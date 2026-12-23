import AppKit
import CoreGraphics
import Foundation
import Metal
import QuartzCore
import simd

// MARK: - Shared Metal Pipeline & GPU Resource Singleton

final class ShibaMetalSharedContext {
    static let bufferedFrameCount = 3
    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let asset: ShibaGLBAsset
    let sampler: MTLSamplerState
    let temperMarkTexture: MTLTexture?

    let shibaFillPipeline: MTLRenderPipelineState
    let shibaOutlinePipeline: MTLRenderPipelineState
    let deskMergedSlabPipeline: MTLRenderPipelineState
    let deskSlabPipeline: MTLRenderPipelineState
    let keycapPipeline: MTLRenderPipelineState
    let billboardPipeline: MTLRenderPipelineState

    let depthReadWrite: MTLDepthStencilState
    let depthReadOnly: MTLDepthStencilState

    let sampleCount: Int = 4

    private static var instance: ShibaMetalSharedContext?
    private static let lock = NSLock()

    static func shared() -> ShibaMetalSharedContext? {
        lock.lock()
        defer { lock.unlock() }
        if let existing = instance { return existing }
        guard let ctx = try? ShibaMetalSharedContext() else { return nil }
        instance = ctx
        return ctx
    }

    private init() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(maxCommandBufferCount: Self.bufferedFrameCount),
              let asset = ShibaGLBAsset.shared(device: device)
        else {
            throw RendererError.deviceUnavailable
        }
        self.device = device
        self.commandQueue = queue
        self.asset = asset

        let library = try device.makeLibrary(source: ShibaShaderSource.msl, options: nil)

        let sampDesc = MTLSamplerDescriptor()
        sampDesc.minFilter = .linear
        sampDesc.magFilter = .linear
        sampDesc.mipFilter = .linear
        sampDesc.sAddressMode = .clampToEdge
        sampDesc.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: sampDesc) else {
            throw RendererError.pipelineFailed
        }
        self.sampler = sampler
        self.temperMarkTexture = Self.makeTemperMarkTexture(device: device)

        let samples = 4
        let colorFormat: MTLPixelFormat = .bgra8Unorm_srgb
        let depthFormat: MTLPixelFormat = .depth32Float

        func makePipeline(vertex: String, fragment: String, blending: Bool = false) throws -> MTLRenderPipelineState {
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = library.makeFunction(name: vertex)
            desc.fragmentFunction = library.makeFunction(name: fragment)
            desc.rasterSampleCount = samples
            desc.colorAttachments[0].pixelFormat = colorFormat
            desc.depthAttachmentPixelFormat = depthFormat
            if blending {
                let att = desc.colorAttachments[0]!
                att.isBlendingEnabled = true
                att.rgbBlendOperation = .add
                att.alphaBlendOperation = .add
                att.sourceRGBBlendFactor = .sourceAlpha
                att.destinationRGBBlendFactor = .oneMinusSourceAlpha
                att.sourceAlphaBlendFactor = .one
                att.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try device.makeRenderPipelineState(descriptor: desc)
        }

        shibaFillPipeline = try makePipeline(vertex: "shiba_fill_vert", fragment: "shiba_fill_frag")
        shibaOutlinePipeline = try makePipeline(vertex: "shiba_outline_vert", fragment: "shiba_outline_frag")
        deskMergedSlabPipeline = try makePipeline(vertex: "desk_merged_slab_vert", fragment: "desk_frag")
        deskSlabPipeline = try makePipeline(vertex: "desk_slab_vert", fragment: "desk_frag")
        keycapPipeline = try makePipeline(vertex: "keycap_instanced_vert", fragment: "desk_frag")
        billboardPipeline = try makePipeline(vertex: "billboard_vert", fragment: "billboard_frag", blending: true)

        let rwDesc = MTLDepthStencilDescriptor()
        rwDesc.depthCompareFunction = .lessEqual
        rwDesc.isDepthWriteEnabled = true
        guard let rw = device.makeDepthStencilState(descriptor: rwDesc) else { throw RendererError.pipelineFailed }
        depthReadWrite = rw

        let roDesc = MTLDepthStencilDescriptor()
        roDesc.depthCompareFunction = .lessEqual
        roDesc.isDepthWriteEnabled = false
        guard let ro = device.makeDepthStencilState(descriptor: roDesc) else { throw RendererError.pipelineFailed }
        depthReadOnly = ro
    }

    private static func makeTemperMarkTexture(device: MTLDevice) -> MTLTexture? {
        let size = 96
        let bytesPerRow = size * 4
        var rgba = [UInt8](repeating: 0, count: bytesPerRow * size)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: &rgba, width: size, height: size,
                bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }

        ctx.translateBy(x: 0, y: CGFloat(size))
        ctx.scaleBy(x: 1, y: -1)
        ctx.translateBy(x: 48, y: 48)
        ctx.rotate(by: -0.18)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(4.5)
        ctx.setStrokeColor(red: 1.0, green: 244.0 / 255.0, blue: 217.0 / 255.0, alpha: 1.0)
        ctx.setFillColor(red: 193.0 / 255.0, green: 75.0 / 255.0, blue: 60.0 / 255.0, alpha: 1.0)

        for length: CGFloat in [34, 40, 30, 36] {
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 4, y: length))
            ctx.addQuadCurve(to: CGPoint(x: 34, y: 4), control: CGPoint(x: 7, y: 6))
            ctx.addQuadCurve(to: CGPoint(x: 24, y: 14), control: CGPoint(x: 34, y: 11))
            ctx.addQuadCurve(to: CGPoint(x: 13, y: length - 2), control: CGPoint(x: 15, y: 18))
            ctx.addQuadCurve(to: CGPoint(x: 4, y: length), control: CGPoint(x: 7, y: length + 4))
            ctx.closePath()
            ctx.drawPath(using: .fillStroke)
            ctx.rotate(by: .pi * 0.5)
        }

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm_srgb, width: size, height: size, mipmapped: false
        )
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0, withBytes: rgba, bytesPerRow: bytesPerRow)
        return tex
    }

    enum RendererError: Error {
        case deviceUnavailable
        case libraryUnavailable
        case pipelineFailed
    }
}

// MARK: - GPU Uniform Structs (matching ShibaShaderSource.swift)

private struct FrameUniforms {
    var viewMatrix: simd_float4x4
    var projMatrix: simd_float4x4
    var viewProjMatrix: simd_float4x4
    var cameraRight: SIMD3<Float>
    var pad0: Float = 0
    var cameraUp: SIMD3<Float>
    var pad1: Float = 0
    var outlineColor: SIMD4<Float>
}

private struct SlabUniforms {
    var modelMatrix: simd_float4x4
    var color: SIMD4<Float>
    var shade: SIMD4<Float>
    var isFlatColor: UInt32
    var pad0: UInt32 = 0
    var pad1: UInt32 = 0
    var pad2: UInt32 = 0
}

private struct BillboardUniforms {
    var worldPos: SIMD3<Float>
    var scale: Float
    var opacity: Float
    var pad0: Float = 0
    var pad1: Float = 0
    var pad2: Float = 0
}

// MARK: - Per-View Native Mega-Batched Metal Renderer

@MainActor
final class ShibaMetalRenderer {
    let shared: ShibaMetalSharedContext
    let rig: ShibaIKRig
    let desk: CompanionDeskMesh
    let motion: ShibaMotionEngine

    // Match the queue capacity so a slot is available when a new command buffer is created.
    private let skinBuffers: [MTLBuffer]
    private let nodeBuffers: [MTLBuffer]
    private let morphWeightBuffers: [MTLBuffer]
    private var keyInstanceBuffers: [MTLBuffer] = []
    private var keyBufferRingMask: UInt8 = 0b111
    private var ringIndex = 0
    private var keyBufferCapacity = 0

    // Reused render pass descriptor (zero per-frame ObjC allocations)
    private let renderPassDescriptor: MTLRenderPassDescriptor
    private var msaaColorTexture: MTLTexture?
    private var msaaDepthTexture: MTLTexture?
    private var targetWidth = 0
    private var targetHeight = 0

    // Camera parameters (exact match to app.js camConfig)
    private let camFovDeg: Float = 21.0
    private let camElevDeg: Float = 19.5
    private let camDist: Float = 7.25
    private let camTarget = SIMD3<Float>(-0.04, 0.76, 0.36)

    private var frameUniforms: FrameUniforms
    private static let zeroMatrix = simd_float4x4(0)

    init?(layout: CompanionKeyboard.LayoutSpec? = nil) {
        guard let shared = ShibaMetalSharedContext.shared(),
              let desk = CompanionDeskMesh(device: shared.device, layout: layout)
        else { return nil }

        self.shared = shared
        self.rig = ShibaIKRig(asset: shared.asset)
        self.desk = desk
        self.motion = ShibaMotionEngine()
        self.motion.attach(rig: rig, desk: desk)

        let skinByteLen = MemoryLayout<simd_float4x4>.stride * max(1, rig.skinMatrices.count)
        let nodeByteLen = MemoryLayout<simd_float4x4>.stride * max(1, rig.worldMatrices.count)
        let morphWByteLen = MemoryLayout<SIMD4<Float>>.stride * max(1, rig.morphWeights.count)

        var sBufs: [MTLBuffer] = []
        var nBufs: [MTLBuffer] = []
        var mBufs: [MTLBuffer] = []
        for _ in 0 ..< ShibaMetalSharedContext.bufferedFrameCount {
            guard let sb = shared.device.makeBuffer(length: skinByteLen, options: .storageModeShared),
                  let nb = shared.device.makeBuffer(length: nodeByteLen, options: .storageModeShared),
                  let mb = shared.device.makeBuffer(length: morphWByteLen, options: .storageModeShared)
            else { return nil }
            sBufs.append(sb); nBufs.append(nb); mBufs.append(mb)
        }
        self.skinBuffers = sBufs
        self.nodeBuffers = nBufs
        self.morphWeightBuffers = mBufs

        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .multisampleResolve
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        rpd.depthAttachment.loadAction = .clear
        rpd.depthAttachment.storeAction = .dontCare
        rpd.depthAttachment.clearDepth = 1.0
        self.renderPassDescriptor = rpd

        self.frameUniforms = Self.makeFrameUniforms(
            fovDeg: camFovDeg, elevDeg: camElevDeg, dist: camDist, target: camTarget,
            aspect: 320.0 / 230.0, outlineColor: shared.asset.outlineColorLinear
        )

        ensureKeyInstanceBuffers()
        motion.step(dt: 0)
    }

    func setLayout(_ layout: CompanionKeyboard.LayoutSpec) {
        desk.setLayout(layout)
        ensureKeyInstanceBuffers()
        keyBufferRingMask = 0b111
        motion.wake(hold: 1.0)
    }

    func handle(_ command: TypingCompanionCommand) {
        switch command {
        case .pressKey(let idx):
            motion.pressKey(idx, down: nil)
        case .trackpad:
            motion.setTrackpad(down: nil)
        case .pointer(let dx, let dy):
            motion.setPointer(dx: Float(dx), dy: Float(dy))
        }
    }

    func updateViewport(width: Int, height: Int) {
        let w = max(1, width)
        let h = max(1, height)
        guard w != targetWidth || h != targetHeight else { return }
        targetWidth = w
        targetHeight = h
        frameUniforms = Self.makeFrameUniforms(
            fovDeg: camFovDeg, elevDeg: camElevDeg, dist: camDist, target: camTarget,
            aspect: Float(w) / Float(h), outlineColor: shared.asset.outlineColorLinear
        )
        rebuildRenderTargets(width: w, height: h)
    }

    @discardableResult
    func render(to layer: CAMetalLayer, dt: Float) -> Bool {
        let w = Int(layer.drawableSize.width)
        let h = Int(layer.drawableSize.height)
        guard w > 0, h > 0 else { return false }
        updateViewport(width: w, height: h)

        motion.step(dt: dt)

        guard let drawable = layer.nextDrawable(),
              let cmdBuffer = shared.commandQueue.makeCommandBuffer()
        else { return false }

        encodeFrame(commandBuffer: cmdBuffer, resolveTexture: drawable.texture)
        cmdBuffer.present(drawable)
        cmdBuffer.commit()
        return true
    }

    /// Benchmarks simulation + Metal command encoding without VSync blocking on CAMetalLayer.nextDrawable().
    func renderToTexture(_ resolveTexture: MTLTexture, dt: Float) {
        updateViewport(width: resolveTexture.width, height: resolveTexture.height)
        motion.step(dt: dt)
        guard let cmdBuffer = shared.commandQueue.makeCommandBuffer() else { return }
        encodeFrame(commandBuffer: cmdBuffer, resolveTexture: resolveTexture)
        cmdBuffer.commit()
    }

    func renderOffscreen(width: Int, height: Int, dt: Float = 0) -> [UInt8]? {
        let w = max(1, width)
        let h = max(1, height)
        updateViewport(width: w, height: h)
        motion.step(dt: dt)

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm_srgb, width: w, height: h, mipmapped: false
        )
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let targetTex = shared.device.makeTexture(descriptor: desc),
              let cmdBuffer = shared.commandQueue.makeCommandBuffer()
        else { return nil }

        encodeFrame(commandBuffer: cmdBuffer, resolveTexture: targetTex)
        cmdBuffer.commit()
        cmdBuffer.waitUntilCompleted()

        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        targetTex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        return bytes
    }

    // MARK: - Mega-Batched Single-Pass Metal Encoding (~16 total draw calls!)

    private func encodeFrame(commandBuffer: MTLCommandBuffer, resolveTexture: MTLTexture) {
        ringIndex = (ringIndex + 1) % ShibaMetalSharedContext.bufferedFrameCount
        let ringBit: UInt8 = 1 << UInt8(ringIndex)

        // Upload skin matrices
        let skinBuf = skinBuffers[ringIndex]
        rig.skinMatrices.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress { memcpy(skinBuf.contents(), base, ptr.count) }
        }

        // Upload node world matrices (hidden nodes written as zero matrix for GPU culling)
        let nodeBuf = nodeBuffers[ringIndex]
        let dstNodes = nodeBuf.contents().assumingMemoryBound(to: simd_float4x4.self)
        let nodeCount = rig.worldMatrices.count
        for i in 0 ..< nodeCount {
            dstNodes[i] = rig.nodeVisible[i] ? rig.worldMatrices[i] : Self.zeroMatrix
        }

        // Upload morph weights
        let morphWBuf = morphWeightBuffers[ringIndex]
        rig.morphWeights.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress { memcpy(morphWBuf.contents(), base, ptr.count) }
        }

        // Upload instanced keycaps ONLY when dirty (single shared buffer for both rims & fills!)
        let keyCount = desk.keyInstances.count
        if desk.instancesDirty {
            keyBufferRingMask = 0b111
            desk.clearDirtyFlag()
        }
        if keyCount > 0 && (keyBufferRingMask & ringBit) != 0 {
            let capBuf = keyInstanceBuffers[ringIndex]
            desk.keyInstances.withUnsafeBytes { ptr in
                if let base = ptr.baseAddress { memcpy(capBuf.contents(), base, ptr.count) }
            }
            keyBufferRingMask &= ~ringBit
        }

        renderPassDescriptor.colorAttachments[0].resolveTexture = resolveTexture
        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else { return }
        enc.setFrontFacing(.counterClockwise)
        enc.setVertexBytes(&frameUniforms, length: MemoryLayout<FrameUniforms>.stride, index: 2)
        enc.setFragmentBytes(&frameUniforms, length: MemoryLayout<FrameUniforms>.stride, index: 2)

        // --- Pass 0: Merged Desk Static Slabs (2 draws) + Trackpad Top (1 draw) + Keycaps (2 instanced draws) ---
        enc.setRenderPipelineState(shared.deskMergedSlabPipeline)
        enc.setDepthStencilState(shared.depthReadWrite)

        if let back = desk.mergedStaticBackOutline {
            enc.setCullMode(.front)
            enc.setVertexBuffer(back.vertexBuffer, offset: 0, index: 0)
            enc.drawIndexedPrimitives(
                type: .triangle, indexCount: back.indexCount,
                indexType: .uint32, indexBuffer: back.indexBuffer, indexBufferOffset: 0
            )
        }
        if let fill = desk.mergedStaticFill {
            enc.setCullMode(.back)
            enc.setVertexBuffer(fill.vertexBuffer, offset: 0, index: 0)
            enc.drawIndexedPrimitives(
                type: .triangle, indexCount: fill.indexCount,
                indexType: .uint32, indexBuffer: fill.indexBuffer, indexBufferOffset: 0
            )
        }

        enc.setRenderPipelineState(shared.deskSlabPipeline)
        enc.setCullMode(.back)
        var tpU = SlabUniforms(
            modelMatrix: desk.trackpadTopModel, color: desk.trackpadTopColor, shade: desk.trackpadTopColor,
            isFlatColor: 1
        )
        enc.setVertexBuffer(desk.trackpadTopVB, offset: 0, index: 0)
        enc.setVertexBytes(&tpU, length: MemoryLayout<SlabUniforms>.stride, index: 3)
        enc.drawIndexedPrimitives(
            type: .triangle, indexCount: desk.trackpadTopIndexCount,
            indexType: .uint16, indexBuffer: desk.trackpadTopIB, indexBufferOffset: 0
        )

        if keyCount > 0 {
            let capInstBuf = keyInstanceBuffers[ringIndex]
            enc.setRenderPipelineState(shared.keycapPipeline)
            enc.setVertexBuffer(capInstBuf, offset: 0, index: 1)

            enc.setCullMode(.front)
            var outlineFlag: UInt32 = 1
            enc.setVertexBuffer(desk.capRimVertexBuffer, offset: 0, index: 0)
            enc.setVertexBytes(&outlineFlag, length: MemoryLayout<UInt32>.stride, index: 3)
            enc.drawIndexedPrimitives(
                type: .triangle, indexCount: desk.capRimIndexCount,
                indexType: .uint16, indexBuffer: desk.capRimIndexBuffer, indexBufferOffset: 0,
                instanceCount: keyCount
            )

            enc.setCullMode(.back)
            outlineFlag = 0
            enc.setVertexBuffer(desk.capVertexBuffer, offset: 0, index: 0)
            enc.setVertexBytes(&outlineFlag, length: MemoryLayout<UInt32>.stride, index: 3)
            enc.drawIndexedPrimitives(
                type: .triangle, indexCount: desk.capIndexCount,
                indexType: .uint16, indexBuffer: desk.capIndexBuffer, indexBufferOffset: 0,
                instanceCount: keyCount
            )
        }

        // --- Passes 10..17: Mega-Batched Shiba (bound ONCE, ~9 draws total!) ---
        let asset = shared.asset
        enc.setVertexBuffer(asset.mergedVertexBuffer, offset: 0, index: 0)
        enc.setVertexBuffer(asset.mergedMorphBuffer, offset: 0, index: 1)
        enc.setVertexBuffer(nodeBuf, offset: 0, index: 3)
        enc.setVertexBuffer(skinBuf, offset: 0, index: 4)
        enc.setVertexBuffer(morphWBuf, offset: 0, index: 5)
        enc.setVertexBuffer(asset.materialsBuffer, offset: 0, index: 6)
        enc.setFragmentBuffer(asset.materialsBuffer, offset: 0, index: 6)
        if let coat = asset.coatTexture {
            enc.setFragmentTexture(coat, index: 0)
        }
        enc.setFragmentSamplerState(shared.sampler, index: 0)

        var currentIsOutline: Bool? = nil
        var currentPolyOffset = false

        let hasExpression = (rig.pantMesh.map { rig.nodeVisible[$0.index] } ?? false)
            || (rig.pantTongue.map { rig.nodeVisible[$0.index] } ?? false)
            || (rig.tongueMesh.map { rig.nodeVisible[$0.index] } ?? false)
            || (rig.sweatMesh.map { rig.nodeVisible[$0.index] } ?? false)

        for batch in asset.batches {
            if !hasExpression && (batch.renderOrder == 17 || (batch.renderOrder == 16 && batch.isOutline)) {
                continue
            }
            if batch.isOutline {
                if currentIsOutline != true {
                    enc.setRenderPipelineState(shared.shibaOutlinePipeline)
                    enc.setDepthStencilState(shared.depthReadOnly)
                    enc.setCullMode(.front)
                    if currentPolyOffset {
                        enc.setDepthBias(0, slopeScale: 0, clamp: 0)
                        currentPolyOffset = false
                    }
                    currentIsOutline = true
                }
            } else {
                if currentIsOutline != false {
                    enc.setRenderPipelineState(shared.shibaFillPipeline)
                    enc.setDepthStencilState(shared.depthReadWrite)
                    enc.setCullMode(.back)
                    currentIsOutline = false
                }
                if batch.polygonOffset != currentPolyOffset {
                    enc.setDepthBias(batch.polygonOffset ? -1.5 : 0, slopeScale: batch.polygonOffset ? -1.5 : 0, clamp: 0)
                    currentPolyOffset = batch.polygonOffset
                }
            }
            enc.drawIndexedPrimitives(
                type: .triangle,
                indexCount: batch.indexCount,
                indexType: .uint32,
                indexBuffer: asset.mergedIndexBuffer,
                indexBufferOffset: batch.indexOffset
            )
        }

        if currentPolyOffset {
            enc.setDepthBias(0, slopeScale: 0, clamp: 0)
        }

        // --- Pass 20: Temper Mark Billboard ---
        if rig.temperMarkVisible, let markTex = shared.temperMarkTexture {
            enc.setRenderPipelineState(shared.billboardPipeline)
            enc.setDepthStencilState(shared.depthReadOnly)
            enc.setCullMode(.none)
            var bb = BillboardUniforms(
                worldPos: rig.temperMarkWorldPos,
                scale: rig.temperMarkScale,
                opacity: rig.temperMarkOpacity
            )
            enc.setVertexBytes(&bb, length: MemoryLayout<BillboardUniforms>.stride, index: 3)
            enc.setFragmentTexture(markTex, index: 0)
            enc.setFragmentSamplerState(shared.sampler, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        enc.endEncoding()
    }

    // MARK: - Helpers

    private func ensureKeyInstanceBuffers() {
        let count = max(1, desk.keyInstances.count)
        guard count > keyBufferCapacity || keyInstanceBuffers.isEmpty else { return }
        keyBufferCapacity = count
        let byteLen = MemoryLayout<KeycapInstanceData>.stride * count
        keyInstanceBuffers = (0 ..< ShibaMetalSharedContext.bufferedFrameCount).compactMap { _ in
            shared.device.makeBuffer(length: byteLen, options: .storageModeShared)
        }
        keyBufferRingMask = 0b111
    }

    private func rebuildRenderTargets(width: Int, height: Int) {
        let colorDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm_srgb, width: width, height: height, mipmapped: false
        )
        colorDesc.textureType = .type2DMultisample
        colorDesc.sampleCount = shared.sampleCount
        colorDesc.usage = .renderTarget
        colorDesc.storageMode = .memoryless
        msaaColorTexture = shared.device.makeTexture(descriptor: colorDesc)

        let depthDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float, width: width, height: height, mipmapped: false
        )
        depthDesc.textureType = .type2DMultisample
        depthDesc.sampleCount = shared.sampleCount
        depthDesc.usage = .renderTarget
        depthDesc.storageMode = .memoryless
        msaaDepthTexture = shared.device.makeTexture(descriptor: depthDesc)

        renderPassDescriptor.colorAttachments[0].texture = msaaColorTexture
        renderPassDescriptor.depthAttachment.texture = msaaDepthTexture
    }

    private static func makeFrameUniforms(
        fovDeg: Float, elevDeg: Float, dist: Float, target: SIMD3<Float>,
        aspect: Float, outlineColor: SIMD4<Float>
    ) -> FrameUniforms {
        let elev = elevDeg * Float.pi / 180.0
        let eye = SIMD3<Float>(
            target.x,
            target.y + dist * sin(elev),
            target.z + dist * cos(elev)
        )
        let view = simd_float4x4.lookAtRightHanded(eye: eye, target: target, up: SIMD3<Float>(0, 1, 0))
        let proj = simd_float4x4.perspectiveRightHanded(
            fovYRadians: fovDeg * Float.pi / 180.0, aspect: aspect, near: 0.1, far: 60.0
        )
        let right = SIMD3<Float>(view.columns.0.x, view.columns.1.x, view.columns.2.x)
        let up = SIMD3<Float>(view.columns.0.y, view.columns.1.y, view.columns.2.y)
        return FrameUniforms(
            viewMatrix: view,
            projMatrix: proj,
            viewProjMatrix: proj * view,
            cameraRight: right,
            cameraUp: up,
            outlineColor: outlineColor
        )
    }
}
