import Foundation
import simd

// MARK: - Sub-stepped Damped Harmonic Springs (zero-allocation value types)

struct SpringScalar {
    var x: Float
    var v: Float = 0
    var hz: Float
    var damping: Float

    init(_ x: Float = 0, hz: Float = 2, damping: Float = 0.7) {
        self.x = x
        self.hz = hz
        self.damping = damping
    }

    @discardableResult
    mutating func step(_ target: Float, dt: Float) -> Float {
        guard dt > 0 else { return x }
        let w = 2 * Float.pi * hz
        let w2 = w * w
        let dw = 2 * damping * w
        let n = max(1, Int(ceil(dt * 240)))
        let h = dt / Float(n)
        for _ in 0 ..< n {
            v += (w2 * (target - x) - dw * v) * h
            x += v * h
        }
        return x
    }

    mutating func kick(_ dv: Float) { v += dv }
    mutating func set(_ value: Float) { x = value; v = 0 }

    func isSettled(_ target: Float, posEps: Float = 0.0025, velEps: Float = 0.008) -> Bool {
        abs(x - target) < posEps && abs(v) < velEps
    }
}

struct SpringVec3 {
    var x: SIMD3<Float>
    var v: SIMD3<Float> = .zero
    var hz: Float
    var damping: Float

    init(_ x: SIMD3<Float>, hz: Float = 3.6, damping: Float = 0.78) {
        self.x = x
        self.hz = hz
        self.damping = damping
    }

    @discardableResult
    mutating func step(_ target: SIMD3<Float>, dt: Float) -> SIMD3<Float> {
        guard dt > 0 else { return x }
        let w = 2 * Float.pi * hz
        let w2 = w * w
        let dw = 2 * damping * w
        let n = max(1, Int(ceil(dt * 240)))
        let h = dt / Float(n)
        for _ in 0 ..< n {
            v += (w2 * (target - x) - dw * v) * h
            x += v * h
        }
        return x
    }

    mutating func set(_ value: SIMD3<Float>) { x = value; v = .zero }

    func isSettled(_ target: SIMD3<Float>, posEps: Float = 0.0025, velEps: Float = 0.008) -> Bool {
        simd_distance(x, target) < posEps && simd_length(v) < velEps
    }
}

// MARK: - ShibaMotionEngine (1:1 port of motion.js)

final class ShibaMotionEngine {
    enum IdleActionKind: String, CaseIterable {
        case tailWag, yawn, noseLick, earFlick, catchBreath
        static let randomPool: [IdleActionKind] = [.tailWag, .yawn, .noseLick, .earFlick]
        var duration: Float {
            switch self {
            case .tailWag: 2.0
            case .yawn: 2.3
            case .noseLick: 2.0
            case .earFlick: 1.15
            case .catchBreath: 1.5
            }
        }
    }

    private struct PawState {
        let isScreenLeft: Bool
        let side: Float
        var rest: SIMD3<Float>
        var soleOffset: Float = 0.083
        var padCenterZ: Float = 0.065
        var pos: SIMD3<Float>
        var from: SIMD3<Float>
        var last: SIMD3<Float>
        var spring: SpringVec3
        var keyArrayIndex: Int? = nil
        var t0: Float = -100
        var dur: Float = 0.065
        var down: Bool = false
        var autoReleaseAt: Float = -1
        var isSpaceStrike: Bool = false
        var liftGain: Float = 1.0
        var curLift: Float = 0
        var curContact: Float = 1
        var wristYaw: Float = 0
        var onTrackpad: Bool = false

        init(isScreenLeft: Bool) {
            self.isScreenLeft = isScreenLeft
            let s: Float = isScreenLeft ? -1 : 1
            self.side = s
            let r = SIMD3<Float>(s * 0.22, 0.06, 0.44)
            self.rest = r
            self.pos = r
            self.from = r
            self.last = r
            self.spring = SpringVec3(r, hz: 3.6, damping: 0.78)
        }
    }

    private struct IdleAct {
        let kind: IdleActionKind
        let t0: Float
        let dur: Float
        let side: Float
    }

    private struct EarTwitch {
        let side: Float
        let t0: Float
        let dur: Float
        let amp: Float
    }

    // Layered follow-through springs
    private var gazeX = SpringScalar(0, hz: 7.0, damping: 0.90)
    private var gazeY = SpringScalar(0, hz: 7.0, damping: 0.90)
    private var yaw = SpringScalar(0, hz: 2.8, damping: 0.72)
    private var pitch = SpringScalar(-0.05, hz: 2.6, damping: 0.70)
    private var roll = SpringScalar(0, hz: 2.3, damping: 0.65)
    private var shift = SpringScalar(0, hz: 2.3, damping: 0.76)
    private var hunch = SpringScalar(0, hz: 2.2, damping: 0.78)
    private var squash = SpringScalar(0, hz: 2.4, damping: 0.58)
    private var ears = SpringScalar(0.1, hz: 5.0, damping: 0.42)
    private var browRaise = SpringScalar(0.08, hz: 4.5, damping: 0.75)
    private var browTilt = SpringScalar(0, hz: 4.5, damping: 0.75)
    private var tailWag = SpringScalar(0, hz: 2.8, damping: 0.52)
    private var tailLift = SpringScalar(0.05, hz: 2.2, damping: 0.65)
    private var bellRoll = SpringScalar(0, hz: 4.4, damping: 0.36)
    private var bellPitch = SpringScalar(0, hz: 4.6, damping: 0.42)

    private var pawLeft = PawState(isScreenLeft: true)
    private var pawRight = PawState(isScreenLeft: false)

    // Simulation state
    private(set) var t: Float = 0
    private var lastInput: Float = 0
    private var lastKey: Float = -100
    private var lastTrackpad: Float = -100
    private var lastPointer: Float = -100
    private var trackpadGlideUntil: Float = -100
    private var trackpadClickDip: Float = 0
    private var busyUntil: Float = 3.0
    private(set) var reduceMotion: Bool = false

    private var trackpadDown: Bool = false
    private var trackpadAutoReleaseAt: Float = -1
    private var pointerDX: Float = 0
    private var pointerDY: Float = 0

    // Excitement & fatigue
    private var strokes: [Double] = []
    private var fatigueStrokes: [Double] = []
    private(set) var excite: Float = 0
    private(set) var fatigue: Float = 0
    private(set) var pantLevel: Float = 0
    private var pantPhase: Float = 0
    private var overworkTime: Float = 0
    private var grumpyStart: Double? = nil
    private var lastEffortUpdate: Double? = nil
    private var tailPhase: Float = 0

    // Idle micro-animations
    private var nextBlink: Float = 3.2
    private var blinkStart: Float = -100
    private let blinkDur: Float = 0.18
    private var idleAct: IdleAct? = nil
    private var idleChoices: [IdleActionKind] = []
    private var lastIdleKind: IdleActionKind? = nil
    private var earListenL: Float = 0
    private var earListenR: Float = 0
    private var yawnFade: Float = 0
    private var tongueFade: Float = 0
    private var tongueWipeHold: Float = 0
    private var nextEarTwitch: Float = 4.0
    private var earTwitch: EarTwitch? = nil

    private let inputClock: () -> Double
    private weak var boundRig: ShibaIKRig?
    private weak var boundDesk: CompanionDeskMesh?

    private(set) var lastPose = ShibaPose()

    private static let noseLicks: [(start: Float, duration: Float, squint: Float)] = [
        (0.05, 0.48, 0.52),
        (0.64, 0.44, 0.22),
        (1.28, 0.60, 0.34),
    ]

    init(inputClock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.inputClock = inputClock
    }

    func attach(rig: ShibaIKRig, desk: CompanionDeskMesh) {
        self.boundRig = rig
        self.boundDesk = desk

        pawLeft.rest = rig.armScreenLeft.restPawWorld
        pawLeft.soleOffset = rig.armScreenLeft.pawSoleOffset
        pawLeft.padCenterZ = rig.armScreenLeft.pawPadCenterZ
        pawLeft.pos = pawLeft.rest; pawLeft.from = pawLeft.rest; pawLeft.last = pawLeft.rest
        pawLeft.spring.set(pawLeft.rest)

        pawRight.rest = rig.armScreenRight.restPawWorld
        pawRight.soleOffset = rig.armScreenRight.pawSoleOffset
        pawRight.padCenterZ = rig.armScreenRight.pawPadCenterZ
        pawRight.pos = pawRight.rest; pawRight.from = pawRight.rest; pawRight.last = pawRight.rest
        pawRight.spring.set(pawRight.rest)

        wake(hold: 1.5)
    }

    func wake(hold: Float = 3.0) {
        lastInput = t
        busyUntil = max(busyUntil, t + hold)
    }

    func setReduceMotion(_ flag: Bool) {
        reduceMotion = flag
        if flag {
            idleAct = nil
            earTwitch = nil
            earListenL = 0; earListenR = 0
            fatigueStrokes.removeAll(keepingCapacity: true)
            fatigue = 0; pantLevel = 0; overworkTime = 0
            grumpyStart = nil
        }
        wake(hold: 0.5)
    }

    // MARK: - Input Commands

    func pressKey(_ keyIndex: Int, down: Bool? = nil) {
        guard let desk = boundDesk, let arrIdx = desk.resolveKeyIndex(keyIndex) else { return }
        let isTapImpulse = (down == nil)
        let pressed = isTapImpulse ? true : down!

        if !pressed {
            desk.pressKey(arrayIndex: arrIdx, down: false)
            if pawLeft.keyArrayIndex == arrIdx { pawLeft.down = false; pawLeft.autoReleaseAt = -1 }
            if pawRight.keyArrayIndex == arrIdx { pawRight.down = false; pawRight.autoReleaseAt = -1 }
            wake(hold: 2.2)
            return
        }

        idleAct = nil
        let keyObj = desk.keys[arrIdx]
        let posWorld = desk.keyTopWorld(arrayIndex: arrIdx)
        let deskCenterX = CompanionDeskMesh.keyboardPos.x

        let useLeft: Bool
        if trackpadDown {
            useLeft = false
        } else if keyObj.isSpace {
            useLeft = pawLeft.t0 <= pawRight.t0
        } else if posWorld.x < deskCenterX - 0.03 {
            useLeft = true
        } else if posWorld.x > deskCenterX + 0.03 {
            useLeft = false
        } else {
            useLeft = pawLeft.t0 <= pawRight.t0
        }

        if useLeft { trackpadGlideUntil = -100 }
        wake(hold: 3.0)

        func strike(_ paw: inout PawState) {
            let contact = keyContactPos(arrIdx, paw: paw)
            let isSpace = keyObj.isSpace
            let fromRest = simd_distance(paw.pos, paw.rest) < 0.14
            paw.from = paw.pos
            paw.keyArrayIndex = arrIdx
            paw.t0 = t
            paw.isSpaceStrike = isSpace
            let dist = simd_distance(paw.pos, contact)
            if isSpace {
                paw.dur = clampf(dist * 0.11 + 0.055, 0.095, 0.118)
                paw.autoReleaseAt = isTapImpulse ? t + paw.dur + 0.13 : -1
                paw.liftGain = 1.25
            } else if fromRest && dist < 0.45 {
                paw.dur = clampf(dist * 0.085 + 0.032, 0.068, 0.088)
                paw.autoReleaseAt = isTapImpulse ? t + paw.dur + 0.095 : -1
                paw.liftGain = mixf(0.95, 1.18, Float.random(in: 0 ... 1))
            } else {
                paw.dur = clampf(dist * 0.072, 0.042, 0.075)
                paw.autoReleaseAt = isTapImpulse ? t + paw.dur + 0.085 : -1
                paw.liftGain = mixf(0.85, 1.18, Float.random(in: 0 ... 1))
            }
            paw.down = true

            if !reduceMotion {
                let reachZ = clampf((contact.z - paw.rest.z) / 0.85, 0, 1)
                let reachX = clampf((contact.x - paw.rest.x) / 0.85, -1, 1)
                let kickScale: Float = isSpace ? 0.68 : 1.0
                squash.kick(0.32 * kickScale)
                pitch.kick(mixf(0.48, 0.82, Float.random(in: 0 ... 1)) * kickScale)
                hunch.kick(reachZ * 0.62 * kickScale)
                shift.kick(reachX * 0.38 * kickScale)
                ears.kick(0.24 * kickScale)
                tailWag.kick(paw.side * 0.35 * kickScale)
                bellRoll.kick(-paw.side * mixf(0.85, 1.45, Float.random(in: 0 ... 1)) * kickScale)
                bellPitch.kick(-mixf(0.70, 1.15, Float.random(in: 0 ... 1)) * kickScale)
            }
        }

        if useLeft { strike(&pawLeft) } else { strike(&pawRight) }
        desk.pressKey(arrayIndex: arrIdx, down: true)

        lastKey = t
        let when = inputClock()
        strokes.append(when)
        if !reduceMotion { fatigueStrokes.append(when) }
    }

    func setTrackpad(down: Bool? = nil) {
        let isTapImpulse = (down == nil)
        let active = isTapImpulse ? true : down!

        idleAct = nil
        trackpadDown = active
        trackpadAutoReleaseAt = isTapImpulse ? t + 0.22 : -1
        if active {
            lastTrackpad = t
            trackpadGlideUntil = max(trackpadGlideUntil, t + 1.0)
            trackpadClickDip = 1.0
            if !reduceMotion {
                squash.kick(0.20)
                ears.kick(0.20)
            }
        }
        boundDesk?.setTrackpadDown(active)
        wake(hold: 3.0)
    }

    func setPointer(dx: Float, dy: Float) {
        let ndx = clampf(dx, -1, 1)
        let ndy = clampf(dy, -1, 1)
        let moved = hypot(ndx - pointerDX, ndy - pointerDY)
        pointerDX = ndx
        pointerDY = ndy
        if moved > 0.008 {
            idleAct = nil
            lastPointer = t
            let leftMidKey = pawLeft.down || (t - pawLeft.t0 < 0.22)
            if !leftMidKey {
                trackpadGlideUntil = t + 1.2
            }
            wake(hold: 2.8)
        }
    }

    func triggerBlink() {
        blinkStart = t
        nextBlink = t + mixf(3.4, 6.2, Float.random(in: 0 ... 1))
        busyUntil = max(busyUntil, t + 0.35)
    }

    func triggerIdleAction(_ kind: IdleActionKind? = nil) {
        guard !reduceMotion else { return }
        if kind == nil && pantLevel > 0.15 { return }
        let picked: IdleActionKind
        if let kind {
            picked = kind
        } else {
            if idleChoices.isEmpty { idleChoices = IdleActionKind.randomPool }
            let filtered = idleChoices.filter { $0 != lastIdleKind }
            picked = filtered.randomElement() ?? idleChoices[0]
            if let idx = idleChoices.firstIndex(of: picked) { idleChoices.remove(at: idx) }
        }
        lastIdleKind = picked
        if picked == .yawn || picked == .noseLick {
            pantLevel = 0
            fatigue = min(fatigue, 0.4)
        }
        let dur = picked.duration
        idleAct = IdleAct(kind: picked, t0: t, dur: dur, side: Bool.random() ? -1 : 1)
        busyUntil = max(busyUntil, t + dur + 0.45)
    }

    // MARK: - Per-Frame Simulation Step

    @discardableResult
    func step(dt: Float) -> ShibaPose {
        let clampedDt = clampf(dt, 0, 0.1)
        t += clampedDt

        // Auto-release tap-mode trackpad
        if trackpadDown && trackpadAutoReleaseAt > 0 && t >= trackpadAutoReleaseAt {
            trackpadDown = false
            trackpadAutoReleaseAt = -1
            boundDesk?.setTrackpadDown(false)
        }

        trackpadClickDip *= exp(-clampedDt * 18)
        if trackpadClickDip < 0.004 { trackpadClickDip = 0 }

        boundDesk?.update(dt: clampedDt)

        updatePaw(&pawLeft, dt: clampedDt)
        updatePaw(&pawRight, dt: clampedDt)

        // Excitement & sustained fast-typing fatigue
        let inputTime = inputClock()
        let effortDt: Float = lastEffortUpdate.map { Float(max(0, inputTime - $0)) } ?? 0
        lastEffortUpdate = inputTime
        strokes.removeAll { inputTime - $0 > 1.5 }
        fatigueStrokes.removeAll { inputTime - $0 > 5.0 }

        let busyness = clampf(Float(strokes.count) / 7.0, 0, 1)
        let padNow = isTrackpadActive()
        excite = max(excite * exp(-clampedDt / 0.85), max(busyness, padNow ? 0.30 : 0))

        let rollingKps = Float(fatigueStrokes.count) / 5.0
        let burstKps = Float(strokes.count) / 1.5
        let typingNow = !strokes.isEmpty && (inputTime - strokes[strokes.count - 1]) < 0.45
        let isFastSustained = typingNow && !reduceMotion &&
            (rollingKps >= 4.4 || (burstKps >= 5.2 && fatigueStrokes.count >= 16))
        let previousFatigue = fatigue
        if isFastSustained {
            let buildRate = 0.26 * clampf(max(rollingKps, burstKps) / 5.0, 0.8, 1.5)
            fatigue = clampf(fatigue + min(effortDt, 0.45) * buildRate, 0, 1)
        } else {
            fatigue = max(0, fatigue - effortDt * 0.19)
        }
        if previousFatigue >= 0.56 && fatigue < 0.56 && pantLevel > 0.04 &&
            t - lastInput > 0.65 && idleAct == nil && !padNow {
            triggerIdleAction(.catchBreath)
        }
        if fatigue < 0.18 { grumpyStart = nil }
        let overworked = typingNow && fatigue > 0.94 && rollingKps >= 5.6 && burstKps >= 5.2
        overworkTime = (overworked && effortDt < 0.45) ? (overworkTime + effortDt) : 0
        if grumpyStart == nil && overworkTime >= 2.5 { grumpyStart = inputTime }
        let protestAge: Float = grumpyStart.map { Float(inputTime - $0) } ?? -1
        let angerShow = smoothf(0.15, 0.38, protestAge) * (1 - smoothf(1.15, 1.48, protestAge))
        let protest = smoothf(0, 0.15, protestAge) * (1 - smoothf(1.48, 1.72, protestAge))
        let weary = smoothf(0.16, 0.38, fatigue) * (1 - smoothf(0.50, 0.78, fatigue))
        let suppressPant = idleAct?.kind == .yawn || idleAct?.kind == .noseLick
        let pantTarget: Float = suppressPant ? 0 : smoothf(0.58, 0.82, fatigue) * (1 - protest)
        pantLevel += (pantTarget - pantLevel) * approachf(pantTarget > pantLevel ? 6.5 : 3.2, clampedDt)
        if pantLevel < 0.008 && pantTarget == 0 { pantLevel = 0 }
        if pantLevel > 0.02 { pantPhase += clampedDt * Float.pi * 2 * 2.7 }
        let pantBounce: Float = pantLevel > 0.02 ? sin(pantPhase) : 0
        let sweatCycle = (t * 0.55).truncatingRemainder(dividingBy: 1)
        let sweatShow = (1 - protest) * smoothf(0.20, 0.65, pantLevel) *
            smoothf(0.0, 0.14, sweatCycle) * (1 - smoothf(0.84, 1.0, sweatCycle))

        // Idle micro-animations
        let idleFor = t - lastInput
        if !reduceMotion {
            if t >= nextBlink && idleFor < 2.2 {
                blinkStart = t
                nextBlink = t + (Float.random(in: 0 ... 1) < 0.18 ? 0.24 : mixf(3.4, 6.2, Float.random(in: 0 ... 1)))
            }
            if let act = idleAct, t > act.t0 + act.dur { idleAct = nil }
            if let tw = earTwitch, t > tw.t0 + tw.dur { earTwitch = nil }
            if idleFor < 1.8 && t > nextEarTwitch {
                nextEarTwitch = t + mixf(4.5, 10.5, Float.random(in: 0 ... 1))
                earTwitch = EarTwitch(side: Bool.random() ? -1 : 1, t0: t, dur: 0.28, amp: mixf(0.35, 0.70, Float.random(in: 0 ... 1)))
            }
        }

        let act = idleAct
        let actU: Float = act.map { clampf((t - $0.t0) / $0.dur, 0, 1) } ?? 0
        let actEnv: Float = act != nil ? (smoothf(0, 0.16, actU) * (1 - smoothf(0.82, 1.0, actU))) : 0

        var yawnGoal: Float = 0, tongueGoal: Float = 0, tongueWipeGoal: Float = 0
        var idleBlink: Float = 0, idleHeadPitch: Float = 0, idleHeadRoll: Float = 0
        var listeningSide: Float = 0, listenFirst: Float = 0, listenSecond: Float = 0
        var idleEarOffset: Float = 0, idleSquash: Float = 0, idleBreatheBoost: Float = 0
        var idleTailWave1: Float = 0, idleTailWave2: Float = 0, idleTailWave3: Float = 0, idleTailLift: Float = 0

        if let act {
            switch act.kind {
            case .yawn:
                let quiver = 1 + 0.04 * sin(t * 20) * smoothf(0.28, 0.45, actU) * (1 - smoothf(0.62, 0.78, actU))
                yawnGoal = clampf(smoothf(0, 0.28, actU) * (1 - smoothf(0.72, 1.0, actU)) * quiver, 0, 1)
                idleBlink = smoothf(0.08, 0.24, actU) * (1 - smoothf(0.76, 0.96, actU))
                idleHeadPitch = -0.26 * yawnGoal
                idleHeadRoll = act.side * 0.07 * yawnGoal
                idleEarOffset = -0.32 * yawnGoal
                idleSquash = -0.06 * yawnGoal
                idleBreatheBoost = 1.6 * yawnGoal
            case .noseLick:
                let elapsed = t - act.t0
                for lick in Self.noseLicks {
                    let u = (elapsed - lick.start) / lick.duration
                    if u < 0 || u > 1 { continue }
                    tongueGoal = smoothf(0.02, 0.32, u) * (1 - smoothf(0.56, 0.87, u))
                    tongueWipeGoal = act.side * smoothf(0.27, 0.60, u) * tongueGoal
                    idleBlink = lick.squint * smoothf(0.17, 0.41, u) * (1 - smoothf(0.64, 0.93, u))
                    break
                }
                idleHeadPitch = -0.055 * actEnv - 0.035 * tongueGoal
                idleHeadRoll = act.side * 0.08 * actEnv
                idleEarOffset = 0.18 * actEnv
                idleTailLift = 0.10 * actEnv
            case .earFlick:
                listenFirst = smoothf(0.03, 0.21, actU) * (1 - smoothf(0.43, 0.70, actU))
                listenSecond = smoothf(0.34, 0.51, actU) * (1 - smoothf(0.68, 0.92, actU))
                listeningSide = act.side * (listenFirst - 0.48 * listenSecond)
                idleHeadRoll = -0.09 * listeningSide
                idleEarOffset = 0.22 * actEnv
            case .catchBreath:
                let inhale = smoothf(0, 0.23, actU) * (1 - smoothf(0.23, 0.52, actU))
                let exhale = smoothf(0.24, 0.54, actU) * (1 - smoothf(0.66, 1, actU))
                idleBlink = exhale * 0.96
                idleHeadPitch = -0.12 * inhale + 0.08 * exhale
                idleSquash = -0.05 * inhale + 0.06 * exhale
                idleBreatheBoost = 1.5 * inhale - 1.2 * exhale
                idleEarOffset = -0.24 * exhale
            case .tailWag:
                let ph = actU * Float.pi * 6
                idleTailWave1 = sin(ph) * 0.56 * actEnv
                idleTailWave2 = sin(ph - 0.55) * 0.72 * actEnv
                idleTailWave3 = sin(ph - 1.10) * 0.86 * actEnv
                idleTailLift = 0.28 * actEnv
                idleEarOffset = 0.34 * actEnv
                idleSquash = abs(sin(ph * 0.5)) * 0.055 * actEnv
                idleHeadRoll = sin(ph * 0.5) * 0.10 * actEnv
                idleHeadPitch = -0.06 * actEnv
            }
        }

        let fadeRate: Float = act != nil ? 22 : 38
        yawnFade += (yawnGoal - yawnFade) * approachf(fadeRate, clampedDt)
        if yawnFade < 0.005 && yawnGoal == 0 { yawnFade = 0 }
        tongueFade += (tongueGoal - tongueFade) * approachf(fadeRate, clampedDt)
        if tongueFade < 0.005 && tongueGoal == 0 { tongueFade = 0 }
        tongueWipeHold += (tongueWipeGoal - tongueWipeHold) * approachf(24, clampedDt)
        let leftLeads = (act?.side ?? 1) < 0
        earListenL += ((leftLeads ? listenFirst : listenSecond) * 1.18 - earListenL) * approachf(22, clampedDt)
        earListenR += ((leftLeads ? listenSecond : listenFirst) * 1.18 - earListenR) * approachf(22, clampedDt)

        // Body lean
        let leftActive = pawLeft.keyArrayIndex != nil && (pawLeft.down || t - pawLeft.t0 < 0.34)
        let rightActive = pawRight.keyArrayIndex != nil && (pawRight.down || t - pawRight.t0 < 0.34)

        var shiftTarget: Float = 0
        var hunchTarget: Float = 0
        var squashTarget: Float = idleSquash

        if padNow {
            shiftTarget = -0.36 + pointerDX * 0.06
            hunchTarget = 0.24 + clampf(pointerDY * 0.06, -0.04, 0.06)
            squashTarget = 0.06 + trackpadClickDip * 0.05
        } else if leftActive && rightActive {
            let latestX = pawLeft.t0 >= pawRight.t0 ? pawLeft.pos.x : pawRight.pos.x
            let avgX = mixf((pawLeft.pos.x + pawRight.pos.x) * 0.5, latestX, 0.55)
            let maxZ = max(pawLeft.pos.z, pawRight.pos.z)
            let reachZ = clampf((maxZ - 0.45) / 0.82, 0, 1)
            shiftTarget = clampf(avgX * 0.26, -0.28, 0.30)
            hunchTarget = clampf(0.28 + reachZ * 0.30, 0.24, 0.58)
            squashTarget = 0.14 + busyness * 0.05
        } else if leftActive || rightActive {
            let ap = leftActive ? pawLeft : pawRight
            let reachX = clampf((ap.pos.x - ap.rest.x) / 0.85, -1, 1)
            let reachZ = clampf((ap.pos.z - ap.rest.z) / 0.85, 0, 1)
            shiftTarget = clampf(reachX * 0.26 + ap.side * 0.06, -0.30, 0.32)
            hunchTarget = clampf(0.22 + reachZ * 0.34 + abs(reachX) * 0.06, 0.18, 0.58)
            squashTarget = 0.09 + reachZ * 0.06 + busyness * 0.04
        } else if t - lastKey < 0.80 {
            hunchTarget = 0.12 + busyness * 0.05
            squashTarget = 0.06 + busyness * 0.04
        }

        // Layered gaze -> head -> body targets
        var gazeXTarget: Float = 0
        var gazeYTarget: Float = -0.05
        var browRaiseTarget: Float = 0.08
        var browTiltTarget: Float = 0

        let pointerFresh = (t - lastPointer < 1.5) || padNow
        if padNow {
            gazeXTarget = clampf(pointerDX * 0.92, -1, 1)
            gazeYTarget = clampf(min(pointerDY, 0) * 0.90 - 0.48, -0.98, 0.15)
            browRaiseTarget = clampf(0.55 - gazeYTarget * 0.32, 0.30, 0.88)
            browTiltTarget = -gazeXTarget * 0.14
        } else if (leftActive || rightActive) && t - lastKey < 0.50 {
            let latestX = pawLeft.t0 >= pawRight.t0 ? pawLeft.pos.x : pawRight.pos.x
            gazeXTarget = clampf(latestX * 0.62, -0.78, 0.78)
            gazeYTarget = 0.34
            browRaiseTarget = -0.04
            browTiltTarget = -0.16
        } else if pointerFresh {
            gazeXTarget = clampf(pointerDX * 0.85, -1, 1)
            gazeYTarget = clampf(pointerDY * 0.75, -0.9, 0.7)
            browRaiseTarget = clampf(0.12 - gazeYTarget * 0.35, -0.1, 0.60)
        }

        gazeXTarget += 0.26 * listeningSide
        gazeYTarget = mixf(gazeYTarget, -0.20, angerShow)
        let yawTarget = gazeXTarget * (padNow ? 0.50 : 0.42)
        let pantDroop = pantLevel * (0.09 + 0.014 * pantBounce) + weary * 0.08
        let pitchTarget = (padNow
            ? clampf(gazeYTarget * 0.36 - 0.12, -0.44, 0.06)
            : clampf(gazeYTarget * 0.16 - 0.04 + hunchTarget * 0.12, -0.34, 0.14)) + idleHeadPitch + pantDroop

        var rollTarget = idleHeadRoll + pantLevel * 0.06
        if leftActive || rightActive {
            rollTarget += clampf(-shiftTarget * 0.36, -0.18, 0.18)
        } else if padNow {
            rollTarget += clampf(-gazeXTarget * 0.14, -0.14, 0.14)
        } else if pointerFresh {
            rollTarget += clampf(-gazeXTarget * 0.10, -0.12, 0.12)
        }

        let earTarget = 0.10 + excite * 0.24 + (padNow ? 0.18 : 0) + idleEarOffset
            - pantLevel * 0.46 - weary * 0.78 - angerShow * 0.95
        browRaiseTarget = mixf(clampf(browRaiseTarget + pantLevel * 0.18 - weary * 0.18, -0.3, 0.9), -0.58, angerShow)
        browTiltTarget = mixf(clampf(browTiltTarget + pantLevel * 0.26 + weary * 0.36, -0.5, 0.5), -0.82, angerShow)
        squashTarget += pantLevel * (0.045 + 0.025 * pantBounce)

        tailPhase += clampedDt * (2.2 + 5.2 * excite)
        let wagAmp: Float = reduceMotion ? 0 : (0.04 + 0.32 * excite + (padNow ? 0.08 : 0))
        let tailWagTarget = sin(tailPhase) * wagAmp - shiftTarget * 0.25
        let tailLiftTarget = 0.05 + excite * 0.22 + (padNow ? 0.10 : 0) + idleTailLift

        let bellRollTarget = clampf(-shift.v * 0.18 - shift.x * 0.22 + idleTailWave1 * 0.28, -0.30, 0.30)
        let bellPitchTarget = clampf(-max(0, hunch.x) * 0.34 - max(0, squash.x) * 0.20 - yawnFade * 0.08, -0.30, 0.05)

        if reduceMotion {
            let k = approachf(14, clampedDt)
            gazeX.set(mixf(gazeX.x, gazeXTarget, k))
            gazeY.set(mixf(gazeY.x, gazeYTarget, k))
            yaw.set(mixf(yaw.x, yawTarget, k))
            pitch.set(mixf(pitch.x, pitchTarget, k))
            roll.set(mixf(roll.x, rollTarget, k))
            shift.set(mixf(shift.x, shiftTarget, k))
            hunch.set(mixf(hunch.x, hunchTarget, k))
            squash.set(mixf(squash.x, squashTarget, k))
            ears.set(mixf(ears.x, earTarget, k))
            browRaise.set(mixf(browRaise.x, browRaiseTarget, k))
            browTilt.set(mixf(browTilt.x, browTiltTarget, k))
            tailWag.set(0)
            tailLift.set(0.05)
            bellRoll.set(0)
            bellPitch.set(clampf(-max(0, hunch.x) * 0.28, -0.26, 0.04))
        } else {
            gazeX.step(gazeXTarget, dt: clampedDt)
            gazeY.step(gazeYTarget, dt: clampedDt)
            yaw.step(yawTarget, dt: clampedDt)
            pitch.step(pitchTarget, dt: clampedDt)
            roll.step(rollTarget, dt: clampedDt)
            shift.step(shiftTarget, dt: clampedDt)
            hunch.step(hunchTarget, dt: clampedDt)
            squash.step(squashTarget, dt: clampedDt)
            ears.step(earTarget, dt: clampedDt)
            browRaise.step(browRaiseTarget, dt: clampedDt)
            browTilt.step(browTiltTarget, dt: clampedDt)
            tailWag.step(tailWagTarget, dt: clampedDt)
            tailLift.step(tailLiftTarget, dt: clampedDt)
            bellRoll.step(bellRollTarget, dt: clampedDt)
            bellPitch.step(bellPitchTarget, dt: clampedDt)
        }

        var blink = max(idleBlink, max(0.37 * weary, 0.32 * angerShow))
        let blinkAge = t - blinkStart
        if blinkAge >= 0 && blinkAge < blinkDur {
            blink = max(blink, sin((blinkAge / blinkDur) * Float.pi))
        }

        var earTwitchL: Float = 0, earTwitchR: Float = 0
        if let tw = earTwitch {
            let tu = (t - tw.t0) / tw.dur
            if tu >= 1 {
                earTwitch = nil
            } else {
                let v = sin(tu * Float.pi * 2) * (1 - tu) * tw.amp
                if tw.side < 0 { earTwitchL = v } else { earTwitchR = v }
            }
        }

        let restBreathing = sin(t * 2.15) * (act?.kind == .catchBreath ? (1 - actEnv) : 1)
        let breathe: Float = reduceMotion ? 0 : (restBreathing + idleBreatheBoost + pantBounce * 0.85 * pantLevel)

        var pose = ShibaPose()
        pose.shift = shift.x
        pose.hunch = hunch.x
        pose.squash = squash.x
        pose.breathe = breathe
        pose.headYaw = yaw.x
        pose.headPitch = pitch.x
        pose.headRoll = roll.x
        pose.gazeX = gazeX.x
        pose.gazeY = gazeY.x
        pose.blink = blink
        pose.browRaise = browRaise.x
        pose.browTilt = browTilt.x
        pose.earPerk = ears.x
        pose.earTwitchL = earTwitchL + earListenL
        pose.earTwitchR = earTwitchR + earListenR
        pose.tailWag = tailWag.x + idleTailWave2
        pose.tailWag1 = tailWag.x + idleTailWave1
        pose.tailWag2 = tailWag.x + idleTailWave2
        pose.tailWag3 = tailWag.x + idleTailWave3
        pose.tailLift = tailLift.x
        pose.bellRoll = clampf(bellRoll.x, -0.36, 0.36)
        pose.bellPitch = clampf(bellPitch.x, -0.32, 0.08)
        pose.yawnOpen = yawnFade
        pose.tongueOut = tongueFade
        pose.tongueWipe = tongueWipeHold
        pose.pantOpen = pantLevel
        pose.pantBounce = pantBounce
        pose.sweatShow = sweatShow
        pose.sweatDrop = sweatCycle
        pose.angerShow = angerShow

        pose.pawLeftTarget = pawLeft.pos
        pose.pawLeftOpts = ShibaPawOpts(
            lift: pawLeft.curLift,
            contact: pawLeft.curContact,
            reachWeight: clampf(simd_distance(pawLeft.pos, pawLeft.rest) / 0.50, 0, 1),
            wristYaw: pawLeft.wristYaw,
            elbowOut: pawLeft.onTrackpad ? 0.28 : 0.14
        )
        pose.pawRightTarget = pawRight.pos
        pose.pawRightOpts = ShibaPawOpts(
            lift: pawRight.curLift,
            contact: pawRight.curContact,
            reachWeight: clampf(simd_distance(pawRight.pos, pawRight.rest) / 0.50, 0, 1),
            wristYaw: pawRight.wristYaw,
            elbowOut: 0.14
        )

        lastPose = pose
        boundRig?.applyPose(pose)
        return pose
    }

    func isIdle() -> Bool {
        if t < busyUntil { return false }
        if trackpadDown || pawLeft.down || pawRight.down { return false }
        if isTrackpadActive() { return false }
        if idleAct != nil || earTwitch != nil { return false }
        if yawnFade > 0.01 || tongueFade > 0.01 || pantLevel > 0.02 || fatigue > 0 { return false }
        if t - blinkStart < blinkDur + 0.05 { return false }
        if excite > 0.04 { return false }
        if boundDesk?.isAnimating() == true { return false }

        let settled = shift.isSettled(0, posEps: 0.01, velEps: 0.025)
            && hunch.isSettled(0, posEps: 0.01, velEps: 0.025)
            && squash.isSettled(0, posEps: 0.01, velEps: 0.025)
            && yaw.isSettled(0, posEps: 0.015, velEps: 0.025)
            && pawLeft.spring.isSettled(pawLeft.rest, posEps: 0.012, velEps: 0.03)
            && pawRight.spring.isSettled(pawRight.rest, posEps: 0.012, velEps: 0.03)
        return settled || (t - lastInput >= 3.3)
    }

    func timeUntilNextBlinkSeconds() -> Double {
        if reduceMotion { return 0 }
        return Double(clampf(nextBlink - t, 0.15, 7.0))
    }

    // MARK: - Helpers

    private func isTrackpadActive() -> Bool {
        trackpadDown || t < trackpadGlideUntil || (t - lastTrackpad < 0.55)
    }

    private func keyContactPos(_ arrIdx: Int, paw: PawState) -> SIMD3<Float> {
        var out = boundDesk?.keyTopWorld(arrayIndex: arrIdx) ?? SIMD3<Float>(0.18, 0.11, 0.94)
        out.y += paw.soleOffset
        out.z -= paw.padCenterZ
        return out
    }

    private func trackpadContactPos(paw: PawState) -> SIMD3<Float> {
        let ox = clampf(pointerDX * 0.72, -0.78, 0.78)
        let oz = clampf(pointerDY * 0.68, -0.72, 0.72)
        var out = boundDesk?.trackpadTopWorld(offsetX: ox, offsetZ: oz)
            ?? SIMD3<Float>(-0.86 + ox * 0.11, 0.04, 0.66 + oz * 0.08)
        out.y += paw.soleOffset - trackpadClickDip * 0.010
        out.z -= paw.padCenterZ
        return out
    }

    private func updatePaw(_ paw: inout PawState, dt: Float) {
        if paw.down && paw.autoReleaseAt > 0 && t >= paw.autoReleaseAt {
            paw.down = false
            paw.autoReleaseAt = -1
            if let kIdx = paw.keyArrayIndex {
                boundDesk?.pressKey(arrayIndex: kIdx, down: false)
            }
        }

        let strikeAge = t - paw.t0
        let onPad = paw.isScreenLeft && isTrackpadActive()
        paw.onTrackpad = onPad

        let postHold: Float = paw.isSpaceStrike ? 0.065 : 0.045
        if !onPad, let kIdx = paw.keyArrayIndex, (paw.down || strikeAge < paw.dur + postHold) {
            let press = keyContactPos(kIdx, paw: paw)
            let hover = SIMD3<Float>(press.x, press.y + (paw.isSpaceStrike ? 0.085 : 0.095), press.z - 0.025)

            if strikeAge < paw.dur {
                let u = smoothf(0, 1, strikeAge / paw.dur)
                paw.pos = simd_mix(paw.from, hover, SIMD3<Float>(repeating: u))
                let minArc: Float = paw.isSpaceStrike ? 0.072 : 0.040
                let arcH = clampf(simd_distance(paw.from, hover) * 0.28, minArc, 0.18) * paw.liftGain
                let arc = sin(sqrt(u) * Float.pi)
                paw.pos.y += arc * arcH
                paw.curLift = clampf(arc, 0, 1)
                paw.curContact = 0
            } else if paw.down {
                let landDur: Float = paw.isSpaceStrike ? 0.036 : 0.020
                let d = clampf((strikeAge - paw.dur) / landDur, 0, 1)
                paw.pos = simd_mix(hover, press, SIMD3<Float>(repeating: d))
                paw.curLift = (1 - d) * 0.25
                paw.curContact = d
            } else {
                paw.pos = simd_mix(paw.pos, hover, SIMD3<Float>(repeating: approachf(paw.isSpaceStrike ? 16 : 30, dt)))
                paw.curLift = 0.36
                paw.curContact = 0
            }
            paw.spring.x = paw.pos
            if dt > 0 {
                paw.spring.v = ((paw.pos - paw.last) / dt) * (paw.isSpaceStrike ? 0.32 : 0.45)
            }
            paw.last = paw.pos
            paw.wristYaw = clampf((press.x - paw.rest.x) * 0.38, -0.28, 0.28)
            return
        }

        let target: SIMD3<Float>
        let hz: Float
        let damping: Float
        let targetLift: Float
        let targetContact: Float

        if onPad {
            target = trackpadContactPos(paw: paw)
            hz = trackpadDown ? 10.0 : 7.5
            damping = 0.88
            targetLift = 0
            targetContact = 1
            paw.wristYaw += (-0.22 - paw.wristYaw) * approachf(14, dt)
        } else if let kIdx = paw.keyArrayIndex, t - paw.t0 < (paw.isSpaceStrike ? 0.30 : 0.38) {
            let press = keyContactPos(kIdx, paw: paw)
            target = SIMD3<Float>(press.x, press.y + (paw.isSpaceStrike ? 0.075 : 0.095), press.z - 0.03)
            hz = paw.isSpaceStrike ? 3.8 : 5.4
            damping = paw.isSpaceStrike ? 0.86 : 0.82
            targetLift = 0.38
            targetContact = 0
            paw.wristYaw += (clampf((press.x - paw.rest.x) * 0.34, -0.28, 0.28) - paw.wristYaw) * approachf(14, dt)
        } else {
            target = paw.rest
            hz = 3.2
            damping = 0.84
            let distToRest = simd_distance(paw.pos, paw.rest)
            targetLift = clampf(distToRest * 1.2, 0, 0.48)
            targetContact = 1 - smoothf(0.02, 0.14, distToRest)
            paw.wristYaw += (0 - paw.wristYaw) * approachf(10, dt)
        }

        if reduceMotion {
            paw.pos = simd_mix(paw.pos, target, SIMD3<Float>(repeating: approachf(18, dt)))
            paw.spring.set(paw.pos)
        } else {
            paw.spring.hz = hz
            paw.spring.damping = damping
            paw.pos = paw.spring.step(target, dt: dt)
        }
        paw.last = paw.pos
        paw.curLift += (targetLift - paw.curLift) * approachf(14, dt)
        paw.curContact += (targetContact - paw.curContact) * approachf(16, dt)
    }

    @inline(__always) private func clampf(_ v: Float, _ lo: Float, _ hi: Float) -> Float { min(hi, max(lo, v)) }
    @inline(__always) private func mixf(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
    @inline(__always) private func smoothf(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let u = clampf((x - a) / (b - a), 0, 1)
        return u * u * (3 - 2 * u)
    }
    @inline(__always) private func approachf(_ rate: Float, _ dt: Float) -> Float { 1 - exp(-rate * max(0, dt)) }
}
