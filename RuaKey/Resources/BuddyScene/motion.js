// Spring kinematics engine, Shiba typing & trackpad behavior, idle auto-sleep, and deterministic QA poses.
// Inspired by keycat-shiba-study layered spring follow-through, tailored strictly to Shiba biomechanics.
// Exposes `window.BuddyMotion`.
(() => {
  'use strict';

  const clamp = (v, a, b) => Math.max(a, Math.min(b, v));
  const mix = (a, b, t) => a + (b - a) * t;
  const smooth = (a, b, x) => {
    const t = clamp((x - a) / (b - a), 0, 1);
    return t * t * (3 - 2 * t);
  };
  const approach = (rate, dt) => 1 - Math.exp(-rate * dt);
  const idleDurations = { tailWag: 2.0, yawn: 2.3, noseLick: 2.0, earFlick: 1.15 };
  // Seconds from the start of grooming. The last sweep takes a little longer.
  const noseLicks = [
    { start: 0.05, duration: 0.48, squint: 0.52 },
    { start: 0.64, duration: 0.44, squint: 0.22 },
    { start: 1.28, duration: 0.60, squint: 0.34 },
  ];

  /**
   * Damped harmonic spring with sub-stepped integration (exact port of prototype Spring).
   * Works on scalar numbers or THREE.Vector3 in place.
   */
  class Spring {
    constructor(x = 0, hz = 2, damping = 0.7) {
      this.vector = typeof x === 'object' && x !== null;
      this.x = this.vector ? x.clone() : x;
      this.v = this.vector ? x.clone().set(0, 0, 0) : 0;
      this.hz = hz;
      this.damping = damping;
    }

    step(target, dt) {
      if (dt <= 0) return this.x;
      const w = 2 * Math.PI * this.hz;
      const n = Math.max(1, Math.ceil(dt * 240));
      const h = dt / n;
      for (let i = 0; i < n; i++) {
        if (this.vector) {
          this.v.x += (w * w * (target.x - this.x.x) - 2 * this.damping * w * this.v.x) * h;
          this.x.x += this.v.x * h;
          this.v.y += (w * w * (target.y - this.x.y) - 2 * this.damping * w * this.v.y) * h;
          this.x.y += this.v.y * h;
          this.v.z += (w * w * (target.z - this.x.z) - 2 * this.damping * w * this.v.z) * h;
          this.x.z += this.v.z * h;
        } else {
          this.v += (w * w * (target - this.x) - 2 * this.damping * w * this.v) * h;
          this.x += this.v * h;
        }
      }
      return this.x;
    }

    kick(v) {
      if (this.vector) this.v.add(v);
      else this.v += v;
    }

    set(x) {
      if (this.vector) {
        this.x.copy(x);
        this.v.set(0, 0, 0);
      } else {
        this.x = x;
        this.v = 0;
      }
    }

    isSettled(target, posEps = 0.0025, velEps = 0.008) {
      if (this.vector) {
        return this.x.distanceTo(target) < posEps && this.v.length() < velEps;
      }
      return Math.abs(this.x - target) < posEps && Math.abs(this.v) < velEps;
    }
  }

  // Canonical 10-pose QA definitions (aligned with shibaCompanionCartoonPoses.png).
  // Pose coordinates are expressed relative to the live desk props (keyboard & trackpad)
  // so paws always contact the actual 3D keycaps and trackpad surface!
  const FROZEN_POSES = {
    seated: {
      shift: 0, hunch: 0, squash: 0,
      headYaw: 0.05, headPitch: -0.05, headRoll: 0.03,
      gazeX: 0, gazeY: -0.05, blink: 0, browRaise: 0.08, browTilt: 0,
      earPerk: 0.12, tailWag: 0.05, tailLift: 0.05,
      leftMode: 'rest', rightMode: 'rest',
    },
    blink: {
      shift: 0, hunch: 0, squash: 0.02,
      headYaw: 0, headPitch: 0.02, headRoll: 0,
      gazeX: 0, gazeY: 0, blink: 1.0, browRaise: -0.15, browTilt: 0,
      earPerk: 0.05, tailWag: 0, tailLift: 0.02,
      leftMode: 'rest', rightMode: 'rest',
    },
    lookLeft: {
      shift: -0.04, hunch: 0, squash: 0,
      headYaw: -0.46, headPitch: -0.06, headRoll: 0.09,
      gazeX: -0.78, gazeY: -0.1, blink: 0, browRaise: 0.12, browTilt: 0.05,
      earPerk: 0.16, tailWag: -0.08, tailLift: 0.08,
      leftMode: 'rest', rightMode: 'rest',
    },
    lookRight: {
      shift: 0.04, hunch: 0, squash: 0,
      headYaw: 0.46, headPitch: -0.06, headRoll: -0.09,
      gazeX: 0.78, gazeY: -0.1, blink: 0, browRaise: 0.12, browTilt: -0.05,
      earPerk: 0.16, tailWag: 0.08, tailLift: 0.08,
      leftMode: 'rest', rightMode: 'rest',
    },
    nearLeft: {
      shift: -0.14, hunch: 0.30, squash: 0.10,
      headYaw: -0.22, headPitch: 0.09, headRoll: 0.08,
      gazeX: -0.42, gazeY: 0.35, blink: 0, browRaise: -0.04, browTilt: -0.14,
      earPerk: 0.18, tailWag: 0.10, tailLift: 0.12,
      leftMode: 'zone', leftZone: { nx: 0.20, ny: 0.24 },
      rightMode: 'rest',
    },
    farLeft: {
      shift: -0.16, hunch: 0.50, squash: 0.14,
      headYaw: -0.34, headPitch: 0.10, headRoll: 0.12,
      gazeX: -0.70, gazeY: 0.30, blink: 0, browRaise: -0.02, browTilt: -0.18,
      earPerk: 0.22, tailWag: 0.14, tailLift: 0.16,
      leftMode: 'zone', leftZone: { nx: 0.02, ny: 0.88 },
      rightMode: 'rest',
    },
    farRight: {
      shift: 0.26, hunch: 0.50, squash: 0.14,
      headYaw: 0.34, headPitch: 0.10, headRoll: -0.12,
      gazeX: 0.70, gazeY: 0.30, blink: 0, browRaise: -0.02, browTilt: -0.18,
      earPerk: 0.22, tailWag: -0.14, tailLift: 0.16,
      leftMode: 'rest',
      rightMode: 'zone', rightZone: { nx: 0.96, ny: 0.88 },
    },
    pressBoth: {
      shift: 0, hunch: 0.48, squash: 0.18,
      headYaw: 0, headPitch: 0.11, headRoll: 0,
      gazeX: 0, gazeY: 0.36, blink: 0, browRaise: -0.06, browTilt: -0.18,
      earPerk: 0.20, tailWag: 0.12, tailLift: 0.16,
      leftMode: 'zone', leftZone: { nx: 0.24, ny: 0.48 },
      rightMode: 'zone', rightZone: { nx: 0.76, ny: 0.48 },
    },
    trackpadLookLeft: {
      shift: -0.40, hunch: 0.24, squash: 0.06,
      headYaw: -0.46, headPitch: -0.34, headRoll: 0.10,
      gazeX: -0.82, gazeY: -0.85, blink: 0, browRaise: 0.72, browTilt: 0.14,
      earPerk: 0.30, tailWag: -0.08, tailLift: 0.12,
      leftMode: 'trackpad', trackpadOffset: { x: -0.05, z: -0.08 },
      rightMode: 'rest',
    },
    trackpadLookUpRight: {
      shift: -0.40, hunch: 0.24, squash: 0.06,
      headYaw: 0.44, headPitch: -0.36, headRoll: -0.10,
      gazeX: 0.80, gazeY: -0.88, blink: 0, browRaise: 0.76, browTilt: -0.12,
      earPerk: 0.32, tailWag: 0.10, tailLift: 0.14,
      leftMode: 'trackpad', trackpadOffset: { x: 0.22, z: -0.10 },
      rightMode: 'rest',
    },
    trackpadLookUp: {
      shift: -0.40, hunch: 0.24, squash: 0.06,
      headYaw: 0.0, headPitch: -0.42, headRoll: 0.02,
      gazeX: 0.0, gazeY: -0.95, blink: 0, browRaise: 0.85, browTilt: 0,
      earPerk: 0.34, tailWag: 0.04, tailLift: 0.12,
      leftMode: 'trackpad', trackpadOffset: { x: 0.08, z: -0.08 },
      rightMode: 'rest',
    },
    trackpadGlide: {
      shift: -0.38, hunch: 0.24, squash: 0.05,
      headYaw: 0.28, headPitch: -0.34, headRoll: -0.08,
      gazeX: 0.56, gazeY: -0.82, blink: 0, browRaise: 0.68, browTilt: -0.08,
      earPerk: 0.30, tailWag: 0.08, tailLift: 0.14,
      leftMode: 'trackpad', trackpadOffset: { x: 0.34, z: -0.26 },
      rightMode: 'rest',
    },
    yawn: {
      shift: 0, hunch: -0.04, squash: -0.06,
      headYaw: 0.04, headPitch: -0.26, headRoll: 0.06,
      gazeX: 0, gazeY: -0.1, blink: 1.0, browRaise: 0.16, browTilt: 0,
      earPerk: -0.30, tailWag: 0.04, tailLift: 0.02,
      yawnOpen: 0.95, tongueOut: 0, tongueWipe: 0,
      leftMode: 'rest', rightMode: 'rest',
    },
    noseLick: {
      shift: 0.02, hunch: 0.02, squash: 0.02,
      headYaw: -0.08, headPitch: -0.09, headRoll: 0.14,
      gazeX: -0.12, gazeY: -0.18, blink: 0.85, browRaise: 0.20, browTilt: 0.08,
      earPerk: 0.22, tailWag: 0.18, tailLift: 0.12,
      yawnOpen: 0, tongueOut: 0.95, tongueWipe: 0.25,
      leftMode: 'rest', rightMode: 'rest',
    },
    tailWag: {
      shift: 0.04, hunch: 0.02, squash: 0.04,
      headYaw: 0.08, headPitch: -0.08, headRoll: 0.11,
      gazeX: 0.12, gazeY: -0.12, blink: 0, browRaise: 0.24, browTilt: 0,
      earPerk: 0.38, tailWag: 0.68, tailWag1: 0.55, tailWag2: 0.72, tailWag3: 0.85, tailLift: 0.32,
      yawnOpen: 0, tongueOut: 0, tongueWipe: 0,
      leftMode: 'rest', rightMode: 'rest',
    },
    earFlick: {
      shift: 0, hunch: 0, squash: 0,
      headYaw: -0.10, headPitch: -0.03, headRoll: 0.09,
      gazeX: -0.28, gazeY: -0.06, blink: 0, browRaise: 0.16, browTilt: 0,
      earPerk: 0.32, earTwitchL: 1.15, earTwitchR: 0.18, tailLift: 0.05,
      leftMode: 'rest', rightMode: 'rest',
    },
    weary: {
      shift: 0, hunch: 0.11, squash: 0.05,
      headYaw: 0, headPitch: 0.10, headRoll: 0.03,
      gazeX: 0, gazeY: 0.18, blink: 0.37, browRaise: -0.20, browTilt: 0.24,
      earPerk: -0.60, tailLift: 0.02,
      leftMode: 'rest', rightMode: 'rest',
    },
    panting: {
      shift: 0, hunch: 0.12, squash: 0.08,
      headYaw: -0.04, headPitch: 0.10, headRoll: 0.08,
      gazeX: 0, gazeY: 0.12, blink: 0, browRaise: 0.20, browTilt: 0.26,
      earPerk: -0.36, tailWag: 0.06, tailLift: 0.02,
      yawnOpen: 0, tongueOut: 0, tongueWipe: 0,
      pantOpen: 1.0, pantBounce: 0.45, sweatShow: 1.0, sweatDrop: 0.32,
      leftMode: 'rest', rightMode: 'rest',
    },
    grumpy: {
      shift: 0, hunch: 0.10, squash: 0.06,
      headYaw: 0, headPitch: 0.02, headRoll: -0.05,
      gazeX: 0, gazeY: -0.20, blink: 0.32, browRaise: -0.58, browTilt: -0.82,
      earPerk: -0.68, tailLift: 0.02, angerShow: 1,
      leftMode: 'rest', rightMode: 'rest',
    },
    catchBreath: {
      shift: 0, hunch: 0, squash: 0.06, breathe: -0.9,
      headYaw: 0, headPitch: 0.09, headRoll: 0.05,
      gazeX: 0, gazeY: -0.04, blink: 0.96, browRaise: 0.08, browTilt: 0.1,
      earPerk: -0.26, tailLift: 0.02,
      leftMode: 'rest', rightMode: 'rest',
    },
  };

  function createEngine(THREE, inputClock = null) {
    const V = (x = 0, y = 0, z = 0) => new THREE.Vector3(x, y, z);

    // Layered follow-through springs matching prototype frequencies:
    // Gaze (7 Hz) -> Head (2.4-2.8 Hz) -> Body (2.0-2.3 Hz, snappy enough to accompany rapid far reaches!)
    const P = {
      gazeX: new Spring(0, 7.0, 0.90),
      gazeY: new Spring(0, 7.0, 0.90),
      yaw: new Spring(0, 2.8, 0.72),
      pitch: new Spring(-0.05, 2.6, 0.70),
      roll: new Spring(0, 2.3, 0.65),
      shift: new Spring(0, 2.3, 0.76),
      hunch: new Spring(0, 2.2, 0.78),
      squash: new Spring(0, 2.4, 0.58),
      ears: new Spring(0.1, 5.0, 0.42),
      browRaise: new Spring(0.08, 4.5, 0.75),
      browTilt: new Spring(0, 4.5, 0.75),
      tailWag: new Spring(0, 2.8, 0.52),
      tailLift: new Spring(0.05, 2.2, 0.65),
      bellRoll: new Spring(0, 4.4, 0.36),
      bellPitch: new Spring(0, 4.6, 0.42),
    };

    const makePawState = (slot, side) => ({
      slot,
      side, // -1 screenLeft (pawR), +1 screenRight (pawL)
      rest: V(side * 0.22, 0.06, 0.44),
      soleOffset: 0.083,
      padCenterZ: 0.065,
      pos: V(side * 0.22, 0.06, 0.44),
      from: V(side * 0.22, 0.06, 0.44),
      last: V(side * 0.22, 0.06, 0.44),
      spring: new Spring(V(side * 0.22, 0.06, 0.44), 3.6, 0.78),
      key: null,
      keyIndex: null,
      t0: -100,
      dur: 0.065,
      down: false,
      autoReleaseAt: -1,
      isSpaceStrike: false,
      liftGain: 1.0,
      curLift: 0,
      curContact: 1,
      wristYaw: 0,
      onTrackpad: false,
    });

    const paws = {
      screenLeft: makePawState('screenLeft', -1),
      screenRight: makePawState('screenRight', 1),
    };

    const S = {
      t: 0,
      lastInput: 0,
      lastKey: -100,
      lastTrackpad: -100,
      lastPointer: -100,
      trackpadGlideUntil: -100,
      trackpadClickDip: 0,
      busyUntil: 3.0,
      reduceMotion: false,
      frozenPose: null,

      // Trackpad state (screen-left paw `pawR`)
      trackpadDown: false,
      trackpadAutoReleaseAt: -1,
      pointer: { dx: 0, dy: 0 }, // dx: -1 left..+1 right; dy: -1 up..+1 down

      // Excitement, typing fatigue / tired panting, & Shiba tail wag phase
      strokes: [],
      fatigueStrokes: [],
      excite: 0,
      fatigue: 0,
      pantLevel: 0,
      pantPhase: 0,
      overworkTime: 0,
      grumpyStart: null,
      lastEffortUpdate: null,
      tailPhase: 0,

      // Natural Shiba idle micro-animations (blink, tailWag, yawn, noseLick — NO cat habits)
      nextBlink: 3.2,
      blinkStart: -100,
      blinkDur: 0.18,
      idleAct: null,
      idleChoices: [],
      lastIdleKind: null,
      earListenL: 0,
      earListenR: 0,
      yawnFade: 0,
      tongueFade: 0,
      tongueWipeHold: 0,
      nextEarTwitch: 4.0,
      earTwitch: null, // { side: -1|1, t0, dur, amp }
    };

    // Production input uses a monotonic clock independently of the render frame rate.
    // Manually stepped previews and tests can use the simulation clock.
    const nowSeconds = inputClock || (() => S.t);

    // Output pose object reused every frame (zero GC churn)
    const outPose = {
      shift: 0,
      hunch: 0,
      squash: 0,
      breathe: 0,
      headYaw: 0,
      headPitch: 0,
      headRoll: 0,
      gazeX: 0,
      gazeY: 0,
      blink: 0,
      browRaise: 0,
      browTilt: 0,
      earPerk: 0,
      earTwitchL: 0,
      earTwitchR: 0,
      tailWag: 0,
      tailWag1: 0,
      tailWag2: 0,
      tailWag3: 0,
      tailLift: 0,
      bellRoll: 0,
      bellPitch: 0,
      yawnOpen: 0,
      tongueOut: 0,
      tongueWipe: 0,
      pantOpen: 0,
      pantBounce: 0,
      sweatShow: 0,
      sweatDrop: 0,
      angerShow: 0,
      pawLeftTarget: V(),
      pawRightTarget: V(),
      pawLeftOpts: { lift: 0, contact: 1, reachWeight: 0, wristYaw: 0, elbowOut: 0 },
      pawRightOpts: { lift: 0, contact: 1, reachWeight: 0, wristYaw: 0, elbowOut: 0 },
    };

    const tmp = V(), tmp2 = V(), tmp3 = V();
    let boundRig = null;
    let boundDesk = null;

    function attach(rig, desk) {
      boundRig = rig;
      boundDesk = desk;
      if (rig) {
        for (const slot of ['screenLeft', 'screenRight']) {
          const arm = rig.arms[slot];
          const p = paws[slot];
          p.rest.copy(arm.restPawWorld);
          p.soleOffset = arm.pawSoleOffset !== undefined ? arm.pawSoleOffset : 0.083;
          p.padCenterZ = arm.pawPadCenterZ !== undefined ? arm.pawPadCenterZ : 0.065;
          p.pos.copy(arm.restPawWorld);
          p.from.copy(arm.restPawWorld);
          p.last.copy(arm.restPawWorld);
          p.spring.set(arm.restPawWorld);
        }
      }
      wake(S.t, 1.5);
    }

    function interruptIdleAction() {
      S.idleAct = null;
    }

    function wake(t, hold = 3.0) {
      S.lastInput = t;
      S.busyUntil = Math.max(S.busyUntil, t + hold);
    }

    // Exact physical surface contact point on keycap top (`soleY=0.083, padCenterZ=0.065` -> ZERO air gap).
    function keyContactPos(keyObj, paw, out) {
      if (boundDesk && keyObj) {
        boundDesk.keyTop(keyObj, out);
      } else {
        out.set(0.18, 0.11, 0.94);
      }
      out.y += paw.soleOffset;
      out.z -= paw.padCenterZ;
      return out;
    }

    function keyTargetPos(keyObj, out) {
      if (boundDesk && keyObj) {
        boundDesk.keyTop(keyObj, out);
      } else {
        out.set(0.18, 0.11, 0.94);
      }
      return out;
    }

    // Exact physical surface contact point on Magic Trackpad glass (glides across pad with pointer).
    function trackpadContactPos(paw, out, offsetOverride = null) {
      const ox = offsetOverride ? offsetOverride.x : clamp(S.pointer.dx * 0.72, -0.78, 0.78);
      const oz = offsetOverride ? offsetOverride.z : clamp(S.pointer.dy * 0.68, -0.72, 0.72);
      if (boundDesk && typeof boundDesk.trackpadTop === 'function') {
        boundDesk.trackpadTop(ox, oz, out);
      } else {
        out.set(-0.86 + ox * 0.11, 0.04, 0.66 + oz * 0.08);
      }
      out.y += paw.soleOffset - S.trackpadClickDip * 0.010;
      out.z -= paw.padCenterZ;
      return out;
    }

    function pickPawForKey(keyObj) {
      const pos = keyTargetPos(keyObj, tmp);
      const deskCenterX = (boundDesk && boundDesk.keyboardGroup) ? boundDesk.keyboardGroup.position.x : 0.22;

      // Only reserve screen-left paw if actively clicking trackpad; cursor glide yields immediately to keys!
      if (S.trackpadDown) return 'screenRight';

      // Space bar / center keys alternate cleanly between paws, otherwise split by board center.
      if (keyObj && (keyObj.isSpace || keyObj.space)) {
        return paws.screenLeft.t0 <= paws.screenRight.t0 ? 'screenLeft' : 'screenRight';
      }
      if (pos.x < deskCenterX - 0.03) return 'screenLeft';
      if (pos.x > deskCenterX + 0.03) return 'screenRight';
      return paws.screenLeft.t0 <= paws.screenRight.t0 ? 'screenLeft' : 'screenRight';
    }

    function isTrackpadActive(t) {
      return S.trackpadDown || t < S.trackpadGlideUntil || (t - S.lastTrackpad < 0.55);
    }

    function triggerKeyStrike(keyObj, keyIndex, down) {
      const t = S.t;
      const isTapImpulse = down === undefined;
      const pressed = isTapImpulse ? true : !!down;

      if (!keyObj) return;

      if (!pressed) {
        if (boundDesk && keyIndex !== undefined && keyIndex !== null) {
          boundDesk.pressKey(keyIndex, false);
        }
        for (const p of [paws.screenLeft, paws.screenRight]) {
          if (p.key === keyObj || (keyIndex !== null && p.keyIndex === keyIndex)) {
            p.down = false;
            p.autoReleaseAt = -1;
          }
        }
        wake(t, 2.2);
        return;
      }

      // Immediately interrupt idle micro-animations and cursor trackpad glide when typing.
      S.frozenPose = null;
      interruptIdleAction();
      const slot = pickPawForKey(keyObj);
      if (slot === 'screenLeft') {
        S.trackpadGlideUntil = -100;
      }
      wake(t, 3.0);

      const paw = paws[slot];
      const contact = keyContactPos(keyObj, paw, tmp);
      const isSpace = Boolean(keyObj.isSpace || keyObj.space);
      const fromRest = paw.pos.distanceTo(paw.rest) < 0.14;

      paw.from.copy(paw.pos);
      paw.key = keyObj;
      paw.keyIndex = keyIndex !== undefined ? keyIndex : (keyObj.index ?? keyObj.i ?? null);
      paw.t0 = t;
      paw.isSpaceStrike = isSpace;
      const dist = paw.pos.distanceTo(contact);
      if (isSpace) {
        // Calm, deliberate paw-pat onto the Spacebar (never a twitchy 45ms jab!).
        paw.dur = clamp(dist * 0.11 + 0.055, 0.095, 0.118);
        paw.autoReleaseAt = isTapImpulse ? t + paw.dur + 0.13 : -1;
        paw.liftGain = 1.25;
      } else if (fromRest && dist < 0.45) {
        // Waking a resting paw for a nearby key gets a smooth minimum arc duration.
        paw.dur = clamp(dist * 0.085 + 0.032, 0.068, 0.088);
        paw.autoReleaseAt = isTapImpulse ? t + paw.dur + 0.095 : -1;
        paw.liftGain = mix(0.95, 1.18, Math.random());
      } else {
        // Keep rapid letter typing snappy!
        paw.dur = clamp(dist * 0.072, 0.042, 0.075);
        paw.autoReleaseAt = isTapImpulse ? t + paw.dur + 0.085 : -1;
        paw.liftGain = mix(0.85, 1.18, Math.random());
      }
      paw.down = true;

      if (boundDesk && paw.keyIndex !== null) {
        boundDesk.pressKey(paw.keyIndex, true);
      }

      S.lastKey = t;
      const when = nowSeconds();
      S.strokes.push(when);
      if (!S.reduceMotion) S.fatigueStrokes.push(when);

      // Every key strike kicks squash + pitch, plus torso anticipation so chest moves with the arm.
      if (!S.reduceMotion) {
        const reachZ = clamp((contact.z - paw.rest.z) / 0.85, 0, 1);
        const reachX = clamp((contact.x - paw.rest.x) / 0.85, -1, 1);
        const kickScale = isSpace ? 0.68 : 1.0;
        P.squash.kick(0.32 * kickScale);
        P.pitch.kick(mix(0.48, 0.82, Math.random()) * kickScale);
        P.hunch.kick(reachZ * 0.62 * kickScale);
        P.shift.kick(reachX * 0.38 * kickScale);
        P.ears.kick(0.24 * kickScale);
        P.tailWag.kick(paw.side * 0.35 * kickScale);
        // Lively little gold bell pendulum kick on each key strike!
        P.bellRoll.kick(-paw.side * mix(0.85, 1.45, Math.random()) * kickScale);
        P.bellPitch.kick(-mix(0.70, 1.15, Math.random()) * kickScale);
      }
    }

    function pressKey(keyIndex, down) {
      if (!boundDesk || typeof boundDesk.resolveKey !== 'function') return;
      const keyObj = boundDesk.resolveKey(keyIndex);
      if (!keyObj) return;
      triggerKeyStrike(keyObj, keyObj.index ?? keyObj.i ?? keyIndex, down);
    }

    function pressZone(nx, ny, down) {
      if (!boundDesk || typeof boundDesk.resolveKey !== 'function') return;
      const keyObj = boundDesk.resolveKey({ nx: clamp(nx, 0, 1), ny: clamp(ny, 0, 1) });
      if (!keyObj) return;
      triggerKeyStrike(keyObj, keyObj.index ?? keyObj.i ?? null, down);
    }

    function setTrackpad(down) {
      const t = S.t;
      const isTapImpulse = down === undefined;
      const active = isTapImpulse ? true : !!down;

      S.frozenPose = null;
      interruptIdleAction();
      S.trackpadDown = active;
      S.trackpadAutoReleaseAt = isTapImpulse ? t + 0.22 : -1;
      if (active) {
        S.lastTrackpad = t;
        S.trackpadGlideUntil = Math.max(S.trackpadGlideUntil, t + 1.0);
        S.trackpadClickDip = 1.0;
        if (!S.reduceMotion) {
          P.squash.kick(0.20);
          P.ears.kick(0.20);
        }
      }
      if (boundDesk && typeof boundDesk.setTrackpadDown === 'function') {
        boundDesk.setTrackpadDown(active);
      }
      wake(t, 3.0);
    }

    function setPointer(dx, dy) {
      const t = S.t;
      const ndx = clamp(Number(dx) || 0, -1, 1);
      const ndy = clamp(Number(dy) || 0, -1, 1);
      const moved = Math.hypot(ndx - S.pointer.dx, ndy - S.pointer.dy);
      S.pointer.dx = ndx;
      S.pointer.dy = ndy;
      if (moved > 0.008) {
        interruptIdleAction();
        S.lastPointer = t;
        // Cursor movement operates the Magic Trackpad unless screen-left paw is mid-keystroke!
        const leftMidKey = paws.screenLeft.down || (t - paws.screenLeft.t0 < 0.22);
        if (!leftMidKey) {
          S.trackpadGlideUntil = t + 1.2;
        }
        wake(t, 2.8);
      }
    }

    function triggerBlink() {
      const t = S.t;
      S.blinkStart = t;
      S.nextBlink = t + mix(3.4, 6.2, Math.random());
      S.busyUntil = Math.max(S.busyUntil, t + 0.35);
    }

    function triggerIdleAction(kind) {
      if (S.reduceMotion || S.frozenPose) return;
      // Suppress random yawn/noseLick while tired panting is active (explicit demo button still works).
      if (!kind && S.pantLevel > 0.15) return;
      const t = S.t;
      let picked = kind;
      if (kind !== 'catchBreath' && !Object.hasOwn(idleDurations, picked)) {
        if (!S.idleChoices.length) S.idleChoices = Object.keys(idleDurations);
        const choices = S.idleChoices.filter(name => name !== S.lastIdleKind);
        picked = choices[Math.floor(Math.random() * choices.length)] || S.idleChoices[0];
        S.idleChoices.splice(S.idleChoices.indexOf(picked), 1);
      }
      S.lastIdleKind = picked;
      if (picked === 'yawn' || picked === 'noseLick') {
        S.pantLevel = 0;
        S.fatigue = Math.min(S.fatigue, 0.4);
      }
      const dur = picked === 'catchBreath' ? 1.5 : idleDurations[picked];
      S.idleAct = { kind: picked, t0: t, dur, side: Math.random() < 0.5 ? -1 : 1 };
      S.busyUntil = Math.max(S.busyUntil, t + dur + 0.45);
    }

    function setReduceMotion(flag) {
      S.reduceMotion = !!flag;
      if (S.reduceMotion) {
        interruptIdleAction();
        S.earTwitch = null;
        S.earListenL = S.earListenR = 0;
        S.fatigueStrokes.length = 0;
        S.fatigue = S.pantLevel = S.overworkTime = 0;
        S.grumpyStart = null;
      }
      wake(S.t, 0.5);
    }

    function setFrozenPose(poseName) {
      if (!poseName || poseName === 'live') {
        S.frozenPose = null;
        if (boundDesk) {
          boundDesk.releaseAll();
          if (typeof boundDesk.setTrackpadDown === 'function') boundDesk.setTrackpadDown(false);
        }
        wake(S.t, 1.5);
        return true;
      }
      if (!FROZEN_POSES[poseName]) return false;
      S.frozenPose = poseName;
      interruptIdleAction();
      S.trackpadDown = false;
      S.trackpadGlideUntil = -100;
      paws.screenLeft.down = false;
      paws.screenRight.down = false;
      if (boundDesk) {
        boundDesk.releaseAll();
        if (typeof boundDesk.setTrackpadDown === 'function') boundDesk.setTrackpadDown(false);
      }
      return true;
    }

    function evaluateFrozenPose(name) {
      const def = FROZEN_POSES[name] || FROZEN_POSES.seated;

      outPose.shift = def.shift;
      outPose.hunch = def.hunch;
      outPose.squash = def.squash;
      outPose.breathe = def.breathe || 0;
      outPose.headYaw = def.headYaw;
      outPose.headPitch = def.headPitch;
      outPose.headRoll = def.headRoll;
      outPose.gazeX = def.gazeX;
      outPose.gazeY = def.gazeY;
      outPose.blink = def.blink;
      outPose.browRaise = def.browRaise;
      outPose.browTilt = def.browTilt;
      outPose.earPerk = def.earPerk;
      outPose.earTwitchL = def.earTwitchL || 0;
      outPose.earTwitchR = def.earTwitchR || 0;
      outPose.tailWag = def.tailWag || 0;
      outPose.tailWag1 = def.tailWag1 !== undefined ? def.tailWag1 : outPose.tailWag;
      outPose.tailWag2 = def.tailWag2 !== undefined ? def.tailWag2 : outPose.tailWag;
      outPose.tailWag3 = def.tailWag3 !== undefined ? def.tailWag3 : outPose.tailWag;
      outPose.tailLift = def.tailLift || 0;
      outPose.bellRoll = clamp(-def.shift * 0.24 + (def.tailWag || 0) * 0.14, -0.28, 0.28);
      outPose.bellPitch = clamp(-Math.max(0, def.hunch) * 0.30, -0.28, 0.04);
      outPose.yawnOpen = def.yawnOpen || 0;
      outPose.tongueOut = def.tongueOut || 0;
      outPose.tongueWipe = def.tongueWipe || 0;
      outPose.pantOpen = def.pantOpen || 0;
      outPose.pantBounce = def.pantBounce || 0;
      outPose.sweatShow = def.sweatShow || 0;
      outPose.sweatDrop = def.sweatDrop || 0;
      outPose.angerShow = def.angerShow || 0;

      // Clear previous key depression on desk before depressing the frozen pose's key(s).
      if (boundDesk) {
        boundDesk.releaseAll();
        if (typeof boundDesk.setTrackpadDown === 'function') {
          boundDesk.setTrackpadDown(def.leftMode === 'trackpad' && name !== 'trackpadGlide');
        }
      }

      // Resolve screen-left paw (`pawR`) target with exact sole-on-surface contact!
      const lp = paws.screenLeft;
      if (def.leftMode === 'zone' && boundDesk) {
        const k = boundDesk.resolveKey(def.leftZone);
        if (k) {
          boundDesk.pressKey(k.index ?? k.i, true);
          boundDesk.update(0.12);
          keyContactPos(k, lp, outPose.pawLeftTarget);
        } else {
          outPose.pawLeftTarget.copy(lp.rest);
        }
        outPose.pawLeftOpts.lift = 0;
        outPose.pawLeftOpts.contact = 1;
        outPose.pawLeftOpts.reachWeight = 1;
        outPose.pawLeftOpts.wristYaw = clamp((outPose.pawLeftTarget.x - lp.rest.x) * 0.40, -0.28, 0.28);
        outPose.pawLeftOpts.elbowOut = 0.18;
      } else if (def.leftMode === 'trackpad') {
        const off = def.trackpadOffset || { x: 0, z: 0 };
        trackpadContactPos(lp, outPose.pawLeftTarget, off);
        outPose.pawLeftOpts.lift = 0;
        outPose.pawLeftOpts.contact = 1;
        outPose.pawLeftOpts.reachWeight = 1;
        outPose.pawLeftOpts.wristYaw = -0.22;
        outPose.pawLeftOpts.elbowOut = 0.28;
      } else {
        outPose.pawLeftTarget.copy(lp.rest);
        outPose.pawLeftOpts.lift = 0;
        outPose.pawLeftOpts.contact = 1;
        outPose.pawLeftOpts.reachWeight = 0;
        outPose.pawLeftOpts.wristYaw = 0;
        outPose.pawLeftOpts.elbowOut = 0;
      }

      // Resolve screen-right paw (`pawL`) target with exact sole-on-surface contact!
      const rp = paws.screenRight;
      if (def.rightMode === 'zone' && boundDesk) {
        const k = boundDesk.resolveKey(def.rightZone);
        if (k) {
          boundDesk.pressKey(k.index ?? k.i, true);
          boundDesk.update(0.12);
          keyContactPos(k, rp, outPose.pawRightTarget);
        } else {
          outPose.pawRightTarget.copy(rp.rest);
        }
        outPose.pawRightOpts.lift = 0;
        outPose.pawRightOpts.contact = 1;
        outPose.pawRightOpts.reachWeight = 1;
        outPose.pawRightOpts.wristYaw = clamp((outPose.pawRightTarget.x - rp.rest.x) * 0.40, -0.28, 0.28);
        outPose.pawRightOpts.elbowOut = 0.18;
      } else {
        outPose.pawRightTarget.copy(rp.rest);
        outPose.pawRightOpts.lift = 0;
        outPose.pawRightOpts.contact = 1;
        outPose.pawRightOpts.reachWeight = 0;
        outPose.pawRightOpts.wristYaw = 0;
        outPose.pawRightOpts.elbowOut = 0;
      }

      return outPose;
    }

    function updatePaw(paw, t, dt) {
      // Auto-release tap impulses from Swift HID/CGEventTap feed.
      if (paw.down && paw.autoReleaseAt > 0 && t >= paw.autoReleaseAt) {
        paw.down = false;
        paw.autoReleaseAt = -1;
        if (boundDesk && paw.keyIndex !== null) {
          boundDesk.pressKey(paw.keyIndex, false);
        }
      }

      const k = paw.key;
      const strikeAge = t - paw.t0;
      const onPad = paw.slot === 'screenLeft' && isTrackpadActive(t);
      paw.onTrackpad = onPad;

      // Active scripted strike arc (early-peaking lift -> firm zero-gap keycap contact).
      const postHold = paw.isSpaceStrike ? 0.065 : 0.045;
      if (!onPad && k && (paw.down || strikeAge < paw.dur + postHold)) {
        const press = keyContactPos(k, paw, tmp3);
        const hover = tmp.set(press.x, press.y + (paw.isSpaceStrike ? 0.085 : 0.095), press.z - 0.025);

        if (strikeAge < paw.dur) {
          const u = smooth(0, 1, strikeAge / paw.dur);
          paw.pos.lerpVectors(paw.from, hover, u);
          const minArc = paw.isSpaceStrike ? 0.072 : 0.040;
          const arcH = clamp(paw.from.distanceTo(hover) * 0.28, minArc, 0.18) * (paw.liftGain || 1);
          const arc = Math.sin(Math.sqrt(u) * Math.PI);
          paw.pos.y += arc * arcH;
          paw.curLift = clamp(arc, 0, 1);
          paw.curContact = 0;
        } else if (paw.down) {
          const landDur = paw.isSpaceStrike ? 0.036 : 0.020;
          const d = clamp((strikeAge - paw.dur) / landDur, 0, 1);
          paw.pos.lerpVectors(hover, press, d);
          paw.curLift = (1 - d) * 0.25;
          paw.curContact = d;
        } else {
          paw.pos.lerp(hover, approach(paw.isSpaceStrike ? 16 : 30, dt));
          paw.curLift = 0.36;
          paw.curContact = 0;
        }
        paw.spring.x.copy(paw.pos);
        if (dt > 0) {
          paw.spring.v.subVectors(paw.pos, paw.last).divideScalar(dt).multiplyScalar(paw.isSpaceStrike ? 0.32 : 0.45);
        }
        paw.last.copy(paw.pos);
        paw.wristYaw = clamp((press.x - paw.rest.x) * 0.38, -0.28, 0.28);
        return;
      }

      // Spring-driven target (trackpad glide/click contact, hover-ready after strike, or planted desk rest).
      let target = tmp;
      let hz = 3.4;
      let damping = 0.80;
      let targetLift = 0;
      let targetContact = 1;

      if (onPad) {
        trackpadContactPos(paw, target);
        hz = S.trackpadDown ? 10.0 : 7.5;
        damping = 0.88;
        targetLift = 0;
        targetContact = 1;
        paw.wristYaw += (-0.22 - paw.wristYaw) * approach(14, dt);
      } else if (k && t - paw.t0 < (paw.isSpaceStrike ? 0.30 : 0.38)) {
        // Hover-ready closely above the key just hit (calmer lift-off on Spacebar).
        const press = keyContactPos(k, paw, target);
        target.set(press.x, press.y + (paw.isSpaceStrike ? 0.075 : 0.095), press.z - 0.03);
        hz = paw.isSpaceStrike ? 3.8 : 5.4;
        damping = paw.isSpaceStrike ? 0.86 : 0.82;
        targetLift = 0.38;
        targetContact = 0;
        paw.wristYaw += (clamp((press.x - paw.rest.x) * 0.34, -0.28, 0.28) - paw.wristYaw) * approach(14, dt);
      } else {
        // Planted firmly on the desk behind the keyboard (Shiba foot pinning!).
        target.copy(paw.rest);
        hz = 3.2;
        damping = 0.84;
        const distToRest = paw.pos.distanceTo(paw.rest);
        targetLift = clamp(distToRest * 1.2, 0, 0.48);
        targetContact = 1 - smooth(0.02, 0.14, distToRest);
        paw.wristYaw += (0 - paw.wristYaw) * approach(10, dt);
      }

      if (S.reduceMotion) {
        paw.pos.lerp(target, approach(18, dt));
        paw.spring.set(paw.pos);
      } else {
        paw.spring.hz = hz;
        paw.spring.damping = damping;
        paw.pos.copy(paw.spring.step(target, dt));
      }
      paw.last.copy(paw.pos);
      paw.curLift += (targetLift - paw.curLift) * approach(14, dt);
      paw.curContact += (targetContact - paw.curContact) * approach(16, dt);
    }

    function step(dt) {
      const clampedDt = clamp(dt || 0, 0, 0.1);
      S.t += clampedDt;
      const t = S.t;

      // Frozen QA pose mode: deterministic, zero drift, instant pose application.
      if (S.frozenPose) {
        const pose = evaluateFrozenPose(S.frozenPose);
        if (boundRig && window.BuddyIK) {
          window.BuddyIK.applyPose(boundRig, pose);
        }
        return pose;
      }

      // Auto-release tap-mode trackpad
      if (S.trackpadDown && S.trackpadAutoReleaseAt > 0 && t >= S.trackpadAutoReleaseAt) {
        S.trackpadDown = false;
        S.trackpadAutoReleaseAt = -1;
        if (boundDesk && typeof boundDesk.setTrackpadDown === 'function') {
          boundDesk.setTrackpadDown(false);
        }
      }

      // Decay trackpad click dip smoothly.
      S.trackpadClickDip *= Math.exp(-clampedDt * 18);
      if (S.trackpadClickDip < 0.004) S.trackpadClickDip = 0;

      // Update desk keycap & trackpad springs first so keyTop reflects depression.
      if (boundDesk && typeof boundDesk.update === 'function') {
        boundDesk.update(clampedDt);
      }

      // Update both front paws.
      updatePaw(paws.screenLeft, t, clampedDt);
      updatePaw(paws.screenRight, t, clampedDt);

      // Typing excitement (1.5s window) + sustained fast-typing fatigue meter (5s window -> tired panting!)
      const inputTime = nowSeconds();
      const effortDt = S.lastEffortUpdate === null ? 0 : Math.max(0, inputTime - S.lastEffortUpdate);
      S.lastEffortUpdate = inputTime;
      while (S.strokes.length && inputTime - S.strokes[0] > 1.5) S.strokes.shift();
      while (S.fatigueStrokes.length && inputTime - S.fatigueStrokes[0] > 5.0) S.fatigueStrokes.shift();
      const busyness = clamp(S.strokes.length / 7, 0, 1);
      S.excite = Math.max(S.excite * Math.exp(-clampedDt / 0.85), busyness, isTrackpadActive(t) ? 0.30 : 0);

      const rollingKps = S.fatigueStrokes.length / 5.0;
      const burstKps = S.strokes.length / 1.5;
      const typingNow = S.strokes.length > 0 && inputTime - S.strokes[S.strokes.length - 1] < 0.45;
      const isFastSustained = typingNow && !S.reduceMotion &&
        (rollingKps >= 4.4 || (burstKps >= 5.2 && S.fatigueStrokes.length >= 16));
      const previousFatigue = S.fatigue;
      if (isFastSustained) {
        const buildRate = 0.26 * clamp(Math.max(rollingKps, burstKps) / 5.0, 0.8, 1.5);
        S.fatigue = clamp(S.fatigue + Math.min(effortDt, 0.45) * buildRate, 0, 1);
      } else {
        S.fatigue = Math.max(0, S.fatigue - effortDt * 0.19);
      }
      if (previousFatigue >= 0.56 && S.fatigue < 0.56 && S.pantLevel > 0.04 &&
          t - S.lastInput > 0.65 && !S.idleAct && !isTrackpadActive(t)) {
        triggerIdleAction('catchBreath');
      }
      // One brief protest per bout, after several extra seconds at full speed.
      // A pause between bursts must not count toward the next protest.
      if (S.fatigue < 0.18) S.grumpyStart = null;
      const overworked = typingNow && S.fatigue > 0.94 && rollingKps >= 5.6 && burstKps >= 5.2;
      S.overworkTime = overworked && effortDt < 0.45 ? S.overworkTime + effortDt : 0;
      if (S.grumpyStart === null && S.overworkTime >= 2.5) S.grumpyStart = inputTime;
      const protestAge = S.grumpyStart === null ? -1 : inputTime - S.grumpyStart;
      const angerShow = smooth(0.15, 0.38, protestAge) * (1 - smooth(1.15, 1.48, protestAge));
      const protest = smooth(0, 0.15, protestAge) * (1 - smooth(1.48, 1.72, protestAge));
      const weary = smooth(0.16, 0.38, S.fatigue) * (1 - smooth(0.50, 0.78, S.fatigue));
      const suppressPant = !!(S.idleAct && (S.idleAct.kind === 'yawn' || S.idleAct.kind === 'noseLick'));
      const pantTarget = suppressPant ? 0 : smooth(0.58, 0.82, S.fatigue) * (1 - protest);
      S.pantLevel += (pantTarget - S.pantLevel) * approach(pantTarget > S.pantLevel ? 6.5 : 3.2, clampedDt);
      if (S.pantLevel < 0.008 && pantTarget === 0) S.pantLevel = 0;
      if (S.pantLevel > 0.02) {
        S.pantPhase += clampedDt * Math.PI * 2 * 2.7;
      }
      const pantBounce = S.pantLevel > 0.02 ? Math.sin(S.pantPhase) : 0;
      const sweatCycle = (t * 0.55) % 1;
      const sweatShow = (1 - protest) * smooth(0.20, 0.65, S.pantLevel) *
        smooth(0.0, 0.14, sweatCycle) * (1 - smooth(0.84, 1.0, sweatCycle));
      const sweatDrop = sweatCycle;

      // Subtle Shiba idle micro-animations (scheduled from app.js sleep timer; never block auto-sleep).
      const idleFor = t - S.lastInput;
      if (!S.reduceMotion) {
        if (t >= S.nextBlink && idleFor < 2.2) {
          S.blinkStart = t;
          S.nextBlink = t + (Math.random() < 0.18 ? 0.24 : mix(3.4, 6.2, Math.random()));
        }
        if (S.idleAct && t > S.idleAct.t0 + S.idleAct.dur) S.idleAct = null;
        if (S.earTwitch && t > S.earTwitch.t0 + S.earTwitch.dur) S.earTwitch = null;
        if (idleFor < 1.8 && t > S.nextEarTwitch) {
          S.nextEarTwitch = t + mix(4.5, 10.5, Math.random());
          S.earTwitch = {
            side: Math.random() < 0.5 ? -1 : 1,
            t0: t,
            dur: 0.28,
            amp: mix(0.35, 0.70, Math.random()),
          };
        }
      }

      // Evaluate active idle micro-animation envelopes (tailWag / yawn / noseLick)
      const act = S.idleAct;
      const actU = act ? clamp((t - act.t0) / act.dur, 0, 1) : 0;
      const actEnv = act ? smooth(0, 0.16, actU) * (1 - smooth(0.82, 1.0, actU)) : 0;

      let yawnGoal = 0;
      let tongueGoal = 0;
      let tongueWipeGoal = 0;
      let idleBlink = 0;
      let idleHeadPitch = 0;
      let idleHeadRoll = 0;
      let listeningSide = 0;
      let listenFirst = 0;
      let listenSecond = 0;
      let idleEarOffset = 0;
      let idleSquash = 0;
      let idleBreatheBoost = 0;
      let idleTailWave1 = 0;
      let idleTailWave2 = 0;
      let idleTailWave3 = 0;
      let idleTailLift = 0;

      if (act && act.kind === 'yawn') {
        const quiver = 1 + 0.04 * Math.sin(t * 20) * smooth(0.28, 0.45, actU) * (1 - smooth(0.62, 0.78, actU));
        yawnGoal = clamp(smooth(0, 0.28, actU) * (1 - smooth(0.72, 1.0, actU)) * quiver, 0, 1);
        idleBlink = smooth(0.08, 0.24, actU) * (1 - smooth(0.76, 0.96, actU));
        idleHeadPitch = -0.26 * yawnGoal;
        idleHeadRoll = act.side * 0.07 * yawnGoal;
        idleEarOffset = -0.32 * yawnGoal;
        idleSquash = -0.06 * yawnGoal;
        idleBreatheBoost = 1.6 * yawnGoal;
      } else if (act && act.kind === 'noseLick') {
        const elapsed = t - act.t0;
        for (const lick of noseLicks) {
          const u = (elapsed - lick.start) / lick.duration;
          if (u < 0 || u > 1) continue;
          tongueGoal = smooth(0.02, 0.32, u) * (1 - smooth(0.56, 0.87, u));
          tongueWipeGoal = act.side * smooth(0.27, 0.60, u) * tongueGoal;
          idleBlink = lick.squint * smooth(0.17, 0.41, u) * (1 - smooth(0.64, 0.93, u));
          break;
        }
        idleHeadPitch = -0.055 * actEnv - 0.035 * tongueGoal;
        idleHeadRoll = act.side * 0.08 * actEnv;
        idleEarOffset = 0.18 * actEnv;
        idleTailLift = 0.10 * actEnv;
      } else if (act && act.kind === 'earFlick') {
        // One ear turns toward the sound first; the other answers before both settle.
        listenFirst = smooth(0.03, 0.21, actU) * (1 - smooth(0.43, 0.70, actU));
        listenSecond = smooth(0.34, 0.51, actU) * (1 - smooth(0.68, 0.92, actU));
        listeningSide = act.side * (listenFirst - 0.48 * listenSecond);
        idleHeadRoll = -0.09 * listeningSide;
        idleEarOffset = 0.22 * actEnv;
      } else if (act && act.kind === 'catchBreath') {
        // A short inhale and a longer release as the paws come to rest.
        const inhale = smooth(0, 0.23, actU) * (1 - smooth(0.23, 0.52, actU));
        const exhale = smooth(0.24, 0.54, actU) * (1 - smooth(0.66, 1, actU));
        idleBlink = exhale * 0.96;
        idleHeadPitch = -0.12 * inhale + 0.08 * exhale;
        idleSquash = -0.05 * inhale + 0.06 * exhale;
        idleBreatheBoost = 1.5 * inhale - 1.2 * exhale;
        idleEarOffset = -0.24 * exhale;
      } else if (act && act.kind === 'tailWag') {
        // Cheerful multi-beat cascading wag along tail1 -> tail2 -> tail3 + happy ear perk & bounce
        const ph = actU * Math.PI * 6;
        idleTailWave1 = Math.sin(ph) * 0.56 * actEnv;
        idleTailWave2 = Math.sin(ph - 0.55) * 0.72 * actEnv;
        idleTailWave3 = Math.sin(ph - 1.10) * 0.86 * actEnv;
        idleTailLift = 0.28 * actEnv;
        idleEarOffset = 0.34 * actEnv;
        idleSquash = Math.abs(Math.sin(ph * 0.5)) * 0.055 * actEnv;
        idleHeadRoll = Math.sin(ph * 0.5) * 0.10 * actEnv;
        idleHeadPitch = -0.06 * actEnv;
      }

      // Smooth fade for yawn/tongue so ANY input interruption hides them cleanly within ~80ms!
      const fadeRate = act ? 22 : 38;
      S.yawnFade += (yawnGoal - S.yawnFade) * approach(fadeRate, clampedDt);
      if (S.yawnFade < 0.005 && yawnGoal === 0) S.yawnFade = 0;
      S.tongueFade += (tongueGoal - S.tongueFade) * approach(fadeRate, clampedDt);
      if (S.tongueFade < 0.005 && tongueGoal === 0) S.tongueFade = 0;
      S.tongueWipeHold += (tongueWipeGoal - S.tongueWipeHold) * approach(24, clampedDt);
      const leftLeads = act && act.side < 0;
      S.earListenL += ((leftLeads ? listenFirst : listenSecond) * 1.18 - S.earListenL) * approach(22, clampedDt);
      S.earListenR += ((leftLeads ? listenSecond : listenFirst) * 1.18 - S.earListenR) * approach(22, clampedDt);

      // Determine body lean (shift, hunch, squash) based on active reach.
      const leftActive = paws.screenLeft.key && (paws.screenLeft.down || t - paws.screenLeft.t0 < 0.34);
      const rightActive = paws.screenRight.key && (paws.screenRight.down || t - paws.screenRight.t0 < 0.34);
      const padActive = isTrackpadActive(t);

      let shiftTarget = 0;
      let hunchTarget = 0;
      let squashTarget = idleSquash;

      if (padActive) {
        // Reaching screen-left paw onto Magic Trackpad: shift chest smoothly left-forward,
        // keeping hind haunches & screen-right support paw firmly pinned.
        shiftTarget = -0.36 + S.pointer.dx * 0.06;
        hunchTarget = 0.24 + clamp(S.pointer.dy * 0.06, -0.04, 0.06);
        squashTarget = 0.06 + S.trackpadClickDip * 0.05;
      } else if (leftActive && rightActive) {
        // Double-paw rapid alternating typing: torso follows the most recently struck paw while
        // hunching deep enough for the farthest active key so paws land flush & shoulders never detach.
        const latestPaw = paws.screenLeft.t0 >= paws.screenRight.t0 ? paws.screenLeft : paws.screenRight;
        const avgX = mix((paws.screenLeft.pos.x + paws.screenRight.pos.x) * 0.5, latestPaw.pos.x, 0.55);
        const maxZ = Math.max(paws.screenLeft.pos.z, paws.screenRight.pos.z);
        const reachZ = clamp((maxZ - 0.45) / 0.82, 0, 1);
        shiftTarget = clamp(avgX * 0.26, -0.28, 0.30);
        hunchTarget = clamp(0.28 + reachZ * 0.30, 0.24, 0.58);
        squashTarget = 0.14 + busyness * 0.05;
      } else if (leftActive || rightActive) {
        const activePaw = leftActive ? paws.screenLeft : paws.screenRight;
        const dx = activePaw.pos.x - activePaw.rest.x;
        const dz = activePaw.pos.z - activePaw.rest.z;
        const reachX = clamp(dx / 0.85, -1, 1);
        const reachZ = clamp(dz / 0.85, 0, 1);
        shiftTarget = clamp(reachX * 0.26 + activePaw.side * 0.06, -0.30, 0.32);
        hunchTarget = clamp(0.22 + reachZ * 0.34 + Math.abs(reachX) * 0.06, 0.18, 0.58);
        squashTarget = 0.09 + reachZ * 0.06 + busyness * 0.04;
      } else if (t - S.lastKey < 0.80) {
        hunchTarget = 0.12 + busyness * 0.05;
        squashTarget = 0.06 + busyness * 0.04;
      }

      // Layered gaze -> head -> body targets.
      let gazeXTarget = 0;
      let gazeYTarget = -0.05;
      let browRaiseTarget = 0.08;
      let browTiltTarget = 0;

      const pointerFresh = (t - S.lastPointer < 1.5) || padActive;
      if (padActive) {
        // Trackpad glide/click + upward monitor gaze!
        gazeXTarget = clamp(S.pointer.dx * 0.92, -1, 1);
        gazeYTarget = clamp(Math.min(S.pointer.dy, 0.0) * 0.90 - 0.48, -0.98, 0.15);
        browRaiseTarget = clamp(0.55 - gazeYTarget * 0.32, 0.30, 0.88);
        browTiltTarget = -gazeXTarget * 0.14;
      } else if ((leftActive || rightActive) && t - S.lastKey < 0.50) {
        const latestPaw = paws.screenLeft.t0 >= paws.screenRight.t0 ? paws.screenLeft : paws.screenRight;
        gazeXTarget = clamp(latestPaw.pos.x * 0.62, -0.78, 0.78);
        gazeYTarget = 0.34;
        browRaiseTarget = -0.04;
        browTiltTarget = -0.16;
      } else if (pointerFresh) {
        gazeXTarget = clamp(S.pointer.dx * 0.85, -1, 1);
        gazeYTarget = clamp(S.pointer.dy * 0.75, -0.9, 0.7);
        browRaiseTarget = clamp(0.12 - gazeYTarget * 0.35, -0.1, 0.60);
      }

      gazeXTarget += 0.26 * listeningSide;
      gazeYTarget = mix(gazeYTarget, -0.20, angerShow);
      const yawTarget = gazeXTarget * (padActive ? 0.50 : 0.42);
      const pantDroop = S.pantLevel * (0.09 + 0.014 * pantBounce) + weary * 0.08;
      const pitchTarget = (padActive
        ? clamp(gazeYTarget * 0.36 - 0.12, -0.44, 0.06)
        : clamp(gazeYTarget * 0.16 - 0.04 + hunchTarget * 0.12, -0.34, 0.14)) + idleHeadPitch + pantDroop;

      let rollTarget = idleHeadRoll + S.pantLevel * 0.06;
      if (leftActive || rightActive) {
        rollTarget += clamp(-shiftTarget * 0.36, -0.18, 0.18);
      } else if (padActive) {
        rollTarget += clamp(-gazeXTarget * 0.14, -0.14, 0.14);
      } else if (pointerFresh) {
        rollTarget += clamp(-gazeXTarget * 0.10, -0.12, 0.12);
      }

      const earTarget = 0.10 + S.excite * 0.24 + (padActive ? 0.18 : 0) + idleEarOffset
        - S.pantLevel * 0.46 - weary * 0.78 - angerShow * 0.95;
      browRaiseTarget = mix(clamp(browRaiseTarget + S.pantLevel * 0.18 - weary * 0.18, -0.3, 0.9), -0.58, angerShow);
      browTiltTarget = mix(clamp(browTiltTarget + S.pantLevel * 0.26 + weary * 0.36, -0.5, 0.5), -0.82, angerShow);
      squashTarget += S.pantLevel * (0.045 + 0.025 * pantBounce);

      // Curled Shiba tail gentle spring wag with excitement + cascading idle tailWag wave.
      S.tailPhase += clampedDt * (2.2 + 5.2 * S.excite);
      const wagAmp = S.reduceMotion ? 0 : (0.04 + 0.32 * S.excite + (padActive ? 0.08 : 0));
      const tailWagTarget = Math.sin(S.tailPhase) * wagAmp - shiftTarget * 0.25;
      const tailLiftTarget = 0.05 + S.excite * 0.22 + (padActive ? 0.10 : 0) + idleTailLift;

      // Gold bell 2D pendulum targets: hangs forward away from chest ruff as torso hunches,
      // and swings with torso sway velocity, tail wag, and yawn bounce!
      const bellRollTarget = clamp(
        -P.shift.v * 0.18 - P.shift.x * 0.22 + idleTailWave1 * 0.28,
        -0.30,
        0.30
      );
      const bellPitchTarget = clamp(
        -Math.max(0, P.hunch.x) * 0.34 - Math.max(0, P.squash.x) * 0.20 - S.yawnFade * 0.08,
        -0.30,
        0.05
      );

      // Step all springs (or smooth-snap when reduceMotion is active).
      if (S.reduceMotion) {
        const k = approach(14, clampedDt);
        P.gazeX.set(mix(P.gazeX.x, gazeXTarget, k));
        P.gazeY.set(mix(P.gazeY.x, gazeYTarget, k));
        P.yaw.set(mix(P.yaw.x, yawTarget, k));
        P.pitch.set(mix(P.pitch.x, pitchTarget, k));
        P.roll.set(mix(P.roll.x, rollTarget, k));
        P.shift.set(mix(P.shift.x, shiftTarget, k));
        P.hunch.set(mix(P.hunch.x, hunchTarget, k));
        P.squash.set(mix(P.squash.x, squashTarget, k));
        P.ears.set(mix(P.ears.x, earTarget, k));
        P.browRaise.set(mix(P.browRaise.x, browRaiseTarget, k));
        P.browTilt.set(mix(P.browTilt.x, browTiltTarget, k));
        P.tailWag.set(0);
        P.tailLift.set(0.05);
        P.bellRoll.set(0);
        P.bellPitch.set(clamp(-Math.max(0, P.hunch.x) * 0.28, -0.26, 0.04));
      } else {
        P.gazeX.step(gazeXTarget, clampedDt);
        P.gazeY.step(gazeYTarget, clampedDt);
        P.yaw.step(yawTarget, clampedDt);
        P.pitch.step(pitchTarget, clampedDt);
        P.roll.step(rollTarget, clampedDt);
        P.shift.step(shiftTarget, clampedDt);
        P.hunch.step(hunchTarget, clampedDt);
        P.squash.step(squashTarget, clampedDt);
        P.ears.step(earTarget, clampedDt);
        P.browRaise.step(browRaiseTarget, clampedDt);
        P.browTilt.step(browTiltTarget, clampedDt);
        P.tailWag.step(tailWagTarget, clampedDt);
        P.tailLift.step(tailLiftTarget, clampedDt);
        P.bellRoll.step(bellRollTarget, clampedDt);
        P.bellPitch.step(bellPitchTarget, clampedDt);
      }

      // Blink envelope (combines natural blinks + idle yawn/noseLick happy blinks)
      let blink = Math.max(idleBlink, 0.37 * weary, 0.32 * angerShow);
      const blinkAge = t - S.blinkStart;
      if (blinkAge >= 0 && blinkAge < S.blinkDur) {
        blink = Math.max(blink, Math.sin((blinkAge / S.blinkDur) * Math.PI));
      }

      // Ear twitch envelope
      let earTwitchL = 0;
      let earTwitchR = 0;
      if (S.earTwitch) {
        const tu = (t - S.earTwitch.t0) / S.earTwitch.dur;
        if (tu >= 1) {
          S.earTwitch = null;
        } else {
          const v = Math.sin(tu * Math.PI * 2) * (1 - tu) * S.earTwitch.amp;
          if (S.earTwitch.side < 0) earTwitchL = v;
          else earTwitchR = v;
        }
      }

      const restBreathing = Math.sin(t * 2.15) * (act?.kind === 'catchBreath' ? 1 - actEnv : 1);
      const breathe = S.reduceMotion ? 0 : restBreathing + idleBreatheBoost + pantBounce * 0.85 * S.pantLevel;

      // Write output pose
      outPose.shift = P.shift.x;
      outPose.hunch = P.hunch.x;
      outPose.squash = P.squash.x;
      outPose.breathe = breathe;
      outPose.headYaw = P.yaw.x;
      outPose.headPitch = P.pitch.x;
      outPose.headRoll = P.roll.x;
      outPose.gazeX = P.gazeX.x;
      outPose.gazeY = P.gazeY.x;
      outPose.blink = blink;
      outPose.browRaise = P.browRaise.x;
      outPose.browTilt = P.browTilt.x;
      outPose.earPerk = P.ears.x;
      outPose.earTwitchL = earTwitchL + S.earListenL;
      outPose.earTwitchR = earTwitchR + S.earListenR;
      outPose.tailWag = P.tailWag.x + idleTailWave2;
      outPose.tailWag1 = P.tailWag.x + idleTailWave1;
      outPose.tailWag2 = P.tailWag.x + idleTailWave2;
      outPose.tailWag3 = P.tailWag.x + idleTailWave3;
      outPose.tailLift = P.tailLift.x;
      outPose.bellRoll = clamp(P.bellRoll.x, -0.36, 0.36);
      outPose.bellPitch = clamp(P.bellPitch.x, -0.32, 0.08);
      outPose.yawnOpen = S.yawnFade;
      outPose.tongueOut = S.tongueFade;
      outPose.tongueWipe = S.tongueWipeHold;
      outPose.pantOpen = S.pantLevel;
      outPose.pantBounce = pantBounce;
      outPose.sweatShow = sweatShow;
      outPose.sweatDrop = sweatDrop;
      outPose.angerShow = angerShow;

      outPose.pawLeftTarget.copy(paws.screenLeft.pos);
      outPose.pawLeftOpts.lift = paws.screenLeft.curLift;
      outPose.pawLeftOpts.contact = paws.screenLeft.curContact;
      outPose.pawLeftOpts.reachWeight = clamp(paws.screenLeft.pos.distanceTo(paws.screenLeft.rest) / 0.50, 0, 1);
      outPose.pawLeftOpts.wristYaw = paws.screenLeft.wristYaw;
      outPose.pawLeftOpts.elbowOut = paws.screenLeft.onTrackpad ? 0.28 : 0.14;

      outPose.pawRightTarget.copy(paws.screenRight.pos);
      outPose.pawRightOpts.lift = paws.screenRight.curLift;
      outPose.pawRightOpts.contact = paws.screenRight.curContact;
      outPose.pawRightOpts.reachWeight = clamp(paws.screenRight.pos.distanceTo(paws.screenRight.rest) / 0.50, 0, 1);
      outPose.pawRightOpts.wristYaw = paws.screenRight.wristYaw;
      outPose.pawRightOpts.elbowOut = 0.14;

      // Apply pose directly onto bound rig via BuddyIK
      if (boundRig && window.BuddyIK) {
        window.BuddyIK.applyPose(boundRig, outPose);
      }

      return outPose;
    }

    function isIdle() {
      if (S.frozenPose) return true;
      const t = S.t;
      if (t < S.busyUntil) return false;
      if (S.trackpadDown || paws.screenLeft.down || paws.screenRight.down) return false;
      if (isTrackpadActive(t)) return false;
      if (S.idleAct || S.earTwitch) return false;
      if (S.yawnFade > 0.01 || S.tongueFade > 0.01 || S.pantLevel > 0.02 || S.fatigue > 0) return false;
      if (t - S.blinkStart < S.blinkDur + 0.05) return false;
      if (S.excite > 0.04) return false;
      if (boundDesk && typeof boundDesk.isAnimating === 'function' && boundDesk.isAnimating()) return false;

      // Verify primary springs have settled (or allow clean settle once >3.3s idle).
      const settled =
        P.shift.isSettled(0, 0.01, 0.025) &&
        P.hunch.isSettled(0, 0.01, 0.025) &&
        P.squash.isSettled(0, 0.01, 0.025) &&
        P.yaw.isSettled(0, 0.015, 0.025) &&
        paws.screenLeft.spring.isSettled(paws.screenLeft.rest, 0.012, 0.03) &&
        paws.screenRight.spring.isSettled(paws.screenRight.rest, 0.012, 0.03);
      return settled || (t - S.lastInput >= 3.3);
    }

    function timeUntilNextBlinkMs() {
      if (S.reduceMotion || S.frozenPose) return 0;
      return clamp((S.nextBlink - S.t) * 1000, 150, 7000);
    }

    return {
      Spring,
      FROZEN_POSES: Object.keys(FROZEN_POSES),
      attach,
      pressKey,
      pressZone,
      setTrackpad,
      setPointer,
      triggerBlink,
      triggerIdleAction,
      setReduceMotion,
      setFrozenPose,
      step,
      isIdle,
      timeUntilNextBlinkMs,
      wake: (hold = 3.0) => wake(S.t, hold),
      getState: () => ({
        t: S.t,
        frozenPose: S.frozenPose,
        excite: S.excite,
        fatigue: S.fatigue,
        pantLevel: S.pantLevel,
        angerShow: outPose.angerShow,
        trackpadDown: S.trackpadDown,
        trackpadActive: isTrackpadActive(S.t),
        idleAct: S.idleAct ? S.idleAct.kind : null,
        idle: isIdle(),
      }),
    };
  }

  window.BuddyMotion = {
    Spring,
    createEngine,
    POSE_NAMES: Object.keys(FROZEN_POSES),
  };
})();
