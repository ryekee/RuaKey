// RuaKey White Shiba Typing Companion Scene App.
// Orchestrates Three.js WebGLRenderer, GLB loading (URL / ArrayBuffer / Base64),
// BuddyShader, BuddyDesk, BuddyIK, BuddyMotion, idle auto-pause, and the privacy-safe `window.ruaBuddy` API.
(() => {
  'use strict';

  const THREE = window.BuddyThree;
  if (!THREE) {
    console.error('[BuddyScene] BuddyThree runtime missing');
    return;
  }

  const notifySwift = message => {
    try {
      window.webkit?.messageHandlers?.buddyScene?.postMessage(message);
    } catch (_) {
      // Ignore outside WKWebView.
    }
  };

  // Optional mount target (preview.html can set `window.BUDDY_MOUNT` to a specific container element).
  const mount = window.BUDDY_MOUNT || document.body;

  // 1. Renderer
  const renderer = new THREE.WebGLRenderer({
    alpha: true,
    antialias: true,
    preserveDrawingBuffer: !!window.BUDDY_PRESERVE_BUFFER,
    powerPreference: 'low-power',
  });
  renderer.setClearColor(0x000000, 0);
  renderer.outputColorSpace = THREE.SRGBColorSpace;
  renderer.toneMapping = THREE.NoToneMapping;
  renderer.setPixelRatio(Math.min(2, window.devicePixelRatio || 1));

  const canvas = renderer.domElement;
  canvas.style.display = 'block';
  canvas.style.width = '100%';
  canvas.style.height = '100%';
  mount.appendChild(canvas);

  // 2. Scene & Soft Illustration Lighting
  const scene = new THREE.Scene();
  const hemiLight = new THREE.HemisphereLight(0xfffaf2, 0xd8c6b2, 1.35);
  const ambLight = new THREE.AmbientLight(0xfff8ee, 0.45);
  const keyLight = new THREE.DirectionalLight(0xfff4e4, 0.95);
  keyLight.position.set(-2.6, 5.2, 4.4);
  scene.add(hemiLight, ambLight, keyLight);

  // 3. Camera — cozy picture-book 3/4 desk view with balanced margin for ears, trackpad, and full keyboard bezel
  const camConfig = {
    fov: 21,
    elevDeg: 19.5,
    dist: 7.25,
    target: new THREE.Vector3(-0.04, 0.76, 0.36),
  };

  const camera = new THREE.PerspectiveCamera(camConfig.fov, 320 / 230, 0.1, 60);

  function applyCamera() {
    const elev = camConfig.elevDeg * Math.PI / 180;
    camera.fov = camConfig.fov;
    camera.position.set(
      camConfig.target.x,
      camConfig.target.y + camConfig.dist * Math.sin(elev),
      camConfig.target.z + camConfig.dist * Math.cos(elev)
    );
    camera.lookAt(camConfig.target);
    camera.updateProjectionMatrix();
  }
  applyCamera();

  function resize() {
    const w = Math.max(1, mount.clientWidth || window.innerWidth || 320);
    const h = Math.max(1, mount.clientHeight || window.innerHeight || 230);
    const pr = Math.min(2, window.devicePixelRatio || 1);
    renderer.setPixelRatio(pr);
    renderer.setSize(w, h, false);
    camera.aspect = w / h;
    camera.updateProjectionMatrix();
    requestRenderOnce();
  }

  const resizeObserver = typeof ResizeObserver !== 'undefined' ? new ResizeObserver(resize) : null;
  if (resizeObserver) resizeObserver.observe(mount);
  window.addEventListener('resize', resize);

  // 4. Desk Props (Keyboard + Magic Trackpad)
  let desk = null;
  if (window.BuddyDesk && typeof window.BuddyDesk.create === 'function') {
    desk = window.BuddyDesk.create(scene, THREE);
    scene.updateMatrixWorld(true);
  }

  // 5. Kinematics Engine
  const motion = window.BuddyMotion.createEngine(THREE, () => performance.now() / 1000);
  const gltfLoader = new THREE.GLTFLoader();

  // 6. Model & Lifecycle State
  let modelRoot = null;
  let rig = null;
  let appearance = 'cartoon';
  let visible = true;
  let contextLost = false;
  let hasRenderedModel = false;
  let rafId = null;
  let idleWakeTimer = null;
  let lastFrameMs = 0;
  let frozenMode = false;
  let deskVisible = true;
  let loadGeneration = 0;

  // Lightweight FPS tracker for preview.html HUD
  const perf = {
    fps: 0,
    sleeping: false,
    frames: 0,
    lastSampleMs: performance.now(),
  };

  function disposeModel(root) {
    if (!root) return;
    scene.remove(root);
    root.traverse(obj => {
      if (obj.geometry && typeof obj.geometry.dispose === 'function') {
        obj.geometry.dispose();
      }
      if (obj.material) {
        const mats = Array.isArray(obj.material) ? obj.material : [obj.material];
        for (const m of mats) {
          if (m.map && typeof m.map.dispose === 'function') m.map.dispose();
          if (typeof m.dispose === 'function') m.dispose();
        }
      }
    });
  }

  function installLoadedGLTF(gltf, gen) {
    if (gen !== loadGeneration) return false;
    disposeModel(modelRoot);

    modelRoot = gltf.scene || (gltf.scenes && gltf.scenes[0]);
    if (!modelRoot) return false;

    scene.add(modelRoot);
    modelRoot.updateMatrixWorld(true);

    // Upgrade GLB materials to hand-painted watercolor + warm brown ink outline via BuddyShader.
    if (window.BuddyShader && typeof window.BuddyShader.apply === 'function') {
      window.BuddyShader.apply(modelRoot, THREE, { appearance });
    }

    // Bind skeleton & rest pose for 2-bone IK + foot pinning.
    rig = window.BuddyIK.bindRig(modelRoot, THREE);
    motion.attach(rig, desk);

    // Compute and draw first frame immediately.
    motion.step(0);
    const ok = drawFrame();
    if (ok) {
      hasRenderedModel = true;
      notifySwift('rendered');
    }
    if (!frozenMode && visible) startLoop();
    return ok;
  }

  function base64ToArrayBuffer(b64) {
    const clean = b64.includes(',') ? b64.split(',').pop() : b64;
    const bin = atob(clean);
    const len = bin.length;
    const bytes = new Uint8Array(len);
    for (let i = 0; i < len; i++) {
      bytes[i] = bin.charCodeAt(i);
    }
    return bytes.buffer;
  }

  function loadModelBuffer(arrayBuffer) {
    const gen = ++loadGeneration;
    return new Promise(resolve => {
      try {
        gltfLoader.parse(
          arrayBuffer,
          '',
          gltf => resolve(installLoadedGLTF(gltf, gen)),
          err => {
            console.error('[BuddyScene] GLB parse error:', err);
            resolve(false);
          }
        );
      } catch (err) {
        console.error('[BuddyScene] GLB parse exception:', err);
        resolve(false);
      }
    });
  }

  function loadModelBase64(b64) {
    try {
      const buf = base64ToArrayBuffer(b64);
      return loadModelBuffer(buf);
    } catch (err) {
      console.error('[BuddyScene] Base64 decode error:', err);
      return Promise.resolve(false);
    }
  }

  function loadModel(url) {
    const gen = ++loadGeneration;
    return new Promise(resolve => {
      gltfLoader.load(
        url,
        gltf => resolve(installLoadedGLTF(gltf, gen)),
        undefined,
        err => {
          console.error('[BuddyScene] GLB load error:', err);
          resolve(false);
        }
      );
    });
  }

  // 7. Render & Idle Power-Saving Loop
  function drawFrame() {
    if (contextLost) return false;
    const gl = renderer.getContext();
    if (gl && gl.isContextLost && gl.isContextLost()) return false;
    renderer.render(scene, camera);
    return true;
  }

  function clearIdleTimer() {
    if (idleWakeTimer !== null) {
      clearTimeout(idleWakeTimer);
      idleWakeTimer = null;
    }
  }

  let quietCycles = 0;

  function stopLoop(scheduleIdleWake = false) {
    if (rafId !== null) {
      cancelAnimationFrame(rafId);
      rafId = null;
    }
    perf.sleeping = true;
    perf.fps = 0;
    clearIdleTimer();

    // Wake for a blink or a short idle gesture, then stop rendering again.
    if (scheduleIdleWake && visible && !frozenMode && !contextLost) {
      const blinkDelayMs = motion.timeUntilNextBlinkMs();
      if (blinkDelayMs > 0) {
        const doIdleAct = quietCycles >= 1 && (quietCycles >= 2 || Math.random() < 0.55);
        const delayMs = doIdleAct ? (7000 + Math.random() * 5500) : blinkDelayMs;
        idleWakeTimer = setTimeout(() => {
          idleWakeTimer = null;
          if (!visible || frozenMode) return;
          if (doIdleAct) {
            quietCycles = 0;
            motion.triggerIdleAction();
          } else {
            quietCycles++;
            motion.triggerBlink();
          }
          startLoop();
        }, delayMs);
      }
    }
  }

  function requestRenderOnce() {
    if (contextLost) return;
    if (rafId === null) {
      motion.step(0);
      drawFrame();
    }
  }

  function startLoop() {
    if (!visible || contextLost || frozenMode) return;
    clearIdleTimer();
    perf.sleeping = false;
    if (rafId !== null) return;
    lastFrameMs = performance.now();
    rafId = requestAnimationFrame(tick);
  }

  function tick(nowMs) {
    rafId = null;
    if (!visible || contextLost || frozenMode) {
      perf.sleeping = true;
      return;
    }

    const dt = Math.min(0.05, Math.max(0, (nowMs - lastFrameMs) / 1000));
    lastFrameMs = nowMs;

    motion.step(dt);
    drawFrame();

    // Update lightweight FPS readout.
    perf.frames++;
    if (nowMs - perf.lastSampleMs >= 500) {
      perf.fps = Math.round((perf.frames * 1000) / (nowMs - perf.lastSampleMs));
      perf.frames = 0;
      perf.lastSampleMs = nowMs;
    }

    // Auto-pause rAF once idle & springs settled (~3s after last input).
    if (motion.isIdle()) {
      stopLoop(true);
      return;
    }

    rafId = requestAnimationFrame(tick);
  }

  // Handle WebGL context loss / restore gracefully.
  canvas.addEventListener('webglcontextlost', event => {
    event.preventDefault();
    contextLost = true;
    stopLoop(false);
    notifySwift('unavailable');
  });

  canvas.addEventListener('webglcontextrestored', () => {
    contextLost = false;
    if (drawFrame() && hasRenderedModel) {
      notifySwift('rendered');
    }
    if (visible && !frozenMode) startLoop();
  });

  // 8. Privacy-Safe Public API (`window.ruaBuddy`)
  // NEVER accepts key character labels or raw screen pixel coordinates!
  const api = {
    get ready() {
      return !contextLost;
    },

    get hasModel() {
      return !!rig;
    },

    get boneCount() {
      return rig ? rig.boneCount : 0;
    },

    get poseNames() {
      return window.BuddyMotion.POSE_NAMES.slice();
    },

    loadModel,
    loadModelBase64,
    loadModelBuffer,

    setLayout(layoutSpec) {
      if (desk && typeof desk.setLayout === 'function') {
        desk.setLayout(layoutSpec);
        scene.updateMatrixWorld(true);
      }
      motion.wake(1.0);
      if (frozenMode) {
        motion.step(0);
        drawFrame();
      } else {
        startLoop();
      }
    },

    pressKey(keyIndex, down) {
      const idx = Number(keyIndex);
      if (!Number.isFinite(idx)) return;
      frozenMode = false;
      motion.pressKey(idx, down);
      startLoop();
    },

    pressZone(nx, ny, down) {
      frozenMode = false;
      motion.pressZone(Number(nx) || 0.5, Number(ny) || 0.5, down);
      startLoop();
    },

    setTrackpad(down) {
      frozenMode = false;
      motion.setTrackpad(down);
      startLoop();
    },

    setPointer(dx, dy) {
      if (frozenMode) return;
      motion.setPointer(dx, dy);
      startLoop();
    },

    // Cartoon-only: kept as a safe no-op for bridge compatibility.
    setAppearance(_style) {
      appearance = 'cartoon';
    },

    setReduceMotion(enabled) {
      motion.setReduceMotion(!!enabled);
      if (!frozenMode && visible) startLoop();
    },

    setVisible(isVisible) {
      const next = !!isVisible;
      if (visible === next) return;
      visible = next;
      if (!visible) {
        stopLoop(false);
      } else if (frozenMode) {
        requestRenderOnce();
      } else {
        motion.wake(1.2);
        startLoop();
      }
    },

    setFrozenPose(poseName) {
      if (!poseName || poseName === 'live') {
        frozenMode = false;
        motion.setFrozenPose(null);
        if (visible) startLoop();
        return true;
      }
      const ok = motion.setFrozenPose(poseName);
      if (!ok) return false;
      frozenMode = true;
      stopLoop(false);
      motion.step(0);
      drawFrame();
      return true;
    },

    step(dt = 1 / 60) {
      motion.step(Number(dt) || 0);
      drawFrame();
    },

    // Helper controls used by `preview.html` for visual QA inspection
    setDeskVisible(show) {
      deskVisible = !!show;
      if (desk && desk.group) desk.group.visible = deskVisible;
      requestRenderOnce();
    },

    setCamera(opts = {}) {
      if (typeof opts.fov === 'number') camConfig.fov = opts.fov;
      if (typeof opts.elevDeg === 'number') camConfig.elevDeg = opts.elevDeg;
      if (typeof opts.dist === 'number') camConfig.dist = opts.dist;
      if (opts.target) {
        camConfig.target.set(
          opts.target.x ?? camConfig.target.x,
          opts.target.y ?? camConfig.target.y,
          opts.target.z ?? camConfig.target.z
        );
      }
      applyCamera();
      requestRenderOnce();
    },

    blink() {
      frozenMode = false;
      motion.triggerBlink();
      startLoop();
    },

    playIdle(kind) {
      frozenMode = false;
      quietCycles = 0;
      motion.triggerIdleAction(kind);
      startLoop();
    },

    getStats() {
      return {
        fps: perf.fps,
        sleeping: perf.sleeping,
        appearance,
        visible,
        deskVisible,
        boneCount: rig ? rig.boneCount : 0,
        motion: motion.getState(),
      };
    },

    getCanvas() {
      return canvas;
    },
  };

  window.ruaBuddy = api;
  resize();
  notifySwift('ready');

  // Auto-load local shiba.glb ONLY when served over HTTP/HTTPS (never over file:// where
  // WKWebView supplies shiba.glb bytes via `loadModelBase64` to avoid CORS errors).
  if ((location.protocol === 'http:' || location.protocol === 'https:') && !window.BUDDY_NO_AUTOLOAD) {
    const modelUrl = window.BUDDY_MODEL_URL || 'shiba.glb';
    loadModel(modelUrl);
  }
})();
