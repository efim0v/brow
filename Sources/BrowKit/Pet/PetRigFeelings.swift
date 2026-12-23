// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import CoreGraphics
import Foundation

/// How each `PetFeeling` looks: its posture, its movement, its acting and what flies around it. The same
/// layers every other behaviour has in `PetRigActions` and `PetRigParticles`, which call into this file.
///
/// In the strip the whole pet is 23 × 20 pt, so a feeling is told by what reads at that size: its
/// silhouette (puffed up, slumped, thrown up), one big shape on the face (gritted teeth, a wail), one
/// colour nothing else has (a flush, blue tears, the account's own light), and only then by the brows.
enum PetRigFeelings {
    typealias F = PetTuning.Feelings
    typealias Root = (dx: Double, lift: Double, squash: Double)

    // MARK: - Postures

    static func posture(_ feeling: PetFeeling, elapsed e: Double) -> PetPosture {
        switch feeling {
        case .rubbed(.ticklish): return ticklish
        case .rubbed(.annoyed): return annoyed
        case .rubbed(.furious): return furious
        case .sulk: return PetRigActions.keyed(e, [(0, sulking, 0.2), (2.85, .content, 0.6)])
        case .renewal(let show):
            return PetRigActions.keyed(e, [(0, .curious, 0.1), (0.42, .happy, 0.15),
                                           (feeling.duration.map { $0 - 0.6 } ?? 2, show.kind == .weekly ? .satisfied : .happy, 0.4)])
        case .lookingForward: return longing
        case .missedYou: return crying
        case .relieved: return PetRigActions.keyed(e, [(0, touched, 0.12), (1.35, .grateful, 0.2), (2.75, .content, 0.5)])
        case .needsYou: return calling
        case .taskDone: return proud
        case .accountFull: return PetRigActions.keyed(e, [(0, brimful, 0.15), (2.0, .content, 0.6)])
        }
    }

    static func blendIn(_ feeling: PetFeeling) -> Double {
        switch feeling {
        case .rubbed(.ticklish): return 0.08
        case .rubbed: return 0.2
        case .missedYou: return 0.3
        default: return 0.12
        }
    }

    private static let ticklish = PetPosture.make(hz: 4.6, zeta: 0.22, breath: 2.0, amp: 0.02, drift: 0.2) { p in
        p.squash = 0.98; p.lidL = 1; p.lidR = 1; p.browLiftL = 0.9; p.browLiftR = 0.9; p.browTiltL = 0.12; p.browTiltR = 0.12
        p.smile = 1; p.mouthOpen = 0.42; p.mouthWide = 1.1; p.blush = 1.2; p.armL = 0.35; p.armR = 0.35; p.glow = 1.18
    }

    private static let annoyed = PetPosture.make(hz: 4.2, zeta: 0.3, breath: 2.0, amp: 0.02, drift: 0.2) { p in
        p.squash = 0.96; p.girth = 1.04; p.lidL = 0.68; p.lidR = 0.68; p.lidSlant = -0.7
        p.browLiftL = -0.75; p.browLiftR = -0.55; p.browTiltL = -0.42; p.browTiltR = -0.38
        p.smile = -0.85; p.mouthWide = 1.25; p.blush = 0.6; p.armL = 0.1; p.armR = 0.1; p.glow = 1.0
    }

    private static let furious = PetPosture.make(hz: 5.0, zeta: 0.22, breath: 1.6, amp: 0.02, drift: 0) { p in
        p.squash = 1.0; p.girth = 1.1; p.lidL = 0.72; p.lidR = 0.72; p.lidSlant = -1.1; p.eyeSize = 1.08
        p.browLiftL = -1.05; p.browLiftR = -1.05; p.browTiltL = -0.62; p.browTiltR = -0.62
        // Fists at its sides: arms flung out would take the room it puffs up into.
        p.smile = -0.9; p.mouthWide = 1.2; p.blush = 0.9; p.armL = -0.45; p.armR = -0.45; p.glow = 1.2
    }

    private static let sulking = PetPosture.make(hz: 2.6, zeta: 0.5, breath: 2.8, amp: 0.026, drift: 0.1) { p in
        p.squash = 0.93; p.girth = 1.05; p.lidL = 0.05; p.lidR = 0.05; p.lidSlant = -0.3
        p.browLiftL = -0.6; p.browLiftR = -0.6; p.browTiltL = -0.4; p.browTiltR = -0.4
        p.smile = -1; p.mouthWide = 0.8; p.blush = 0.95; p.armL = -0.75; p.armR = -0.75; p.nod = 0.12; p.glow = 0.95
    }

    private static let longing = PetPosture.make(hz: 4.2, zeta: 0.24, breath: 2.0, amp: 0.018, drift: 0.2) { p in
        p.squash = 1.05; p.eyeSize = 1.24; p.lidL = 1; p.lidR = 1; p.shine = 1; p.browLiftL = 1.2; p.browLiftR = 1.2
        p.smile = 0.95; p.mouthOpen = 0.2; p.mouthWide = 0.95; p.blush = 1; p.armL = -0.2; p.armR = -0.2; p.glow = 1.1
    }

    private static let crying = PetPosture.make(hz: 2.4, zeta: 0.4, breath: 2.0, amp: 0.02, drift: 0.1) { p in
        p.squash = 0.93; p.girth = 1.02; p.lidL = 0.0; p.lidR = 0.0; p.lidSlant = 0.75
        p.browLiftL = 0.75; p.browLiftR = 0.75; p.browTiltL = 0.62; p.browTiltR = 0.62
        p.smile = -1; p.mouthOpen = 0.12; p.mouthWide = 0.95; p.blush = 1.0; p.armL = -0.1; p.armR = -0.1; p.glow = 0.85
    }

    private static let touched = PetPosture.make(hz: 3.6, zeta: 0.3, breath: 2.0, amp: 0.016, drift: 0.1) { p in
        p.squash = 1.02; p.eyeSize = 1.3; p.lidL = 1; p.lidR = 1; p.shine = 1; p.browLiftL = 1.0; p.browLiftR = 1.0
        p.browTiltL = 0.35; p.browTiltR = 0.35; p.smile = 0.2; p.mouthOpen = 0.2; p.mouthWide = 0.5; p.blush = 1.1
        p.glow = 1.0
    }

    private static let calling = PetPosture.make(hz: 4.4, zeta: 0.24, breath: 2.0, amp: 0.016, drift: 0.1) { p in
        p.squash = 1.03; p.eyeSize = 1.2; p.lidL = 1; p.lidR = 1; p.browLiftL = 1.3; p.browLiftR = 1.3
        p.smile = 0.5; p.mouthOpen = 0.36; p.mouthWide = 0.7; p.blush = 0.8; p.armL = 0.2; p.armR = 0.2; p.glow = 1.15
    }

    private static let proud = PetPosture.make(hz: 3.8, zeta: 0.28, breath: 2.0, amp: 0.018, drift: 0.2) { p in
        p.squash = 1.05; p.lidL = 1; p.lidR = 1; p.happy = 1; p.nod = 0.25; p.browLiftL = 0.8; p.browLiftR = 0.8
        p.smile = 1; p.mouthWide = 1.35; p.blush = 1.1; p.armL = -0.5; p.armR = -0.5; p.glow = 1.2
    }

    private static let brimful = PetPosture.make(hz: 2.4, zeta: 0.3, breath: 2.0, amp: 0.02, drift: 0.1) { p in
        p.squash = 0.94; p.girth = 1.08; p.eyeSize = 1.12; p.lidL = 1; p.lidR = 1; p.browLiftL = 1.0; p.browLiftR = 1.0
        p.browTiltL = 0.4; p.browTiltR = 0.4; p.smile = -0.4; p.mouthWide = 0.55; p.blush = 1.15; p.armL = 0.1; p.armR = 0.1
    }

    // MARK: - Movement

    /// What the finite ones move by. The open ones have no movement of their own (`act` shakes them), as
    /// every open behaviour.
    static func root(_ feeling: PetFeeling, elapsed e: Double, room: PetRigRoom) -> Root {
        let s = room.scale
        func hop(_ at: Double, _ height: Double, air: Double = 0.44, k: Double = 0.7) -> Root {
            PetRigActions.hopRoot(e, at: at, crouch: 0.22, air: air, height: height * s, dx: 0, k: k)
        }
        switch feeling {
        case .rubbed, .missedYou:
            return (0, 0, 0)
        case .sulk:
            // The huff: a deep breath in, out through the nose.
            return (0, 0, 0.05 * PetCurve.envelope(e, 2.35, 2.65, 2.7, 2.85) - 0.05 * PetCurve.envelope(e, 2.75, 2.9, 2.95, 3.4))
        case .renewal(let show):
            let gasp = 0.065 * PetCurve.envelope(e, 0.02, 0.22, 0.3, 0.46)
            guard show.kind == .weekly else { return add((0, 0, gasp), add(hop(0.42, 3.0), hop(1.2, 2.0))) }
            // Two leaps, then a dance from foot to foot.
            let sway = PetCurve.envelope(e, 2.15, 2.6, 3.15, 3.65)
            let dance = sin(2 * .pi * 1.5 * (e - 2.15)) * sway
            let bob = abs(sin(2 * .pi * 1.5 * (e - 2.15))) * sway
            return add((1.5 * s * dance, 0.7 * s * bob, gasp - 0.02 * bob), add(hop(0.42, 3.4, air: 0.48), hop(1.25, 3.0)))
        case .lookingForward:
            let toes = 0.03 * PetCurve.envelope(e, 0.1, 0.35, 2.2, 2.6)
            return add((0, 0, toes), add(add(hop(0.3, 1.0, air: 0.3, k: 0.4), hop(0.85, 1.0, air: 0.3, k: 0.4)),
                                         hop(1.4, 1.9, air: 0.36, k: 0.5)))
        case .relieved:
            return add((0, 0, 0.05 * PetCurve.envelope(e, 0, 0.14, 0.2, 0.5)), hop(1.45, 2.6))
        case .needsYou:
            return add(hop(0.05, 2.2, air: 0.44), hop(0.85, 2.2, air: 0.44))
        case .taskDone:
            return add((0, 0, 0.03 * PetCurve.envelope(e, 0.7, 0.95, 1.6, 2.1)), hop(0.05, 2.2))
        case .accountFull:
            let sigh = PetCurve.envelope(e, 1.9, 2.1, 2.15, 2.7)
            return (0, 0, 0.03 * PetCurve.bump(e, 1.6, 2.0) - 0.05 * sigh)
        }
    }

    private static func add(_ a: Root, _ b: Root) -> Root { (a.dx + b.dx, a.lift + b.lift, a.squash + b.squash) }

    static func impulses(_ feeling: PetFeeling) -> [(Double, PetRigSecondary.Spring, Double)] {
        switch feeling {
        case .renewal: return [(1.08, .jiggle, -0.9)]
        case .relieved: return [(2.11, .jiggle, -0.8)]
        case .needsYou: return [(0.67, .jiggle, -0.8), (1.47, .jiggle, -0.8)]
        case .taskDone: return [(0.71, .jiggle, -0.7)]
        default: return []
        }
    }

    // MARK: - Acting

    /// Where the hand is over the pet, −1 its left edge ... 1 its right, with a spring's lag; 0 away.
    static func handSide(_ scene: PetRigPoser) -> Double {
        guard let last = scene.pointer.samples.lastIndex(where: { $0.t <= scene.t }) else { return 0 }
        let x = Double(scene.zone.anchor.x), half = PetBodyGeometry.restHalfWidth * scene.s
        return PetRigGaze.respond(scene.pointer.samples, through: last, at: scene.t, window: 0.4,
                                  spring: PetSpring(omega: 26, zeta: 0.8)) { point in
            PetRigGaze.Look(x: PetCurve.clamp((Double(point.x) - x) / half, -1, 1))
        }.x
    }

    static func act(_ feeling: PetFeeling, _ p: inout PetBody, e: Double, room: PetRigRoom, scene: PetRigPoser) {
        // Reduce Motion keeps the face and drops the shaking.
        let moves: Double = scene.motion.reduceMotion ? 0 : 1
        let away = -room.foodSide
        func wave(_ hz: Double, _ phase: Double = 0) -> Double { sin(2 * .pi * hz * e + phase) }
        switch feeling {
        case .rubbed(let stage):
            rubbed(stage, &p, e: e, moves: moves, hand: handSide(scene))
        case .sulk:
            // Its back to you; one eye peeks round; away again; a huff, and it lets it go.
            let turned = PetCurve.envelope(e, 0, 0.28, 2.6, 3.1) - 0.75 * PetCurve.envelope(e, 1.35, 1.6, 2.0, 2.2)
            p.turn += 1.0 * away * turned
            p.lookX -= 0.9 * away * PetCurve.envelope(e, 1.35, 1.55, 2.0, 2.15)
            let peek = PetCurve.envelope(e, 1.4, 1.5, 2.05, 2.15)
            if away > 0 { p.lidL = max(p.lidL, 0.75 * peek) } else { p.lidR = max(p.lidR, 0.75 * peek) }
            p.cheekPuff += 0.9 * PetCurve.envelope(e, 0.1, 0.4, 2.65, 2.85)
            p.flush += 0.45 * (1 - PetCurve.ramp(e, 0.2, 2.6))
            p.browBold += 0.7 * (1 - PetCurve.ramp(e, 2.6, 3.0))
        case .renewal(let show):
            renewal(show, &p, e: e, dir: room.foodSide, moves: moves)
        case .lookingForward(let color):
            // On its toes, rubbing its hands, eyes up at the dots it counts.
            let rub = PetCurve.envelope(e, 0.1, 0.3, 1.5, 1.7)
            p.armL += -0.5 * rub + 0.35 * wave(4) * rub * moves
            p.armR += -0.5 * rub - 0.35 * wave(4) * rub * moves
            p.lookY += 0.9 * PetCurve.envelope(e, 0.2, 0.35, 1.6, 1.8)
            p.nod += 0.3 * PetCurve.envelope(e, 0.2, 0.4, 1.6, 1.9)
            let joy = PetCurve.envelope(e, 1.7, 1.85, 2.4, 2.75)
            p.armL += 1.4 * joy; p.armR += 1.4 * joy
            p.mouthOpen = max(p.mouthOpen, 0.42 * joy)
            light(&p, .account(color), 0.6 * PetCurve.envelope(e, 0.3, 1.6, 2.2, 2.8))
        case .missedYou:
            // Sobs, and every so often a wail with its head thrown back.
            let cycle = e.truncatingRemainder(dividingBy: 1.9)
            let wail = e < 0.25 ? 0 : PetCurve.envelope(cycle, 0.25, 0.45, 1.15, 1.4)
            let sob = PetCurve.bump(cycle, 1.4, 1.58) + PetCurve.bump(cycle, 1.62, 1.8)
            p.tears += PetCurve.ramp(e, 0.1, 0.5)
            p.pool += PetCurve.ramp(e, 0.5, 5)
            p.mouthOpen += 0.55 * wail
            p.mouthWide += 0.25 * wail
            p.nod += 0.3 * wail
            p.squash += moves * (0.05 * wail - 0.06 * sob)
            p.tremor += moves * 0.5 * wave(9) * wail
            p.armL += 0.75 * wail; p.armR += 0.75 * wail
            p.squeeze = max(p.squeeze, wail)
        case .relieved:
            // It sees you: the tears stop, one eye wiped, the other, and then it is all joy.
            p.tears += 1 - PetCurve.ramp(e, 0.05, 0.9)
            p.pool += 0.8 * (1 - PetCurve.ramp(e, 0.3, 2.0))
            let left = PetCurve.envelope(e, 0.3, 0.56, 0.7, 0.96), right = PetCurve.envelope(e, 0.78, 1.04, 1.18, 1.44)
            p.armL += 1.7 * left; p.armR += 1.7 * right
            p.lidL *= 1 - left; p.lidR *= 1 - right
            p.tilt += 0.06 * (left - right) * moves
            let joy = PetCurve.envelope(e, 1.55, 1.85, 2.5, 2.9)
            p.armL += 1.4 * joy; p.armR += 1.4 * joy
            p.mouthOpen = max(p.mouthOpen, 0.5 * joy)
        case .needsYou:
            // One arm up and waving, the mouth calling.
            let up = PetCurve.envelope(e, 0.02, 0.48, 2.0, 2.4)
            let waving = 1.6 * up + 0.26 * wave(2.8) * up * moves
            if away > 0 { p.armL += waving } else { p.armR += waving }
            p.mouthOpen += 0.14 * wave(3.2) * up
            light(&p, .alert, 0.5 * up)
        case .taskDone:
            let up = PetCurve.envelope(e, 0.1, 0.42, 1.7, 2.1)
            if away > 0 { p.armR += 1.7 * up } else { p.armL += 1.7 * up }
            light(&p, .good, 0.5 * up)
        case .accountFull(let color):
            // Cheeks full to bursting, a shake of the head, and a long breath out.
            let full = PetCurve.envelope(e, 0, 0.25, 1.85, 2.1)
            p.cheekPuff += 0.4 * full
            p.girth += 0.05 * full
            p.belly = max(p.belly, 0.45 * full)
            p.turn += 0.55 * wave(1.8, -0.4) * PetCurve.envelope(e, 0.4, 0.6, 1.5, 1.75)
            p.armL += -0.6 * full; p.armR += -0.6 * full
            p.flush += 0.2 * full
            p.mouthOpen += 0.28 * PetCurve.envelope(e, 1.9, 2.02, 2.3, 2.5)
            light(&p, .account(color), 0.75 * full)
        }
    }

    private static func light(_ p: inout PetBody, _ tint: PetParticle.Tint, _ amount: Double) {
        p.aura = tint
        p.auraLight = max(p.auraLight, amount)
    }

    private static func rubbed(_ stage: PetRubStage, _ p: inout PetBody, e: Double, moves: Double, hand: Double) {
        let on = PetCurve.ramp(e, 0, 0.12)
        func wave(_ hz: Double, _ phase: Double = 0) -> Double { sin(2 * .pi * hz * e + phase) }
        switch stage {
        case .ticklish:
            // Squirming with laughter, leaning out from under the hand, feet kicking.
            p.squeeze = max(p.squeeze, on)
            p.lean += moves * on * (0.075 * wave(5) - 0.13 * hand)
            p.tilt -= moves * on * 0.03 * wave(5, -0.7)
            p.squash += moves * on * 0.028 * wave(10)
            p.mouthOpen += 0.12 * on * wave(5)
            p.armL += on * (0.35 + 0.35 * moves * wave(5, 0.4)); p.armR += on * (0.35 - 0.35 * moves * wave(5, 0.4))
            p.footL += moves * on * 1.3 * max(0, wave(5)); p.footR += moves * on * 1.3 * max(0, -wave(5))
        case .annoyed:
            // No longer funny: a flat stare, a foot tapping, a slap at the hand.
            p.flush += 0.3 * on
            p.browBold += 0.7 * on
            p.cheekPuff += 0.55 * on
            p.tremor += moves * 0.5 * wave(9) * on
            let slap = PetCurve.bump(e.truncatingRemainder(dividingBy: 0.62), 0.12, 0.5) * on
            if hand < 0 { p.armL += 1.6 * slap } else { p.armR += 1.6 * slap }
            p.tilt += moves * 0.05 * (hand < 0 ? -1 : 1) * slap
            if hand < 0 { p.footR += moves * 1.6 * slap } else { p.footL += moves * 1.6 * slap }
        case .furious:
            // Puffed up and red, fists shaking, stamping, and a roar now and then. It grows while the hand
            // goes on.
            let grown = PetCurve.ramp(e, 0, 1.4)
            let cycle = e.truncatingRemainder(dividingBy: 1.5)
            let roar = PetCurve.envelope(cycle, 0.75, 0.95, 1.25, 1.45)
            p.flush += (0.6 + 0.4 * grown) * on
            p.browBold += on
            p.teeth += on * (1 - roar)
            p.mouthOpen += 0.62 * roar
            p.girth += 0.03 * grown + 0.03 * roar
            p.cheekPuff += 0.35 * on
            p.tremor += moves * 0.3 * wave(11) * on
            let step = wave(2.3)
            p.tilt += moves * 0.06 * step * on
            p.footL += moves * 2.6 * max(0, step) * on; p.footR += moves * 2.6 * max(0, -step) * on
            p.squash -= moves * 0.035 * PetCurve.ramp(1 - abs(step), 0.4, 1) * on
            p.armL += on * 0.22 * moves * wave(5.2); p.armR -= on * 0.22 * moves * wave(5.2)
            light(&p, .rage, (0.7 + 0.3 * grown) * on)
        }
    }

    private static func renewal(_ show: PetRenewalShow, _ p: inout PetBody, e: Double, dir: Double, moves: Double) {
        let end = PetFeeling.renewal(show).duration ?? 0
        // A glance at the number, wide-eyed.
        let gasp = PetCurve.envelope(e, 0, 0.08, 0.36, 0.5)
        p.eyeSize += 0.22 * gasp
        p.browLiftL += 0.6 * gasp; p.browLiftR += 0.9 * gasp
        p.lookX += 0.8 * dir * gasp; p.turn += 0.35 * dir * gasp
        // The leaps, arms up, a shout of joy.
        let first = PetCurve.envelope(e, 0.55, 0.72, 1.05, 1.25)
        let second = PetCurve.envelope(e, show.kind == .weekly ? 1.4 : 1.35, 1.55, 1.85, 2.05)
        let up = max(first, second)
        p.armL += 1.5 * up; p.armR += 1.5 * up
        p.happy = max(p.happy, PetRigMoodBeats.eyes(e, open: 0.6, close: end - 0.15))
        p.mouthOpen = max(p.mouthOpen, 0.6 * PetCurve.envelope(e, 0.5, 0.65, end - 1.0, end - 0.6))
        p.footL -= 0.5 * up; p.footR -= 0.5 * up
        if show.kind == .weekly {
            // The dance: one arm, then the other.
            let dance = PetCurve.envelope(e, 2.1, 2.6, 3.15, 3.65)
            let beat = sin(2 * .pi * 1.5 * (e - 2.15))
            p.armL += dance * (0.9 + 0.65 * beat); p.armR += dance * (0.9 - 0.65 * beat)
            p.tilt += 0.09 * beat * dance * moves
            p.footL += 1.1 * max(0, -beat) * dance * moves; p.footR += 1.1 * max(0, beat) * dance * moves
        }
        // The account's light: with several, each in turn, changing on a leap or a beat of the dance.
        if let tint = tint(show, at: e) { light(&p, tint, PetCurve.envelope(e, 0.35, 0.7, end - 0.8, end - 0.1)) }
    }

    /// When a show for several accounts turns to the next one's colour, in the order the changes are
    /// used: the second leap's take-off first, then the beats of the dance (a short show: its landings).
    static func colorBeats(_ kind: PetLimitKind) -> [Double] {
        kind == .weekly ? [1.47, 2.32, 2.98, 2.65, 3.3] : [1.42, 1.08, 1.86]
    }

    /// The colour of the light `e` into the show: over 0.15 s from one account's to the next one's.
    static func tint(_ show: PetRenewalShow, at e: Double) -> PetParticle.Tint? {
        guard var color = show.colors.first else { return nil }
        for (next, beat) in zip(show.colors.dropFirst(), colorBeats(show.kind).prefix(show.colors.count - 1).sorted()) {
            let part = PetCurve.ramp(e, beat - 0.075, beat + 0.075)
            if part <= 0 { break }
            if part < 1 { return .accounts(color, next, part) }
            color = next
        }
        return .account(color)
    }

    // MARK: - Around it

    static func particles(_ feeling: PetFeeling, start: Double, end: Double?, body: PetBody, scene: PetRigPoser,
                          into out: inout PetRigParticles.Extras) {
        let tau = scene.t - start, s = scene.s
        let anchor = scene.zone.anchor
        let away = -scene.foodSide
        let crown = CGPoint(x: Double(anchor.x), y: Double(anchor.y) - 21 * s)
        let alive = (end ?? .infinity) - start
        /// The moments of something that repeats every `every` while the feeling lasts, still in the air.
        func each(_ every: Double, from: Double = 0, life: Double, _ spawn: (Int, Double) -> Void) {
            let first = max(0, Int(((tau - life - from) / every).rounded(.up))), last = Int(((tau - from) / every).rounded(.down))
            guard last >= first, tau >= from else { return }
            for k in first...last where from + Double(k) * every < alive { spawn(k, tau - from - Double(k) * every) }
        }
        switch feeling {
        case .rubbed(.furious):
            each(0.2, life: 0.62) { k, age in steam(age, side: k % 2 == 0 ? -1 : 1, size: 1, body: body, scene: scene, into: &out) }
        case .rubbed(.annoyed):
            each(0.55, from: 0.3, life: 0.62) { k, age in steam(age, side: k % 2 == 0 ? -1 : 1, size: 0.65, body: body, scene: scene, into: &out) }
        case .rubbed(.ticklish):
            break
        case .sulk:
            if tau >= 2.75, tau < 3.4, alive > 2.75 {
                for side in [-1.0, 1.0] { steam(tau - 2.75, side: side, size: 0.8, body: body, scene: scene, into: &out) }
            }
        case .renewal(let show):
            confetti(tau - 0.82, count: show.kind == .weekly ? 9 : 5, colors: show.colors, key: start, scene: scene, into: &out)
            if show.kind == .weekly { confetti(tau - 2.05, count: 8, colors: show.colors, key: start + 1, scene: scene, into: &out) }
            let flash = tau - 0.78
            if flash >= 0, flash < 0.5, let color = show.colors.first {
                let u = flash / 0.5
                out.particles.append(PetParticle(kind: .ring, position: CGPoint(x: Double(anchor.x), y: Double(anchor.y) - 11 * s),
                                                 size: s * PetCurve.mix(8, 13, PetEase.outCubic(u)),
                                                 opacity: 0.8 * (1 - u) * PetCurve.ramp(flash, 0, 0.06), tint: .account(color)))
            }
        case .lookingForward(let color):
            // Three dots over its head light up one by one: soon, soon, now.
            for k in 0..<3 {
                let at = 0.35 + 0.42 * Double(k)
                let o = PetCurve.envelope(tau, 0.1, 0.25, 1.75, 2.0)
                let lit = PetCurve.ramp(tau, at, at + 0.1)
                let pop = 1 + 0.6 * PetCurve.envelope(tau, at, at + 0.08, at + 0.1, at + 0.3)
                guard o > 0.003 else { continue }
                let y = PetRigParticles.belowCeiling(Double(crown.y) - (k == 1 ? 5.4 : 4.4) * s, Double(scene.zone.bounds.minY) + 2 * s)
                out.particles.append(PetParticle(kind: .dot, position: CGPoint(x: Double(anchor.x) + Double(k - 1) * 5 * s, y: y),
                                                 size: 1.25 * s * pop, opacity: o * (0.28 + 0.72 * lit), tint: .account(color)))
            }
            confetti(tau - 1.85, count: 4, colors: [color], key: start, scene: scene, into: &out)
        case .missedYou:
            each(0.24, from: 0.35, life: 0.6) { k, age in tear(age, k: k, body: body, scene: scene, key: start, into: &out) }
        case .relieved:
            for (k, at) in [1.55, 1.8, 2.05].enumerated() where alive > at {
                heart(tau - at, x: [-9.0, 9, 2][k], k: k, crown: crown, scene: scene, into: &out)
            }
        case .needsYou:
            mark(.bang, tau, last: 2.3, tint: .alert, away: away, scene: scene, into: &out)
        case .taskDone:
            mark(.tick, tau - 0.3, last: 1.9, tint: .good, away: away, scene: scene, into: &out)
        case .accountFull:
            each(0.7, from: 0.2, life: 0.7) { k, age in
                guard k < 3 else { return }
                let side = k % 2 == 0 ? away : -away
                let from = PetBodyGeometry(body).point(u: side * 0.8, v: 0.75)
                out.particles.append(PetParticle(kind: .tear, position: CGPoint(x: Double(from.x) + side * (1.6 + 3 * age) * s,
                                                                                y: Double(from.y) + (9 * age * age - 1) * s),
                                                 size: 1.5 * s, opacity: PetCurve.envelope(age, 0, 0.08, 0.5, 0.7), tint: .tear))
            }
            if tau >= 1.95, tau < 2.7 {
                let u = (tau - 1.95) / 0.75
                out.particles.append(PetParticle(kind: .puff, position: CGPoint(x: Double(anchor.x) + away * (8 + 7 * PetEase.outQuad(u)) * s,
                                                                                y: Double(anchor.y) - (7 + 2 * u) * s),
                                                 size: (1.4 + 1.8 * u) * s, opacity: 0.8 * PetCurve.envelope(u, 0, 0.15, 0.5, 1), tint: .steam))
            }
        }
    }

    /// Steam out of the side of its head.
    private static func steam(_ age: Double, side: Double, size: Double, body: PetBody, scene: PetRigPoser,
                              into out: inout PetRigParticles.Extras) {
        let life = 0.6
        guard age >= 0, age < life else { return }
        let s = scene.s, u = age / life
        let still = scene.motion.reduceMotion
        let from = PetBodyGeometry(body).point(u: side * 0.86, v: 0.62)
        let out1 = still ? 2.5 : 1 + 5.5 * PetEase.outCubic(u)
        let p = CGPoint(x: Double(from.x) + side * out1 * s, y: Double(from.y) - (still ? 1 : 3.5 * u) * s)
        out.particles.append(PetParticle(kind: .puff, position: p, size: size * (1.3 + 1.7 * PetEase.outQuad(u)) * s,
                                         opacity: 0.95 * PetCurve.envelope(u, 0, 0.12, 0.35, 1), tint: .steam))
    }

    /// Scraps of the accounts' colours thrown up at the top of a leap, fluttering down.
    private static func confetti(_ tau: Double, count: Int, colors: [Int], key: Double, scene: PetRigPoser,
                                 into out: inout PetRigParticles.Extras) {
        guard tau >= 0, tau < 2, !colors.isEmpty else { return }
        let s = scene.s, still = scene.motion.reduceMotion
        let zone = scene.zone
        for i in 0..<count {
            let r = { (k: Int) in PetRigParticles.hash(scene.seed, key, 200 + i * 9 + k) }
            let life = 1.2 + 0.6 * r(0)
            guard tau < life else { continue }
            // Thrown out of its hands to both sides, clear of the face, slowed by the air, then falling at a
            // steady flutter. Under the strip's ceiling there is hardly any room above its head, so they fly
            // sideways past its shoulders, each at its own speed and moment and to its own height.
            let age = still ? tau : tau - 0.18 * r(7)
            guard age >= 0 else { continue }
            let side: Double = i % 2 == 0 ? -1 : 1
            let size = (1.15 + 0.5 * r(5)) * s
            let crown = Double(zone.anchor.y) - 21 * s
            let room = max(0, crown - Double(zone.bounds.minY) - 1.4 * size - 0.5)
            let spread = side * (1 + 9 * (Double(i) + r(1)) / Double(count)) * s
            let reach = still ? 1 : 1 - exp(-age / (0.18 + 0.16 * r(8)))
            // From where the hands are to a height of its own under the ceiling.
            let from = 5 * s, rise = min((5 + 4 * r(2)) * s, room * (0.2 + 0.8 * r(2)))
            let fall = still ? 0 : (9 + 6 * r(3)) * s * max(0, age - 0.18)
            var x = Double(zone.anchor.x) + side * 9.5 * s + spread * reach + (still ? 0 : 1.2 * s * sin(2 * .pi * (1.2 + r(4)) * age))
            var y = crown + from - (from + rise) * reach + fall
            y = min(PetRigParticles.belowCeiling(y, Double(zone.bounds.minY) + size), Double(zone.anchor.y) - 0.6 * s)
            x = PetCurve.clamp(x, Double(zone.bounds.minX) + 1.3 * size + 0.6, Double(zone.bounds.maxX) - 1.3 * size - 0.6)
            out.particles.append(PetParticle(kind: .confetti, position: CGPoint(x: x, y: y), size: size,
                                             opacity: PetCurve.envelope(age, 0, 0.05, life - 0.35, life),
                                             angle: 2 * .pi * r(6) + (still ? 0 : (r(1) - 0.5) * 9 * tau), tint: .account(colors[i % colors.count])))
        }
    }

    /// A tear flung from the corner of an eye.
    private static func tear(_ age: Double, k: Int, body: PetBody, scene: PetRigPoser, key: Double,
                             into out: inout PetRigParticles.Extras) {
        guard age >= 0, age < 0.6 else { return }
        let s = scene.s, side: Double = k % 2 == 0 ? -1 : 1
        let from = PetBodyGeometry(body).point(u: side * 0.72, v: 0.28)
        let r = PetRigParticles.hash(scene.seed, key, 400 + k % 16)
        if scene.motion.reduceMotion { return }
        let vx = side * (11 + 5 * r), vy = -(15 + 6 * r)
        let p = CGPoint(x: Double(from.x) + (side * 1.5 + vx * age) * s, y: Double(from.y) + (vy * age + 0.5 * 95 * age * age) * s)
        out.particles.append(PetParticle(kind: .tear, position: p, size: (1.35 + 0.4 * r) * s,
                                         opacity: PetCurve.envelope(age, 0, 0.06, 0.45, 0.6),
                                         angle: atan2(vx, vy + 95 * age) * -1, tint: .tear))
    }

    private static func heart(_ tau: Double, x: Double, k: Int, crown: CGPoint, scene: PetRigPoser,
                              into out: inout PetRigParticles.Extras) {
        guard tau >= 0, tau < 1.1 else { return }
        let s = scene.s, u = tau / 1.1
        let still = scene.motion.reduceMotion
        let size = 2.3 * s * (still ? 1 : PetEase.outBack(min(1, tau / 0.18)))
        let y = Double(crown.y) + 4 * s - (still ? 0 : 7 * s * PetEase.outQuad(u))
        out.particles.append(PetParticle(kind: .heart, position: CGPoint(
            x: Double(crown.x) + x * s + (still ? 0 : 0.8 * s * sin(2 * .pi * 1.1 * tau + Double(k))),
            y: PetRigParticles.belowCeiling(y, Double(scene.zone.bounds.minY) + size + 0.5)),
            size: size, opacity: PetCurve.envelope(u, 0, 0.08, 0.6, 1), angle: 0.16 * sin(2 * .pi * tau), tint: .heart))
    }

    /// A sign it holds up beside its head, on the side away from the numbers.
    private static func mark(_ kind: PetParticle.Kind, _ tau: Double, last: Double, tint: PetParticle.Tint, away: Double,
                             scene: PetRigPoser, into out: inout PetRigParticles.Extras) {
        guard tau >= 0, tau < last else { return }
        let s = scene.s
        let grow = scene.motion.reduceMotion ? 1 : PetEase.outBack(min(1, tau / 0.2))
        let beat = scene.motion.reduceMotion ? 0 : 0.12 * PetCurve.bump(tau.truncatingRemainder(dividingBy: 0.8), 0, 0.3)
        let size = 3.7 * s * grow * (1 + beat)
        let y = max(Double(scene.zone.anchor.y) - 17.5 * s, Double(scene.zone.bounds.minY) + 5.4 * s)
        out.particles.append(PetParticle(kind: kind, position: CGPoint(x: Double(scene.zone.anchor.x) + away * 14.8 * s, y: y),
                                         size: size, opacity: 1 - PetCurve.ramp(tau, last - 0.25, last),
                                         angle: 0.12 * away, tint: tint))
    }
}
