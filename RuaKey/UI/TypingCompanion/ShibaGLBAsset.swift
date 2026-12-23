import Foundation
import Metal
import simd
import CoreGraphics
import ImageIO

// MARK: - Shared GPU Vertex & Uniform Structures (must match ShibaShaderSource.swift)

struct ShibaVertex {
    var position: SIMD3<Float>
    var normal: SIMD3<Float>
    var uv: SIMD2<Float>
    var color: SIMD4<Float>      // r=outlineWeight, g=innerDetail, b=rootPush(raw), a=1
    var joints: SIMD4<UInt16>
    var weights: SIMD4<Float>
    var meta: SIMD4<UInt32>      // x=nodeIndex, y=materialIndex, z=flags (1=skinned, 2=hasMorph, 4=useInnerMask), w=pad
    var outlineParams: SIMD4<Float> // x=outlineWidth, y=rootPushAmount, z=0, w=0
}

struct ShibaMorphDelta {
    var dPos0: SIMD3<Float>
    var dNorm0: SIMD3<Float>
    var dPos1: SIMD3<Float>
    var dNorm1: SIMD3<Float>
    var dPos2: SIMD3<Float>
    var dNorm2: SIMD3<Float>
    var dPos3: SIMD3<Float>
    var dNorm3: SIMD3<Float>
}

struct ShibaMaterialParams {
    var baseColor: SIMD4<Float>      // rgb linear, a=hasMap
    var shadeColor: SIMD4<Float>     // rgb linear, a=shadeStrength
    var warmLight: SIMD4<Float>      // rgb linear, a=grainStrength
    var inkRimColor: SIMD4<Float>    // rgb linear, a=inkRimStrength
    var extra: SIMD4<Float>          // x=rimWarmth, y=goldHighlight, z=rootPushAmount, w=isInk
}

// MARK: - Parsed GLB Scene Asset (immutable, mega-batched, shared across all renderers)

final class ShibaGLBAsset {
    struct NodeDef {
        let index: Int
        let name: String
        let parentIndex: Int
        let children: [Int]
        let restTranslation: SIMD3<Float>
        let restRotation: simd_quatf
        let restScale: SIMD3<Float>
        let meshIndex: Int?
        let skinIndex: Int?
        let gazeSlope: SIMD2<Float>?
    }

    struct PrimitiveMeta {
        let morphTargetNames: [String]
    }

    struct MeshMeta {
        let index: Int
        let name: String
        let primitives: [PrimitiveMeta]
    }

    struct MergedBatch {
        let renderOrder: Int
        let isOutline: Bool
        let polygonOffset: Bool
        let indexOffset: Int       // byte offset into mergedIndexBuffer
        let indexCount: Int
    }

    let device: MTLDevice
    let nodes: [NodeDef]
    let topologicalOrder: [Int]
    let meshes: [MeshMeta]
    let jointNodeIndices: [Int]
    let inverseBindMatrices: [simd_float4x4]
    let coatTexture: MTLTexture?

    // Mega-batched static GPU buffers (bound once per frame!)
    let mergedVertexBuffer: MTLBuffer
    let mergedMorphBuffer: MTLBuffer
    let mergedIndexBuffer: MTLBuffer
    let materialsBuffer: MTLBuffer
    let outlineColorLinear: SIMD4<Float>
    let batches: [MergedBatch]

    let nodeIndexByName: [String: Int]
    let nodeIndexByLowerName: [String: Int]

    private static var cached: ShibaGLBAsset?
    private static let cacheLock = NSLock()

    static func shared(device: MTLDevice) -> ShibaGLBAsset? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let existing = cached, existing.device === device {
            return existing
        }
        guard let url = BuddySceneResourceLocator.glbURL(),
              let data = try? Data(contentsOf: url),
              let asset = try? ShibaGLBAsset(device: device, glbData: data)
        else {
            return nil
        }
        cached = asset
        return asset
    }

    init(device: MTLDevice, glbData: Data) throws {
        self.device = device

        guard glbData.count >= 20 else { throw GLBError.invalidHeader }
        let magic = glbData.withUnsafeBytes { $0.load(fromByteOffset: 0, as: UInt32.self) }
        guard magic == 0x46546C67 else { throw GLBError.invalidHeader }

        let jsonLen = Int(glbData.withUnsafeBytes { $0.load(fromByteOffset: 12, as: UInt32.self) })
        let jsonType = glbData.withUnsafeBytes { $0.load(fromByteOffset: 16, as: UInt32.self) }
        guard jsonType == 0x4E4F534A, 20 + jsonLen <= glbData.count else { throw GLBError.invalidHeader }

        let jsonData = glbData.subdata(in: 20 ..< (20 + jsonLen))
        let binChunkOffset = 20 + jsonLen
        guard binChunkOffset + 8 <= glbData.count else { throw GLBError.missingBinChunk }
        let binLen = Int(glbData.withUnsafeBytes { $0.load(fromByteOffset: binChunkOffset, as: UInt32.self) })
        let binStart = binChunkOffset + 8
        guard binStart + binLen <= glbData.count else { throw GLBError.missingBinChunk }
        let binData = glbData.subdata(in: binStart ..< (binStart + binLen))

        guard let root = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            throw GLBError.invalidJSON
        }

        let bufferViews = root["bufferViews"] as? [[String: Any]] ?? []
        let accessors = root["accessors"] as? [[String: Any]] ?? []
        let rawNodes = root["nodes"] as? [[String: Any]] ?? []
        let rawMeshes = root["meshes"] as? [[String: Any]] ?? []
        let rawMaterials = root["materials"] as? [[String: Any]] ?? []
        let rawSkins = root["skins"] as? [[String: Any]] ?? []
        let rawImages = root["images"] as? [[String: Any]] ?? []

        func accessorInfo(_ accessorIndex: Int) -> (start: Int, count: Int, componentType: Int, type: String, stride: Int, normalized: Bool)? {
            guard accessorIndex >= 0, accessorIndex < accessors.count else { return nil }
            let acc = accessors[accessorIndex]
            guard let bvIdx = acc["bufferView"] as? Int, bvIdx >= 0, bvIdx < bufferViews.count else { return nil }
            let bv = bufferViews[bvIdx]
            let bvOffset = bv["byteOffset"] as? Int ?? 0
            let accOffset = acc["byteOffset"] as? Int ?? 0
            let count = acc["count"] as? Int ?? 0
            let compType = acc["componentType"] as? Int ?? 5126
            let typeStr = acc["type"] as? String ?? "SCALAR"
            let normalized = acc["normalized"] as? Bool ?? false
            let compSize: Int = switch compType {
            case 5120, 5121: 1
            case 5122, 5123: 2
            case 5125, 5126: 4
            default: 4
            }
            let elemCount: Int = switch typeStr {
            case "SCALAR": 1
            case "VEC2": 2
            case "VEC3": 3
            case "VEC4": 4
            case "MAT4": 16
            default: 1
            }
            let packedStride = compSize * elemCount
            let stride = (bv["byteStride"] as? Int) ?? packedStride
            let start = bvOffset + accOffset
            guard start >= 0, start + max(0, count - 1) * stride + packedStride <= binData.count else { return nil }
            return (start, count, compType, typeStr, stride, normalized)
        }

        func readFloat3(_ accessorIndex: Int) -> [SIMD3<Float>] {
            guard let s = accessorInfo(accessorIndex) else { return [] }
            return binData.withUnsafeBytes { base in
                var out = [SIMD3<Float>]()
                out.reserveCapacity(s.count)
                for i in 0 ..< s.count {
                    let off = s.start + i * s.stride
                    out.append(SIMD3<Float>(
                        base.loadUnaligned(fromByteOffset: off, as: Float.self),
                        base.loadUnaligned(fromByteOffset: off + 4, as: Float.self),
                        base.loadUnaligned(fromByteOffset: off + 8, as: Float.self)
                    ))
                }
                return out
            }
        }

        func readFloat2(_ accessorIndex: Int) -> [SIMD2<Float>] {
            guard let s = accessorInfo(accessorIndex) else { return [] }
            return binData.withUnsafeBytes { base in
                var out = [SIMD2<Float>]()
                out.reserveCapacity(s.count)
                for i in 0 ..< s.count {
                    let off = s.start + i * s.stride
                    out.append(SIMD2<Float>(
                        base.loadUnaligned(fromByteOffset: off, as: Float.self),
                        base.loadUnaligned(fromByteOffset: off + 4, as: Float.self)
                    ))
                }
                return out
            }
        }

        func readColor4(_ accessorIndex: Int) -> [SIMD4<Float>] {
            guard let s = accessorInfo(accessorIndex) else { return [] }
            return binData.withUnsafeBytes { base in
                var out = [SIMD4<Float>]()
                out.reserveCapacity(s.count)
                let comps = s.type == "VEC3" ? 3 : 4
                for i in 0 ..< s.count {
                    let off = s.start + i * s.stride
                    switch s.componentType {
                    case 5126:
                        let r = base.loadUnaligned(fromByteOffset: off, as: Float.self)
                        let g = base.loadUnaligned(fromByteOffset: off + 4, as: Float.self)
                        let b = base.loadUnaligned(fromByteOffset: off + 8, as: Float.self)
                        let a = comps == 4 ? base.loadUnaligned(fromByteOffset: off + 12, as: Float.self) : 1
                        out.append(SIMD4<Float>(r, g, b, a))
                    case 5123:
                        let scale: Float = s.normalized ? (1.0 / 65535.0) : 1.0
                        let r = Float(base.loadUnaligned(fromByteOffset: off, as: UInt16.self)) * scale
                        let g = Float(base.loadUnaligned(fromByteOffset: off + 2, as: UInt16.self)) * scale
                        let b = Float(base.loadUnaligned(fromByteOffset: off + 4, as: UInt16.self)) * scale
                        let a = comps == 4 ? Float(base.loadUnaligned(fromByteOffset: off + 6, as: UInt16.self)) * scale : 1
                        out.append(SIMD4<Float>(r, g, b, a))
                    case 5121:
                        let scale: Float = s.normalized ? (1.0 / 255.0) : 1.0
                        let r = Float(base.loadUnaligned(fromByteOffset: off, as: UInt8.self)) * scale
                        let g = Float(base.loadUnaligned(fromByteOffset: off + 1, as: UInt8.self)) * scale
                        let b = Float(base.loadUnaligned(fromByteOffset: off + 2, as: UInt8.self)) * scale
                        let a = comps == 4 ? Float(base.loadUnaligned(fromByteOffset: off + 3, as: UInt8.self)) * scale : 1
                        out.append(SIMD4<Float>(r, g, b, a))
                    default:
                        out.append(SIMD4<Float>(1, 0, 0, 1))
                    }
                }
                return out
            }
        }

        func readJoints4(_ accessorIndex: Int) -> [SIMD4<UInt16>] {
            guard let s = accessorInfo(accessorIndex) else { return [] }
            return binData.withUnsafeBytes { base in
                var out = [SIMD4<UInt16>]()
                out.reserveCapacity(s.count)
                for i in 0 ..< s.count {
                    let off = s.start + i * s.stride
                    if s.componentType == 5121 {
                        out.append(SIMD4<UInt16>(
                            UInt16(base.loadUnaligned(fromByteOffset: off, as: UInt8.self)),
                            UInt16(base.loadUnaligned(fromByteOffset: off + 1, as: UInt8.self)),
                            UInt16(base.loadUnaligned(fromByteOffset: off + 2, as: UInt8.self)),
                            UInt16(base.loadUnaligned(fromByteOffset: off + 3, as: UInt8.self))
                        ))
                    } else {
                        out.append(SIMD4<UInt16>(
                            base.loadUnaligned(fromByteOffset: off, as: UInt16.self),
                            base.loadUnaligned(fromByteOffset: off + 2, as: UInt16.self),
                            base.loadUnaligned(fromByteOffset: off + 4, as: UInt16.self),
                            base.loadUnaligned(fromByteOffset: off + 6, as: UInt16.self)
                        ))
                    }
                }
                return out
            }
        }

        func readIndices(_ accessorIndex: Int) -> [UInt32] {
            guard let s = accessorInfo(accessorIndex) else { return [] }
            return binData.withUnsafeBytes { base in
                var out = [UInt32]()
                out.reserveCapacity(s.count)
                for i in 0 ..< s.count {
                    let off = s.start + i * s.stride
                    switch s.componentType {
                    case 5121: out.append(UInt32(base.loadUnaligned(fromByteOffset: off, as: UInt8.self)))
                    case 5123: out.append(UInt32(base.loadUnaligned(fromByteOffset: off, as: UInt16.self)))
                    case 5125: out.append(base.loadUnaligned(fromByteOffset: off, as: UInt32.self))
                    default: out.append(0)
                    }
                }
                return out
            }
        }

        func readMat4(_ accessorIndex: Int) -> [simd_float4x4] {
            guard let s = accessorInfo(accessorIndex) else { return [] }
            return binData.withUnsafeBytes { base in
                var out = [simd_float4x4]()
                out.reserveCapacity(s.count)
                for i in 0 ..< s.count {
                    let off = s.start + i * s.stride
                    let c0 = SIMD4<Float>(
                        base.loadUnaligned(fromByteOffset: off + 0, as: Float.self),
                        base.loadUnaligned(fromByteOffset: off + 4, as: Float.self),
                        base.loadUnaligned(fromByteOffset: off + 8, as: Float.self),
                        base.loadUnaligned(fromByteOffset: off + 12, as: Float.self)
                    )
                    let c1 = SIMD4<Float>(
                        base.loadUnaligned(fromByteOffset: off + 16, as: Float.self),
                        base.loadUnaligned(fromByteOffset: off + 20, as: Float.self),
                        base.loadUnaligned(fromByteOffset: off + 24, as: Float.self),
                        base.loadUnaligned(fromByteOffset: off + 28, as: Float.self)
                    )
                    let c2 = SIMD4<Float>(
                        base.loadUnaligned(fromByteOffset: off + 32, as: Float.self),
                        base.loadUnaligned(fromByteOffset: off + 36, as: Float.self),
                        base.loadUnaligned(fromByteOffset: off + 40, as: Float.self),
                        base.loadUnaligned(fromByteOffset: off + 44, as: Float.self)
                    )
                    let c3 = SIMD4<Float>(
                        base.loadUnaligned(fromByteOffset: off + 48, as: Float.self),
                        base.loadUnaligned(fromByteOffset: off + 52, as: Float.self),
                        base.loadUnaligned(fromByteOffset: off + 56, as: Float.self),
                        base.loadUnaligned(fromByteOffset: off + 60, as: Float.self)
                    )
                    out.append(simd_float4x4(c0, c1, c2, c3))
                }
                return out
            }
        }

        // Decode embedded PNG texture (Mat_Coat, sRGB)
        var loadedCoatTexture: MTLTexture?
        if let firstImg = rawImages.first, let bvIdx = firstImg["bufferView"] as? Int, bvIdx < bufferViews.count {
            let bv = bufferViews[bvIdx]
            let off = bv["byteOffset"] as? Int ?? 0
            let len = bv["byteLength"] as? Int ?? 0
            if off >= 0, off + len <= binData.count {
                loadedCoatTexture = Self.loadSRGBTexture(device: device, pngData: binData.subdata(in: off ..< (off + len)))
            }
        }
        self.coatTexture = loadedCoatTexture

        // Parse nodes
        var parentOf = Array(repeating: -1, count: rawNodes.count)
        for (idx, n) in rawNodes.enumerated() {
            if let children = n["children"] as? [Int] {
                for c in children where c >= 0 && c < rawNodes.count {
                    parentOf[c] = idx
                }
            }
        }

        var parsedNodes: [NodeDef] = []
        parsedNodes.reserveCapacity(rawNodes.count)
        var exactMap: [String: Int] = [:]
        var lowerMap: [String: Int] = [:]

        for (idx, n) in rawNodes.enumerated() {
            let name = n["name"] as? String ?? ""
            if !name.isEmpty {
                if exactMap[name] == nil { exactMap[name] = idx }
                let lc = name.lowercased()
                if lowerMap[lc] == nil { lowerMap[lc] = idx }
            }
            let tArr = n["translation"] as? [Double]
            let rArr = n["rotation"] as? [Double]
            let sArr = n["scale"] as? [Double]
            let translation = tArr.map { SIMD3<Float>(Float($0[0]), Float($0[1]), Float($0[2])) } ?? .zero
            let rotation = rArr.map {
                simd_quatf(ix: Float($0[0]), iy: Float($0[1]), iz: Float($0[2]), r: Float($0[3]))
            } ?? simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
            let scale = sArr.map { SIMD3<Float>(Float($0[0]), Float($0[1]), Float($0[2])) } ?? SIMD3<Float>(1, 1, 1)

            var slope: SIMD2<Float>?
            if let extras = n["extras"] as? [String: Any],
               let gs = extras["gazeSlope"] as? [Double], gs.count >= 2 {
                slope = SIMD2<Float>(Float(gs[0]), Float(gs[1]))
            }

            parsedNodes.append(NodeDef(
                index: idx, name: name, parentIndex: parentOf[idx],
                children: n["children"] as? [Int] ?? [],
                restTranslation: translation, restRotation: simd_normalize(rotation), restScale: scale,
                meshIndex: n["mesh"] as? Int, skinIndex: n["skin"] as? Int, gazeSlope: slope
            ))
        }
        self.nodes = parsedNodes
        self.nodeIndexByName = exactMap
        self.nodeIndexByLowerName = lowerMap

        var topo: [Int] = []
        topo.reserveCapacity(parsedNodes.count)
        var visited = Array(repeating: false, count: parsedNodes.count)
        func visit(_ idx: Int) {
            guard !visited[idx] else { return }
            visited[idx] = true
            topo.append(idx)
            for c in parsedNodes[idx].children { visit(c) }
        }
        for i in 0 ..< parsedNodes.count where parentOf[i] == -1 { visit(i) }
        for i in 0 ..< parsedNodes.count where !visited[i] { visit(i) }
        self.topologicalOrder = topo

        // Parse skin
        if let firstSkin = rawSkins.first {
            self.jointNodeIndices = firstSkin["joints"] as? [Int] ?? []
            if let ibmAcc = firstSkin["inverseBindMatrices"] as? Int {
                self.inverseBindMatrices = readMat4(ibmAcc)
            } else {
                self.inverseBindMatrices = Array(repeating: matrix_identity_float4x4, count: self.jointNodeIndices.count)
            }
        } else {
            self.jointNodeIndices = []
            self.inverseBindMatrices = []
        }

        // Parse raw primitives in CPU memory first, then mega-batch by (renderOrder, isOutline, polygonOffset)
        struct RawPrim {
            let positions: [SIMD3<Float>]
            let normals: [SIMD3<Float>]
            let uvs: [SIMD2<Float>]
            let colors: [SIMD4<Float>]
            let joints: [SIMD4<UInt16>]
            let weights: [SIMD4<Float>]
            let morphs: [ShibaMorphDelta]?
            let indices: [UInt32]
            let materialName: String
            let isSkinned: Bool
            let targetNames: [String]
        }

        var rawMeshPrims: [[RawPrim]] = []
        var meshMetas: [MeshMeta] = []

        for (mIdx, m) in rawMeshes.enumerated() {
            let mName = m["name"] as? String ?? ""
            let targetNames = ((m["extras"] as? [String: Any])?["targetNames"] as? [String]) ?? []
            let rawPrims = m["primitives"] as? [[String: Any]] ?? []
            var prims: [RawPrim] = []
            var primMetas: [PrimitiveMeta] = []

            for p in rawPrims {
                let attrs = p["attributes"] as? [String: Int] ?? [:]
                guard let posAcc = attrs["POSITION"], let idxAcc = p["indices"] as? Int else { continue }
                let positions = readFloat3(posAcc)
                let normals = attrs["NORMAL"].map(readFloat3) ?? Array(repeating: SIMD3<Float>(0, 1, 0), count: positions.count)
                let uvs = attrs["TEXCOORD_0"].map(readFloat2) ?? Array(repeating: SIMD2<Float>(0, 0), count: positions.count)
                let rawColors = attrs["COLOR_0"].map(readColor4)
                let colors: [SIMD4<Float>] = (0 ..< positions.count).map { i in
                    if let rawColors, i < rawColors.count {
                        return SIMD4<Float>(min(1, max(0, rawColors[i].x)), min(1, max(0, rawColors[i].y)), min(1, max(0, rawColors[i].z)), 1)
                    }
                    return SIMD4<Float>(1, 0, 0, 1)
                }
                let rawJoints = attrs["JOINTS_0"].map(readJoints4)
                let rawWeights = attrs["WEIGHTS_0"].map(readColor4)
                let isSkinned = rawJoints != nil && rawWeights != nil
                let joints = rawJoints ?? Array(repeating: SIMD4<UInt16>(0, 0, 0, 0), count: positions.count)
                let weights = rawWeights ?? Array(repeating: SIMD4<Float>(1, 0, 0, 0), count: positions.count)
                let indices = readIndices(idxAcc)

                var morphs: [ShibaMorphDelta]?
                if let rawTargets = p["targets"] as? [[String: Int]], !rawTargets.isEmpty {
                    var deltas = Array(repeating: ShibaMorphDelta(
                        dPos0: .zero, dNorm0: .zero, dPos1: .zero, dNorm1: .zero,
                        dPos2: .zero, dNorm2: .zero, dPos3: .zero, dNorm3: .zero
                    ), count: positions.count)
                    for (tIdx, tDict) in rawTargets.prefix(4).enumerated() {
                        let dp = tDict["POSITION"].map(readFloat3) ?? []
                        let dn = tDict["NORMAL"].map(readFloat3) ?? []
                        for i in 0 ..< positions.count {
                            let pDelta = i < dp.count ? dp[i] : .zero
                            let nDelta = i < dn.count ? dn[i] : .zero
                            switch tIdx {
                            case 0: deltas[i].dPos0 = pDelta; deltas[i].dNorm0 = nDelta
                            case 1: deltas[i].dPos1 = pDelta; deltas[i].dNorm1 = nDelta
                            case 2: deltas[i].dPos2 = pDelta; deltas[i].dNorm2 = nDelta
                            case 3: deltas[i].dPos3 = pDelta; deltas[i].dNorm3 = nDelta
                            default: break
                            }
                        }
                    }
                    morphs = deltas
                }

                let matIdx = p["material"] as? Int
                let matName = matIdx.flatMap { $0 < rawMaterials.count ? rawMaterials[$0]["name"] as? String : nil } ?? ""
                prims.append(RawPrim(
                    positions: positions, normals: normals, uvs: uvs, colors: colors,
                    joints: joints, weights: weights, morphs: morphs, indices: indices,
                    materialName: matName, isSkinned: isSkinned, targetNames: targetNames
                ))
                primMetas.append(PrimitiveMeta(morphTargetNames: targetNames))
            }
            rawMeshPrims.append(prims)
            meshMetas.append(MeshMeta(index: mIdx, name: mName, primitives: primMetas))
        }
        self.meshes = meshMetas

        // Build material table & mega-batched vertex/morph/index arrays
        var materialTable: [ShibaMaterialParams] = []
        var materialIndexByName: [String: UInt32] = [:]
        func getMaterialIndex(_ matName: String) -> (UInt32, Bool) {
            let (params, polyOff) = Self.materialParams(for: matName, hasCoatMap: loadedCoatTexture != nil)
            if let existing = materialIndexByName[matName] { return (existing, polyOff) }
            let idx = UInt32(materialTable.count)
            materialTable.append(params)
            materialIndexByName[matName] = idx
            return (idx, polyOff)
        }

        struct BatchKey: Hashable, Comparable {
            let renderOrder: Int
            let isOutline: Bool
            let polygonOffset: Bool
            static func < (lhs: BatchKey, rhs: BatchKey) -> Bool {
                if lhs.renderOrder != rhs.renderOrder { return lhs.renderOrder < rhs.renderOrder }
                if lhs.isOutline != rhs.isOutline { return lhs.isOutline && !rhs.isOutline }
                return !lhs.polygonOffset && rhs.polygonOffset
            }
        }

        struct BatchEntry {
            let nodeIndex: Int
            let prim: RawPrim
            let matIndex: UInt32
            let outlineWidth: Float
            let useInnerMask: Bool
            let rootPushAmount: Float
        }

        var grouped: [BatchKey: [BatchEntry]] = [:]

        for node in parsedNodes {
            guard let mIdx = node.meshIndex, mIdx < rawMeshPrims.count else { continue }
            let nodeName = node.name
            let parentName = node.parentIndex >= 0 ? parsedNodes[node.parentIndex].name : ""

            for prim in rawMeshPrims[mIdx] {
                let matName = prim.materialName
                let (matIdx, polyOff) = getMaterialIndex(matName)

                let isInk = matName.hasPrefix("Mat_Ink")
                let isInnerEar = matName.hasPrefix("Mat_InnerEar")
                let isCollar = matName == "Mat_Collar" || nodeName == "collar"
                let isBell = matName == "Mat_Bell" || nodeName.hasPrefix("Shiba_Bell") || parentName == "Shiba_Bell"
                let isYawn = nodeName.hasPrefix("Shiba_Yawn") || parentName == "Shiba_Yawn"
                let isTongue = nodeName.hasPrefix("Shiba_Tongue")
                let isPant = nodeName.hasPrefix("Shiba_Pant") || parentName == "Shiba_Pant"
                let isSweat = nodeName.hasPrefix("Shiba_Sweat") || matName.hasPrefix("Mat_Sweat")
                let isTongueMat = matName.hasPrefix("Mat_Tongue")

                func addFill(order: Int) {
                    let key = BatchKey(renderOrder: order, isOutline: false, polygonOffset: polyOff)
                    grouped[key, default: []].append(BatchEntry(
                        nodeIndex: node.index, prim: prim, matIndex: matIdx,
                        outlineWidth: 0, useInnerMask: false, rootPushAmount: 0
                    ))
                }
                func addOutline(order: Int, width: Float, innerMask: Bool, rootPush: Float) {
                    let key = BatchKey(renderOrder: order, isOutline: true, polygonOffset: false)
                    grouped[key, default: []].append(BatchEntry(
                        nodeIndex: node.index, prim: prim, matIndex: matIdx,
                        outlineWidth: width, useInnerMask: innerMask, rootPushAmount: rootPush
                    ))
                }

                if isYawn || isTongue || isPant || isSweat {
                    addFill(order: 17)
                    if isTongue || isSweat || (isPant && isTongueMat) {
                        addOutline(order: 16, width: Self.outlineWidth(for: nodeName), innerMask: false, rootPush: 0)
                    }
                } else if isBell && isInk {
                    addFill(order: 16)
                } else if isInk {
                    addFill(order: 16)
                } else if isCollar || isBell {
                    addFill(order: 15)
                    addOutline(order: 14, width: Self.outlineWidth(for: nodeName), innerMask: false, rootPush: 0)
                } else if isInnerEar {
                    addFill(order: 13)
                } else {
                    addFill(order: 11)
                    let isArm = nodeName == "Shiba_ArmR" || nodeName == "Shiba_ArmL"
                    addOutline(order: 10, width: Self.outlineWidth(for: nodeName), innerMask: false, rootPush: isArm ? 0.055 : 0)
                    if nodeName == "Shiba_Head" || isArm || nodeName == "Shiba_HindR" || nodeName == "Shiba_HindL" {
                        let innerW: Float = nodeName == "Shiba_Head" ? 0.0175 : 0.0135
                        addOutline(order: 12, width: innerW, innerMask: true, rootPush: 0)
                    }
                }
            }
        }

        var mergedVerts: [ShibaVertex] = []
        var mergedMorphs: [ShibaMorphDelta] = []
        var mergedIndices: [UInt32] = []
        var mergedBatches: [MergedBatch] = []

        let zeroMorph = ShibaMorphDelta(
            dPos0: .zero, dNorm0: .zero, dPos1: .zero, dNorm1: .zero,
            dPos2: .zero, dNorm2: .zero, dPos3: .zero, dNorm3: .zero
        )

        for key in grouped.keys.sorted() {
            let entries = grouped[key]!
            let startIdxCount = mergedIndices.count
            for e in entries {
                let baseVertex = UInt32(mergedVerts.count)
                var flags: UInt32 = 0
                if e.prim.isSkinned { flags |= 1 }
                if e.prim.morphs != nil { flags |= 2 }
                if e.useInnerMask { flags |= 4 }
                let meta = SIMD4<UInt32>(UInt32(e.nodeIndex), e.matIndex, flags, 0)
                let oParams = SIMD4<Float>(e.outlineWidth, e.rootPushAmount, 0, 0)

                for i in 0 ..< e.prim.positions.count {
                    mergedVerts.append(ShibaVertex(
                        position: e.prim.positions[i],
                        normal: e.prim.normals[i],
                        uv: e.prim.uvs[i],
                        color: e.prim.colors[i],
                        joints: e.prim.joints[i],
                        weights: e.prim.weights[i],
                        meta: meta,
                        outlineParams: oParams
                    ))
                    mergedMorphs.append(e.prim.morphs?[i] ?? zeroMorph)
                }
                for idx in e.prim.indices {
                    mergedIndices.append(baseVertex + idx)
                }
            }
            let count = mergedIndices.count - startIdxCount
            if count > 0 {
                mergedBatches.append(MergedBatch(
                    renderOrder: key.renderOrder,
                    isOutline: key.isOutline,
                    polygonOffset: key.polygonOffset,
                    indexOffset: startIdxCount * MemoryLayout<UInt32>.stride,
                    indexCount: count
                ))
            }
        }

        guard let vb = device.makeBuffer(bytes: mergedVerts, length: MemoryLayout<ShibaVertex>.stride * max(1, mergedVerts.count), options: .storageModeShared),
              let mb = device.makeBuffer(bytes: mergedMorphs, length: MemoryLayout<ShibaMorphDelta>.stride * max(1, mergedMorphs.count), options: .storageModeShared),
              let ib = device.makeBuffer(bytes: mergedIndices, length: MemoryLayout<UInt32>.stride * max(1, mergedIndices.count), options: .storageModeShared),
              let matBuf = device.makeBuffer(bytes: materialTable, length: MemoryLayout<ShibaMaterialParams>.stride * max(1, materialTable.count), options: .storageModeShared)
        else {
            throw GLBError.bufferCreationFailed
        }

        self.mergedVertexBuffer = vb
        self.mergedMorphBuffer = mb
        self.mergedIndexBuffer = ib
        self.materialsBuffer = matBuf
        self.batches = mergedBatches
        self.outlineColorLinear = SIMD4<Float>(Self.linearColor(hex: Self.outlineColorHex), 1)
    }

    // MARK: - Material & Outline Definitions (1:1 parity with shiba-shader.js)

    private static let outlineColorHex: UInt32 = 0x4F3A2D

    private static let outlineWidths: [(prefix: String, width: Float)] = [
        ("Shiba_Head", 0.0185),
        ("Shiba_EarR", 0.0170),
        ("Shiba_EarL", 0.0170),
        ("Shiba_Torso", 0.0185),
        ("Shiba_Tail", 0.0185),
        ("Shiba_ArmR", 0.0175),
        ("Shiba_ArmL", 0.0175),
        ("Shiba_HindR", 0.0180),
        ("Shiba_HindL", 0.0180),
        ("Shiba_Tongue", 0.0075),
        ("Shiba_Pant", 0.0085),
        ("Shiba_Sweat", 0.0095),
        ("Shiba_Bell", 0.0105),
        ("collar", 0.0165),
    ]

    private static func outlineWidth(for nodeName: String) -> Float {
        for entry in outlineWidths {
            if nodeName == entry.prefix || nodeName.hasPrefix(entry.prefix) {
                return entry.width
            }
        }
        return 0.017
    }

    static func linearColor(hex: UInt32) -> SIMD3<Float> {
        let sr = Float((hex >> 16) & 0xFF) / 255.0
        let sg = Float((hex >> 8) & 0xFF) / 255.0
        let sb = Float(hex & 0xFF) / 255.0
        func srgbToLinear(_ c: Float) -> Float {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return SIMD3<Float>(srgbToLinear(sr), srgbToLinear(sg), srgbToLinear(sb))
    }

    private static func materialParams(for matName: String, hasCoatMap: Bool) -> (ShibaMaterialParams, Bool) {
        let inkOutline = linearColor(hex: outlineColorHex)
        func make(base: UInt32, shade: UInt32, warm: UInt32,
                  hasMap: Bool = false, grain: Float = 0.015, shadeStr: Float = 0.13,
                  rimWarmth: Float = 0.045, inkRimStr: Float = 0.0, gold: Float = 0.0,
                  rootPush: Float = 0.0, isInk: Bool = false) -> ShibaMaterialParams {
            let b = linearColor(hex: base)
            let s = linearColor(hex: shade)
            let w = linearColor(hex: warm)
            return ShibaMaterialParams(
                baseColor: SIMD4<Float>(b.x, b.y, b.z, hasMap ? 1 : 0),
                shadeColor: SIMD4<Float>(s.x, s.y, s.z, shadeStr),
                warmLight: SIMD4<Float>(w.x, w.y, w.z, grain),
                inkRimColor: SIMD4<Float>(inkOutline.x, inkOutline.y, inkOutline.z, inkRimStr),
                extra: SIMD4<Float>(rimWarmth, gold, rootPush, isInk ? 1 : 0)
            )
        }

        if matName.hasPrefix("Mat_Coat") {
            return (make(base: 0xFDF8EE, shade: 0xE0C5AB, warm: 0xFFFDF7,
                         hasMap: hasCoatMap, grain: 0.015, shadeStr: 0.13,
                         rimWarmth: 0.045, rootPush: 0.055), false)
        } else if matName.hasPrefix("Mat_InnerEar") {
            return (make(base: 0xE5B59B, shade: 0xCE967B, warm: 0xF4CEB8,
                         grain: 0.014, shadeStr: 0.15, rimWarmth: 0.04), true)
        } else if matName.hasPrefix("Mat_Collar") {
            return (make(base: 0xC84B42, shade: 0x99322C, warm: 0xDF6E63,
                         grain: 0.014, shadeStr: 0.16, rimWarmth: 0.05, inkRimStr: 0.95), false)
        } else if matName.hasPrefix("Mat_Bell") {
            return (make(base: 0xF2C55A, shade: 0xC8922D, warm: 0xFFE594,
                         grain: 0.010, shadeStr: 0.22, rimWarmth: 0.06,
                         inkRimStr: 0.90, gold: 0.85), false)
        } else if matName.hasPrefix("Mat_MouthInner") {
            return (make(base: 0x6B2F34, shade: 0x522025, warm: 0x823D43,
                         grain: 0.014, shadeStr: 0.12, rimWarmth: 0.03), true)
        } else if matName.hasPrefix("Mat_Tongue") {
            return (make(base: 0xF2969F, shade: 0xDE7B86, warm: 0xFFB3BA,
                         grain: 0.014, shadeStr: 0.14, rimWarmth: 0.04), true)
        } else if matName.hasPrefix("Mat_Sweat") {
            return (make(base: 0x8FD0F2, shade: 0x67B1DA, warm: 0xFFFFFF,
                         grain: 0.010, shadeStr: 0.16, rimWarmth: 0.04, gold: 0.92), true)
        } else if matName.hasPrefix("Mat_Ink") {
            return (make(base: 0x4A3528, shade: 0x3B281D, warm: 0x5A4233, isInk: true), true)
        } else {
            return (make(base: 0xFDF8EE, shade: 0xDFC7B0, warm: 0xFFFDF7,
                         grain: 0.015, shadeStr: 0.13), false)
        }
    }

    private static func loadSRGBTexture(device: MTLDevice, pngData: Data) -> MTLTexture? {
        guard let source = CGImageSourceCreateWithData(pngData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }

        let width = cgImage.width
        let height = cgImage.height
        let bytesPerRow = width * 4
        var rgba = [UInt8](repeating: 0, count: bytesPerRow * height)

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: &rgba, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }

        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm_srgb, width: width, height: height, mipmapped: true
        )
        desc.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: desc) else { return nil }
        texture.replace(
            region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
            withBytes: rgba, bytesPerRow: bytesPerRow
        )
        if let queue = device.makeCommandQueue(),
           let cmd = queue.makeCommandBuffer(),
           let blit = cmd.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
        }
        return texture
    }

    enum GLBError: Error {
        case invalidHeader
        case missingBinChunk
        case invalidJSON
        case bufferCreationFailed
    }
}

enum BuddySceneResourceLocator {
    static func glbURL() -> URL? {
        if let url = Bundle.main.url(forResource: "shiba", withExtension: "glb", subdirectory: "BuddyScene") {
            return url
        }
        if let url = Bundle.main.url(forResource: "shiba", withExtension: "glb") {
            return url
        }
        for bundle in Bundle.allBundles {
            if let url = bundle.url(forResource: "shiba", withExtension: "glb", subdirectory: "BuddyScene") {
                return url
            }
        }
        return nil
    }
}
