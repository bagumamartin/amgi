import CoreGraphics
import Foundation

/// Story beats of the session-end nut-planting animation.
enum SquirrelPlantingPhase: Equatable, Sendable {
    /// Bounding hop into frame clutching the shiny acorn.
    case approach
    /// Dramatic overhead lift of the acorn before driving it home.
    case windup
    /// Pushing the acorn firmly down into the soil patch.
    case plant
    /// Quick affectionate pat-pat on the mound to tuck it in.
    case pat
    /// Twin-leaf sprout pops out of the soil with sparkles; squirrel hops in delight.
    case sprout
    /// Living joyful idle beside the sprouted sapling.
    case celebrate
}

/// Facial expression driven by the planting timeline.
enum SquirrelExpression: Equatable, Sendable {
    /// Wide glossy eyes gleaming at the acorn or sprout.
    case bright
    /// Focused, puffed-cheek effort while pushing the nut into the earth.
    case determined
    /// Happy curved crescents (`^ ^`) with rosy cheeks on sprout pop and cheer.
    case joyful
}

/// A deterministic soil crumb launched when the acorn hits and gets patted.
struct SoilCrumbParticle: Equatable, Sendable {
    let position: CGPoint
    let radius: CGFloat
    let opacity: Double
    let isDark: Bool
}

/// A deterministic celebratory star sparkle or festive petal.
struct CelebrationSparkle: Equatable, Sendable {
    let position: CGPoint
    let size: CGFloat
    let rotation: Double
    let opacity: Double
    let colorSlot: Int
    let isStar: Bool
}

/// Complete, pure-value pose for one rendered frame of the squirrel scene.
/// Evaluated in logical `260 x 210` scene coordinates.
struct SquirrelPlantingPose: Equatable, Sendable {
    let phase: SquirrelPlantingPhase

    /// Squirrel root position (ground contact below hind feet).
    let bodyOrigin: CGPoint
    /// Squash-and-stretch scale applied around `bodyOrigin`.
    let bodyScaleX: CGFloat
    let bodyScaleY: CGFloat
    /// Forward/backward lean in radians (positive leans right toward the mound).
    let bodyLean: Double
    /// Additional head tilt in radians relative to the body.
    let headTilt: Double
    /// Gaze offset (-1...1) shifting eye pupils/highlights toward the acorn or sprout.
    let gazeX: CGFloat
    let gazeY: CGFloat
    /// 0 = closed blink, 1 = fully open.
    let eyeOpenness: CGFloat
    /// 0...1 rosy cheek intensity.
    let blushIntensity: Double
    /// 0...1 smile openness.
    let smileOpenness: CGFloat
    /// Tail sway angle in radians.
    let tailSwing: Double
    /// Subtle perky ear twitch angle in radians.
    let earTwitch: Double
    let expression: SquirrelExpression

    /// Front paw positions in logical scene space (left = rear-side paw, right = near-side paw).
    let backPaw: CGPoint
    let frontPaw: CGPoint

    /// Acorn center position, tilt, scale, and visibility.
    let acornCenter: CGPoint
    let acornRotation: Double
    let acornScale: CGFloat
    /// True once the acorn is below the soil rim and should clip behind the foreground mound lip.
    let acornClippedToSoil: Bool
    let acornOpacity: Double

    /// Soil mound elastic bounce when the nut lands, gets patted, or sprouts.
    let moundSquash: CGFloat
    /// 0...1 sprout emergence progress (overshoots slightly >1 on pop for elastic feel).
    let sproutGrowth: CGFloat
    /// Gentle breeze sway angle on the sprouted leaves.
    let sproutSway: Double
    /// 0...1 warm ambient celebration halo glow.
    let haloGlow: Double

    let soilCrumbs: [SoilCrumbParticle]
    let sparkles: [CelebrationSparkle]

    /// True once the nut is planted and the sprout has begun popping — the cue
    /// for session stats to cascade in below the hero.
    var statsRevealReady: Bool {
        phase == .sprout || phase == .celebrate
    }
}

/// Pure, deterministic evaluator mapping elapsed seconds (plus an optional
/// interactive tap-cheer time) to a ``SquirrelPlantingPose``.
enum SquirrelPlantingTimeline {
    static let logicalSize = CGSize(width: 260, height: 210)
    static let plantingSpot = CGPoint(x: 162, y: 164)
    static let standOrigin = CGPoint(x: 112, y: 166)

    // Phase end timestamps (seconds).
    static let approachEnd: Double = 0.48
    static let windupEnd: Double = 0.88
    static let plantEnd: Double = 1.28
    static let patEnd: Double = 1.76
    static let sproutEnd: Double = 2.32
    /// Exact moment the stats cascade triggers (right as the sprout blooms).
    static let revealTriggerTime: Double = 1.98

    // Haptic beat timestamps for crisp Duolingo-style tactile accents.
    static let plantImpactBeat: Double = 0.96
    static let firstPatBeat: Double = 1.36
    static let secondPatBeat: Double = 1.56
    static let sproutPopBeat: Double = 1.80

    /// Settled joyful pose for Reduce Motion and static snapshots.
    static var settled: SquirrelPlantingPose {
        pose(at: 2.85, cheerAge: nil)
    }

    static func phase(at elapsed: Double) -> SquirrelPlantingPhase {
        let t = max(0, elapsed)
        switch t {
        case ..<approachEnd: return .approach
        case ..<windupEnd: return .windup
        case ..<plantEnd: return .plant
        case ..<patEnd: return .pat
        case ..<sproutEnd: return .sprout
        default: return .celebrate
        }
    }

    /// Evaluates one frame at `elapsed` seconds since appearance.
    /// - Parameter cheerAge: Seconds since the user tapped the mascot to cheer, or `nil`.
    static func pose(at elapsed: Double, cheerAge: Double? = nil) -> SquirrelPlantingPose {
        let t = max(0, elapsed)
        let currentPhase = phase(at: t)

        // Base pose defaults (standing happily beside the planting spot).
        var bodyOrigin = standOrigin
        var scaleX: CGFloat = 1
        var scaleY: CGFloat = 1
        var bodyLean: Double = 0
        var headTilt: Double = 0
        var gazeX: CGFloat = 0.35
        var gazeY: CGFloat = 0.1
        var eyeOpenness: CGFloat = 1
        var blushIntensity: Double = 0.42
        var smileOpenness: CGFloat = 0.25
        var tailSwing: Double = 0
        var earTwitch: Double = 0
        var expression: SquirrelExpression = .bright

        var backPaw = CGPoint(x: 132, y: 126)
        var frontPaw = CGPoint(x: 124, y: 129)

        var acornCenter = CGPoint(x: 138, y: 123)
        var acornRotation: Double = -0.18
        var acornScale: CGFloat = 1
        var acornClipped = false
        var acornOpacity: Double = 1

        var moundSquash: CGFloat = 0
        var sproutGrowth: CGFloat = 0
        var sproutSway: Double = 0
        var haloGlow: Double = 0.35

        switch currentPhase {
        case .approach:
            let p = unit(t, start: 0, end: approachEnd)
            let eased = easeOutCubic(p)
            // Bounding hop arc into frame from the left.
            let hopArc = sin(p * .pi)
            bodyOrigin = CGPoint(
                x: lerp(54, standOrigin.x, eased),
                y: standOrigin.y - CGFloat(hopArc) * 28
            )
            // Stretch in mid-air, soft squash right at landing.
            let landingSquash = p > 0.78 ? sin(((p - 0.78) / 0.22) * .pi) : 0
            scaleX = 1 - CGFloat(hopArc) * 0.05 + CGFloat(landingSquash) * 0.09
            scaleY = 1 + CGFloat(hopArc) * 0.07 - CGFloat(landingSquash) * 0.08
            bodyLean = 0.12 * (1 - eased) + 0.05 * hopArc
            headTilt = -0.06 * hopArc
            tailSwing = -0.26 * hopArc + 0.08 * sin(p * .pi * 2)
            earTwitch = 0.08 * hopArc

            // Clutches the acorn proudly against her chest as she bounds in.
            let dx = bodyOrigin.x - standOrigin.x
            let dy = bodyOrigin.y - standOrigin.y
            acornCenter = CGPoint(x: 141 + dx, y: 122 + dy - CGFloat(hopArc) * 3)
            acornRotation = -0.22 + 0.14 * hopArc
            backPaw = CGPoint(x: acornCenter.x + 8, y: acornCenter.y + 4)
            frontPaw = CGPoint(x: acornCenter.x - 7, y: acornCenter.y + 5)
            gazeX = 0.45
            gazeY = 0.18
            haloGlow = 0.25 + 0.15 * eased

        case .windup:
            let p = unit(t, start: approachEnd, end: windupEnd)
            let lift = easeOutBack(p, overshoot: 1.35)
            // Cute stretch upward as she hoists the prized acorn overhead!
            bodyOrigin = CGPoint(x: standOrigin.x + CGFloat(easeInOut(p)) * 4, y: standOrigin.y)
            scaleX = 1 - CGFloat(lift) * 0.05
            scaleY = 1 + CGFloat(lift) * 0.09
            bodyLean = lerp(0.02, -0.09, lift)
            headTilt = lerp(0, -0.16, lift)
            tailSwing = lerp(0.02, -0.22, lift)
            earTwitch = 0.10 * sin(p * .pi)
            gazeX = 0.45
            gazeY = lerp(0.15, -0.45, easeInOut(p))
            blushIntensity = 0.50
            smileOpenness = 0.45

            // Acorn arcs up above the planting spot, primed to plunge down.
            acornCenter = CGPoint(
                x: lerp(141, plantingSpot.x - 10, easeInOut(p)),
                y: lerp(122, 92, lift)
            )
            acornRotation = lerp(-0.22, 0.08, easeInOut(p))
            acornScale = 1 + CGFloat(sin(p * .pi)) * 0.08
            backPaw = CGPoint(x: acornCenter.x + 8, y: acornCenter.y + 6)
            frontPaw = CGPoint(x: acornCenter.x - 9, y: acornCenter.y + 8)
            haloGlow = 0.40 + 0.15 * p

        case .plant:
            let p = unit(t, start: windupEnd, end: plantEnd)
            // Snappy downward plunge in first 35%, then deep firm push into the earth!
            let drop = easeInOut(min(1, p / 0.38))
            let sink = easeOutCubic(max(0, (p - 0.22) / 0.78))
            let impactPulse = p > 0.24 ? sin(min(1, (p - 0.24) / 0.28) * .pi) : 0

            bodyOrigin = CGPoint(x: standOrigin.x + 4 + CGFloat(drop) * 7, y: standOrigin.y)
            scaleX = 1 + CGFloat(impactPulse) * 0.11 + CGFloat(sink) * 0.04
            scaleY = 1 - CGFloat(impactPulse) * 0.10 - CGFloat(sink) * 0.05
            bodyLean = lerp(-0.09, 0.20, drop)
            headTilt = lerp(-0.16, 0.15, drop)
            tailSwing = lerp(-0.22, 0.30, easeOutCubic(p))
            earTwitch = -0.07 * impactPulse
            gazeX = 0.58
            gazeY = 0.55
            expression = p > 0.22 ? .determined : .bright
            blushIntensity = 0.58
            smileOpenness = 0.15

            acornCenter = CGPoint(
                x: lerp(plantingSpot.x - 10, plantingSpot.x, drop),
                y: lerp(92, plantingSpot.y + 12, easeInCubic(min(1, p / 0.55)) * 0.72 + sink * 0.28)
            )
            acornRotation = lerp(0.08, 0.0, drop)
            acornClipped = acornCenter.y > plantingSpot.y - 14
            acornOpacity = p > 0.84 ? lerp(1, 0, (p - 0.84) / 0.16) : 1

            // Grip the sides of the acorn cleanly below the face so her expression stays clear.
            let pawTargetY = min(plantingSpot.y - 6, max(124, acornCenter.y + 2))
            backPaw = CGPoint(x: acornCenter.x + 8, y: pawTargetY)
            frontPaw = CGPoint(x: acornCenter.x - 9, y: pawTargetY + 3)
            moundSquash = CGFloat(impactPulse) * 0.22
            haloGlow = 0.55

        case .pat:
            let p = unit(t, start: plantEnd, end: patEnd)
            // Two crisp adorable Scrat-meets-chipmunk pats on the soil mound!
            let pat1 = sin(unit(p, start: 0.05, end: 0.48) * .pi)
            let pat2 = sin(unit(p, start: 0.48, end: 0.92) * .pi)
            let activePat = max(pat1, pat2)
            let liftBetween = sin(unit(p, start: 0.32, end: 0.62) * .pi)

            bodyOrigin = CGPoint(x: standOrigin.x + 10, y: standOrigin.y)
            scaleX = 1 + CGFloat(activePat) * 0.05
            scaleY = 1 - CGFloat(activePat) * 0.05
            bodyLean = 0.22 - 0.06 * liftBetween + 0.05 * activePat
            headTilt = 0.14 + 0.04 * activePat
            tailSwing = 0.22 + 0.12 * sin(p * .pi * 4)
            earTwitch = 0.05 * activePat
            gazeX = 0.55
            gazeY = 0.50
            expression = .joyful
            blushIntensity = 0.60
            smileOpenness = 0.35

            // Acorn is tucked safely underground now.
            acornCenter = CGPoint(x: plantingSpot.x, y: plantingSpot.y + 18)
            acornClipped = true
            acornOpacity = 0

            // Alternating paws pat the mound cleanly.
            let frontPatY = plantingSpot.y - 16 + CGFloat(pat1) * 14
            let backPatY = plantingSpot.y - 18 + CGFloat(pat2) * 15
            frontPaw = CGPoint(x: plantingSpot.x - 9, y: frontPatY)
            backPaw = CGPoint(x: plantingSpot.x + 6, y: backPatY)
            moundSquash = CGFloat(activePat) * 0.16
            haloGlow = 0.55 + 0.12 * p

        case .sprout:
            let p = unit(t, start: patEnd, end: sproutEnd)
            let hopOut = easeOutCubic(min(1, p / 0.55))
            let hopArc = sin(min(1, p / 0.62) * .pi)
            let sproutPop = easeOutBack(unit(p, start: 0.04, end: 0.68), overshoot: 2.15)
            let settle = easeInOut(unit(p, start: 0.65, end: 1.0))

            // Squirrel hops back a cute half-step in delight and throws her paws up!
            bodyOrigin = CGPoint(
                x: lerp(standOrigin.x + 10, standOrigin.x - 8, hopOut),
                y: standOrigin.y - CGFloat(hopArc) * 18
            )
            scaleX = 1 - CGFloat(hopArc) * 0.06 + CGFloat(settle) * 0.02
            scaleY = 1 + CGFloat(hopArc) * 0.08 - CGFloat(settle) * 0.02
            bodyLean = lerp(0.20, -0.05, hopOut)
            headTilt = lerp(0.14, -0.08, hopOut) + 0.05 * sin(p * .pi * 2)
            tailSwing = lerp(0.22, -0.18, hopOut) + 0.16 * sin(p * .pi * 3)
            earTwitch = 0.14 * hopArc
            gazeX = 0.45
            gazeY = 0.10
            expression = .joyful
            blushIntensity = 0.72
            smileOpenness = 0.85

            acornCenter = CGPoint(x: plantingSpot.x, y: plantingSpot.y + 18)
            acornClipped = true
            acornOpacity = 0

            // Paws open cheerfully below her chin toward the fresh sprout!
            let dx = bodyOrigin.x - standOrigin.x
            let dy = bodyOrigin.y - standOrigin.y
            frontPaw = CGPoint(x: 121 + dx + CGFloat(hopOut) * 4, y: 132 + dy - CGFloat(hopArc) * 8)
            backPaw = CGPoint(x: 139 + dx + CGFloat(hopOut) * 5, y: 125 + dy - CGFloat(hopArc) * 10)

            moundSquash = -CGFloat(sin(min(1, p / 0.25) * .pi)) * 0.16
            sproutGrowth = CGFloat(max(0, sproutPop))
            sproutSway = 0.14 * sin(p * .pi * 2.5) * (1 - p * 0.4)
            haloGlow = 0.68 + 0.32 * sin(min(1, p / 0.55) * .pi)

        case .celebrate:
            let idleT = t - sproutEnd
            // Gentle breathing, joyful periodic blink, tail wag, sprout breeze.
            let breath = sin(idleT * 2.4)
            let sway = sin(idleT * 1.7)
            let cheerFactor = cheerPulse(age: cheerAge)
            let cheerHop = sin(cheerFactor.progress * .pi)

            bodyOrigin = CGPoint(
                x: standOrigin.x - 8,
                y: standOrigin.y - CGFloat(cheerHop) * 16
            )
            scaleX = 1 + CGFloat(breath) * 0.014 - CGFloat(cheerHop) * 0.05
            scaleY = 1 - CGFloat(breath) * 0.014 + CGFloat(cheerHop) * 0.07
            bodyLean = -0.04 + 0.025 * sway - 0.04 * cheerHop
            headTilt = -0.05 + 0.045 * sin(idleT * 1.45) - 0.06 * cheerHop
            tailSwing = 0.15 * sin(idleT * 2.9) + 0.24 * sin(cheerFactor.progress * .pi * 3) * cheerFactor.strength
            earTwitch = earTwitchWave(idleT) + 0.14 * cheerHop

            // Periodic friendly blink every ~3.4 seconds (stays joyful crescents during tap-cheer).
            eyeOpenness = blinkOpenness(idleT)
            expression = cheerFactor.strength > 0.08 ? .joyful : (idleT < 1.2 ? .joyful : .bright)
            blushIntensity = 0.58 + 0.18 * cheerFactor.strength
            smileOpenness = 0.55 + 0.30 * cheerFactor.strength
            gazeX = 0.42 + CGFloat(sin(idleT * 0.9)) * 0.08
            gazeY = 0.08 + CGFloat(cos(idleT * 0.7)) * 0.05

            acornCenter = CGPoint(x: plantingSpot.x, y: plantingSpot.y + 18)
            acornClipped = true
            acornOpacity = 0

            let dy = bodyOrigin.y - standOrigin.y
            frontPaw = CGPoint(
                x: 118,
                y: 135 + dy + CGFloat(breath) * 1.5 - CGFloat(cheerHop) * 10
            )
            backPaw = CGPoint(
                x: 136,
                y: 129 + dy + CGFloat(breath) * 1.5 - CGFloat(cheerHop) * 12
            )

            sproutGrowth = 1.0 + CGFloat(cheerHop) * 0.08
            sproutSway = 0.08 * sin(idleT * 2.1 + 0.6) + 0.14 * sin(cheerFactor.progress * .pi * 2) * cheerFactor.strength
            haloGlow = 0.62 + 0.08 * breath + 0.25 * cheerFactor.strength
        }

        let crumbs = soilCrumbs(at: t)
        let sparkles = celebrationSparkles(at: t, cheerAge: cheerAge)

        return SquirrelPlantingPose(
            phase: currentPhase,
            bodyOrigin: bodyOrigin,
            bodyScaleX: scaleX,
            bodyScaleY: scaleY,
            bodyLean: bodyLean,
            headTilt: headTilt,
            gazeX: gazeX,
            gazeY: gazeY,
            eyeOpenness: eyeOpenness,
            blushIntensity: blushIntensity,
            smileOpenness: smileOpenness,
            tailSwing: tailSwing,
            earTwitch: earTwitch,
            expression: expression,
            backPaw: backPaw,
            frontPaw: frontPaw,
            acornCenter: acornCenter,
            acornRotation: acornRotation,
            acornScale: acornScale,
            acornClippedToSoil: acornClipped,
            acornOpacity: acornOpacity,
            moundSquash: moundSquash,
            sproutGrowth: sproutGrowth,
            sproutSway: sproutSway,
            haloGlow: haloGlow,
            soilCrumbs: crumbs,
            sparkles: sparkles
        )
    }

    // MARK: - Particles

    private static func soilCrumbs(at t: Double) -> [SoilCrumbParticle] {
        // Three mini bursts: acorn impact (0.96s), pat 1 (1.36s), pat 2 (1.56s).
        struct Spec {
            let start: Double
            let life: Double
            let vx: CGFloat
            let vy: CGFloat
            let radius: CGFloat
            let dark: Bool
        }
        let specs: [Spec] = [
            // Impact burst
            Spec(start: 0.96, life: 0.42, vx: -28, vy: -42, radius: 3.2, dark: true),
            Spec(start: 0.96, life: 0.38, vx: -15, vy: -52, radius: 2.4, dark: false),
            Spec(start: 0.97, life: 0.44, vx: 18, vy: -48, radius: 3.0, dark: true),
            Spec(start: 0.97, life: 0.40, vx: 32, vy: -38, radius: 2.2, dark: false),
            Spec(start: 0.98, life: 0.34, vx: 5, vy: -56, radius: 2.0, dark: true),
            // Pat 1
            Spec(start: 1.35, life: 0.28, vx: -22, vy: -26, radius: 2.2, dark: false),
            Spec(start: 1.36, life: 0.30, vx: 19, vy: -28, radius: 2.0, dark: true),
            // Pat 2
            Spec(start: 1.55, life: 0.28, vx: -18, vy: -24, radius: 2.0, dark: true),
            Spec(start: 1.56, life: 0.28, vx: 24, vy: -22, radius: 2.2, dark: false),
        ]

        var result: [SoilCrumbParticle] = []
        result.reserveCapacity(specs.count)
        let gravity: CGFloat = 195
        for spec in specs {
            let age = t - spec.start
            guard age >= 0, age <= spec.life else { continue }
            let a = CGFloat(age)
            let p = age / spec.life
            let x = plantingSpot.x + spec.vx * a
            let y = plantingSpot.y - 4 + spec.vy * a + 0.5 * gravity * a * a
            let opacity = p < 0.7 ? 1.0 : lerp(1, 0, (p - 0.7) / 0.3)
            result.append(SoilCrumbParticle(
                position: CGPoint(x: x, y: y),
                radius: spec.radius * CGFloat(1 - p * 0.25),
                opacity: opacity,
                isDark: spec.dark
            ))
        }
        return result
    }

    private static func celebrationSparkles(at t: Double, cheerAge: Double?) -> [CelebrationSparkle] {
        var result: [CelebrationSparkle] = []

        // 1) Sprout-pop radial celebration burst (starts at 1.78s).
        let burstAge = t - 1.78
        if burstAge >= 0, burstAge <= 1.25 {
            result.append(contentsOf: sparkleBurst(
                origin: CGPoint(x: plantingSpot.x, y: plantingSpot.y - 26),
                age: burstAge,
                duration: 1.25,
                count: 10
            ))
        }

        // 2) Interactive tap-cheer burst around the squirrel and sprout.
        if let cheerAge, cheerAge >= 0, cheerAge <= 0.95 {
            result.append(contentsOf: sparkleBurst(
                origin: CGPoint(x: 132, y: 104),
                age: cheerAge,
                duration: 0.95,
                count: 7
            ))
        }

        // 3) Gentle persistent twinkling ambient stars once sprouted.
        if t >= 2.05 {
            let ambientFade = min(1.0, (t - 2.05) / 0.45)
            let anchors: [(CGPoint, Double, CGFloat, Int)] = [
                (CGPoint(x: 196, y: 102), 0.0, 7.0, 0),
                (CGPoint(x: 148, y: 80), 1.4, 5.5, 1),
                (CGPoint(x: 68, y: 74), 2.7, 6.0, 2),
                (CGPoint(x: 208, y: 134), 3.9, 5.0, 3),
            ]
            for (anchor, phaseOffset, baseSize, slot) in anchors {
                let twinkle = 0.5 + 0.5 * sin((t * 2.4) + phaseOffset)
                let floatY = CGFloat(sin(t * 1.4 + phaseOffset)) * 3.5
                result.append(CelebrationSparkle(
                    position: CGPoint(x: anchor.x, y: anchor.y + floatY),
                    size: baseSize * CGFloat(0.68 + 0.36 * twinkle),
                    rotation: phaseOffset * 0.4 + sin(t + phaseOffset) * 0.2,
                    opacity: ambientFade * (0.35 + 0.55 * twinkle),
                    colorSlot: slot,
                    isStar: true
                ))
            }
        }

        return result
    }

    private static func sparkleBurst(
        origin: CGPoint,
        age: Double,
        duration: Double,
        count: Int
    ) -> [CelebrationSparkle] {
        let p = age / duration
        let spread = easeOutCubic(p)
        var out: [CelebrationSparkle] = []
        out.reserveCapacity(count)
        for index in 0..<count {
            let fraction = Double(index) / Double(count)
            // Fan upward and outward in a joyful arc above the sprout.
            let angle = -.pi * 0.92 + fraction * .pi * 0.84
            let reach: CGFloat = index.isMultiple(of: 2) ? 62 : 44
            let dist = reach * CGFloat(spread)
            let lift = CGFloat(p * p) * 14 // slight upward drift then settle
            let x = origin.x + cos(angle) * dist
            let y = origin.y + sin(angle) * dist + lift
            let fadeIn = min(1.0, p / 0.14)
            let fadeOut = p > 0.55 ? lerp(1, 0, (p - 0.55) / 0.45) : 1.0
            let scale = (0.45 + 0.75 * sin(min(1, p / 0.45) * .pi * 0.5)) * (1 - p * 0.25)
            out.append(CelebrationSparkle(
                position: CGPoint(x: x, y: y),
                size: (index.isMultiple(of: 2) ? 8.5 : 5.2) * CGFloat(scale),
                rotation: angle + p * 1.4,
                opacity: fadeIn * fadeOut,
                colorSlot: index % 4,
                isStar: index.isMultiple(of: 2)
            ))
        }
        return out
    }

    // MARK: - Helpers

    private static func cheerPulse(age: Double?) -> (progress: Double, strength: Double) {
        guard let age, age >= 0, age < 0.65 else { return (0, 0) }
        let p = age / 0.65
        return (p, 1 - p)
    }

    private static func blinkOpenness(_ idleT: Double) -> CGFloat {
        let cycle = 3.4
        let local = idleT.truncatingRemainder(dividingBy: cycle)
        let blinkStart = 2.65
        let blinkDuration = 0.16
        guard local >= blinkStart, local < blinkStart + blinkDuration else { return 1 }
        let u = (local - blinkStart) / blinkDuration
        return CGFloat(max(0.06, 1 - sin(u * .pi)))
    }

    private static func earTwitchWave(_ idleT: Double) -> Double {
        let cycle = 4.8
        let local = idleT.truncatingRemainder(dividingBy: cycle)
        guard local >= 1.2, local < 1.5 else { return 0 }
        let u = (local - 1.2) / 0.3
        return 0.11 * sin(u * .pi * 2)
    }

    private static func unit(_ value: Double, start: Double, end: Double) -> Double {
        guard end > start else { return 1 }
        return min(1, max(0, (value - start) / (end - start)))
    }

    private static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * t
    }

    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: Double) -> CGFloat {
        a + (b - a) * CGFloat(t)
    }

    private static func easeOutCubic(_ t: Double) -> Double {
        let inv = 1 - t
        return 1 - inv * inv * inv
    }

    private static func easeInCubic(_ t: Double) -> Double {
        t * t * t
    }

    private static func easeInOut(_ t: Double) -> Double {
        t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
    }

    private static func easeOutBack(_ t: Double, overshoot c1: Double = 1.70158) -> Double {
        let c3 = c1 + 1
        let x = t - 1
        return 1 + c3 * x * x * x + c1 * x * x
    }
}
