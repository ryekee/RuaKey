import Foundation
import Metal
import simd

// MARK: - Shared GPU Structures for Desk Props & Instanced Keycaps

struct DeskVertex {
    var position: SIMD3<Float>
    var normal: SIMD3<Float>
    var faceKind: UInt32 // 0 = side, 1 = top, 2 = bottom/ink
}

struct MergedSlabVertex {
    var position: SIMD3<Float>
    var normal: SIMD3<Float>
    var localXZ: SIMD2<Float>
    var color: SIMD4<Float>      // rgb linear, a=isFlat
    var shade: SIMD4<Float>      // rgb linear, a=0
}

struct KeycapInstanceData {
    var modelMatrix: simd_float4x4
    var topColor: SIMD4<Float>       // linear rgb, a=1
    var sideColor: SIMD4<Float>      // linear rgb, a=rimScaleX
    var sideShade: SIMD4<Float>      // linear rgb, a=rimScaleZ
}

struct MergedSlabBatch {
    let vertexBuffer: MTLBuffer
    let indexBuffer: MTLBuffer
    let indexCount: Int
}

// MARK: - CompanionDeskMesh (1:1 port of desk-props.js with single-draw instanced keycaps)

final class CompanionDeskMesh {
    static let keyboardPos = SIMD3<Float>(0.18, 0.0, 0.94)
    static let keyboardTiltX: Float = 0.050
    static let maxBoardW: Float = 1.56
    static let maxBoardD: Float = 0.62

    static let trackpadPos = SIMD3<Float>(-0.86, 0.0, 0.66)
    static let trackpadRot = SIMD3<Float>(0.045, -0.20, 0.0)
    static let padW: Float = 0.38
    static let padD: Float = 0.30
    static let padH: Float = 0.036

    static let caseH: Float = 0.070
    static let capH: Float = 0.042
    static let pressDepth: Float = 0.024

    // Linear palette matching desk-props.js PALETTE
    static let inkRGB = ShibaGLBAsset.linearColor(hex: 0x4F3A2D)
    static let caseFillRGB = ShibaGLBAsset.linearColor(hex: 0xD8C7B2)
    static let caseShadeRGB = ShibaGLBAsset.linearColor(hex: 0xC4B099)
    static let plateFillRGB = ShibaGLBAsset.linearColor(hex: 0xBFA992)
    static let plateShadeRGB = ShibaGLBAsset.linearColor(hex: 0xB29B83)
    static let capBaseTopRGB = ShibaGLBAsset.linearColor(hex: 0xF8F0E3)
    static let capBaseSideRGB = ShibaGLBAsset.linearColor(hex: 0xE5D6C3)
    static let capBaseSideShadeRGB = ShibaGLBAsset.linearColor(hex: 0xD6C4AE)
    static let capModTopRGB = ShibaGLBAsset.linearColor(hex: 0xECE0CE)
    static let capModSideRGB = ShibaGLBAsset.linearColor(hex: 0xD5C3AD)
    static let capModSideShadeRGB = ShibaGLBAsset.linearColor(hex: 0xC4B098)
    static let capAccentTopRGB = ShibaGLBAsset.linearColor(hex: 0xEBC398)
    static let capAccentSideRGB = ShibaGLBAsset.linearColor(hex: 0xD4A576)
    static let capAccentSideShadeRGB = ShibaGLBAsset.linearColor(hex: 0xC19263)
    static let capHitRGB = ShibaGLBAsset.linearColor(hex: 0xF0AE5D)
    static let padBaseRGB = ShibaGLBAsset.linearColor(hex: 0xD5C5B2)
    static let padBaseShadeRGB = ShibaGLBAsset.linearColor(hex: 0xBEA992)
    static let padSurfaceRGB = ShibaGLBAsset.linearColor(hex: 0xF8F0E4)
    static let padPressedRGB = ShibaGLBAsset.linearColor(hex: 0xEBDEC9)

    struct KeyState {
        let index: Int
        let localX: Float
        let localZ: Float
        let width: Float
        let depthFootprint: Float
        let rotY: Float
        let isSpace: Bool
        let isControl: Bool
        let baseTopColor: SIMD3<Float>
        let sideColor: SIMD3<Float>
        let sideShade: SIMD3<Float>
        var nx: Float
        var ny: Float
        var down: Bool = false
        var pulseTimer: Float = 0
        var depth: Float = 0
        var glow: Float = 0
    }

    let device: MTLDevice
    let capVertexBuffer: MTLBuffer
    let capIndexBuffer: MTLBuffer
    let capIndexCount: Int
    let capRimVertexBuffer: MTLBuffer
    let capRimIndexBuffer: MTLBuffer
    let capRimIndexCount: Int

    private(set) var keys: [KeyState] = []
    private var keyByIndex: [Int: Int] = [:]
    private(set) var keyInstances: [KeycapInstanceData] = []

    private(set) var mergedStaticBackOutline: MergedSlabBatch?
    private(set) var mergedStaticFill: MergedSlabBatch?
    private(set) var trackpadTopVB: MTLBuffer!
    private(set) var trackpadTopIB: MTLBuffer!
    private(set) var trackpadTopIndexCount: Int = 0
    private(set) var trackpadTopModel: simd_float4x4 = matrix_identity_float4x4
    private(set) var trackpadTopColor: SIMD4<Float> = SIMD4<Float>(padSurfaceRGB, 1)

    private struct RawSlabSpec {
        let w: Float; let d: Float; let h: Float; let radius: Float; let yShift: Float
        let modelMatrix: simd_float4x4
        let color: SIMD3<Float>; let shade: SIMD3<Float>
        let isBackOutline: Bool; let isFlat: Bool
    }
    private var trackpadStaticSpecs: [RawSlabSpec] = []

    let keyboardWorldMatrix: simd_float4x4
    let trackpadWorldMatrix: simd_float4x4

    private(set) var trackpadDown = false
    private(set) var trackpadPress: Float = 0
    private var trackpadPulseTimer: Float = 0
    private(set) var instancesDirty = true

    init?(device: MTLDevice, layout: CompanionKeyboard.LayoutSpec? = nil) {
        self.device = device
        self.keyboardWorldMatrix = simd_float4x4.translation(Self.keyboardPos)
            * simd_float4x4.rotationX(Self.keyboardTiltX)
        self.trackpadWorldMatrix = simd_float4x4.translation(Self.trackpadPos)
            * simd_float4x4.rotationXYZ(Self.trackpadRot)

        guard let cap = Self.makeFrustumBuffers(device: device, rTop: sqrt(0.5) * 0.80, rBot: sqrt(0.5) * 0.98, height: 1.0, yOffset: 0.5),
              let rim = Self.makeFrustumBuffers(device: device, rTop: sqrt(0.5) * 0.87, rBot: sqrt(0.5) * 1.04, height: 1.06, yOffset: 0.49)
        else { return nil }

        self.capVertexBuffer = cap.vb
        self.capIndexBuffer = cap.ib
        self.capIndexCount = cap.count
        self.capRimVertexBuffer = rim.vb
        self.capRimIndexBuffer = rim.ib
        self.capRimIndexCount = rim.count

        buildTrackpadSlabs()
        setLayout(layout)
    }

    private func buildTrackpadSlabs() {
        let padOutline: Float = 0.015
        trackpadStaticSpecs = [
            RawSlabSpec(w: Self.padW + padOutline * 2, d: Self.padD + padOutline * 2, h: Self.padH + padOutline * 1.4,
                        radius: 0.036 + padOutline * 0.7, yShift: -padOutline * 0.6,
                        modelMatrix: trackpadWorldMatrix, color: Self.inkRGB, shade: Self.inkRGB,
                        isBackOutline: true, isFlat: true),
            RawSlabSpec(w: Self.padW, d: Self.padD, h: Self.padH, radius: 0.036, yShift: 0,
                        modelMatrix: trackpadWorldMatrix, color: Self.padBaseRGB, shade: Self.padBaseShadeRGB,
                        isBackOutline: false, isFlat: false),
            RawSlabSpec(w: Self.padW - 0.012, d: Self.padD - 0.012, h: 0.005, radius: 0.031, yShift: 0,
                        modelMatrix: trackpadWorldMatrix * simd_float4x4.translation(SIMD3<Float>(0, Self.padH + 0.001, 0)),
                        color: Self.inkRGB, shade: Self.inkRGB, isBackOutline: true, isFlat: true),
        ]
        if let top = Self.makeRoundedSlabBuffers(device: device, w: Self.padW - 0.024, d: Self.padD - 0.024, h: 0.007, radius: 0.028, yShift: 0) {
            trackpadTopVB = top.vb
            trackpadTopIB = top.ib
            trackpadTopIndexCount = top.count
            trackpadTopModel = trackpadWorldMatrix * simd_float4x4.translation(SIMD3<Float>(0, Self.padH, 0))
            trackpadTopColor = SIMD4<Float>(Self.padSurfaceRGB, 1)
        }
    }

    private func buildMergedStaticSlabs(_ specs: [RawSlabSpec]) -> (back: MergedSlabBatch?, fill: MergedSlabBatch?) {
        func merge(_ list: [RawSlabSpec]) -> MergedSlabBatch? {
            var verts: [MergedSlabVertex] = []
            var indices: [UInt32] = []
            for s in list {
                let (rawV, rawI) = Self.makeRoundedSlabArrays(w: s.w, d: s.d, h: s.h, radius: s.radius, yShift: s.yShift)
                let base = UInt32(verts.count)
                let m = s.modelMatrix
                let nM = simd_float3x3(
                    SIMD3<Float>(m.columns.0.x, m.columns.0.y, m.columns.0.z),
                    SIMD3<Float>(m.columns.1.x, m.columns.1.y, m.columns.1.z),
                    SIMD3<Float>(m.columns.2.x, m.columns.2.y, m.columns.2.z)
                )
                let c4 = SIMD4<Float>(s.color, s.isFlat ? 1 : 0)
                let sh4 = SIMD4<Float>(s.shade, 0)
                for v in rawV {
                    let wp = m * SIMD4<Float>(v.position, 1)
                    let wn = simd_normalize(nM * v.normal)
                    verts.append(MergedSlabVertex(
                        position: SIMD3<Float>(wp.x, wp.y, wp.z),
                        normal: wn,
                        localXZ: SIMD2<Float>(v.position.x, v.position.z),
                        color: c4,
                        shade: sh4
                    ))
                }
                for idx in rawI { indices.append(base + UInt32(idx)) }
            }
            guard !verts.isEmpty,
                  let vb = device.makeBuffer(bytes: verts, length: MemoryLayout<MergedSlabVertex>.stride * verts.count, options: .storageModeShared),
                  let ib = device.makeBuffer(bytes: indices, length: MemoryLayout<UInt32>.stride * indices.count, options: .storageModeShared)
            else { return nil }
            return MergedSlabBatch(vertexBuffer: vb, indexBuffer: ib, indexCount: indices.count)
        }
        return (merge(specs.filter(\.isBackOutline)), merge(specs.filter { !$0.isBackOutline }))
    }

    func setLayout(_ spec: CompanionKeyboard.LayoutSpec?) {
        let layout = spec ?? CompanionKeyboard(layout: KBLayouts.macbook).layoutSpec
        let boardWu = max(1.0, Float(layout.boardW))
        let boardHu = max(1.0, Float(layout.boardH))
        let uScale = min((Self.maxBoardW - 0.14) / boardWu, (Self.maxBoardD - 0.14) / boardHu)

        let padU: Float = 0.42
        let fullW = (boardWu + padU * 2) * uScale
        let fullD = (boardHu + padU * 2) * uScale

        // Rebuild merged keyboard case, plate & trackpad static slabs (2 draw calls total!)
        let caseOutline: Float = 0.018
        var allSpecs: [RawSlabSpec] = [
            RawSlabSpec(w: fullW + caseOutline * 2, d: fullD + caseOutline * 2, h: Self.caseH + caseOutline * 1.4,
                        radius: 0.055 + caseOutline * 0.7, yShift: -caseOutline * 0.6,
                        modelMatrix: keyboardWorldMatrix, color: Self.inkRGB, shade: Self.inkRGB,
                        isBackOutline: true, isFlat: true),
            RawSlabSpec(w: fullW, d: fullD, h: Self.caseH, radius: 0.055, yShift: 0,
                        modelMatrix: keyboardWorldMatrix, color: Self.caseFillRGB, shade: Self.caseShadeRGB,
                        isBackOutline: false, isFlat: false),
            RawSlabSpec(w: fullW - 0.06, d: fullD - 0.06, h: 0.008, radius: 0.038, yShift: 0,
                        modelMatrix: keyboardWorldMatrix * simd_float4x4.translation(SIMD3<Float>(0, Self.caseH, 0)),
                        color: Self.plateFillRGB, shade: Self.plateShadeRGB,
                        isBackOutline: false, isFlat: false),
        ]
        allSpecs.append(contentsOf: trackpadStaticSpecs)
        let merged = buildMergedStaticSlabs(allSpecs)
        mergedStaticBackOutline = merged.back
        mergedStaticFill = merged.fill

        // Build key states
        keys.removeAll(keepingCapacity: true)
        keyByIndex.removeAll(keepingCapacity: true)

        let halfWu = boardWu * 0.5
        let halfHu = boardHu * 0.5
        var minLx = Float.greatestFiniteMagnitude
        var maxLx = -Float.greatestFiniteMagnitude
        var minLz = Float.greatestFiniteMagnitude
        var maxLz = -Float.greatestFiniteMagnitude

        for cluster in layout.clusters {
            let cx = Float(cluster.centerX)
            let cy = Float(cluster.centerY)
            let lw = Float(cluster.localW)
            let lh = Float(cluster.localH)
            let rotRad = Float(cluster.rotation) * .pi / 180.0
            let cosR = cos(rotRad)
            let sinR = sin(rotRad)

            for kd in cluster.keys {
                let kw = max(0.5, Float(kd.w))
                let kh = max(0.5, Float(kd.h))
                let kx = Float(kd.x)
                let ky = Float(kd.y)

                let lxC = kx + kw * 0.5 - lw * 0.5
                let lyC = ky + kh * 0.5 - lh * 0.5
                let bx = cx + lxC * cosR - lyC * sinR
                let by = cy + lxC * sinR + lyC * cosR

                let wx = (halfWu - bx) * uScale
                let wz = (halfHu - by) * uScale

                minLx = min(minLx, wx); maxLx = max(maxLx, wx)
                minLz = min(minLz, wz); maxLz = max(maxLz, wz)

                let isSpace = kd.space || kw >= 4.0
                let isControl = kd.control || (!isSpace && kw >= 1.25)
                let isAccent = !isSpace && (
                    (ky < 0.5 && kx < 0.5) ||
                    (ky >= 1.8 && ky <= 2.6 && kx + kw >= lw - 0.2)
                )

                let topRGB = isAccent ? Self.capAccentTopRGB : (isControl ? Self.capModTopRGB : Self.capBaseTopRGB)
                let sideRGB = isAccent ? Self.capAccentSideRGB : (isControl ? Self.capModSideRGB : Self.capBaseSideRGB)
                let sideShade = isAccent ? Self.capAccentSideShadeRGB : (isControl ? Self.capModSideShadeRGB : Self.capBaseSideShadeRGB)

                let capW = max(0.03, kw * uScale - uScale * 0.14)
                let capD = max(0.03, kh * uScale - uScale * 0.14)

                let arrayIdx = keys.count
                keys.append(KeyState(
                    index: kd.i, localX: wx, localZ: wz,
                    width: capW, depthFootprint: capD, rotY: -rotRad,
                    isSpace: isSpace, isControl: isControl,
                    baseTopColor: topRGB, sideColor: sideRGB, sideShade: sideShade,
                    nx: 0.5, ny: 0.5
                ))
                keyByIndex[kd.i] = arrayIdx
            }
        }

        let spanX = max(0.001, maxLx - minLx)
        let spanZ = max(0.001, maxLz - minLz)
        for i in 0 ..< keys.count {
            keys[i].nx = (keys[i].localX - minLx) / spanX
            keys[i].ny = (keys[i].localZ - minLz) / spanZ
        }

        keyInstances = Array(repeating: KeycapInstanceData(
            modelMatrix: matrix_identity_float4x4,
            topColor: .zero, sideColor: .zero, sideShade: .zero
        ), count: keys.count)
        rebuildInstanceData()
    }

    // MARK: - Key / Trackpad Queries

    func resolveKeyIndex(_ keyIndex: Int) -> Int? {
        if let pos = keyByIndex[keyIndex] { return pos }
        guard !keys.isEmpty else { return nil }
        return ((keyIndex % keys.count) + keys.count) % keys.count
    }

    func resolveNearestByNormalized(nx: Float, ny: Float) -> Int? {
        guard !keys.isEmpty else { return nil }
        let tx = min(1, max(0, nx))
        let ty = min(1, max(0, ny))
        var best = 0
        var bestD2 = Float.greatestFiniteMagnitude
        for i in 0 ..< keys.count {
            let dx = keys[i].nx - tx
            let dy = keys[i].ny - ty
            let d2 = dx * dx + dy * dy
            if d2 < bestD2 {
                bestD2 = d2
                best = i
            }
        }
        return best
    }

    func keyTopWorld(arrayIndex: Int) -> SIMD3<Float> {
        guard arrayIndex >= 0, arrayIndex < keys.count else {
            return SIMD3<Float>(Self.keyboardPos.x, Self.caseH + Self.capH, Self.keyboardPos.z)
        }
        let k = keys[arrayIndex]
        let local = SIMD4<Float>(k.localX, Self.caseH + 0.006 + Self.capH - k.depth, k.localZ, 1)
        let world = keyboardWorldMatrix * local
        return SIMD3<Float>(world.x, world.y, world.z)
    }

    func trackpadTopWorld(offsetX: Float, offsetZ: Float) -> SIMD3<Float> {
        let ox = min(1, max(-1, offsetX)) * (Self.padW * 0.30)
        let oz = min(1, max(-1, offsetZ)) * (Self.padD * 0.28)
        let sink = trackpadPress * 0.006
        let local = SIMD4<Float>(ox, Self.padH + 0.007 - sink, oz, 1)
        let world = trackpadWorldMatrix * local
        return SIMD3<Float>(world.x, world.y, world.z)
    }

    // MARK: - Input & Per-Frame Update

    @discardableResult
    func pressKey(arrayIndex: Int, down: Bool?) -> Bool {
        guard arrayIndex >= 0, arrayIndex < keys.count else { return false }
        if let down {
            keys[arrayIndex].down = down
            keys[arrayIndex].pulseTimer = 0
        } else {
            keys[arrayIndex].down = true
            keys[arrayIndex].pulseTimer = 0.115
        }
        instancesDirty = true
        return true
    }

    func setTrackpadDown(_ down: Bool?) {
        if let down {
            trackpadDown = down
            trackpadPulseTimer = 0
        } else {
            trackpadDown = true
            trackpadPulseTimer = 0.12
        }
    }

    func releaseAll() {
        for i in 0 ..< keys.count {
            keys[i].down = false
            keys[i].pulseTimer = 0
        }
        trackpadDown = false
        trackpadPulseTimer = 0
        instancesDirty = true
    }

    @discardableResult
    func update(dt: Float) -> Bool {
        let step = min(0.1, max(0, dt))
        var active = false
        var anyKeyChanged = false

        let downDepthAlpha = 1 - exp(-55 * step)
        let upDepthAlpha = 1 - exp(-22 * step)
        let downGlowAlpha = 1 - exp(-42 * step)
        let upGlowAlpha = 1 - exp(-7.5 * step)

        for i in 0 ..< keys.count {
            if keys[i].pulseTimer > 0 {
                keys[i].pulseTimer -= step
                if keys[i].pulseTimer <= 0 {
                    keys[i].pulseTimer = 0
                    keys[i].down = false
                }
            }
            if !keys[i].down && keys[i].depth == 0 && keys[i].glow == 0 {
                continue
            }
            let depthTarget: Float = keys[i].down ? Self.pressDepth : 0
            let glowTarget: Float = keys[i].down ? 1 : 0
            keys[i].depth += (depthTarget - keys[i].depth) * (keys[i].down ? downDepthAlpha : upDepthAlpha)
            keys[i].glow += (glowTarget - keys[i].glow) * (keys[i].down ? downGlowAlpha : upGlowAlpha)
            if keys[i].depth < 0.0003 && !keys[i].down { keys[i].depth = 0 }
            if keys[i].glow < 0.002 && !keys[i].down { keys[i].glow = 0 }

            updateSingleKeyInstance(i)
            anyKeyChanged = true
            if keys[i].down || keys[i].depth > 0 || keys[i].glow > 0 { active = true }
        }

        if anyKeyChanged { instancesDirty = true }

        if trackpadPulseTimer > 0 {
            trackpadPulseTimer -= step
            if trackpadPulseTimer <= 0 {
                trackpadPulseTimer = 0
                trackpadDown = false
            }
        }
        let tpTarget: Float = trackpadDown ? 1 : 0
        let tpAlpha = 1 - exp(-(trackpadDown ? 36 : 16) * step)
        trackpadPress += (tpTarget - trackpadPress) * tpAlpha
        if trackpadPress < 0.002 && !trackpadDown { trackpadPress = 0 }

        let surfColor = simd_mix(Self.padSurfaceRGB, Self.padPressedRGB, SIMD3<Float>(repeating: trackpadPress))
        trackpadTopColor = SIMD4<Float>(surfColor, 1)
        trackpadTopModel = trackpadWorldMatrix * simd_float4x4.translation(SIMD3<Float>(0, Self.padH - trackpadPress * 0.005, 0))

        if trackpadDown || trackpadPress > 0 { active = true }
        return active
    }

    func isAnimating() -> Bool {
        if trackpadDown || trackpadPress > 0.002 { return true }
        for k in keys where k.down || k.depth > 0.0005 || k.glow > 0.003 {
            return true
        }
        return false
    }

    func clearDirtyFlag() {
        instancesDirty = false
    }

    private func rebuildInstanceData() {
        for i in 0 ..< keys.count {
            updateSingleKeyInstance(i)
        }
        instancesDirty = true
    }

    @inline(__always)
    private func updateSingleKeyInstance(_ i: Int) {
        let k = keys[i]
        let holder = keyboardWorldMatrix
            * simd_float4x4.translation(SIMD3<Float>(k.localX, Self.caseH + 0.006 - k.depth, k.localZ))
            * simd_float4x4.rotationY(k.rotY)
        let capM = holder * simd_float4x4.scale(SIMD3<Float>(k.width, Self.capH, k.depthFootprint))
        let topCol = simd_mix(k.baseTopColor, Self.capHitRGB, SIMD3<Float>(repeating: k.glow))
        let rimScaleX = (k.width + 0.011) / max(0.01, k.width)
        let rimScaleZ = (k.depthFootprint + 0.011) / max(0.01, k.depthFootprint)

        keyInstances[i] = KeycapInstanceData(
            modelMatrix: capM,
            topColor: SIMD4<Float>(topCol, 1),
            sideColor: SIMD4<Float>(k.sideColor, rimScaleX),
            sideShade: SIMD4<Float>(k.sideShade, rimScaleZ)
        )
    }

    // MARK: - Procedural Geometry Builders

    /// 4-sided tapered frustum rotated 45° around Y (exact match to Three.js CylinderGeometry(rTop, rBot, h, 4, 1)).
    private static func makeFrustumBuffers(device: MTLDevice, rTop: Float, rBot: Float, height: Float, yOffset: Float) -> (vb: MTLBuffer, ib: MTLBuffer, count: Int)? {
        let halfH = height * 0.5
        let yTop = halfH + yOffset
        let yBot = -halfH + yOffset

        // 4 corners rotated by 45° around Y: angles = pi/4 + k * pi/2
        var topPts: [SIMD3<Float>] = []
        var botPts: [SIMD3<Float>] = []
        for k in 0 ..< 4 {
            let a = Float.pi * 0.25 + Float(k) * (Float.pi * 0.5)
            let sx = sin(a)
            let cz = cos(a)
            topPts.append(SIMD3<Float>(rTop * sx, yTop, rTop * cz))
            botPts.append(SIMD3<Float>(rBot * sx, yBot, rBot * cz))
        }

        var verts: [DeskVertex] = []
        var indices: [UInt16] = []

        // 4 side quads (faceKind = 0)
        for k in 0 ..< 4 {
            let next = (k + 1) % 4
            let t0 = topPts[k], t1 = topPts[next]
            let b0 = botPts[k], b1 = botPts[next]
            let n = simd_normalize(simd_cross(b0 - t0, t1 - t0))
            let base = UInt16(verts.count)
            verts.append(DeskVertex(position: t0, normal: n, faceKind: 0))
            verts.append(DeskVertex(position: b0, normal: n, faceKind: 0))
            verts.append(DeskVertex(position: b1, normal: n, faceKind: 0))
            verts.append(DeskVertex(position: t1, normal: n, faceKind: 0))
            indices.append(contentsOf: [base, base + 1, base + 2, base, base + 2, base + 3])
        }

        // Top cap (faceKind = 1)
        let topBase = UInt16(verts.count)
        let up = SIMD3<Float>(0, 1, 0)
        for k in 0 ..< 4 {
            verts.append(DeskVertex(position: topPts[k], normal: up, faceKind: 1))
        }
        indices.append(contentsOf: [topBase, topBase + 1, topBase + 2, topBase, topBase + 2, topBase + 3])

        // Bottom cap (faceKind = 2)
        let botBase = UInt16(verts.count)
        let down = SIMD3<Float>(0, -1, 0)
        for k in 0 ..< 4 {
            verts.append(DeskVertex(position: botPts[k], normal: down, faceKind: 2))
        }
        indices.append(contentsOf: [botBase, botBase + 2, botBase + 1, botBase, botBase + 3, botBase + 2])

        guard let vb = device.makeBuffer(bytes: verts, length: MemoryLayout<DeskVertex>.stride * verts.count, options: .storageModeShared),
              let ib = device.makeBuffer(bytes: indices, length: MemoryLayout<UInt16>.stride * indices.count, options: .storageModeShared)
        else { return nil }
        return (vb, ib, indices.count)
    }

    /// Rounded-rectangle extruded slab in XZ plane, y in [yShift, yShift + h].
    private static func makeRoundedSlabArrays(w: Float, d: Float, h: Float, radius: Float, yShift: Float) -> ([DeskVertex], [UInt16]) {
        let r = min(radius, min(w * 0.45, d * 0.45))
        let hw = w * 0.5
        let hd = d * 0.5
        let segs = 6

        var ring: [SIMD2<Float>] = []
        ring.reserveCapacity((segs + 1) * 4)

        func addArc(cx: Float, cz: Float, startAngle: Float, endAngle: Float) {
            for i in 0 ... segs {
                let t = Float(i) / Float(segs)
                let a = startAngle + (endAngle - startAngle) * t
                ring.append(SIMD2<Float>(cx + r * cos(a), cz + r * sin(a)))
            }
        }
        addArc(cx: hw - r, cz: -hd + r, startAngle: -Float.pi * 0.5, endAngle: 0)
        addArc(cx: hw - r, cz: hd - r, startAngle: 0, endAngle: Float.pi * 0.5)
        addArc(cx: -hw + r, cz: hd - r, startAngle: Float.pi * 0.5, endAngle: Float.pi)
        addArc(cx: -hw + r, cz: -hd + r, startAngle: Float.pi, endAngle: Float.pi * 1.5)

        let yBot = yShift
        let yTop = yShift + h
        var verts: [DeskVertex] = []
        var indices: [UInt16] = []

        let topCenter = UInt16(verts.count)
        let up = SIMD3<Float>(0, 1, 0)
        verts.append(DeskVertex(position: SIMD3<Float>(0, yTop, 0), normal: up, faceKind: 1))
        let topStart = UInt16(verts.count)
        for p in ring { verts.append(DeskVertex(position: SIMD3<Float>(p.x, yTop, p.y), normal: up, faceKind: 1)) }
        let n = ring.count
        for i in 0 ..< n {
            let next = (i + 1) % n
            indices.append(contentsOf: [topCenter, topStart + UInt16(next), topStart + UInt16(i)])
        }

        let botCenter = UInt16(verts.count)
        let down = SIMD3<Float>(0, -1, 0)
        verts.append(DeskVertex(position: SIMD3<Float>(0, yBot, 0), normal: down, faceKind: 2))
        let botStart = UInt16(verts.count)
        for p in ring { verts.append(DeskVertex(position: SIMD3<Float>(p.x, yBot, p.y), normal: down, faceKind: 2)) }
        for i in 0 ..< n {
            let next = (i + 1) % n
            indices.append(contentsOf: [botCenter, botStart + UInt16(i), botStart + UInt16(next)])
        }

        for i in 0 ..< n {
            let next = (i + 1) % n
            let p0 = ring[i]; let p1 = ring[next]
            let dx = p1.x - p0.x; let dz = p1.y - p0.y
            let len = max(1e-5, hypot(dx, dz))
            let normal = SIMD3<Float>(dz / len, 0, -dx / len)
            let base = UInt16(verts.count)
            verts.append(DeskVertex(position: SIMD3<Float>(p0.x, yTop, p0.y), normal: normal, faceKind: 0))
            verts.append(DeskVertex(position: SIMD3<Float>(p1.x, yTop, p1.y), normal: normal, faceKind: 0))
            verts.append(DeskVertex(position: SIMD3<Float>(p1.x, yBot, p1.y), normal: normal, faceKind: 0))
            verts.append(DeskVertex(position: SIMD3<Float>(p0.x, yBot, p0.y), normal: normal, faceKind: 0))
            indices.append(contentsOf: [base, base + 1, base + 2, base, base + 2, base + 3])
        }
        return (verts, indices)
    }

    private static func makeRoundedSlabBuffers(device: MTLDevice, w: Float, d: Float, h: Float, radius: Float, yShift: Float) -> (vb: MTLBuffer, ib: MTLBuffer, count: Int)? {
        let (verts, indices) = makeRoundedSlabArrays(w: w, d: d, h: h, radius: radius, yShift: yShift)
        guard let vb = device.makeBuffer(bytes: verts, length: MemoryLayout<DeskVertex>.stride * verts.count, options: .storageModeShared),
              let ib = device.makeBuffer(bytes: indices, length: MemoryLayout<UInt16>.stride * indices.count, options: .storageModeShared)
        else { return nil }
        return (vb, ib, indices.count)
    }
}

// MARK: - SIMD Matrix Helpers

extension simd_float4x4 {
    static func translation(_ t: SIMD3<Float>) -> simd_float4x4 {
        var m = matrix_identity_float4x4
        m.columns.3 = SIMD4<Float>(t.x, t.y, t.z, 1)
        return m
    }

    static func scale(_ s: SIMD3<Float>) -> simd_float4x4 {
        simd_float4x4(diagonal: SIMD4<Float>(s.x, s.y, s.z, 1))
    }

    static func rotationX(_ a: Float) -> simd_float4x4 {
        let c = cos(a), s = sin(a)
        return simd_float4x4(
            SIMD4<Float>(1, 0, 0, 0),
            SIMD4<Float>(0, c, s, 0),
            SIMD4<Float>(0, -s, c, 0),
            SIMD4<Float>(0, 0, 0, 1)
        )
    }

    static func rotationY(_ a: Float) -> simd_float4x4 {
        let c = cos(a), s = sin(a)
        return simd_float4x4(
            SIMD4<Float>(c, 0, -s, 0),
            SIMD4<Float>(0, 1, 0, 0),
            SIMD4<Float>(s, 0, c, 0),
            SIMD4<Float>(0, 0, 0, 1)
        )
    }

    static func rotationZ(_ a: Float) -> simd_float4x4 {
        let c = cos(a), s = sin(a)
        return simd_float4x4(
            SIMD4<Float>(c, s, 0, 0),
            SIMD4<Float>(-s, c, 0, 0),
            SIMD4<Float>(0, 0, 1, 0),
            SIMD4<Float>(0, 0, 0, 1)
        )
    }

    static func rotationXYZ(_ r: SIMD3<Float>) -> simd_float4x4 {
        rotationX(r.x) * rotationY(r.y) * rotationZ(r.z)
    }

    static func trs(translation: SIMD3<Float>, rotation: simd_quatf, scale: SIMD3<Float>) -> simd_float4x4 {
        var m = simd_float4x4(rotation)
        m.columns.0 *= scale.x
        m.columns.1 *= scale.y
        m.columns.2 *= scale.z
        m.columns.3 = SIMD4<Float>(translation.x, translation.y, translation.z, 1)
        return m
    }

    static func perspectiveRightHanded(fovYRadians: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
        let ys = 1.0 / tan(fovYRadians * 0.5)
        let xs = ys / max(0.01, aspect)
        let zs = far / (near - far)
        return simd_float4x4(
            SIMD4<Float>(xs, 0, 0, 0),
            SIMD4<Float>(0, ys, 0, 0),
            SIMD4<Float>(0, 0, zs, -1),
            SIMD4<Float>(0, 0, zs * near, 0)
        )
    }

    static func lookAtRightHanded(eye: SIMD3<Float>, target: SIMD3<Float>, up: SIMD3<Float>) -> simd_float4x4 {
        let z = simd_normalize(eye - target)
        let x = simd_normalize(simd_cross(up, z))
        let y = simd_cross(z, x)
        return simd_float4x4(
            SIMD4<Float>(x.x, y.x, z.x, 0),
            SIMD4<Float>(x.y, y.y, z.y, 0),
            SIMD4<Float>(x.z, y.z, z.z, 0),
            SIMD4<Float>(-simd_dot(x, eye), -simd_dot(y, eye), -simd_dot(z, eye), 1)
        )
    }
}
