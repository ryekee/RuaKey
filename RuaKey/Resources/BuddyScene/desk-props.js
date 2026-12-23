/* RuaKey White Shiba — Stylized 3D Watercolor & Ink Desk Props
 * Exposes window.BuddyDesk
 *
 * Builds:
 *   1. Stylized 3D keyboard around (0.22, 0.0, 1.18), width ~1.96, depth ~0.76,
 *      gently sloped toward the dog (space row nearest dog, mirrored left/right).
 *      Supports both built-in default 60%/MacBook layout AND custom Swift KBLayout layoutSpec:
 *      { id, boardW, boardH, clusters: [{ localW, localH, centerX, centerY, rotation,
 *        keys: [{ i, x, y, w, h, control, space }] }] }
 *   2. Stylized 3D Magic Trackpad on screen-left (-1.05, 0.0, 0.85), angled toward dog.
 * Both styled with warm cream/beige watercolor fill + #4F3A2D warm brown ink outlines.
 */
(function () {
  'use strict';

  const KEYBOARD_POS = { x: 0.18, y: 0.0, z: 0.94 };
  const KEYBOARD_TILT_X = 0.050; // far edge slightly raised, gently sloping toward dog
  const MAX_BOARD_W = 1.56;
  const MAX_BOARD_D = 0.62;

  const TRACKPAD_POS = { x: -0.86, y: 0.0, z: 0.66 };
  const TRACKPAD_ROT = { x: 0.045, y: -0.20, z: 0.0 };
  const PAD_W = 0.38;
  const PAD_D = 0.30;
  const PAD_H = 0.036;

  const PALETTE = {
    ink: '#4F3A2D',
    caseFill: '#D8C7B2',
    caseShade: '#C4B099',
    plateFill: '#BFA992',
    capBaseTop: '#F8F0E3',
    capBaseSide: '#E5D6C3',
    capModTop: '#ECE0CE',
    capModSide: '#D5C3AD',
    capAccentTop: '#EBC398',
    capAccentSide: '#D4A576',
    capHit: '#F0AE5D',
    padBase: '#D5C5B2',
    padSurface: '#F8F0E4',
    padPressed: '#EBDEC9',
  };

  function clamp(v, lo, hi) {
    return v < lo ? lo : v > hi ? hi : v;
  }

  function approach(rate, dt) {
    return 1 - Math.exp(-rate * Math.max(0, dt));
  }

  function colorSpaceChunk(THREE) {
    if (THREE && THREE.ShaderChunk && THREE.ShaderChunk.colorspace_fragment) {
      return '#include <colorspace_fragment>';
    }
    return '#include <encodings_fragment>';
  }

  function createDefaultLayoutSpec() {
    // Clean 60% / MacBook-inspired layout in standard `u` coordinates (privacy-safe: geometry only)
    const rowDefs = [
      // y=0: Number row (15u total)
      [[1, 1], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [2, 1]],
      // y=1: QWERTY row
      [[1.5, 1], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1.5, 1]],
      // y=2: Home row
      [[1.75, 1], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [2.25, 1]],
      // y=3: Bottom alpha row
      [[2.25, 1], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1, 0], [1.75, 1], [1, 1]],
      // y=4: Spacebar row (nearest dog)
      [[1.25, 1], [1.25, 1], [1.25, 1], [6.25, 0, true], [1.25, 1], [1.25, 1], [1.25, 1], [1.25, 1]],
    ];
    const keys = [];
    let idx = 0;
    for (let r = 0; r < rowDefs.length; r++) {
      let x = 0;
      for (const entry of rowDefs[r]) {
        const w = entry[0];
        const control = Boolean(entry[1]);
        const space = Boolean(entry[2]);
        keys.push({ i: idx++, x, y: r, w, h: 1, control, space });
        x += w;
      }
    }
    return {
      id: 'default60',
      boardW: 15,
      boardH: 5,
      clusters: [{
        localW: 15,
        localH: 5,
        centerX: 7.5,
        centerY: 2.5,
        rotation: 0,
        keys,
      }],
    };
  }

  function makeWatercolorPropMat(THREE, hexColor, shadeHex, isBackOutline) {
    if (isBackOutline) {
      return new THREE.MeshBasicMaterial({
        color: new THREE.Color(hexColor),
        side: THREE.BackSide,
      });
    }
    const base = new THREE.Color(hexColor);
    const shade = new THREE.Color(shadeHex || hexColor);
    return new THREE.ShaderMaterial({
      uniforms: {
        uColor: { value: base },
        uShade: { value: shade },
      },
      vertexShader: `
        varying vec3 vNormalView;
        varying vec3 vLocalPos;
        void main() {
          vLocalPos = position;
          vNormalView = normalize(normalMatrix * normal);
          gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
        }
      `,
      fragmentShader: `
        uniform vec3 uColor;
        uniform vec3 uShade;
        varying vec3 vNormalView;
        varying vec3 vLocalPos;

        float hash21(vec2 p) {
          p = fract(p * vec2(127.1, 311.7));
          p += dot(p, p + 34.1);
          return fract(p.x * p.y);
        }

        void main() {
          vec3 n = normalize(vNormalView);
          float lit = smoothstep(-0.4, 0.85, dot(n, normalize(vec3(-0.35, 0.78, 0.52))));
          vec3 col = mix(uShade, uColor, mix(0.62, 1.0, lit));
          float grain = (hash21(floor(vLocalPos.xz * 48.0)) - 0.5) * 0.025;
          col *= 1.0 + grain;
          gl_FragColor = vec4(col, 1.0);
          ${colorSpaceChunk(THREE)}
        }
      `,
    });
  }

  function roundedSlabGeo(THREE, w, d, h, radius) {
    const r = Math.min(radius, w * 0.45, d * 0.45);
    const s = new THREE.Shape();
    const x0 = -w / 2;
    const z0 = -d / 2;
    s.moveTo(x0 + r, z0);
    s.lineTo(x0 + w - r, z0);
    s.quadraticCurveTo(x0 + w, z0, x0 + w, z0 + r);
    s.lineTo(x0 + w, z0 + d - r);
    s.quadraticCurveTo(x0 + w, z0 + d, x0 + w - r, z0 + d);
    s.lineTo(x0 + r, z0 + d);
    s.quadraticCurveTo(x0, z0 + d, x0, z0 + d - r);
    s.lineTo(x0, z0 + r);
    s.quadraticCurveTo(x0, z0, x0 + r, z0);
    const geo = new THREE.ExtrudeGeometry(s, {
      depth: h,
      bevelEnabled: false,
      curveSegments: 6,
    });
    geo.rotateX(Math.PI / 2);
    geo.translate(0, h, 0);
    geo.computeVertexNormals();
    return geo;
  }

  function makeOutlinedSlab(THREE, w, d, h, radius, fillMat, inkMat, outlinePad) {
    const grp = new THREE.Group();
    const fillGeo = roundedSlabGeo(THREE, w, d, h, radius);
    const fillMesh = new THREE.Mesh(fillGeo, fillMat);
    const pad = outlinePad || 0.016;
    const rimGeo = roundedSlabGeo(THREE, w + pad * 2, d + pad * 2, h + pad * 1.4, radius + pad * 0.7);
    rimGeo.translate(0, -pad * 0.6, 0);
    const rimMesh = new THREE.Mesh(rimGeo, inkMat);
    rimMesh.renderOrder = -1;
    grp.add(rimMesh, fillMesh);
    grp.userData.fillMesh = fillMesh;
    grp.userData.rimMesh = rimMesh;
    return grp;
  }

  function create(scene, THREE, layoutSpec) {
    const root = new THREE.Group();
    root.name = 'BuddyDesk';
    scene.add(root);

    const inkMat = makeWatercolorPropMat(THREE, PALETTE.ink, PALETTE.ink, true);
    const inkLineMat = new THREE.MeshBasicMaterial({ color: new THREE.Color(PALETTE.ink) });
    const caseMat = makeWatercolorPropMat(THREE, PALETTE.caseFill, PALETTE.caseShade, false);
    const plateMat = makeWatercolorPropMat(THREE, PALETTE.plateFill, '#B29B83', false);
    const baseSideMat = makeWatercolorPropMat(THREE, PALETTE.capBaseSide, '#D6C4AE', false);
    const modSideMat = makeWatercolorPropMat(THREE, PALETTE.capModSide, '#C4B098', false);
    const accentSideMat = makeWatercolorPropMat(THREE, PALETTE.capAccentSide, '#C19263', false);

    // Tapered frustum keycap geometry (unit footprint, unit height)
    const capGeo = new THREE.CylinderGeometry(Math.SQRT1_2 * 0.80, Math.SQRT1_2 * 0.98, 1, 4, 1);
    capGeo.rotateY(Math.PI / 4);
    capGeo.translate(0, 0.5, 0);
    capGeo.computeVertexNormals();

    // Subtle ink outline frame around keycap base for crisp picture-book readability
    const capRimGeo = new THREE.CylinderGeometry(Math.SQRT1_2 * 0.87, Math.SQRT1_2 * 1.04, 1.06, 4, 1);
    capRimGeo.rotateY(Math.PI / 4);
    capRimGeo.translate(0, 0.49, 0);

    const hitColor = new THREE.Color(PALETTE.capHit);

    // --- Keyboard Group ---
    const keyboardGroup = new THREE.Group();
    keyboardGroup.name = 'BuddyKeyboard';
    keyboardGroup.position.set(KEYBOARD_POS.x, KEYBOARD_POS.y, KEYBOARD_POS.z);
    keyboardGroup.rotation.x = KEYBOARD_TILT_X;
    root.add(keyboardGroup);

    const CASE_H = 0.070;
    const CAP_H = 0.042;
    const PRESS_DEPTH = 0.024;

    const state = {
      layout: null,
      keys: [],
      keyByIndex: new Map(),
      uScale: 0.125,
      boardW: 1.96,
      boardD: 0.76,
      trackpadDown: false,
      trackpadPress: 0,
      trackpadPulseTimer: 0,
    };

    function clearKeyboardMeshes() {
      while (keyboardGroup.children.length > 0) {
        const ch = keyboardGroup.children[0];
        keyboardGroup.remove(ch);
      }
      state.keys = [];
      state.keyByIndex.clear();
    }

    function normalizeLayoutSpec(spec) {
      if (!spec || !Array.isArray(spec.clusters) || spec.clusters.length === 0) {
        return createDefaultLayoutSpec();
      }
      return spec;
    }

    function setLayout(spec) {
      clearKeyboardMeshes();
      const layout = normalizeLayoutSpec(spec);
      state.layout = layout;

      const boardWu = Math.max(1, Number(layout.boardW) || 15);
      const boardHu = Math.max(1, Number(layout.boardH) || 5);
      // Fit cleanly inside the desk footprint without hitting the Magic Trackpad
      const uScale = Math.min((MAX_BOARD_W - 0.14) / boardWu, (MAX_BOARD_D - 0.14) / boardHu);
      state.uScale = uScale;

      const padU = 0.42;
      const fullW = (boardWu + padU * 2) * uScale;
      const fullD = (boardHu + padU * 2) * uScale;
      state.boardW = fullW;
      state.boardD = fullD;

      // Outer rounded watercolor case with warm brown ink outline
      const caseSlab = makeOutlinedSlab(THREE, fullW, fullD, CASE_H, 0.055, caseMat, inkMat, 0.018);
      keyboardGroup.add(caseSlab);

      // Subtle inner recessed plate
      const plateGeo = roundedSlabGeo(THREE, fullW - 0.06, fullD - 0.06, 0.008, 0.038);
      const plateMesh = new THREE.Mesh(plateGeo, plateMat);
      plateMesh.position.y = CASE_H;
      keyboardGroup.add(plateMesh);

      // Build keys across all clusters (supports flat boards AND split/angled Alice!)
      let autoIndex = 0;
      const halfWu = boardWu * 0.5;
      const halfHu = boardHu * 0.5;

      // Track min/max in board local space for zone resolution
      let minLx = Infinity, maxLx = -Infinity, minLz = Infinity, maxLz = -Infinity;

      for (const cluster of layout.clusters) {
        const cx = Number(cluster.centerX) || halfWu;
        const cy = Number(cluster.centerY) || halfHu;
        const lw = Number(cluster.localW) || boardWu;
        const lh = Number(cluster.localH) || boardHu;
        const rotDeg = Number(cluster.rotation) || 0;
        const rotRad = (rotDeg * Math.PI) / 180;
        const cosR = Math.cos(rotRad);
        const sinR = Math.sin(rotRad);

        const clusterKeys = Array.isArray(cluster.keys) ? cluster.keys : [];
        for (let k = 0; k < clusterKeys.length; k++) {
          const kd = clusterKeys[k];
          const keyIdx = typeof kd.i === 'number' ? kd.i : autoIndex;
          autoIndex = Math.max(autoIndex + 1, keyIdx + 1);

          const kw = Math.max(0.5, Number(kd.w) || 1);
          const kh = Math.max(0.5, Number(kd.h) || 1);
          const kx = Number(kd.x) || 0;
          const ky = Number(kd.y) || 0;

          // Center in cluster-local coordinates
          const lx_c = kx + kw * 0.5 - lw * 0.5;
          const ly_c = ky + kh * 0.5 - lh * 0.5;
          // Rotate around cluster center (clockwise in X-right, Y-down)
          const bx = cx + lx_c * cosR - ly_c * sinR;
          const by = cy + lx_c * sinR + ly_c * cosR;

          // Map user board space -> Three.js dog-facing space:
          // User left (small bx) -> screen-right (+X)
          // User bottom / spacebar (large by) -> near dog (-Z)
          const wx = (halfWu - bx) * uScale;
          const wz = (halfHu - by) * uScale;

          minLx = Math.min(minLx, wx);
          maxLx = Math.max(maxLx, wx);
          minLz = Math.min(minLz, wz);
          maxLz = Math.max(maxLz, wz);

          const isSpace = Boolean(kd.space) || kw >= 4.0;
          const isControl = Boolean(kd.control) || (!isSpace && kw >= 1.25);
          // Warm apricot accent on Esc (top-left user = max X, max Z) and Return (right control on row 2)
          const isAccent = !isSpace && (
            (ky < 0.5 && kx < 0.5) ||
            (ky >= 1.8 && ky <= 2.6 && kx + kw >= lw - 0.2)
          );

          const topHex = isAccent
            ? PALETTE.capAccentTop
            : isControl
              ? PALETTE.capModTop
              : PALETTE.capBaseTop;
          const sideMat = isAccent
            ? accentSideMat
            : isControl
              ? modSideMat
              : baseSideMat;

          const baseColor = new THREE.Color(topHex);
          const topMat = new THREE.MeshBasicMaterial({ color: baseColor.clone() });

          const capW = Math.max(0.03, kw * uScale - uScale * 0.14);
          const capD = Math.max(0.03, kh * uScale - uScale * 0.14);

          const holder = new THREE.Group();
          holder.position.set(wx, CASE_H + 0.006, wz);
          holder.rotation.y = -rotRad;

          const capMesh = new THREE.Mesh(capGeo, [sideMat, topMat, inkLineMat]);
          capMesh.scale.set(capW, CAP_H, capD);

          const rimMesh = new THREE.Mesh(capRimGeo, inkMat);
          rimMesh.scale.set(capW + 0.011, CAP_H, capD + 0.011);

          holder.add(rimMesh, capMesh);
          keyboardGroup.add(holder);

          const keyObj = {
            index: keyIdx,
            holder,
            topMat,
            baseColor,
            localX: wx,
            localZ: wz,
            width: capW,
            depthFootprint: capD,
            isSpace,
            isControl,
            nx: 0.5, // computed below once bounds known
            ny: 0.5, // 0 = near dog (space), 1 = far (numbers)
            down: false,
            pulseTimer: 0,
            depth: 0,
            glow: 0,
          };
          state.keys.push(keyObj);
          state.keyByIndex.set(keyIdx, keyObj);
        }
      }

      // Compute normalized screen-space board coordinates for every key:
      // nx: 0 = screen-left (-X), 1 = screen-right (+X)
      // ny: 0 = near dog (spacebar, min Z), 1 = far from dog (number row, max Z)
      const spanX = Math.max(0.001, maxLx - minLx);
      const spanZ = Math.max(0.001, maxLz - minLz);
      for (const key of state.keys) {
        key.nx = (key.localX - minLx) / spanX;
        key.ny = (key.localZ - minLz) / spanZ;
      }
    }

    // --- Magic Trackpad on Screen-Left (-1.05, 0.0, 0.85) ---
    const trackpadGroup = new THREE.Group();
    trackpadGroup.name = 'BuddyTrackpad';
    trackpadGroup.position.set(TRACKPAD_POS.x, TRACKPAD_POS.y, TRACKPAD_POS.z);
    root.add(trackpadGroup);

    const padPivot = new THREE.Group();
    padPivot.rotation.set(TRACKPAD_ROT.x, TRACKPAD_ROT.y, TRACKPAD_ROT.z);
    trackpadGroup.add(padPivot);

    const padBaseMat = makeWatercolorPropMat(THREE, PALETTE.padBase, '#BEA992', false);
    const padSurfColor = new THREE.Color(PALETTE.padSurface);
    const padPressColor = new THREE.Color(PALETTE.padPressed);
    const padTopMat = new THREE.MeshBasicMaterial({ color: padSurfColor.clone() });

    const padBaseSlab = makeOutlinedSlab(THREE, PAD_W, PAD_D, PAD_H, 0.036, padBaseMat, inkMat, 0.015);
    padPivot.add(padBaseSlab);

    const padTopGeo = roundedSlabGeo(THREE, PAD_W - 0.024, PAD_D - 0.024, 0.007, 0.028);
    const padTopMesh = new THREE.Mesh(padTopGeo, padTopMat);
    padTopMesh.position.y = PAD_H;
    padPivot.add(padTopMesh);

    // Subtle thin ink inset line along trackpad top edge for hand-drawn detail
    const padEdgeGeo = roundedSlabGeo(THREE, PAD_W - 0.012, PAD_D - 0.012, 0.005, 0.031);
    const padEdgeMesh = new THREE.Mesh(padEdgeGeo, inkMat);
    padEdgeMesh.position.y = PAD_H + 0.001;
    padPivot.add(padEdgeMesh);

    // Initialize default layout
    setLayout(layoutSpec);

    // --- Resolution & World Coordinate Queries ---
    const PRESET_ZONES = {
      nearLeft:  { nx: 0.22, ny: 0.28 },
      farLeft:   { nx: 0.14, ny: 0.86 },
      nearRight: { nx: 0.78, ny: 0.28 },
      farRight:  { nx: 0.86, ny: 0.86 },
      leftHome:  { nx: 0.26, ny: 0.48 },
      rightHome: { nx: 0.74, ny: 0.48 },
      center:    { nx: 0.50, ny: 0.48 },
      space:     { nx: 0.50, ny: 0.04 },
    };

    function findNearestByNormalized(nx, ny) {
      if (state.keys.length === 0) return null;
      const tx = clamp(nx, 0, 1);
      const ty = clamp(ny, 0, 1);
      let best = state.keys[0];
      let bestD2 = Infinity;
      for (let i = 0; i < state.keys.length; i++) {
        const k = state.keys[i];
        const dx = k.nx - tx;
        const dy = k.ny - ty;
        const d2 = dx * dx + dy * dy;
        if (d2 < bestD2) {
          bestD2 = d2;
          best = k;
        }
      }
      return best;
    }

    function resolveKey(indexOrZone) {
      if (indexOrZone == null) return null;
      if (typeof indexOrZone === 'object' && indexOrZone.holder) {
        return indexOrZone;
      }
      if (typeof indexOrZone === 'number') {
        if (state.keyByIndex.has(indexOrZone)) return state.keyByIndex.get(indexOrZone);
        if (state.keys.length === 0) return null;
        const wrapped = ((Math.floor(indexOrZone) % state.keys.length) + state.keys.length) % state.keys.length;
        return state.keys[wrapped];
      }
      if (typeof indexOrZone === 'string') {
        if (indexOrZone === 'space') {
          const sp = state.keys.find(k => k.isSpace);
          if (sp) return sp;
        }
        const preset = PRESET_ZONES[indexOrZone];
        if (preset) return findNearestByNormalized(preset.nx, preset.ny);
        const asNum = Number(indexOrZone);
        if (!Number.isNaN(asNum)) return resolveKey(asNum);
        return null;
      }
      if (typeof indexOrZone === 'object') {
        if (typeof indexOrZone.index === 'number') return resolveKey(indexOrZone.index);
        if (typeof indexOrZone.nx === 'number' && typeof indexOrZone.ny === 'number') {
          return findNearestByNormalized(indexOrZone.nx, indexOrZone.ny);
        }
      }
      return null;
    }

    const tmpVec = new THREE.Vector3();

    function keyTop(keyOrZone, outVec3) {
      const key = resolveKey(keyOrZone);
      const out = outVec3 || new THREE.Vector3();
      if (!key) {
        return out.set(KEYBOARD_POS.x, CASE_H + CAP_H, KEYBOARD_POS.z);
      }
      keyboardGroup.updateMatrixWorld(true);
      out.set(key.localX, CASE_H + 0.006 + CAP_H - key.depth, key.localZ);
      return out.applyMatrix4(keyboardGroup.matrixWorld);
    }

    function pressKey(keyIndexOrZone, down) {
      const key = resolveKey(keyIndexOrZone);
      if (!key) return null;
      if (down === undefined) {
        // Auto-release impulse mode (matches RuaKey live HID down-tap stream)
        key.down = true;
        key.pulseTimer = 0.115;
      } else {
        key.down = Boolean(down);
        key.pulseTimer = 0;
      }
      return key;
    }

    function trackpadTop(offsetX, offsetZ, outVec3) {
      const out = outVec3 || new THREE.Vector3();
      padPivot.updateMatrixWorld(true);
      // Accept normalized -1..1 offsets (scaled safely inside the active touch surface)
      const ox = clamp(Number(offsetX) || 0, -1, 1) * (PAD_W * 0.30);
      const oz = clamp(Number(offsetZ) || 0, -1, 1) * (PAD_D * 0.28);
      const pressSink = state.trackpadPress * 0.006;
      tmpVec.set(ox, PAD_H + 0.007 - pressSink, oz);
      return out.copy(tmpVec).applyMatrix4(padPivot.matrixWorld);
    }

    function setTrackpadDown(down) {
      if (down === undefined) {
        state.trackpadDown = true;
        state.trackpadPulseTimer = 0.12;
      } else {
        state.trackpadDown = Boolean(down);
        state.trackpadPulseTimer = 0;
      }
    }

    function releaseAll() {
      for (let i = 0; i < state.keys.length; i++) {
        state.keys[i].down = false;
        state.keys[i].pulseTimer = 0;
      }
      state.trackpadDown = false;
      state.trackpadPulseTimer = 0;
    }

    function update(dt) {
      const step = clamp(Number(dt) || 0, 0, 0.1);
      let active = false;

      for (let i = 0; i < state.keys.length; i++) {
        const key = state.keys[i];
        if (key.pulseTimer > 0) {
          key.pulseTimer -= step;
          if (key.pulseTimer <= 0) {
            key.pulseTimer = 0;
            key.down = false;
          }
        }
        const depthTarget = key.down ? PRESS_DEPTH : 0;
        const glowTarget = key.down ? 1 : 0;
        key.depth += (depthTarget - key.depth) * approach(key.down ? 55 : 22, step);
        key.glow += (glowTarget - key.glow) * approach(key.down ? 42 : 7.5, step);
        if (key.depth < 0.0003 && !key.down) key.depth = 0;
        if (key.glow < 0.002 && !key.down) key.glow = 0;

        key.holder.position.y = CASE_H + 0.006 - key.depth;
        key.topMat.color.copy(key.baseColor).lerp(hitColor, key.glow);

        if (key.down || key.depth > 0 || key.glow > 0) active = true;
      }

      if (state.trackpadPulseTimer > 0) {
        state.trackpadPulseTimer -= step;
        if (state.trackpadPulseTimer <= 0) {
          state.trackpadPulseTimer = 0;
          state.trackpadDown = false;
        }
      }
      const tpTarget = state.trackpadDown ? 1 : 0;
      state.trackpadPress += (tpTarget - state.trackpadPress) * approach(state.trackpadDown ? 36 : 16, step);
      if (state.trackpadPress < 0.002 && !state.trackpadDown) state.trackpadPress = 0;
      padTopMat.color.copy(padSurfColor).lerp(padPressColor, state.trackpadPress);
      padTopMesh.position.y = PAD_H - state.trackpadPress * 0.005;

      if (state.trackpadDown || state.trackpadPress > 0) active = true;
      return active;
    }

    function isAnimating() {
      if (state.trackpadDown || state.trackpadPress > 0.002) return true;
      for (let i = 0; i < state.keys.length; i++) {
        if (state.keys[i].down || state.keys[i].depth > 0.0005 || state.keys[i].glow > 0.003) return true;
      }
      return false;
    }

    return {
      group: root,
      keyboardGroup,
      trackpadGroup,
      get keys() { return state.keys; },
      getKeyCount() { return state.keys.length; },
      setLayout,
      resolveKey,
      keyTop,
      pressKey,
      trackpadTop,
      setTrackpadDown,
      update,
      releaseAll,
      isAnimating,
      setAppearance() {},
    };
  }

  window.BuddyDesk = {
    create,
    KEYBOARD_POS,
    TRACKPAD_POS,
    PALETTE,
  };
})();
