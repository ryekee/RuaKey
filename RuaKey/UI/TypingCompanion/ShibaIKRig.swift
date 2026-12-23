import Foundation
import simd

// MARK: - Pose Input Structure (zero-allocation value type)

struct ShibaPawOpts {
    var lift: Float = 0
    var contact: Float = 1
    var reachWeight: Float = 0
    var wristYaw: Float = 0
    var elbowOut: Float = 0
    var torsoHunch: Float = 0
}

struct ShibaPose {
    var shift: Float = 0
    var hunch: Float = 0
    var squash: Float = 0
    var breathe: Float = 0
    var headYaw: Float = 0
    var headPitch: Float = 0
    var headRoll: Float = 0
    var gazeX: Float = 0
    var gazeY: Float = 0
    var blink: Float = 0
    var browRaise: Float = 0
    var browTilt: Float = 0
    var earPerk: Float = 0
    var earTwitchL: Float = 0
    var earTwitchR: Float = 0
    var tailWag: Float = 0
    var tailWag1: Float = 0
    var tailWag2: Float = 0
    var tailWag3: Float = 0
    var tailLift: Float = 0
    var bellRoll: Float = 0
    var bellPitch: Float = 0
    var yawnOpen: Float = 0
    var tongueOut: Float = 0
    var tongueWipe: Float = 0
    var pantOpen: Float = 0
    var pantBounce: Float = 0
    var sweatShow: Float = 0
    var sweatDrop: Float = 0
    var angerShow: Float = 0
    var pawLeftTarget: SIMD3<Float> = .zero
    var pawRightTarget: SIMD3<Float> = .zero
    var pawLeftOpts = ShibaPawOpts()
    var pawRightOpts = ShibaPawOpts()
}

// MARK: - ShibaIKRig (1:1 port of ik.js, flat topological array, zero per-frame allocations)

final class ShibaIKRig {
    struct NodeSnapshot {
        let index: Int
        let restPos: SIMD3<Float>
        let restQuat: simd_quatf
        let restScale: SIMD3<Float>
        let restWorldPos: SIMD3<Float>
        let restWorldQuat: simd_quatf
        let parentRestWorldQuat: simd_quatf
        let parentRestWorldQuatInv: simd_quatf
        let parentRestWorldScale: SIMD3<Float>
        let gazeSlope: SIMD2<Float>?
    }

    struct ArmRig {
        let side: Float
        let shoulder: NodeSnapshot?
        let upperArm: NodeSnapshot?
        let foreArm: NodeSnapshot?
        let paw: NodeSnapshot?
        let l1: Float
        let l2: Float
        let restPawWorld: SIMD3<Float>
        let pawSoleOffset: Float
        let pawPadCenterZ: Float
    }

    let asset: ShibaGLBAsset

    // Mutable per-node local & world transforms (indexed by nodeIndex)
    var localPositions: [SIMD3<Float>]
    var localRotations: [simd_quatf]
    var localScales: [SIMD3<Float>]
    var nodeVisible: [Bool]
    var worldMatrices: [simd_float4x4]
    var worldQuaternions: [simd_quatf]
    var skinMatrices: [simd_float4x4]

    // Morph weights per nodeIndex (up to 4 targets packed in SIMD4<Float>)
    var morphWeights: [SIMD4<Float>]

    // Temper mark billboard state (attached to head)
    var temperMarkLocalPos: SIMD3<Float> = .zero
    var temperMarkWorldPos: SIMD3<Float> = .zero
    var temperMarkScale: Float = 0
    var temperMarkOpacity: Float = 0
    var temperMarkVisible: Bool = false

    // Bound snapshots
    let pelvis: NodeSnapshot?
    let spine: NodeSnapshot?
    let chest: NodeSnapshot?
    let neck: NodeSnapshot?
    let head: NodeSnapshot?
    let earR: NodeSnapshot?
    let earL: NodeSnapshot?
    let tail1: NodeSnapshot?
    let tail2: NodeSnapshot?
    let tail3: NodeSnapshot?
    let hindR: NodeSnapshot?
    let hindL: NodeSnapshot?
    let eyeR: NodeSnapshot?
    let eyeL: NodeSnapshot?
    let lidR: NodeSnapshot?
    let lidL: NodeSnapshot?
    let browR: NodeSnapshot?
    let browL: NodeSnapshot?
    let nose: NodeSnapshot?
    let mouth: NodeSnapshot?
    let collar: NodeSnapshot?
    let bell: NodeSnapshot?
    let yawnMesh: NodeSnapshot?
    let tongueMesh: NodeSnapshot?
    let pantMesh: NodeSnapshot?
    let jawSkin: NodeSnapshot?
    let pantTongue: NodeSnapshot?
    let sweatMesh: NodeSnapshot?

    let armScreenLeft: ArmRig
    let armScreenRight: ArmRig

    private let allSnapshots: [NodeSnapshot]
    private var morphTargetMaps: [Int: [String: Int]] = [:]

    var boneCount: Int { asset.jointNodeIndices.count }

    init(asset: ShibaGLBAsset) {
        self.asset = asset
        let n = asset.nodes.count
        self.localPositions = asset.nodes.map(\.restTranslation)
        self.localRotations = asset.nodes.map(\.restRotation)
        self.localScales = asset.nodes.map(\.restScale)
        self.nodeVisible = Array(repeating: true, count: n)
        self.worldMatrices = Array(repeating: matrix_identity_float4x4, count: n)
        self.worldQuaternions = Array(repeating: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), count: n)
        self.skinMatrices = Array(repeating: matrix_identity_float4x4, count: max(1, asset.jointNodeIndices.count))
        self.morphWeights = Array(repeating: .zero, count: n)

        // Compute rest world matrices
        for idx in asset.topologicalOrder {
            let node = asset.nodes[idx]
            let localM = simd_float4x4.trs(
                translation: node.restTranslation,
                rotation: node.restRotation,
                scale: node.restScale
            )
            if node.parentIndex >= 0 {
                worldMatrices[idx] = worldMatrices[node.parentIndex] * localM
                worldQuaternions[idx] = simd_normalize(worldQuaternions[node.parentIndex] * node.restRotation)
            } else {
                worldMatrices[idx] = localM
                worldQuaternions[idx] = node.restRotation
            }
        }

        // Cache morph target name -> index map per node
        for node in asset.nodes {
            if let mIdx = node.meshIndex, mIdx < asset.meshes.count,
               let firstPrim = asset.meshes[mIdx].primitives.first,
               !firstPrim.morphTargetNames.isEmpty {
                var dict: [String: Int] = [:]
                for (i, tName) in firstPrim.morphTargetNames.prefix(4).enumerated() {
                    dict[tName] = i
                }
                morphTargetMaps[node.index] = dict
            }
        }

        let wm = worldMatrices
        let wq = worldQuaternions
        func findIdx(_ names: String...) -> Int? {
            for name in names {
                if let i = asset.nodeIndexByName[name] { return i }
                if let i = asset.nodeIndexByLowerName[name.lowercased()] { return i }
            }
            return nil
        }
        func snap(_ names: String...) -> NodeSnapshot? {
            for name in names {
                if let idx = asset.nodeIndexByName[name] ?? asset.nodeIndexByLowerName[name.lowercased()] {
                    let node = asset.nodes[idx]
                    let pIdx = node.parentIndex
                    let pQ = pIdx >= 0 ? wq[pIdx] : simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
                    let pScale: SIMD3<Float>
                    if pIdx >= 0 {
                        let pm = wm[pIdx]
                        pScale = SIMD3<Float>(
                            simd_length(SIMD3<Float>(pm.columns.0.x, pm.columns.0.y, pm.columns.0.z)),
                            simd_length(SIMD3<Float>(pm.columns.1.x, pm.columns.1.y, pm.columns.1.z)),
                            simd_length(SIMD3<Float>(pm.columns.2.x, pm.columns.2.y, pm.columns.2.z))
                        )
                    } else {
                        pScale = SIMD3<Float>(1, 1, 1)
                    }
                    let wPos = SIMD3<Float>(wm[idx].columns.3.x, wm[idx].columns.3.y, wm[idx].columns.3.z)
                    return NodeSnapshot(
                        index: idx,
                        restPos: node.restTranslation,
                        restQuat: node.restRotation,
                        restScale: node.restScale,
                        restWorldPos: wPos,
                        restWorldQuat: wq[idx],
                        parentRestWorldQuat: pQ,
                        parentRestWorldQuatInv: pQ.inverse,
                        parentRestWorldScale: pScale,
                        gazeSlope: node.gazeSlope
                    )
                }
            }
            return nil
        }

        pelvis = snap("pelvis", "Pelvis", "hips", "Hips", "root")
        spine = snap("spine", "Spine", "spine1")
        chest = snap("chest", "Chest", "spine2", "upperSpine")
        neck = snap("neck", "Neck")
        head = snap("head", "Head")
        earR = snap("earR", "ear_R", "EarR", "ear.R")
        earL = snap("earL", "ear_L", "EarL", "ear.L")
        tail1 = snap("tail1", "tail_1", "Tail1", "tail.001")
        tail2 = snap("tail2", "tail_2", "Tail2", "tail.002")
        tail3 = snap("tail3", "tail_3", "Tail3", "tail.003")
        hindR = snap("hindR", "hind_R", "HindR", "hind.R")
        hindL = snap("hindL", "hind_L", "HindL", "hind.L")
        eyeR = snap("eyeR", "eye_R", "EyeR", "eye.R")
        eyeL = snap("eyeL", "eye_L", "EyeL", "eye.L")
        lidR = snap("lidR", "lid_R", "LidR", "lid.R")
        lidL = snap("lidL", "lid_L", "LidL", "lid.L")
        browR = snap("browR", "brow_R", "BrowR", "brow.R")
        browL = snap("browL", "brow_L", "BrowL", "brow.L")
        nose = snap("nose", "Nose")
        mouth = snap("mouth", "Mouth")
        collar = snap("collar", "Collar")
        bell = snap("Shiba_Bell", "bell", "Bell")
        yawnMesh = snap("Shiba_Yawn", "yawn", "Yawn")
        tongueMesh = snap("Shiba_Tongue", "tongue", "Tongue")
        pantMesh = snap("Shiba_Pant", "pant", "Pant")
        jawSkin = snap("Shiba_Head")
        pantTongue = snap("Shiba_PantTongue")
        sweatMesh = snap("Shiba_Sweat", "sweat", "Sweat")

        func buildArm(side: Float, sh: NodeSnapshot?, ua: NodeSnapshot?, fa: NodeSnapshot?, pw: NodeSnapshot?) -> ArmRig {
            var l1: Float = 0.28
            var l2: Float = 0.28
            var restPaw = SIMD3<Float>(side * 0.22, 0.06, 0.44)
            var soleOffset: Float = 0.065
            if let ua, let fa, let pw {
                l1 = max(0.05, simd_distance(ua.restWorldPos, fa.restWorldPos))
                l2 = max(0.05, simd_distance(fa.restWorldPos, pw.restWorldPos))
                restPaw = pw.restWorldPos
                soleOffset = min(0.086, max(0.03, pw.restWorldPos.y - 0.002))
            } else if let ua, let fa {
                l1 = max(0.05, simd_distance(ua.restWorldPos, fa.restWorldPos))
                l2 = l1 * 0.9
            }
            return ArmRig(side: side, shoulder: sh, upperArm: ua, foreArm: fa, paw: pw,
                          l1: l1, l2: l2, restPawWorld: restPaw, pawSoleOffset: soleOffset, pawPadCenterZ: 0.065)
        }

        armScreenLeft = buildArm(
            side: -1,
            sh: snap("shoulderR", "shoulder_R", "ShoulderR", "shoulder.R"),
            ua: snap("upperArmR", "upper_arm_R", "UpperArmR", "upperArm.R"),
            fa: snap("foreArmR", "fore_arm_R", "ForeArmR", "foreArm.R"),
            pw: snap("pawR", "paw_R", "PawR", "paw.R")
        )
        armScreenRight = buildArm(
            side: 1,
            sh: snap("shoulderL", "shoulder_L", "ShoulderL", "shoulder.L"),
            ua: snap("upperArmL", "upper_arm_L", "UpperArmL", "upperArm.L"),
            fa: snap("foreArmL", "fore_arm_L", "ForeArmL", "foreArm.L"),
            pw: snap("pawL", "paw_L", "PawL", "paw.L")
        )

        let cands: [NodeSnapshot?] = [
            pelvis, spine, chest, neck, head,
            earR, earL, tail1, tail2, tail3,
            hindR, hindL,
            eyeR, eyeL, lidR, lidL, browR, browL,
            nose, mouth, collar, bell, yawnMesh, tongueMesh, pantMesh, sweatMesh,
            armScreenLeft.shoulder, armScreenLeft.upperArm, armScreenLeft.foreArm, armScreenLeft.paw,
            armScreenRight.shoulder, armScreenRight.upperArm, armScreenRight.foreArm, armScreenRight.paw,
        ]
        allSnapshots = cands.compactMap { $0 }

        // Temper mark local position relative to head
        if let head, let browR {
            let worldTarget = SIMD4<Float>(
                browR.restWorldPos.x - 0.15,
                browR.restWorldPos.y + 0.16,
                browR.restWorldPos.z + 0.02,
                1
            )
            let local = wm[head.index].inverse * worldTarget
            temperMarkLocalPos = SIMD3<Float>(local.x, local.y, local.z)
        }

        // Hide expression meshes at rest
        if let s = lidR { nodeVisible[s.index] = false }
        if let s = lidL { nodeVisible[s.index] = false }
        if let s = yawnMesh { nodeVisible[s.index] = false }
        if let s = tongueMesh { nodeVisible[s.index] = false }
        if let s = pantMesh { nodeVisible[s.index] = false }
        if let s = pantTongue { nodeVisible[s.index] = false }
        if let s = sweatMesh { nodeVisible[s.index] = false }

        _ = findIdx // silence unused warning
        updateSkinMatrices()
    }

    // MARK: - Math Helpers

    @inline(__always)
    private func clampf(_ v: Float, _ lo: Float, _ hi: Float) -> Float {
        min(hi, max(lo, v))
    }

    @inline(__always)
    private func smoothstepf(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = clampf((x - a) / (b - a), 0, 1)
        return t * t * (3 - 2 * t)
    }

    @inline(__always)
    private func eulerYXZ(_ pitchX: Float, _ yawY: Float, _ rollZ: Float) -> simd_quatf {
        // Matches Three.js Euler(x, y, z, 'YXZ'): q = qY * qX * qZ
        let qY = simd_quatf(angle: yawY, axis: SIMD3<Float>(0, 1, 0))
        let qX = simd_quatf(angle: pitchX, axis: SIMD3<Float>(1, 0, 0))
        let qZ = simd_quatf(angle: rollZ, axis: SIMD3<Float>(0, 0, 1))
        return qY * qX * qZ
    }

    @inline(__always)
    private func quatFromUnitVectors(_ from: SIMD3<Float>, _ to: SIMD3<Float>) -> simd_quatf {
        let r = simd_dot(from, to) + 1.0
        if r < 1e-6 {
            let axis = abs(from.x) > abs(from.z)
                ? SIMD3<Float>(-from.y, from.x, 0)
                : SIMD3<Float>(0, -from.z, from.y)
            return simd_normalize(simd_quatf(ix: axis.x, iy: axis.y, iz: axis.z, r: 0))
        }
        let c = simd_cross(from, to)
        return simd_normalize(simd_quatf(ix: c.x, iy: c.y, iz: c.z, r: r))
    }

    @inline(__always)
    private func rotateWorldDelta(_ snap: NodeSnapshot?, _ pitchX: Float, _ yawY: Float, _ rollZ: Float) {
        guard let snap else { return }
        let q0 = eulerYXZ(pitchX, yawY, rollZ)
        localRotations[snap.index] = snap.parentRestWorldQuatInv * q0 * snap.parentRestWorldQuat * snap.restQuat
    }

    @inline(__always)
    private func translateWorldDelta(_ snap: NodeSnapshot?, _ dx: Float, _ dy: Float, _ dz: Float) {
        guard let snap else { return }
        let v = snap.parentRestWorldQuatInv.act(SIMD3<Float>(dx, dy, dz))
        let ps = snap.parentRestWorldScale
        localPositions[snap.index] = SIMD3<Float>(
            snap.restPos.x + v.x / (ps.x == 0 ? 1 : ps.x),
            snap.restPos.y + v.y / (ps.y == 0 ? 1 : ps.y),
            snap.restPos.z + v.z / (ps.z == 0 ? 1 : ps.z)
        )
    }

    @inline(__always)
    private func applyWorldDeltaToCurrent(_ nodeIndex: Int, _ qWorld: simd_quatf) {
        let pIdx = asset.nodes[nodeIndex].parentIndex
        guard pIdx >= 0 else { return }
        let qParent = worldQuaternions[pIdx]
        let qCur = worldQuaternions[nodeIndex]
        localRotations[nodeIndex] = qParent.inverse * qWorld * qCur
    }

    @inline(__always)
    private func setMorph(_ snap: NodeSnapshot?, _ name: String, _ weight: Float) {
        guard let snap, let map = morphTargetMaps[snap.index], let slot = map[name] else { return }
        morphWeights[snap.index][slot] = weight
    }

    @inline(__always)
    private func worldPos(_ idx: Int) -> SIMD3<Float> {
        let c = worldMatrices[idx].columns.3
        return SIMD3<Float>(c.x, c.y, c.z)
    }

    func updateWorldMatrices() {
        for idx in asset.topologicalOrder {
            let pIdx = asset.nodes[idx].parentIndex
            let localM = simd_float4x4.trs(
                translation: localPositions[idx],
                rotation: localRotations[idx],
                scale: localScales[idx]
            )
            if pIdx >= 0 {
                worldMatrices[idx] = worldMatrices[pIdx] * localM
                worldQuaternions[idx] = simd_normalize(worldQuaternions[pIdx] * localRotations[idx])
            } else {
                worldMatrices[idx] = localM
                worldQuaternions[idx] = localRotations[idx]
            }
        }
    }

    private func updateSubtree(_ startIdx: Int) {
        let pIdx = asset.nodes[startIdx].parentIndex
        let localM = simd_float4x4.trs(
            translation: localPositions[startIdx],
            rotation: localRotations[startIdx],
            scale: localScales[startIdx]
        )
        if pIdx >= 0 {
            worldMatrices[startIdx] = worldMatrices[pIdx] * localM
            worldQuaternions[startIdx] = simd_normalize(worldQuaternions[pIdx] * localRotations[startIdx])
        } else {
            worldMatrices[startIdx] = localM
            worldQuaternions[startIdx] = localRotations[startIdx]
        }
        for c in asset.nodes[startIdx].children {
            updateSubtree(c)
        }
    }

    private func updateSkinMatrices() {
        let joints = asset.jointNodeIndices
        let ibms = asset.inverseBindMatrices
        for i in 0 ..< joints.count {
            skinMatrices[i] = worldMatrices[joints[i]] * ibms[i]
        }
    }

    private func resetToRest() {
        for s in allSnapshots {
            localPositions[s.index] = s.restPos
            localRotations[s.index] = s.restQuat
            localScales[s.index] = s.restScale
        }
        updateWorldMatrices()
    }

    // MARK: - 2-Bone Analytical Foreleg IK (1:1 port of solveForelegIK)

    private func solveForelegIK(_ arm: ArmRig, targetWorld: SIMD3<Float>, opts: ShibaPawOpts) {
        guard let upperArm = arm.upperArm, let foreArm = arm.foreArm, let paw = arm.paw else { return }

        let side = arm.side
        let lift = opts.lift
        let contact = opts.contact
        let reachWeight = opts.reachWeight
        let wristYaw = opts.wristYaw

        // 1. Subtle scapula glide locked inside ribcage
        if let shoulder = arm.shoulder {
            localPositions[shoulder.index] = shoulder.restPos
            localRotations[shoulder.index] = shoulder.restQuat
            updateSubtree(shoulder.index)

            let dx = targetWorld.x - arm.restPawWorld.x
            let dz = targetWorld.z - arm.restPawWorld.z
            let reachDist = hypot(dx, dz)
            let glideGain = smoothstepf(0.04, 0.72, reachDist) * smoothstepf(0.0, 0.6, reachWeight)
            let supportTuck = (1 - smoothstepf(0.05, 0.45, reachWeight)) * opts.torsoHunch
            let gx = clampf(dx * 0.055 * glideGain, -0.032, 0.032)
            let gz = clampf(dz * 0.068 * glideGain - supportTuck * 0.022, -0.025, 0.045)
            let gy = clampf(-reachDist * 0.028 * glideGain - supportTuck * 0.024 + lift * 0.006, -0.032, 0.008)
            translateWorldDelta(shoulder, gx, gy, gz)
            updateSubtree(shoulder.index)
        }

        // 2. Clean rest local rotations
        localRotations[upperArm.index] = upperArm.restQuat
        localRotations[foreArm.index] = foreArm.restQuat
        localRotations[paw.index] = paw.restQuat
        updateSubtree(upperArm.index)

        let A = worldPos(upperArm.index)
        var B = worldPos(foreArm.index)
        var C = worldPos(paw.index)

        let l1 = arm.l1
        let l2 = arm.l2
        let totalLen = l1 + l2

        // 3. Ground-plane-preserving reach cap
        var toTarget = targetWorld - A
        let rawDist = simd_length(toTarget)
        let minDist = max(0.06, abs(l1 - l2) + 0.025)
        let softStart = totalLen * 0.93
        let softMax = totalLen * 0.992

        if rawDist > softStart {
            let span = max(0.008, softMax - softStart)
            let clampedDist = min(softMax, softStart + span * (1 - exp(-(rawDist - softStart) / span)))
            let dy = toTarget.y
            if abs(dy) < clampedDist * 0.96 {
                let maxHoriz = sqrt(max(1e-5, clampedDist * clampedDist - dy * dy))
                let curHoriz = hypot(toTarget.x, toTarget.z)
                if curHoriz > maxHoriz {
                    let s = maxHoriz / curHoriz
                    toTarget.x *= s
                    toTarget.z *= s
                }
            } else {
                toTarget *= clampedDist / max(1e-5, rawDist)
            }
        }

        let effDist = simd_length(toTarget)
        let D = clampf(effDist, minDist, softMax)
        let u = effDist > 1e-5 ? (toTarget / effDist) : SIMD3<Float>(0, -1, 0)

        // 4. C1-continuous Shiba elbow pole
        let reachBlend = smoothstepf(0.05, 0.50, reachWeight)
        let elbowOut = 0.32 + (0.18 + opts.elbowOut * 0.12 - 0.32) * reachBlend
        let elbowDown = -0.34 + (-0.22 - (-0.34)) * reachBlend
        var pole = simd_normalize(SIMD3<Float>(side * elbowOut, elbowDown, -1.0))
        pole -= u * simd_dot(pole, u)
        if simd_length_squared(pole) < 1e-5 {
            pole = SIMD3<Float>(side * 0.5, 0, -1) - u * (side * 0.5 * u.x - u.z)
        }
        pole = simd_normalize(pole)

        // 5. Law of cosines
        let cosAlpha = clampf((l1 * l1 + D * D - l2 * l2) / (2 * l1 * D), -1, 1)
        let sinAlpha = sqrt(max(0, 1 - cosAlpha * cosAlpha))
        let E = A + u * (l1 * cosAlpha) + pole * (l1 * sinAlpha)

        // 6. Rotate upperArm
        let curUpperDir = simd_normalize(B - A)
        let desUpperDir = simd_normalize(E - A)
        let qUpper = quatFromUnitVectors(curUpperDir, desUpperDir)
        applyWorldDeltaToCurrent(upperArm.index, qUpper)
        updateSubtree(upperArm.index)

        // 7. Rotate foreArm
        B = worldPos(foreArm.index)
        C = worldPos(paw.index)
        let W = A + u * D
        let curFore = C - B
        let desFore = W - B
        if simd_length_squared(curFore) > 1e-6 && simd_length_squared(desFore) > 1e-6 {
            let qFore = quatFromUnitVectors(simd_normalize(curFore), simd_normalize(desFore))
            applyWorldDeltaToCurrent(foreArm.index, qFore)
            updateSubtree(foreArm.index)
        }

        // 8. Wrist / paw orientation
        let pawParentIdx = asset.nodes[paw.index].parentIndex
        if pawParentIdx >= 0 {
            let qParent = worldQuaternions[pawParentIdx]
            let flexPitch = clampf(lift, 0, 1) * 0.28 * (1 - contact * 0.7)
            let safeYaw = clampf(wristYaw, -0.28, 0.28)
            let qDesired = eulerYXZ(flexPitch, safeYaw, 0) * paw.restWorldQuat
            let qCur = worldQuaternions[paw.index]
            let levelBlend = clampf(0.65 + 0.35 * contact, 0, 1)
            let qBlended = simd_slerp(qCur, qDesired, levelBlend)
            localRotations[paw.index] = qParent.inverse * qBlended
            updateSubtree(paw.index)
        }
    }

    // MARK: - Full Pose Application (1:1 port of applyPose)

    func applyPose(_ pose: ShibaPose) {
        resetToRest()

        let shift = pose.shift
        let hunch = pose.hunch
        let squash = pose.squash
        let breathe = pose.breathe

        // 2. Pelvis
        var pelvisPitch: Float = 0
        var pelvisYaw: Float = 0
        if let pelvis {
            pelvisPitch = clampf(hunch * 0.04, -0.02, 0.05)
            pelvisYaw = clampf(shift * 0.05, -0.05, 0.05)
            rotateWorldDelta(pelvis, pelvisPitch, pelvisYaw, 0)
            translateWorldDelta(pelvis, shift * 0.02, 0, clampf(hunch * 0.03, -0.01, 0.04))
        }

        // Hind legs pinned on y = 0
        rotateWorldDelta(hindR, -pelvisPitch, -pelvisYaw * 0.6, 0)
        rotateWorldDelta(hindL, -pelvisPitch, -pelvisYaw * 0.6, 0)

        // 3. Spine + Chest
        var spinePitch: Float = 0
        var spineYaw: Float = 0
        var spineRoll: Float = 0
        if let spine {
            spinePitch = clampf(hunch * 0.38 + squash * 0.14, -0.08, 0.42)
            spineYaw = clampf(shift * 0.34, -0.32, 0.32)
            spineRoll = clampf(-shift * 0.14, -0.15, 0.15)
            rotateWorldDelta(spine, spinePitch, spineYaw, spineRoll)
            translateWorldDelta(spine, shift * 0.22, -squash * 0.055 + breathe * 0.010, hunch * 0.16)
        }

        var chestPitch: Float = 0
        var chestYaw: Float = 0
        var chestRoll: Float = 0
        if let chest {
            chestPitch = clampf(hunch * 0.24 + squash * 0.10, -0.06, 0.26)
            chestYaw = clampf(shift * 0.24, -0.24, 0.24)
            chestRoll = clampf(-shift * 0.08, -0.10, 0.10)
            rotateWorldDelta(chest, chestPitch, chestYaw, chestRoll)
            translateWorldDelta(chest, shift * 0.12, -squash * 0.03, hunch * 0.10)
            let bs = 1 + breathe * 0.014
            localScales[chest.index] = SIMD3<Float>(
                chest.restScale.x * bs,
                chest.restScale.y * (1 + breathe * 0.008 - squash * 0.025),
                chest.restScale.z * bs
            )
        }

        // 4. Neck + Head
        let torsoPitch = pelvisPitch + spinePitch + chestPitch
        let torsoYaw = pelvisYaw + spineYaw + chestYaw
        let torsoRoll = spineRoll + chestRoll

        rotateWorldDelta(
            neck,
            -torsoPitch * 0.45 + pose.headPitch * 0.30,
            -torsoYaw * 0.35 + pose.headYaw * 0.30,
            -torsoRoll * 0.45 + pose.headRoll * 0.25
        )

        updateWorldMatrices()

        if let head {
            let pIdx = asset.nodes[head.index].parentIndex
            let qParent = pIdx >= 0 ? worldQuaternions[pIdx] : simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
            let qDesired = eulerYXZ(pose.headPitch, pose.headYaw, pose.headRoll) * head.restWorldQuat
            localRotations[head.index] = qParent.inverse * qDesired
        }

        // Temper mark
        let anger = clampf(pose.angerShow, 0, 1)
        temperMarkVisible = anger > 0.015
        if temperMarkVisible {
            temperMarkScale = 0.21 * (0.66 + 0.34 * anger)
            temperMarkOpacity = anger
        }

        // 5. Ears
        rotateWorldDelta(earR, -pose.earPerk * 0.12 + pose.earTwitchL * 0.18, 0, pose.earPerk * 0.14 - pose.earTwitchL * 0.28)
        rotateWorldDelta(earL, -pose.earPerk * 0.12 + pose.earTwitchR * 0.18, 0, -pose.earPerk * 0.14 + pose.earTwitchR * 0.28)

        // 5b. Gold bell
        if let bell {
            rotateWorldDelta(bell, clampf(pose.bellPitch, -0.32, 0.08), 0, clampf(pose.bellRoll, -0.36, 0.36))
        }

        // 6. Tail
        rotateWorldDelta(tail1, -pose.tailLift * 0.14, pose.tailWag1 * 0.30, pose.tailWag1 * 0.18)
        rotateWorldDelta(tail2, -pose.tailLift * 0.10, pose.tailWag2 * 0.38, pose.tailWag2 * 0.24)
        rotateWorldDelta(tail3, -pose.tailLift * 0.08, pose.tailWag3 * 0.46, pose.tailWag3 * 0.30)

        // 7. Face drivers
        let gazeX = clampf(pose.gazeX, -1, 1)
        let gazeY = clampf(pose.gazeY, -1, 1)
        let blink = clampf(pose.blink, 0, 1)
        let browRaise = clampf(pose.browRaise, -1, 1)
        let browTilt = clampf(pose.browTilt, -1, 1)
        let yawnOpen = clampf(pose.yawnOpen, 0, 1)
        let tongueOut = clampf(pose.tongueOut, 0, 1)
        let pantOpen = clampf(pose.pantOpen, 0, 1)
        let pantBounce = clampf(pose.pantBounce, -1, 1)
        let sweatShow = clampf(pose.sweatShow, 0, 1)
        let sweatDrop = clampf(pose.sweatDrop, 0, 1)

        let eyesClosed = blink > 0.48
        let eyeSquashY = eyesClosed ? 0.08 : clampf(1 - blink * 0.85, 0.12, 1)
        let eyeShiftX = gazeX * 0.022
        let eyeShiftY = -gazeY * 0.017

        func applyEye(_ eye: NodeSnapshot?, _ lid: NodeSnapshot?) {
            guard let eye else { return }
            nodeVisible[eye.index] = !(eyesClosed && lid != nil)
            let dz: Float = if let slope = eye.gazeSlope { slope.x * eyeShiftX + slope.y * eyeShiftY } else { 0 }
            translateWorldDelta(eye, eyeShiftX, eyeShiftY, dz)
            localScales[eye.index] = SIMD3<Float>(eye.restScale.x, eye.restScale.y * eyeSquashY, eye.restScale.z)
        }
        applyEye(eyeR, lidR)
        applyEye(eyeL, lidL)
        if let lidR { nodeVisible[lidR.index] = eyesClosed }
        if let lidL { nodeVisible[lidL.index] = eyesClosed }

        if let pantTongue, let pantMesh, let tongueMesh, let jawSkin {
            let yawn = yawnOpen
            let pant = min(1 - yawn, pantOpen) * (0.91 + 0.09 * pantBounce)
            let lick = min(1 - yawn - pant, tongueOut)
            let open = max(pant, yawn)
            nodeVisible[pantMesh.index] = open > 0.025
            nodeVisible[pantTongue.index] = open > 0.08
            nodeVisible[tongueMesh.index] = lick > 0.06
            let yawnHalf = 2 * min(yawn, 1 - yawn)
            let yawnFull = max(0, 2 * yawn - 1)
            let pantShare = 1 - yawnHalf - yawnFull
            let pantHalf = 2 * min(pant, 1 - pant) * pantShare
            let pantFull = max(0, 2 * pant - 1) * pantShare
            setMorph(jawSkin, "jawOpen", 0.62 * (0.5 * pantHalf + pantFull) + yawn)
            setMorph(pantMesh, "pantHalf", pantHalf)
            setMorph(pantMesh, "pantFull", pantFull)
            setMorph(pantMesh, "yawnHalf", yawnHalf)
            setMorph(pantMesh, "yawnFull", yawnFull)
            setMorph(pantTongue, "tucked", max(0, 1 - pantHalf - pantFull - yawnHalf - yawnFull))
            setMorph(pantTongue, "pantHalf", pantHalf)
            setMorph(pantTongue, "yawnHalf", yawnHalf)
            setMorph(pantTongue, "yawnFull", yawnFull)
            setMorph(tongueMesh, "tucked", max(0, 1 - 2 * lick))
            setMorph(tongueMesh, "lickHalf", 2 * min(lick, 1 - lick))
        }

        // Sweat drop
        if let sweatMesh {
            let showSweat = sweatShow > 0.03
            nodeVisible[sweatMesh.index] = showSweat
            if showSweat {
                let sc = (0.62 + 0.38 * sweatShow) * (1 + 0.05 * pantBounce)
                localScales[sweatMesh.index] = sweatMesh.restScale * sc
                translateWorldDelta(sweatMesh, 0, -sweatDrop * 0.045, 0)
            }
        }

        // Eyebrows
        let browY = (browRaise * 0.020) - (blink * 0.011) - (gazeY * 0.008)
        let browX = gazeX * 0.010
        if let browR {
            translateWorldDelta(browR, browX, browY, 0)
            rotateWorldDelta(browR, 0, 0, browTilt * 0.16 + browRaise * 0.08)
        }
        if let browL {
            translateWorldDelta(browL, browX, browY, 0)
            rotateWorldDelta(browL, 0, 0, -browTilt * 0.16 - browRaise * 0.08)
        }

        // Update world matrices after spine/head before solving foreleg IK
        updateWorldMatrices()

        // 8. Foreleg 2-bone IK + Foot pinning
        var leftOpts = pose.pawLeftOpts
        leftOpts.torsoHunch = hunch
        var rightOpts = pose.pawRightOpts
        rightOpts.torsoHunch = hunch

        solveForelegIK(armScreenLeft, targetWorld: pose.pawLeftTarget, opts: leftOpts)
        solveForelegIK(armScreenRight, targetWorld: pose.pawRightTarget, opts: rightOpts)

        updateWorldMatrices()
        updateSkinMatrices()

        if temperMarkVisible, let head {
            let w = worldMatrices[head.index] * SIMD4<Float>(temperMarkLocalPos, 1)
            temperMarkWorldPos = SIMD3<Float>(w.x, w.y, w.z)
        }
    }
}
