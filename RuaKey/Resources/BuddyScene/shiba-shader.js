/* RuaKey White Shiba — Cartoon Watercolor & Unified Comic Silhouette Shader (Round 6)
 * Exposes window.BuddyShader
 *
 * Unified Background Comic Silhouette Architecture (works identically on Light #F3F3F3 & Dark backdrops):
 *   - renderOrder 0:  BuddyDesk (keyboard & trackpad write desk depth)
 *   - renderOrder 10: UNIFIED 100%-opaque uniform-width #4F3A2D BackSide outer silhouette of ALL fur meshes
 *                     (head, ears, torso, ENTIRE forelegs shoulder-to-toe, hind legs, curled tail)
 *                     with depthTest=true, depthWrite=false.
 *                     -> Outstretched arms against light wallpaper have a 100% crisp, continuous comic outline!
 *                     -> Paws resting on keycaps/trackpad pass depthTest and outline crisply on top of desk!
 *                     -> Shoulder balls inside chest do NOT write depth, so fur fills cover them cleanly (ZERO seam!).
 *   - renderOrder 11: ALL Shiba fur fills (depthTest=true, depthWrite=true) -> seamless fusion at shoulders & ears!
 *   - renderOrder 12: Clean chin separation outline (lower jaw/cheeks over collar/chest) & inner paw separation
 *                     (depthTest=true, depthWrite=false, zero upper-arm/shoulder seam, zero view-angle flicker!)
 *   - renderOrder 13: Warm peach inner ear dish
 *   - renderOrder 14: Red collar & gold bell BackSide outlines
 *   - renderOrder 15: Red collar (#C84B42) & Japanese gold bell (#F2C55A with warm sheen)
 *   - renderOrder 16: Ink face/paw details (bean eyes, brows, nose, smile, whisker dots, toe creases) & tongue hull
 *   - renderOrder 17: Idle Shiba_Yawn & Shiba_Tongue fills
 */
(function () {
  'use strict';

  const DEFAULT_OPTIONS = {
    outlineColor: '#4F3A2D',
    outlineScale: 1.0,
  };

  // Uniform bold comic outer silhouette width (in scene units; Shiba height ~1.95)
  const OUTLINE_WIDTHS = {
    Shiba_Head: 0.0185,
    Shiba_EarR: 0.0170,
    Shiba_EarL: 0.0170,
    Shiba_Torso: 0.0185,
    Shiba_Tail: 0.0185,
    Shiba_ArmR: 0.0175,
    Shiba_ArmL: 0.0175,
    Shiba_HindR: 0.0180,
    Shiba_HindL: 0.0180,
    Shiba_Tongue: 0.0075,
    Shiba_Pant: 0.0085,
    Shiba_Sweat: 0.0095,
    Shiba_Bell: 0.0105,
    collar: 0.0165,
  };

  function colorSpaceChunk(THREE) {
    if (THREE && THREE.ShaderChunk && THREE.ShaderChunk.colorspace_fragment) {
      return '#include <colorspace_fragment>';
    }
    return '#include <encodings_fragment>';
  }

  function ensureShibaAttributes(geometry, THREE) {
    if (geometry.attributes.aOutlineWeight &&
        geometry.attributes.aInnerDetail &&
        geometry.attributes.aRootPush) {
      return;
    }
    const pos = geometry.attributes.position;
    const count = pos ? pos.count : 0;
    const weights = new Float32Array(count);
    const inners = new Float32Array(count);
    const pushes = new Float32Array(count);
    const col = geometry.attributes.color;

    if (col && col.count === count) {
      for (let i = 0; i < count; i++) {
        weights[i] = Math.max(0, Math.min(1, col.getX(i)));
        inners[i] = col.itemSize >= 2 ? Math.max(0, Math.min(1, col.getY(i))) : 0.0;
        pushes[i] = col.itemSize >= 3 ? Math.max(0, Math.min(1, col.getZ(i))) : 0.0;
      }
    } else {
      weights.fill(1.0);
      inners.fill(0.0);
      pushes.fill(0.0);
    }

    geometry.setAttribute('aOutlineWeight', new THREE.BufferAttribute(weights, 1));
    geometry.setAttribute('aInnerDetail', new THREE.BufferAttribute(inners, 1));
    geometry.setAttribute('aRootPush', new THREE.BufferAttribute(pushes, 1));
  }

  function buildWatercolorMaterial(THREE, opts) {
    const {
      map = null,
      baseColor = '#FDF8EE',
      shadeColor = '#E2C8B0',
      warmLightColor = '#FFFDF7',
      grainStrength = 0.015,
      shadeStrength = 0.13,
      rimWarmth = 0.045,
      inkRimStrength = 0.0,
      inkRimColor = '#4F3A2D',
      goldHighlight = 0.0,
      rootPushAmount = 0.0,
      isInk = false,
      polygonOffset = false,
    } = opts;

    const uniforms = {
      uMap: { value: map },
      uHasMap: { value: map ? 1.0 : 0.0 },
      uBaseColor: { value: new THREE.Color(baseColor) },
      uShadeColor: { value: new THREE.Color(shadeColor) },
      uWarmLight: { value: new THREE.Color(warmLightColor) },
      uGrainStrength: { value: grainStrength },
      uShadeStrength: { value: shadeStrength },
      uRimWarmth: { value: rimWarmth },
      uInkRimStrength: { value: inkRimStrength },
      uInkRimColor: { value: new THREE.Color(inkRimColor) },
      uGoldHighlight: { value: goldHighlight },
      uRootPushAmount: { value: rootPushAmount },
      uIsInk: { value: isInk ? 1.0 : 0.0 },
    };

    const vertexShader = `
      #include <common>
      #include <skinning_pars_vertex>
      #include <morphtarget_pars_vertex>
      attribute float aOutlineWeight;
      attribute float aRootPush;
      uniform float uRootPushAmount;
      varying vec2 vUv;
      varying vec3 vViewNormal;
      varying vec3 vBindPos;
      varying vec3 vViewDir;
      varying float vOutlineWeight;

      void main() {
        vUv = uv;
        vBindPos = position;
        vOutlineWeight = aOutlineWeight;
        #include <morphinstance_vertex>
        #include <beginnormal_vertex>
        #include <morphnormal_vertex>
        #include <skinbase_vertex>
        #include <skinnormal_vertex>
        #include <defaultnormal_vertex>
        vViewNormal = normalize(transformedNormal);

        #include <begin_vertex>
        #include <morphtarget_vertex>
        #include <skinning_vertex>
        vec4 mvPosition = vec4(transformed, 1.0);
        #ifdef USE_INSTANCING
          mvPosition = instanceMatrix * mvPosition;
        #endif
        mvPosition = modelViewMatrix * mvPosition;
        // Subtle ARM_ROOT_PUSH: tucks the embedded shoulder core cleanly behind chest/collar
        mvPosition.z -= aRootPush * uRootPushAmount;
        gl_Position = projectionMatrix * mvPosition;
        vViewDir = normalize(-mvPosition.xyz);
      }
    `;

    const fragmentShader = `
      uniform sampler2D uMap;
      uniform float uHasMap;
      uniform vec3 uBaseColor;
      uniform vec3 uShadeColor;
      uniform vec3 uWarmLight;
      uniform float uGrainStrength;
      uniform float uShadeStrength;
      uniform float uRimWarmth;
      uniform float uInkRimStrength;
      uniform vec3 uInkRimColor;
      uniform float uGoldHighlight;
      uniform float uIsInk;

      varying vec2 vUv;
      varying vec3 vViewNormal;
      varying vec3 vBindPos;
      varying vec3 vViewDir;
      varying float vOutlineWeight;

      float hash21(vec2 p) {
        p = fract(p * vec2(123.34, 456.21));
        p += dot(p, p + 45.32);
        return fract(p.x * p.y);
      }

      float paperNoise(vec3 p) {
        vec2 q = p.xy * 26.0 + p.z * 19.0;
        vec2 i = floor(q);
        vec2 f = fract(q);
        f = f * f * (3.0 - 2.0 * f);
        float a = hash21(i);
        float b = hash21(i + vec2(1.0, 0.0));
        float c = hash21(i + vec2(0.0, 1.0));
        float d = hash21(i + vec2(1.0, 1.0));
        return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
      }

      void main() {
        vec3 albedo = uBaseColor;
        if (uHasMap > 0.5) {
          albedo = texture2D(uMap, vUv).rgb;
        }

        if (uIsInk > 0.5) {
          float g = (paperNoise(vBindPos * 1.4) - 0.5) * 0.03;
          gl_FragColor = vec4(albedo * (1.0 + g), 1.0);
          ${colorSpaceChunk(THREE)}
          return;
        }

        vec3 n = normalize(vViewNormal);
        vec3 v = normalize(vViewDir);

        // Soft top-left picture-book lighting (zero plastic CGI specular)
        vec3 lightDir = normalize(vec3(-0.36, 0.72, 0.58));
        float ndl = dot(n, lightDir);
        float softLit = smoothstep(-0.55, 0.78, ndl);

        vec3 shadowTint = albedo * mix(vec3(1.0), uShadeColor / max(vec3(0.75), uBaseColor), 0.55);
        vec3 col = mix(shadowTint, albedo, mix(1.0 - uShadeStrength, 1.0, softLit));

        // Gentle top-left warm lift
        float topWarm = smoothstep(0.35, 0.95, ndl) * 0.05;
        col = mix(col, uWarmLight, topWarm);

        // Crisp stylized painted highlight dot ONLY on the golden bell (Mat_Bell)
        if (uGoldHighlight > 0.01) {
          vec3 halfVec = normalize(lightDir + v);
          float specDot = smoothstep(0.86, 0.93, dot(n, halfVec));
          col = mix(col, uWarmLight, specDot * uGoldHighlight);
        }

        // Soft watercolor edge pigment pooling near turning silhouette
        float ndv = clamp(dot(n, v), 0.0, 1.0);
        float edgePool = pow(1.0 - ndv, 2.0) * uRimWarmth;
        col = mix(col, uShadeColor * 0.90, edgePool);

        // Subtle deterministic cold-press watercolor paper grain locked to bind pose
        float p1 = paperNoise(vBindPos * 1.6);
        float p2 = paperNoise(vBindPos * 4.5 + 7.1);
        float grain = (p1 * 0.55 + p2 * 0.45 - 0.5) * 2.0;
        col *= 1.0 + grain * uGrainStrength;

        // Crisp depth-proof ink edge contour (ONLY on collar & gold bell — NEVER on arms!)
        if (uInkRimStrength > 0.001) {
          float inkRim = (1.0 - smoothstep(0.18, 0.36, ndv)) * uInkRimStrength * vOutlineWeight;
          col = mix(col, uInkRimColor, inkRim);
        }

        gl_FragColor = vec4(col, 1.0);
        ${colorSpaceChunk(THREE)}
      }
    `;

    const mat = new THREE.ShaderMaterial({
      uniforms,
      vertexShader,
      fragmentShader,
      side: THREE.FrontSide,
      polygonOffset,
      polygonOffsetFactor: polygonOffset ? -1.5 : 0,
      polygonOffsetUnits: polygonOffset ? -1.5 : 0,
    });
    mat.userData.buddyMaterial = true;
    return mat;
  }

  function buildOutlineMaterial(THREE, opts) {
    const {
      colorHex = '#4F3A2D',
      width = 0.018,
      useInnerMask = false,
      rootPushAmount = 0.0,
      depthWrite = false,
    } = opts;

    const uniforms = {
      uColor: { value: new THREE.Color(colorHex) },
      uWidth: { value: width },
      uRootPushAmount: { value: rootPushAmount },
    };

    const weightAttr = useInnerMask ? 'aInnerDetail' : 'aOutlineWeight';

    const vertexShader = `
      #include <common>
      #include <skinning_pars_vertex>
      #include <morphtarget_pars_vertex>
      attribute float ${weightAttr};
      attribute float aRootPush;
      uniform float uWidth;
      uniform float uRootPushAmount;
      varying float vMask;

      void main() {
        vMask = ${weightAttr};
        #include <morphinstance_vertex>
        #include <beginnormal_vertex>
        #include <morphnormal_vertex>
        #include <begin_vertex>
        #include <morphtarget_vertex>
        // Extrude cleanly along smooth bind-space normal before skinning
        transformed += normalize(objectNormal) * (uWidth * vMask);

        #include <skinbase_vertex>
        #include <skinning_vertex>
        vec4 mvPosition = vec4(transformed, 1.0);
        #ifdef USE_INSTANCING
          mvPosition = instanceMatrix * mvPosition;
        #endif
        mvPosition = modelViewMatrix * mvPosition;
        mvPosition.z -= aRootPush * uRootPushAmount;
        gl_Position = projectionMatrix * mvPosition;
        gl_Position.z += 0.00025 * gl_Position.w;
      }
    `;

    const fragmentShader = `
      uniform vec3 uColor;
      varying float vMask;

      void main() {
        if (vMask < 0.02) discard;
        // 100% opaque, solid warm-brown comic ink outline (never fades into light wallpaper!)
        gl_FragColor = vec4(uColor, 1.0);
        ${colorSpaceChunk(THREE)}
      }
    `;

    const mat = new THREE.ShaderMaterial({
      uniforms,
      vertexShader,
      fragmentShader,
      side: THREE.BackSide,
      transparent: false,
      depthWrite,
      depthTest: true,
    });
    mat.userData.isOutlineMaterial = true;
    return mat;
  }

  function getOutlineWidthForMesh(mesh, baseScale) {
    const name = mesh.name || '';
    for (const key in OUTLINE_WIDTHS) {
      if (name === key || name.startsWith(key)) {
        return OUTLINE_WIDTHS[key] * baseScale;
      }
    }
    return 0.017 * baseScale;
  }

  function attachHull(mesh, THREE, oMat, nameSuffix, renderOrder) {
    let hull;
    if (mesh.isSkinnedMesh && mesh.skeleton) {
      hull = new THREE.SkinnedMesh(mesh.geometry, oMat);
      hull.bind(mesh.skeleton, mesh.bindMatrix);
      hull.position.copy(mesh.position);
      hull.quaternion.copy(mesh.quaternion);
      hull.scale.copy(mesh.scale);
      hull.frustumCulled = false;
      hull.renderOrder = renderOrder;
      hull.userData.isOutline = true;
      if (mesh.parent) mesh.parent.add(hull);
    } else {
      // Non-skinned mesh (e.g. Shiba_Tongue, Shiba_Bell): attach outline as direct child so transforms stay 100% locked!
      hull = new THREE.Mesh(mesh.geometry, oMat);
      hull.frustumCulled = false;
      hull.renderOrder = renderOrder;
      hull.userData.isOutline = true;
      mesh.add(hull);
    }
    // Both ink and fill use the same jaw/tongue shape-key weights.
    if (mesh.morphTargetInfluences) hull.morphTargetInfluences = mesh.morphTargetInfluences;
    hull.name = (mesh.name || 'mesh') + nameSuffix;
    return hull;
  }

  function apply(root, THREE, options) {
    const cfg = Object.assign({}, DEFAULT_OPTIONS, options || {});
    const outlineScale = cfg.outlineScale || 1.0;

    // Clean any previously attached outline meshes so apply() is safely idempotent
    const stale = [];
    root.traverse(obj => {
      if (obj.userData && obj.userData.isOutline) stale.push(obj);
    });
    for (const obj of stale) {
      if (obj.parent) obj.parent.remove(obj);
      if (obj.material && obj.material.dispose) obj.material.dispose();
    }

    const materialCache = new Map();
    const furOutlineTargets = [];
    const detailOutlineTargets = [];
    const managedMats = [];
    const outlineMats = [];

    function upgradeMaterial(origMat) {
      if (!origMat) return origMat;
      const matName = origMat.name || '';
      if (materialCache.has(matName)) return materialCache.get(matName);

      let upgraded = null;
      if (matName === 'Mat_Coat' || matName.startsWith('Mat_Coat')) {
        const map = origMat.map || null;
        if (map && THREE.SRGBColorSpace) {
          map.colorSpace = THREE.SRGBColorSpace;
          map.needsUpdate = true;
        }
        upgraded = buildWatercolorMaterial(THREE, {
          map,
          baseColor: '#FDF8EE',
          shadeColor: '#E0C5AB',
          warmLightColor: '#FFFDF7',
          grainStrength: 0.015,
          shadeStrength: 0.13,
          rimWarmth: 0.045,
          rootPushAmount: 0.055,
        });
        upgraded.name = 'Mat_Coat';
        upgraded.userData.role = 'coat';
      } else if (matName === 'Mat_InnerEar' || matName.startsWith('Mat_InnerEar')) {
        upgraded = buildWatercolorMaterial(THREE, {
          baseColor: '#E5B59B',
          shadeColor: '#CE967B',
          warmLightColor: '#F4CEB8',
          grainStrength: 0.014,
          shadeStrength: 0.15,
          rimWarmth: 0.04,
          polygonOffset: true,
        });
        upgraded.name = 'Mat_InnerEar';
        upgraded.userData.role = 'innerEar';
      } else if (matName === 'Mat_Collar' || matName.startsWith('Mat_Collar')) {
        upgraded = buildWatercolorMaterial(THREE, {
          baseColor: '#C84B42',
          shadeColor: '#99322C',
          warmLightColor: '#DF6E63',
          grainStrength: 0.014,
          shadeStrength: 0.16,
          rimWarmth: 0.05,
          inkRimStrength: 0.95,
          inkRimColor: cfg.outlineColor,
        });
        upgraded.name = 'Mat_Collar';
        upgraded.userData.role = 'collar';
      } else if (matName === 'Mat_Bell' || matName.startsWith('Mat_Bell')) {
        // Warm Japanese Shiba gold bell (#F2C55A) with crisp comic highlight (#FFE594) + ink border
        upgraded = buildWatercolorMaterial(THREE, {
          baseColor: '#F2C55A',
          shadeColor: '#C8922D',
          warmLightColor: '#FFE594',
          grainStrength: 0.010,
          shadeStrength: 0.22,
          rimWarmth: 0.06,
          goldHighlight: 0.85,
          inkRimStrength: 0.90,
          inkRimColor: cfg.outlineColor,
        });
        upgraded.name = 'Mat_Bell';
        upgraded.userData.role = 'bell';
      } else if (matName === 'Mat_MouthInner' || matName.startsWith('Mat_MouthInner')) {
        upgraded = buildWatercolorMaterial(THREE, {
          baseColor: '#6B2F34',
          shadeColor: '#522025',
          warmLightColor: '#823D43',
          grainStrength: 0.014,
          shadeStrength: 0.12,
          rimWarmth: 0.03,
          polygonOffset: true,
        });
        upgraded.name = 'Mat_MouthInner';
        upgraded.userData.role = 'mouthInner';
      } else if (matName === 'Mat_Tongue' || matName.startsWith('Mat_Tongue')) {
        upgraded = buildWatercolorMaterial(THREE, {
          baseColor: '#F2969F',
          shadeColor: '#DE7B86',
          warmLightColor: '#FFB3BA',
          grainStrength: 0.014,
          shadeStrength: 0.14,
          rimWarmth: 0.04,
          polygonOffset: true,
        });
        upgraded.name = 'Mat_Tongue';
        upgraded.userData.role = 'tongue';
      } else if (matName === 'Mat_Sweat' || matName.startsWith('Mat_Sweat')) {
        // Cute picture-book sky-blue watercolor sweat drop (#8FD0F2) with crisp white water highlight dot
        upgraded = buildWatercolorMaterial(THREE, {
          baseColor: '#8FD0F2',
          shadeColor: '#67B1DA',
          warmLightColor: '#FFFFFF',
          grainStrength: 0.010,
          shadeStrength: 0.16,
          rimWarmth: 0.04,
          goldHighlight: 0.92,
          polygonOffset: true,
        });
        upgraded.name = 'Mat_Sweat';
        upgraded.userData.role = 'sweat';
      } else if (matName === 'Mat_Ink' || matName.startsWith('Mat_Ink')) {
        upgraded = buildWatercolorMaterial(THREE, {
          baseColor: '#4A3528',
          shadeColor: '#3B281D',
          warmLightColor: '#5A4233',
          isInk: true,
          polygonOffset: true,
        });
        upgraded.name = 'Mat_Ink';
        upgraded.userData.role = 'ink';
      } else {
        const map = origMat.map || null;
        const hex = origMat.color ? '#' + origMat.color.getHexString() : '#FDF8EE';
        upgraded = buildWatercolorMaterial(THREE, {
          map,
          baseColor: hex,
          shadeColor: '#DFC7B0',
          grainStrength: 0.015,
          shadeStrength: 0.13,
        });
        upgraded.name = matName || 'Mat_Fallback';
        upgraded.userData.role = 'coat';
      }

      materialCache.set(matName, upgraded);
      managedMats.push(upgraded);
      return upgraded;
    }

    root.traverse(obj => {
      if (!obj.isMesh || (obj.userData && obj.userData.isOutline)) return;
      obj.frustumCulled = false;
      ensureShibaAttributes(obj.geometry, THREE);

      const origMat = Array.isArray(obj.material) ? obj.material[0] : obj.material;
      const matName = origMat ? (origMat.name || '') : '';
      const upgraded = Array.isArray(obj.material)
        ? obj.material.map(upgradeMaterial)
        : upgradeMaterial(origMat);
      obj.material = upgraded;

      const isInk = matName === 'Mat_Ink' || matName.startsWith('Mat_Ink');
      const isInnerEar = matName === 'Mat_InnerEar' || matName.startsWith('Mat_InnerEar');
      const isCollar = matName === 'Mat_Collar' || obj.name === 'collar';
      const isBell = matName === 'Mat_Bell' || obj.name === 'Shiba_Bell' ||
        obj.name.startsWith('Shiba_Bell') || (obj.parent && obj.parent.name === 'Shiba_Bell');
      const isYawn = obj.name === 'Shiba_Yawn' || obj.name.startsWith('Shiba_Yawn') ||
        (obj.parent && obj.parent.name === 'Shiba_Yawn');
      const isTongue = obj.name === 'Shiba_Tongue' || obj.name.startsWith('Shiba_Tongue');
      const isPant = obj.name === 'Shiba_Pant' || obj.name.startsWith('Shiba_Pant') ||
        (obj.parent && obj.parent.name === 'Shiba_Pant');
      const isSweat = obj.name === 'Shiba_Sweat' || obj.name.startsWith('Shiba_Sweat') ||
        matName === 'Mat_Sweat' || matName.startsWith('Mat_Sweat');
      const isTongueMat = matName === 'Mat_Tongue' || matName.startsWith('Mat_Tongue');

      if (isYawn || isTongue || isPant || isSweat) {
        obj.renderOrder = 17;
        // Direct-child #4F3A2D outline on Shiba_Tongue, Shiba_Sweat, and Shiba_Pant's pink hanging tongue!
        if (isTongue || isSweat || (isPant && isTongueMat)) {
          detailOutlineTargets.push({ mesh: obj, order: 16 });
        }
      } else if (isBell && isInk) {
        // Bell keyhole slit renders cleanly right on top of the gold bell
        obj.renderOrder = 16;
      } else if (isInk) {
        obj.renderOrder = 16;
      } else if (isCollar || isBell) {
        obj.renderOrder = 15;
        detailOutlineTargets.push({ mesh: obj, order: 14 });
      } else if (isInnerEar) {
        obj.renderOrder = 13;
      } else {
        // ALL fur fills render together at renderOrder = 11 (above unified background outline pass 10!)
        obj.renderOrder = 11;
        furOutlineTargets.push(obj);
      }
    });

    // Pass A (renderOrder = 10, depthWrite = false): UNIFIED 100%-opaque #4F3A2D comic outer silhouette
    // Covers head, ears, torso, ENTIRE forelegs (shoulder->toe!), hind legs, and curled tail.
    for (const mesh of furOutlineTargets) {
      ensureShibaAttributes(mesh.geometry, THREE);
      const isArm = mesh.name === 'Shiba_ArmR' || mesh.name === 'Shiba_ArmL';
      const baseWidth = getOutlineWidthForMesh(mesh, 1.0);
      const oMat = buildOutlineMaterial(THREE, {
        colorHex: cfg.outlineColor,
        width: baseWidth * outlineScale,
        useInnerMask: false,
        rootPushAmount: isArm ? 0.055 : 0.0,
        depthWrite: false,
      });
      oMat.userData.baseWidth = baseWidth;
      outlineMats.push(oMat);
      attachHull(mesh, THREE, oMat, '__outline', 10);

      // Pass B (renderOrder = 12, depthTest = true, depthWrite = false):
      // Crisp chin separation above collar/chest (Shiba_Head) & inner paw separation (Shiba_ArmR/L, Shiba_HindR/L)
      // Masked strictly by COLOR_0.G so upper arms & shoulders stay 100% seamless inside chest!
      if (mesh.name === 'Shiba_Head' || isArm || mesh.name === 'Shiba_HindR' || mesh.name === 'Shiba_HindL') {
        const innerWidth = (mesh.name === 'Shiba_Head' ? 0.0175 : 0.0135) * outlineScale;
        const innerMat = buildOutlineMaterial(THREE, {
          colorHex: cfg.outlineColor,
          width: innerWidth,
          useInnerMask: true,
          rootPushAmount: 0.0,
          depthWrite: false,
        });
        innerMat.userData.baseWidth = innerWidth;
        outlineMats.push(innerMat);
        attachHull(mesh, THREE, innerMat, '__innerOutline', 12);
      }
    }

    // Detail outlines for collar, gold bell, and idle nose-lick tongue
    for (const { mesh, order } of detailOutlineTargets) {
      ensureShibaAttributes(mesh.geometry, THREE);
      const baseWidth = getOutlineWidthForMesh(mesh, 1.0);
      const oMat = buildOutlineMaterial(THREE, {
        colorHex: cfg.outlineColor,
        width: baseWidth * outlineScale,
        useInnerMask: false,
        rootPushAmount: 0.0,
        depthWrite: false,
      });
      oMat.userData.baseWidth = baseWidth;
      outlineMats.push(oMat);
      attachHull(mesh, THREE, oMat, '__outline', order);
    }

    root.userData.buddyShaderState = {
      appearance: 'cartoon',
      outlineScale,
      managedMats,
      outlineMats,
    };

    return root.userData.buddyShaderState;
  }

  // Cartoon-only: kept as a harmless no-op for API safety.
  function setAppearance(_root, _style) {}

  window.BuddyShader = {
    apply,
    setAppearance,
    OUTLINE_WIDTHS,
  };
})();
