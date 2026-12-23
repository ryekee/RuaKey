// 2-bone analytical IK, scapula glide, foot pinning, and skeleton rig binding for RuaKey Shiba Buddy.
// Exposes `window.BuddyIK`.
(() => {
  'use strict';

  const clamp = (v, a, b) => Math.max(a, Math.min(b, v));
  const mix = (a, b, t) => a + (b - a) * t;
  const smoothstep = (a, b, x) => {
    const t = clamp((x - a) / (b - a), 0, 1);
    return t * t * (3 - 2 * t);
  };

  // Case-insensitive lookup helper with common Blender suffix tolerance (e.g. `.001`).
  function findNode(map, names) {
    for (const name of names) {
      if (map.exact.has(name)) return map.exact.get(name);
      const lower = name.toLowerCase();
      if (map.lower.has(lower)) return map.lower.get(lower);
    }
    return null;
  }

  function collectNodes(root) {
    const exact = new Map();
    const lower = new Map();
    const bones = [];
    const skinnedMeshes = [];
    const morphMeshes = [];

    root.traverse(obj => {
      if (obj.name) {
        if (!exact.has(obj.name)) exact.set(obj.name, obj);
        const lc = obj.name.toLowerCase();
        if (!lower.has(lc)) lower.set(lc, obj);
      }
      if (obj.isBone) bones.push(obj);
      if (obj.isSkinnedMesh) skinnedMeshes.push(obj);
      if (obj.isMesh && obj.morphTargetDictionary && obj.morphTargetInfluences) {
        morphMeshes.push(obj);
      }
    });

    // Also inspect skeleton bone arrays in case a bone is unattached to scene traversal.
    for (const sm of skinnedMeshes) {
      if (!sm.skeleton) continue;
      for (const bone of sm.skeleton.bones) {
        if (bone.name && !exact.has(bone.name)) {
          exact.set(bone.name, bone);
          lower.set(bone.name.toLowerCase(), bone);
        }
      }
    }

    return { exact, lower, bones, skinnedMeshes, morphMeshes };
  }

  function snapshotNode(node, THREE) {
    if (!node) return null;
    const restPos = node.position.clone();
    const restQuat = node.quaternion.clone();
    const restScale = node.scale.clone();
    const restWorldPos = new THREE.Vector3();
    const restWorldQuat = new THREE.Quaternion();
    const parentRestWorldQuat = new THREE.Quaternion();
    const parentRestWorldScale = new THREE.Vector3(1, 1, 1);

    node.getWorldPosition(restWorldPos);
    node.getWorldQuaternion(restWorldQuat);
    if (node.parent) {
      node.parent.getWorldQuaternion(parentRestWorldQuat);
      node.parent.getWorldScale(parentRestWorldScale);
    }

    return {
      node,
      restPos,
      restQuat,
      restScale,
      restWorldPos,
      restWorldQuat,
      parentRestWorldQuat,
      parentRestWorldQuatInv: parentRestWorldQuat.clone().invert(),
      parentRestWorldScale,
    };
  }

  // Four tapered ink strokes above the brow, drawn once at bind time.
  function makeTemperMark(THREE, head, brow) {
    if (!head || !brow) return null;
    const canvas = document.createElement('canvas');
    canvas.width = canvas.height = 96;
    const ink = canvas.getContext('2d');
    ink.translate(48, 48);
    ink.rotate(-0.18);
    ink.lineJoin = 'round';
    ink.strokeStyle = '#fff4d9';
    ink.fillStyle = '#c14b3c';
    ink.lineWidth = 4.5;
    for (const length of [34, 40, 30, 36]) {
      ink.beginPath();
      ink.moveTo(4, length);
      ink.quadraticCurveTo(7, 6, 34, 4);
      ink.quadraticCurveTo(34, 11, 24, 14);
      ink.quadraticCurveTo(15, 18, 13, length - 2);
      ink.quadraticCurveTo(7, length + 4, 4, length);
      ink.closePath();
      ink.stroke();
      ink.fill();
      ink.rotate(Math.PI / 2);
    }
    const texture = new THREE.CanvasTexture(canvas);
    texture.colorSpace = THREE.SRGBColorSpace;
    const mark = new THREE.Sprite(new THREE.SpriteMaterial({ map: texture, depthWrite: false }));
    mark.name = 'Shiba_TemperMark';
    head.node.add(mark);
    mark.position.copy(brow.restWorldPos);
    mark.position.x -= 0.15;
    mark.position.y += 0.16;
    mark.position.z += 0.02;
    head.node.worldToLocal(mark.position);
    mark.renderOrder = 20;
    mark.visible = false;
    return mark;
  }

  // Build reusable math scratch objects per rig instance to avoid per-frame allocations.
  function makeScratch(THREE) {
    return {
      v0: new THREE.Vector3(),
      v1: new THREE.Vector3(),
      v2: new THREE.Vector3(),
      v3: new THREE.Vector3(),
      v4: new THREE.Vector3(),
      v5: new THREE.Vector3(),
      v6: new THREE.Vector3(),
      q0: new THREE.Quaternion(),
      q1: new THREE.Quaternion(),
      q2: new THREE.Quaternion(),
      q3: new THREE.Quaternion(),
      e0: new THREE.Euler(0, 0, 0, 'YXZ'),
      e1: new THREE.Euler(0, 0, 0, 'XYZ'),
      m0: new THREE.Matrix4(),
    };
  }

  /**
   * Bind a loaded GLTF scene root and capture all rest transforms for IK & procedural motion.
   * World space convention: Y-up, right-handed, ground y = 0, dog faces +Z.
   * Screen-left (-X) = anatomical right (`shoulderR/upperArmR/foreArmR/pawR`, `earR`, `eyeR`).
   * Screen-right (+X) = anatomical left (`shoulderL/upperArmL/foreArmL/pawL`, `earL`, `eyeL`).
   */
  function bindRig(root, THREE) {
    root.updateMatrixWorld(true);
    const map = collectNodes(root);
    const S = makeScratch(THREE);

    const get = (...names) => snapshotNode(findNode(map, names), THREE);

    const rig = {
      root,
      THREE,
      scratch: S,
      boneCount: map.bones.length,
      skinnedMeshes: map.skinnedMeshes,
      morphMeshes: map.morphMeshes,

      // Spine / head
      pelvis: get('pelvis', 'Pelvis', 'hips', 'Hips', 'root'),
      spine: get('spine', 'Spine', 'spine1'),
      chest: get('chest', 'Chest', 'spine2', 'upperSpine'),
      neck: get('neck', 'Neck'),
      head: get('head', 'Head'),

      // Ears
      earR: get('earR', 'ear_R', 'EarR', 'ear.R'),
      earL: get('earL', 'ear_L', 'EarL', 'ear.L'),

      // Tail
      tail1: get('tail1', 'tail_1', 'Tail1', 'tail.001'),
      tail2: get('tail2', 'tail_2', 'Tail2', 'tail.002'),
      tail3: get('tail3', 'tail_3', 'Tail3', 'tail.003'),

      // Forelegs: screenLeft = anatomical right (R, -X), screenRight = anatomical left (L, +X)
      arms: {
        screenLeft: {
          side: -1,
          shoulder: get('shoulderR', 'shoulder_R', 'ShoulderR', 'shoulder.R'),
          upperArm: get('upperArmR', 'upper_arm_R', 'UpperArmR', 'upperArm.R'),
          foreArm: get('foreArmR', 'fore_arm_R', 'ForeArmR', 'foreArm.R'),
          paw: get('pawR', 'paw_R', 'PawR', 'paw.R'),
          l1: 0.28,
          l2: 0.28,
          restPawWorld: new THREE.Vector3(-0.22, 0.06, 0.44),
          pawSoleOffset: 0.065,
          pawToeOffset: 0.075,
        },
        screenRight: {
          side: 1,
          shoulder: get('shoulderL', 'shoulder_L', 'ShoulderL', 'shoulder.L'),
          upperArm: get('upperArmL', 'upper_arm_L', 'UpperArmL', 'upperArm.L'),
          foreArm: get('foreArmL', 'fore_arm_L', 'ForeArmL', 'foreArm.L'),
          paw: get('pawL', 'paw_L', 'PawL', 'paw.L'),
          l1: 0.28,
          l2: 0.28,
          restPawWorld: new THREE.Vector3(0.22, 0.06, 0.44),
          pawSoleOffset: 0.065,
          pawToeOffset: 0.075,
        },
      },

      // Hind legs
      hindR: get('hindR', 'hind_R', 'HindR', 'hind.R'),
      hindL: get('hindL', 'hind_L', 'HindL', 'hind.L'),

      // Face / collar / idle expression drivers (may be Bones or child Meshes/Groups under head)
      eyeR: get('eyeR', 'eye_R', 'EyeR', 'eye.R'),
      eyeL: get('eyeL', 'eye_L', 'EyeL', 'eye.L'),
      lidR: get('lidR', 'lid_R', 'LidR', 'lid.R'),
      lidL: get('lidL', 'lid_L', 'LidL', 'lid.L'),
      browR: get('browR', 'brow_R', 'BrowR', 'brow.R'),
      browL: get('browL', 'brow_L', 'BrowL', 'brow.L'),
      nose: get('nose', 'Nose'),
      mouth: get('mouth', 'Mouth'),
      collar: get('collar', 'Collar'),
      bell: get('Shiba_Bell', 'bell', 'Bell'),
      yawnMesh: get('Shiba_Yawn', 'yawn', 'Yawn'),
      tongueMesh: get('Shiba_Tongue', 'tongue', 'Tongue'),
      pantMesh: get('Shiba_Pant', 'pant', 'Pant'),
      jawSkin: get('Shiba_Head'),
      pantTongue: get('Shiba_PantTongue'),
      sweatMesh: get('Shiba_Sweat', 'sweat', 'Sweat'),
      yawnOutlines: [],
      tongueOutlines: [],
      bellOutlines: [],
      pantOutlines: [],
      sweatOutlines: [],

      bounds: new THREE.Box3().setFromObject(root),
      allSnapshots: [],
    };

    // Collect ONLY sibling inverted-hull outline meshes attached by BuddyShader for expression/prop meshes.
    // Direct child outlines inherit parent visible/position/quaternion/scale automatically (copying
    // parent transforms onto a direct child would double-apply its local offset!).
    root.traverse(obj => {
      if (!obj.name || !obj.userData?.isOutline) return;
      if (rig.yawnMesh && obj.parent !== rig.yawnMesh.node && obj.name.startsWith(rig.yawnMesh.node.name + '__outline')) {
        rig.yawnOutlines.push(snapshotNode(obj, THREE));
      } else if (rig.tongueMesh && obj.parent !== rig.tongueMesh.node && obj.name.startsWith(rig.tongueMesh.node.name + '__outline')) {
        rig.tongueOutlines.push(snapshotNode(obj, THREE));
      } else if (rig.bell && obj.parent !== rig.bell.node && obj.name.startsWith(rig.bell.node.name + '__outline')) {
        rig.bellOutlines.push(snapshotNode(obj, THREE));
      } else if (rig.pantMesh && obj.parent !== rig.pantMesh.node && obj.name.startsWith(rig.pantMesh.node.name + '__outline')) {
        rig.pantOutlines.push(snapshotNode(obj, THREE));
      } else if (rig.sweatMesh && obj.parent !== rig.sweatMesh.node && obj.name.startsWith(rig.sweatMesh.node.name + '__outline')) {
        rig.sweatOutlines.push(snapshotNode(obj, THREE));
      }
    });

    rig.temperMark = makeTemperMark(THREE, rig.head, rig.browR);

    // Measure foreleg bone lengths & rest paw planting coordinates directly from the GLB.
    const metaOffsets = root.userData?.pawOffsets || window.BuddyDesk?.PAW_OFFSETS || null;
    for (const key of ['screenLeft', 'screenRight']) {
      const arm = rig.arms[key];
      if (arm.upperArm && arm.foreArm && arm.paw) {
        arm.l1 = Math.max(0.05, arm.upperArm.restWorldPos.distanceTo(arm.foreArm.restWorldPos));
        arm.l2 = Math.max(0.05, arm.foreArm.restWorldPos.distanceTo(arm.paw.restWorldPos));
        arm.restPawWorld.copy(arm.paw.restWorldPos);
        arm.pawSoleOffset = metaOffsets && typeof metaOffsets.soleY === 'number'
          ? metaOffsets.soleY
          : clamp(arm.paw.restWorldPos.y - 0.002, 0.03, 0.086);
        arm.pawPadCenterZ = metaOffsets && typeof metaOffsets.padCenterZ === 'number'
          ? metaOffsets.padCenterZ
          : 0.065;
      } else if (arm.upperArm && arm.foreArm) {
        arm.l1 = Math.max(0.05, arm.upperArm.restWorldPos.distanceTo(arm.foreArm.restWorldPos));
        arm.l2 = arm.l1 * 0.9;
      }
    }

    // Collect every bound snapshot for fast reset-to-rest each frame.
    const candidates = [
      rig.pelvis, rig.spine, rig.chest, rig.neck, rig.head,
      rig.earR, rig.earL, rig.tail1, rig.tail2, rig.tail3,
      rig.hindR, rig.hindL,
      rig.eyeR, rig.eyeL, rig.lidR, rig.lidL, rig.browR, rig.browL,
      rig.nose, rig.mouth, rig.collar, rig.bell, rig.yawnMesh, rig.tongueMesh, rig.pantMesh, rig.sweatMesh,
      ...rig.yawnOutlines, ...rig.tongueOutlines, ...rig.bellOutlines, ...rig.pantOutlines, ...rig.sweatOutlines,
      rig.arms.screenLeft.shoulder, rig.arms.screenLeft.upperArm,
      rig.arms.screenLeft.foreArm, rig.arms.screenLeft.paw,
      rig.arms.screenRight.shoulder, rig.arms.screenRight.upperArm,
      rig.arms.screenRight.foreArm, rig.arms.screenRight.paw,
    ];
    for (const snap of candidates) {
      if (snap) rig.allSnapshots.push(snap);
    }

    // Initialize lids, yawn, tongue, pant, and sweat hidden at rest.
    if (rig.lidR) rig.lidR.node.visible = false;
    if (rig.lidL) rig.lidL.node.visible = false;
    if (rig.yawnMesh) rig.yawnMesh.node.visible = false;
    if (rig.tongueMesh) rig.tongueMesh.node.visible = false;
    if (rig.pantMesh) rig.pantMesh.node.visible = false;
    if (rig.pantTongue) rig.pantTongue.node.visible = false;
    if (rig.sweatMesh) rig.sweatMesh.node.visible = false;
    for (const o of rig.yawnOutlines) o.node.visible = false;
    for (const o of rig.tongueOutlines) o.node.visible = false;
    for (const o of rig.pantOutlines) o.node.visible = false;
    for (const o of rig.sweatOutlines) o.node.visible = false;

    return rig;
  }

  function applyEyeGaze(eye, lid, closed, squash, dx, dy, scratch) {
    if (!eye) return;
    eye.node.visible = !(closed && lid);
    const slope = eye.node.userData.gazeSlope;
    const dz = slope ? slope[0] * dx + slope[1] * dy : 0;
    translateWorldDelta(eye, dx, dy, dz, scratch);
    eye.node.scale.set(eye.restScale.x, eye.restScale.y * squash, eye.restScale.z);
  }

  function setShape(mesh, name, weight) {
    const index = mesh.morphTargetDictionary?.[name];
    if (index !== undefined) mesh.morphTargetInfluences[index] = weight;
  }

  function resetToRest(rig) {
    for (let i = 0; i < rig.allSnapshots.length; i++) {
      const s = rig.allSnapshots[i];
      s.node.position.copy(s.restPos);
      s.node.quaternion.copy(s.restQuat);
      s.node.scale.copy(s.restScale);
    }
    rig.root.updateMatrixWorld(true);
  }

  /**
   * Apply a world-space delta rotation (Euler pitch X, yaw Y, roll Z) on top of a bone's rest
   * orientation, completely invariant to Blender bone roll or local axis conventions.
   */
  function rotateWorldDelta(snap, pitchX, yawY, rollZ, S, order = 'YXZ') {
    if (!snap) return;
    S.e0.set(pitchX, yawY, rollZ, order);
    S.q0.setFromEuler(S.e0); // R_w in world space
    // q_local = parentRestWorldQ^-1 * R_w * parentRestWorldQ * restQuat
    snap.node.quaternion
      .copy(snap.parentRestWorldQuatInv)
      .multiply(S.q0)
      .multiply(snap.parentRestWorldQuat)
      .multiply(snap.restQuat);
  }

  /**
   * Apply a world-space delta translation to a bone/node relative to its rest position.
   */
  function translateWorldDelta(snap, dx, dy, dz, S) {
    if (!snap) return;
    S.v0.set(dx, dy, dz).applyQuaternion(snap.parentRestWorldQuatInv);
    const ps = snap.parentRestWorldScale;
    snap.node.position.set(
      snap.restPos.x + S.v0.x / (ps.x || 1),
      snap.restPos.y + S.v0.y / (ps.y || 1),
      snap.restPos.z + S.v0.z / (ps.z || 1)
    );
  }

  /**
   * Rotate a bone in-place by a world-space delta quaternion `qWorld` on top of its CURRENT world orientation.
   */
  function applyWorldDeltaToCurrent(bone, qWorld, S) {
    if (!bone || !bone.parent) return;
    bone.parent.getWorldQuaternion(S.q1); // Q_parent
    bone.getWorldQuaternion(S.q2);        // Q_cur
    S.q3.copy(S.q1).invert().multiply(qWorld).multiply(S.q2);
    bone.quaternion.copy(S.q3);
  }

  /**
   * Solve 2-bone analytical IK for one foreleg with scapula glide, elbow pole alignment,
   * and desk/keycap-level wrist orientation.
   *
   * @param {object} rig - Bound rig from `bindRig`
   * @param {'screenLeft'|'screenRight'} slot - Which foreleg
   * @param {THREE.Vector3} targetWorld - Desired world position of the paw bone (or wrist)
   * @param {object} opts - { lift: 0..1, contact: 0..1, reachWeight: 0..1, wristYaw: rad, elbowOut: 0..1 }
   */
  function solveForelegIK(rig, slot, targetWorld, opts = {}) {
    const arm = rig.arms[slot];
    if (!arm || !arm.upperArm || !arm.foreArm || !arm.paw) return;

    const S = rig.scratch;
    const side = arm.side; // -1 screenLeft (R), +1 screenRight (L)
    const lift = opts.lift || 0;
    const contact = opts.contact !== undefined ? opts.contact : 1;
    const reachWeight = opts.reachWeight || 0;
    const wristYaw = opts.wristYaw || 0;

    // 1. Subtle scapula / shoulder glide STRICTLY locked deep inside the ribcage wall
    // so the arm cap can NEVER detach ("脱模") or pop upward over the collar on extreme reaches.
    if (arm.shoulder) {
      arm.shoulder.node.position.copy(arm.shoulder.restPos);
      arm.shoulder.node.quaternion.copy(arm.shoulder.restQuat);
      arm.shoulder.node.updateMatrixWorld(true);

      const dx = targetWorld.x - arm.restPawWorld.x;
      const dz = targetWorld.z - arm.restPawWorld.z;
      const reachDist = Math.hypot(dx, dz);
      const glideGain = smoothstep(0.04, 0.72, reachDist) * smoothstep(0.0, 0.6, reachWeight);

      // Support arm tucks softly down/back inside the chest; reaching arm glides gently within socket.
      const supportTuck = (1 - smoothstep(0.05, 0.45, reachWeight)) * (opts.torsoHunch || 0);
      const gx = clamp(dx * 0.055 * glideGain, -0.032, 0.032);
      const gz = clamp(dz * 0.068 * glideGain - supportTuck * 0.022, -0.025, 0.045);
      const gy = clamp(-reachDist * 0.028 * glideGain - supportTuck * 0.024 + lift * 0.006, -0.032, 0.008);
      translateWorldDelta(arm.shoulder, gx, gy, gz, S);
      arm.shoulder.node.updateMatrixWorld(true);
    }

    // 2. Start upperArm / foreArm / paw from clean rest local rotations so twist never drifts.
    arm.upperArm.node.quaternion.copy(arm.upperArm.restQuat);
    arm.foreArm.node.quaternion.copy(arm.foreArm.restQuat);
    arm.paw.node.quaternion.copy(arm.paw.restQuat);
    arm.upperArm.node.updateMatrixWorld(true);

    // Joint world positions at current spine pose.
    const A = S.v0; // upperArm world pos
    const B = S.v1; // foreArm world pos
    const C = S.v2; // paw world pos
    arm.upperArm.node.getWorldPosition(A);
    arm.foreArm.node.getWorldPosition(B);
    arm.paw.node.getWorldPosition(C);

    const l1 = arm.l1;
    const l2 = arm.l2;
    const totalLen = l1 + l2;

    // 3. Vector from shoulder joint A to target T with ground-plane-preserving reach cap.
    // When target exceeds arm length, clamp HORIZONTAL XZ reach while preserving exact target Y
    // so the paw sole ALWAYS lands flush on the keycap/trackpad surface with ZERO air gap!
    const toTarget = S.v3.subVectors(targetWorld, A);
    const rawDist = toTarget.length();
    const minDist = Math.max(0.06, Math.abs(l1 - l2) + 0.025);
    const softStart = totalLen * 0.93;
    const softMax = totalLen * 0.992;

    if (rawDist > softStart) {
      const span = Math.max(0.008, softMax - softStart);
      const clampedDist = Math.min(softMax, softStart + span * (1 - Math.exp(-(rawDist - softStart) / span)));
      const dy = toTarget.y;
      if (Math.abs(dy) < clampedDist * 0.96) {
        // Keep exact vertical contact Y; only trim excess horizontal reach.
        const maxHoriz = Math.sqrt(Math.max(1e-5, clampedDist * clampedDist - dy * dy));
        const curHoriz = Math.hypot(toTarget.x, toTarget.z);
        if (curHoriz > maxHoriz) {
          const s = maxHoriz / curHoriz;
          toTarget.x *= s;
          toTarget.z *= s;
        }
      } else {
        toTarget.multiplyScalar(clampedDist / (rawDist || 1));
      }
    }

    const effDist = toTarget.length();
    const D = clamp(effDist, minDist, softMax);
    const u = S.v4.copy(toTarget).divideScalar(effDist > 1e-5 ? effDist : 1);

    // 4. C1-continuous Shiba elbow pole (zero threshold snapping during rapid typing!):
    // points cleanly backward (-Z) and slightly downward/outward so forearm outlines never pop.
    const reachBlend = smoothstep(0.05, 0.50, reachWeight);
    const elbowOut = mix(0.32, 0.18 + (opts.elbowOut || 0) * 0.12, reachBlend);
    const elbowDown = mix(-0.34, -0.22, reachBlend);
    const pole = S.v5.set(side * elbowOut, elbowDown, -1.0).normalize();
    // Project pole perpendicular to u.
    const dot = pole.dot(u);
    pole.addScaledVector(u, -dot);
    if (pole.lengthSq() < 1e-5) {
      pole.set(side * 0.5, 0, -1).addScaledVector(u, -(side * 0.5 * u.x - u.z));
    }
    pole.normalize();

    // 5. Law of Cosines for shoulder bend angle.
    const cosAlpha = clamp((l1 * l1 + D * D - l2 * l2) / (2 * l1 * D), -1, 1);
    const sinAlpha = Math.sqrt(Math.max(0, 1 - cosAlpha * cosAlpha));

    // Desired elbow world position E and clamped wrist position W.
    const E = S.v6.copy(A)
      .addScaledVector(u, l1 * cosAlpha)
      .addScaledVector(pole, l1 * sinAlpha);

    // 6. Rotate upperArm so (B - A) aligns with (E - A).
    const curUpperDir = B.clone().sub(A).normalize();
    const desUpperDir = E.clone().sub(A).normalize();
    S.q0.setFromUnitVectors(curUpperDir, desUpperDir);
    applyWorldDeltaToCurrent(arm.upperArm.node, S.q0, S);
    arm.upperArm.node.updateMatrixWorld(true);

    // 7. Re-read foreArm and paw positions, rotate foreArm so (C' - E') aligns with (W - E').
    arm.foreArm.node.getWorldPosition(B);
    arm.paw.node.getWorldPosition(C);
    const W = S.v3.copy(A).addScaledVector(u, D);

    const curForeDir = C.clone().sub(B).normalize();
    const desForeDir = W.clone().sub(B).normalize();
    if (curForeDir.lengthSq() > 1e-6 && desForeDir.lengthSq() > 1e-6) {
      S.q0.setFromUnitVectors(curForeDir, desForeDir);
      applyWorldDeltaToCurrent(arm.foreArm.node, S.q0, S);
      arm.foreArm.node.updateMatrixWorld(true);
    }

    // 8. Wrist / paw orientation:
    // Keep paw flat/level on desk or keycap when planted (`contact -> 1`), and flex wrist down
    // gently when lifted mid-arc (`lift -> 1`, matching "屈腕回收"). Clamped yaw avoids shaft twist snaps.
    arm.paw.node.parent.getWorldQuaternion(S.q1); // current foreArm world quat
    // Desired paw world quat starts from its rest world quat (already flat on desk!) + yaw/pitch tweaks.
    const flexPitch = clamp(lift, 0, 1) * 0.28 * (1 - contact * 0.7);
    const safeYaw = clamp(wristYaw, -0.28, 0.28);
    S.e0.set(flexPitch, safeYaw, 0, 'YXZ');
    S.q0.setFromEuler(S.e0).multiply(arm.paw.restWorldQuat);

    // Blend between following the forearm and staying level on the surface.
    arm.paw.node.getWorldQuaternion(S.q2);
    const levelBlend = clamp(0.65 + 0.35 * contact, 0, 1);
    S.q2.slerp(S.q0, levelBlend);

    // Convert desired world quat back to paw local space.
    arm.paw.node.quaternion.copy(S.q1).invert().multiply(S.q2);
    arm.paw.node.updateMatrixWorld(true);
  }

  /**
   * Apply a full high-level Shiba pose produced by `BuddyMotion` onto the bound rig.
   */
  function applyPose(rig, pose) {
    if (!rig) return;
    const S = rig.scratch;

    // 1. Reset entire rig to clean rest transforms before applying procedural pose + IK.
    resetToRest(rig);

    const shift = pose.shift || 0;       // sideways chest shift (-X screen-left, +X screen-right)
    const hunch = pose.hunch || 0;       // forward chest lean (+Z)
    const squash = pose.squash || 0;     // downward chest dip / strike bounce
    const breathe = pose.breathe || 0;

    // 2. Pelvis stays grounded & firmly seated on the desk (haunches & hind legs stay pinned at y=0!).
    // Zero roll and zero vertical lift so neither hind foot ever leaves the desk plane.
    let pelvisPitch = 0;
    let pelvisYaw = 0;
    const pelvisRoll = 0;
    if (rig.pelvis) {
      pelvisPitch = clamp(hunch * 0.04, -0.02, 0.05);
      pelvisYaw = clamp(shift * 0.05, -0.05, 0.05);
      rotateWorldDelta(rig.pelvis, pelvisPitch, pelvisYaw, 0, S);
      translateWorldDelta(rig.pelvis, shift * 0.02, 0, clamp(hunch * 0.03, -0.01, 0.04), S);
    }

    // Counter-rotate hind legs so haunches & hind paws stay rock-solid on y = 0.
    if (rig.hindR) {
      rotateWorldDelta(rig.hindR, -pelvisPitch, -pelvisYaw * 0.6, 0, S);
    }
    if (rig.hindL) {
      rotateWorldDelta(rig.hindL, -pelvisPitch, -pelvisYaw * 0.6, 0, S);
    }

    // 3. Spine + Chest carry the forward reach, diagonal lean, strike squash, and subtle breathing
    // while keeping the supporting shoulder tucked below the collar and within comfortable arm reach.
    let spinePitch = 0;
    let spineYaw = 0;
    let spineRoll = 0;
    if (rig.spine) {
      spinePitch = clamp(hunch * 0.38 + squash * 0.14, -0.08, 0.42);
      spineYaw = clamp(shift * 0.34, -0.32, 0.32);
      spineRoll = clamp(-shift * 0.14, -0.15, 0.15);
      rotateWorldDelta(rig.spine, spinePitch, spineYaw, spineRoll, S);
      translateWorldDelta(
        rig.spine,
        shift * 0.22,
        -squash * 0.055 + breathe * 0.010,
        hunch * 0.16,
        S
      );
    }

    let chestPitch = 0;
    let chestYaw = 0;
    let chestRoll = 0;
    if (rig.chest) {
      chestPitch = clamp(hunch * 0.24 + squash * 0.10, -0.06, 0.26);
      chestYaw = clamp(shift * 0.24, -0.24, 0.24);
      chestRoll = clamp(-shift * 0.08, -0.10, 0.10);
      rotateWorldDelta(rig.chest, chestPitch, chestYaw, chestRoll, S);
      translateWorldDelta(
        rig.chest,
        shift * 0.12,
        -squash * 0.03,
        hunch * 0.10,
        S
      );
      const bs = 1 + breathe * 0.014;
      rig.chest.node.scale.set(
        rig.chest.restScale.x * bs,
        rig.chest.restScale.y * (1 + breathe * 0.008 - squash * 0.025),
        rig.chest.restScale.z * bs
      );
    }

    // 4. Neck + Head: 100% exact counter-pitch/roll/yaw against torso lean so the Shiba's face
    // ALWAYS stays upright & readable to the camera even during deep forward key reaches!
    const headYaw = pose.headYaw || 0;
    const headPitch = pose.headPitch || 0;
    const headRoll = pose.headRoll || 0;

    const torsoPitch = pelvisPitch + spinePitch + chestPitch;
    const torsoYaw = pelvisYaw + spineYaw + chestYaw;
    const torsoRoll = pelvisRoll + spineRoll + chestRoll;

    // Neck absorbs 45% of counter-rotation + 30% of expressive head pose.
    if (rig.neck) {
      rotateWorldDelta(
        rig.neck,
        -torsoPitch * 0.45 + headPitch * 0.30,
        -torsoYaw * 0.35 + headYaw * 0.30,
        -torsoRoll * 0.45 + headRoll * 0.25,
        S
      );
    }
    // Head completes the remaining exact world-aligned target orientation (zero downward face dive!).
    if (rig.head) {
      rig.head.node.parent.updateMatrixWorld(true);
      rig.head.node.parent.getWorldQuaternion(S.q1); // current neck world quat
      S.e0.set(headPitch, headYaw, headRoll, 'YXZ');
      S.q0.setFromEuler(S.e0).multiply(rig.head.restWorldQuat); // exact desired world quat
      rig.head.node.quaternion.copy(S.q1).invert().multiply(S.q0);
    }

    if (rig.temperMark) {
      const anger = clamp(pose.angerShow || 0, 0, 1);
      rig.temperMark.visible = anger > 0.015;
      if (rig.temperMark.visible) {
        rig.temperMark.scale.setScalar(0.21 * (0.66 + 0.34 * anger));
        rig.temperMark.material.opacity = anger;
      }
    }

    // 5. Ears: Shiba ears perk/bounce slightly with excitement, plus independent twitch.
    const earPerk = pose.earPerk || 0;
    const earTwitchL = pose.earTwitchL || 0; // screen-left (earR)
    const earTwitchR = pose.earTwitchR || 0; // screen-right (earL)
    if (rig.earR) {
      rotateWorldDelta(rig.earR, -earPerk * 0.12 + earTwitchL * 0.18, 0, earPerk * 0.14 - earTwitchL * 0.28, S);
    }
    if (rig.earL) {
      rotateWorldDelta(rig.earL, -earPerk * 0.12 + earTwitchR * 0.18, 0, -earPerk * 0.14 + earTwitchR * 0.28, S);
    }

    // 5b. Japanese Gold Bell (`Shiba_Bell`) pendulum under the red collar:
    // Pivoted at top ring hanging down (-Y); negative pitch swings bottom FORWARD (+Z) away from chest ruff
    // so it hangs naturally with gravity during forward hunch and never clips into the chest!
    if (rig.bell) {
      const bellPitch = clamp(pose.bellPitch || 0, -0.32, 0.08);
      const bellRoll = clamp(pose.bellRoll || 0, -0.36, 0.36);
      rotateWorldDelta(rig.bell, bellPitch, 0, bellRoll, S);
      for (let i = 0; i < rig.bellOutlines.length; i++) {
        const o = rig.bellOutlines[i].node;
        o.position.copy(rig.bell.node.position);
        o.quaternion.copy(rig.bell.node.quaternion);
        o.scale.copy(rig.bell.node.scale);
      }
    }

    // 6. Tail: Curled Shiba tail with cascading spring wag (tail1 -> tail2 -> tail3 wave) & inertia.
    const tailWag = pose.tailWag || 0;
    const tailWag1 = pose.tailWag1 !== undefined ? pose.tailWag1 : tailWag;
    const tailWag2 = pose.tailWag2 !== undefined ? pose.tailWag2 : tailWag;
    const tailWag3 = pose.tailWag3 !== undefined ? pose.tailWag3 : tailWag;
    const tailLift = pose.tailLift || 0;
    if (rig.tail1) {
      rotateWorldDelta(rig.tail1, -tailLift * 0.14, tailWag1 * 0.30, tailWag1 * 0.18, S);
    }
    if (rig.tail2) {
      rotateWorldDelta(rig.tail2, -tailLift * 0.10, tailWag2 * 0.38, tailWag2 * 0.24, S);
    }
    if (rig.tail3) {
      rotateWorldDelta(rig.tail3, -tailLift * 0.08, tailWag3 * 0.46, tailWag3 * 0.30, S);
    }

    // 7. Face drivers: Bean eyes gaze shift, blink arc swap, expressive eyebrows, idle yawn & nose-lick.
    const gazeX = clamp(pose.gazeX || 0, -1, 1); // -1 screen-left, +1 screen-right
    const gazeY = clamp(pose.gazeY || 0, -1, 1); // -1 screen-up, +1 screen-down
    const blink = clamp(pose.blink || 0, 0, 1);
    const browRaise = clamp(pose.browRaise || 0, -1, 1);
    const browTilt = clamp(pose.browTilt || 0, -1, 1);
    const yawnOpen = clamp(pose.yawnOpen || 0, 0, 1);
    const tongueOut = clamp(pose.tongueOut || 0, 0, 1);
    const tongueWipe = clamp(pose.tongueWipe || 0, -1, 1);
    const pantOpen = clamp(pose.pantOpen || 0, 0, 1);
    const pantBounce = clamp(pose.pantBounce || 0, -1, 1);
    const sweatShow = clamp(pose.sweatShow || 0, 0, 1);
    const sweatDrop = clamp(pose.sweatDrop || 0, 0, 1);

    const eyesClosed = blink > 0.48;
    const eyeSquashY = eyesClosed ? 0.08 : clamp(1 - blink * 0.85, 0.12, 1);
    const eyeShiftX = gazeX * 0.022;
    const eyeShiftY = -gazeY * 0.017;

    applyEyeGaze(rig.eyeR, rig.lidR, eyesClosed, eyeSquashY, eyeShiftX, eyeShiftY, S);
    applyEyeGaze(rig.eyeL, rig.lidL, eyesClosed, eyeSquashY, eyeShiftX, eyeShiftY, S);
    if (rig.lidR) rig.lidR.node.visible = eyesClosed;
    if (rig.lidL) rig.lidL.node.visible = eyesClosed;

    if (rig.pantTongue && rig.pantMesh && rig.tongueMesh && rig.jawSkin) {
      // The upper lip and whiskers stay painted on the head. Interpolate
      // between closed, half and full models of the muzzle, jaw and tongue.
      const yawn = yawnOpen;
      const pant = Math.min(1 - yawn, pantOpen) * (0.91 + 0.09 * pantBounce);
      const lick = Math.min(1 - yawn - pant, tongueOut);
      const open = Math.max(pant, yawn);
      const aperture = rig.pantMesh.node;
      const hangingTongue = rig.pantTongue.node;
      const lickTongue = rig.tongueMesh.node;
      aperture.visible = open > 0.025;
      hangingTongue.visible = open > 0.08;
      lickTongue.visible = lick > 0.06;
      const yawnHalf = 2 * Math.min(yawn, 1 - yawn);
      const yawnFull = Math.max(0, 2 * yawn - 1);
      // Yawning takes over from panting. Even during interruption these
      // in-between weights must form a convex mix of fitted surfaces.
      const pantShare = 1 - yawnHalf - yawnFull;
      const pantHalf = 2 * Math.min(pant, 1 - pant) * pantShare;
      const pantFull = Math.max(0, 2 * pant - 1) * pantShare;
      setShape(rig.jawSkin.node, 'jawOpen', 0.62 * (0.5 * pantHalf + pantFull) + yawn);
      setShape(aperture, 'pantHalf', pantHalf);
      setShape(aperture, 'pantFull', pantFull);
      setShape(aperture, 'yawnHalf', yawnHalf);
      setShape(aperture, 'yawnFull', yawnFull);
      // The tongue's basis is full pant (and, on its own mesh, full lick).
      setShape(hangingTongue, 'tucked', Math.max(0, 1 - pantHalf - pantFull - yawnHalf - yawnFull));
      setShape(hangingTongue, 'pantHalf', pantHalf);
      setShape(hangingTongue, 'yawnHalf', yawnHalf);
      setShape(hangingTongue, 'yawnFull', yawnFull);
      setShape(lickTongue, 'tucked', Math.max(0, 1 - 2 * lick));
      setShape(lickTongue, 'lickHalf', 2 * Math.min(lick, 1 - lick));
    } else {
      // Older review GLBs use separate rigid facial parts.
      // Hide resting closed smile line cleanly while yawning wide or panting.
      if (rig.mouth) {
        rig.mouth.node.visible = yawnOpen < 0.22 && pantOpen < 0.18;
      }

      // Idle yawn mouth (`Shiba_Yawn`): opens smoothly downward from top-center pivot below philtrum.
      if (rig.yawnMesh) {
        const showYawn = yawnOpen > 0.03;
        rig.yawnMesh.node.visible = showYawn;
        if (showYawn) {
          const sx = 0.65 + 0.40 * yawnOpen;
          const sy = Math.max(0.05, yawnOpen);
          rig.yawnMesh.node.scale.set(
            rig.yawnMesh.restScale.x * sx,
            rig.yawnMesh.restScale.y * sy,
            rig.yawnMesh.restScale.z
          );
        }
        for (let i = 0; i < rig.yawnOutlines.length; i++) {
          const o = rig.yawnOutlines[i].node;
          o.visible = showYawn;
          if (showYawn) {
            o.position.copy(rig.yawnMesh.node.position);
            o.quaternion.copy(rig.yawnMesh.node.quaternion);
            o.scale.copy(rig.yawnMesh.node.scale);
          }
        }
      }

      // Idle nose-lick (`Shiba_Tongue`): curls upward right across the lower edge of the brown nose tip;
      // direct child outline inherits visibility & transform automatically.
      if (rig.tongueMesh) {
        const showTongue = tongueOut > 0.03;
        rig.tongueMesh.node.visible = showTongue;
        if (showTongue) {
          const sx = 0.80 + 0.24 * tongueOut;
          const sy = 0.08 + 1.18 * tongueOut;
          const sz = 0.78 + 0.28 * tongueOut;
          rig.tongueMesh.node.scale.set(
            rig.tongueMesh.restScale.x * sx,
            rig.tongueMesh.restScale.y * sy,
            rig.tongueMesh.restScale.z * sz
          );
          rotateWorldDelta(
            rig.tongueMesh,
            -0.18 * tongueOut,
            tongueWipe * 0.14,
            tongueWipe * 0.26,
            S
          );
          translateWorldDelta(
            rig.tongueMesh,
            tongueWipe * 0.012,
            tongueOut * 0.020,
            tongueOut * 0.008,
            S
          );
        }
        for (let i = 0; i < rig.tongueOutlines.length; i++) {
          const o = rig.tongueOutlines[i].node;
          o.visible = showTongue;
          if (showTongue) {
            o.position.copy(rig.tongueMesh.node.position);
            o.quaternion.copy(rig.tongueMesh.node.quaternion);
            o.scale.copy(rig.tongueMesh.node.scale);
          }
        }
      }

      // Tired panting mouth + lolling pink tongue (`Shiba_Pant`): hidden immediately if yawn/noseLick runs.
      if (rig.pantMesh) {
        const showPant = pantOpen > 0.03 && yawnOpen < 0.08 && tongueOut < 0.08;
        rig.pantMesh.node.visible = showPant;
        if (showPant) {
          const sx = 0.78 + 0.24 * pantOpen;
          const sy = Math.max(0.06, pantOpen * (0.94 + 0.16 * pantBounce));
          const sz = 0.80 + 0.22 * pantOpen;
          rig.pantMesh.node.scale.set(
            rig.pantMesh.restScale.x * sx,
            rig.pantMesh.restScale.y * sy,
            rig.pantMesh.restScale.z * sz
          );
          rotateWorldDelta(rig.pantMesh, 0.09 * pantBounce * pantOpen, 0, 0, S);
        }
        for (let i = 0; i < rig.pantOutlines.length; i++) {
          const o = rig.pantOutlines[i].node;
          o.visible = showPant;
          if (showPant) {
            o.position.copy(rig.pantMesh.node.position);
            o.quaternion.copy(rig.pantMesh.node.quaternion);
            o.scale.copy(rig.pantMesh.node.scale);
          }
        }
      }
    }

    // Cute picture-book sweat drop (`Shiba_Sweat`) near upper-right temple when fatigued/panting.
    if (rig.sweatMesh) {
      const showSweat = sweatShow > 0.03;
      rig.sweatMesh.node.visible = showSweat;
      if (showSweat) {
        const sc = (0.62 + 0.38 * sweatShow) * (1 + 0.05 * pantBounce);
        rig.sweatMesh.node.scale.set(
          rig.sweatMesh.restScale.x * sc,
          rig.sweatMesh.restScale.y * sc,
          rig.sweatMesh.restScale.z * sc
        );
        translateWorldDelta(rig.sweatMesh, 0, -sweatDrop * 0.045, 0, S);
      }
      for (let i = 0; i < rig.sweatOutlines.length; i++) {
        const o = rig.sweatOutlines[i].node;
        o.visible = showSweat;
        if (showSweat) {
          o.position.copy(rig.sweatMesh.node.position);
          o.quaternion.copy(rig.sweatMesh.node.quaternion);
          o.scale.copy(rig.sweatMesh.node.scale);
        }
      }
    }

    // Eyebrows: lift on upward/curious gaze, soften during blink, subtle tilt when focused.
    const browY = (browRaise * 0.020) - (blink * 0.011) - (gazeY * 0.008);
    const browX = gazeX * 0.010;
    if (rig.browR) {
      translateWorldDelta(rig.browR, browX, browY, 0, S);
      rotateWorldDelta(rig.browR, 0, 0, browTilt * 0.16 + browRaise * 0.08, S);
    }
    if (rig.browL) {
      translateWorldDelta(rig.browL, browX, browY, 0, S);
      rotateWorldDelta(rig.browL, 0, 0, -browTilt * 0.16 - browRaise * 0.08, S);
    }

    // Morph target blink support if a hot-swapped GLB uses blendshapes.
    for (let i = 0; i < rig.morphMeshes.length; i++) {
      const m = rig.morphMeshes[i];
      const dict = m.morphTargetDictionary;
      if (dict.blink !== undefined) m.morphTargetInfluences[dict.blink] = blink;
      if (dict.blinkR !== undefined) m.morphTargetInfluences[dict.blinkR] = blink;
      if (dict.blinkL !== undefined) m.morphTargetInfluences[dict.blinkL] = blink;
    }

    // Update world matrices after spine/head transforms before solving foreleg IK!
    rig.root.updateMatrixWorld(true);

    // 8. Foreleg 2-bone IK + Foot Pinning:
    // Both paws are ALWAYS solved in world space after spine/chest movement, so any paw
    // targeting its rest position remains PINNED to the desk while the body leans!
    const leftOpts = Object.assign({ torsoHunch: hunch }, pose.pawLeftOpts || {});
    const rightOpts = Object.assign({ torsoHunch: hunch }, pose.pawRightOpts || {});

    if (pose.pawLeftTarget) {
      solveForelegIK(rig, 'screenLeft', pose.pawLeftTarget, leftOpts);
    } else {
      solveForelegIK(rig, 'screenLeft', rig.arms.screenLeft.restPawWorld, { contact: 1, lift: 0, reachWeight: 0, torsoHunch: hunch });
    }

    if (pose.pawRightTarget) {
      solveForelegIK(rig, 'screenRight', pose.pawRightTarget, rightOpts);
    } else {
      solveForelegIK(rig, 'screenRight', rig.arms.screenRight.restPawWorld, { contact: 1, lift: 0, reachWeight: 0, torsoHunch: hunch });
    }

    rig.root.updateMatrixWorld(true);
  }

  window.BuddyIK = {
    bindRig,
    resetToRest,
    solveForelegIK,
    applyPose,
  };
})();
