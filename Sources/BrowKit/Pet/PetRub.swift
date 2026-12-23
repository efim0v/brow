// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import CoreGraphics
import Foundation

/// Tells strokes over the pet from a pointer that hovers, trembles or passes by. Fed the pointer's
/// moves by `PetController`, it answers true at each stroke of a hand going back and forth; it needs
/// no clock of its own and no timer, so a pointer that is not over the pet costs one comparison.
///
/// A stroke counts only when it answers one the other way, so crossing the pet once, however fast, is
/// passing by. Both axes are watched: rubbing its head up and down counts too.
struct PetStrokes: Sendable, Equatable {
    /// One axis: how far the pointer has gone over the pet since it last turned.
    private struct Leg: Sendable, Equatable {
        /// −1 or 1; 0 before the first move.
        var direction = 0.0
        /// Travelled over the pet in `direction`, in points at scale 1.
        var length = 0.0
        /// Come back since the furthest point: a turn once it is more than `Rub.turn`.
        var back = 0.0
        var counted = false
        var lastStroke: (t: TimeInterval, direction: Double)?

        static func == (a: Leg, b: Leg) -> Bool {
            a.direction == b.direction && a.length == b.length && a.back == b.back && a.counted == b.counted
                && a.lastStroke?.t == b.lastStroke?.t && a.lastStroke?.direction == b.lastStroke?.direction
        }

        /// Takes a move of `delta` over the pet; true when it completes a stroke that answers one the
        /// other way.
        mutating func move(_ delta: Double, body: Double, at t: TimeInterval) -> Bool {
            guard delta != 0 else { return false }
            let sign: Double = delta > 0 ? 1 : -1
            if direction == 0 { direction = sign }
            if sign == direction {
                length += abs(delta) - min(back, abs(delta))
                back = max(0, back - abs(delta))
            } else {
                back += abs(delta)
                guard back > PetTuning.Rub.turn else { return false }
                direction = sign
                length = back
                back = 0
                counted = false
            }
            guard !counted, length >= PetTuning.Rub.strokeLength * body else { return false }
            counted = true
            defer { lastStroke = (t, direction) }
            guard let last = lastStroke else { return false }
            return last.direction != direction && t - last.t <= PetTuning.Rub.backWithin
        }
    }

    private var across = Leg()
    private var along = Leg()
    private var previous: CGPoint?
    private var last: TimeInterval = -.infinity

    private static let half = PetBodyGeometry.restHalfWidth
    private static let tall = PetBodyGeometry.restHeight + PetBodyGeometry.restFeet
    /// Where the pointer strokes it, in points at scale 1 from the feet, y up.
    private static let box = CGRect(x: -half, y: 0, width: 2 * half, height: tall)
        .insetBy(dx: -PetTuning.Rub.reach, dy: -PetTuning.Rub.reach)

    /// `point` from the feet, at scale 1, so the strip's pet and the panel's are one.
    private static func local(_ point: CGPoint, feet: CGPoint, scale: Double) -> CGPoint {
        CGPoint(x: Double(point.x - feet.x) / scale, y: Double(feet.y - point.y) / scale)
    }

    /// How far `point` is from where it strokes the pet, in points at scale 1; 0 on it.
    static func distance(of point: CGPoint, feet: CGPoint, scale: Double) -> Double {
        let here = local(point, feet: feet, scale: scale)
        return hypot(max(box.minX - here.x, 0, here.x - box.maxX), max(box.minY - here.y, 0, here.y - box.maxY))
    }

    /// The pointer moved to `point`; `feet` and `scale` are where the pet stands.
    mutating func move(to point: CGPoint, feet: CGPoint, scale: Double, at t: TimeInterval) -> Bool {
        let half = Self.half, tall = Self.tall, box = Self.box
        let here = Self.local(point, feet: feet, scale: scale)
        defer { previous = here }
        guard let from = previous, box.contains(here) || box.contains(from) else { return false }
        // Only the part of the move that is over the pet, so a wide sweep counts for the pet's width.
        func over(_ a: Double, _ b: Double, _ lo: Double, _ hi: Double) -> Double { min(max(b, lo), hi) - min(max(a, lo), hi) }
        let dx = over(from.x, here.x, box.minX, box.maxX), dy = over(from.y, here.y, box.minY, box.maxY)
        let strokedAcross = across.move(dx, body: 2 * half, at: t)
        let strokedAlong = along.move(dy, body: tall, at: t)
        guard strokedAcross || strokedAlong, t - last >= PetTuning.Rub.refractory else { return false }
        last = t
        return true
    }

    /// The pet moved under the pointer (the hop into the panel): the next move is measured from there,
    /// and the strokes so far still count.
    mutating func petMoved() { previous = nil }
}

/// How much rubbing the pet has had: heat that each stroke adds to and time takes away. A hand that
/// comes back to a pet it has just tickled finds it a little warm still; a sulk that has played to its
/// end forgives everything.
struct PetRub: Sendable, Equatable {
    private var heat = 0.0
    private(set) var last: TimeInterval?
    /// Strokes since the hand last stopped.
    private var run = 0

    mutating func stroke(at t: TimeInterval) {
        let rested = last.map { max(0, t - $0) } ?? 0
        run = rested < PetTuning.Rub.stops ? run + 1 : 1
        heat = min(PetTuning.Rub.maximum, max(0, heat - rested * PetTuning.Rub.cooling) + 1)
        last = t
    }

    /// When the hand will have stopped, if no other stroke comes.
    var endsAt: TimeInterval? { last.map { $0 + PetTuning.Rub.stops } }

    /// Whether it is being rubbed: one stroke is a pointer that went over it and came back.
    func isOn(at t: TimeInterval) -> Bool { run >= PetTuning.Rub.fromStrokes && endsAt.map { t < $0 - 1e-9 } ?? false }

    var stage: PetRubStage {
        heat >= PetTuning.Rub.furious ? .furious : heat >= PetTuning.Rub.annoyed ? .annoyed : .ticklish
    }

    /// `stage` starts: whatever the heat was, the next stage is at least two more strokes away.
    mutating func enter(_ stage: PetRubStage) {
        switch stage {
        case .ticklish: heat = min(heat, PetTuning.Rub.annoyed - 2)
        case .annoyed: heat = min(max(heat, PetTuning.Rub.annoyed), PetTuning.Rub.furious - 2)
        case .furious: break
        }
    }

    mutating func forgive() { heat = 0 }
}

/// The pointer on the pet in the closed strip, where hovering opens the panel and the pet would hop
/// away from under the hand: how long the opening waits, so that it can be stroked there.
struct PetHand: Sendable, Equatable {
    private var arrived: TimeInterval?
    private var moved: TimeInterval = 0
    private var stroked: TimeInterval = 0

    /// - Parameter distance: from where it strokes the pet (`PetStrokes.distance`). A stroke overshoots
    ///   the body, so the pointer has left only a little way beyond it.
    mutating func move(distance: Double, stroke: Bool, at t: TimeInterval) {
        if distance > PetTuning.Hand.leaves { arrived = nil }
        if distance == 0, arrived == nil { arrived = t }
        moved = t
        if stroke { stroked = t }
    }

    mutating func leave() { arrived = nil }

    var isOn: Bool { arrived != nil }

    /// Until when the panel stays shut: the pointer has rested, or has moved about for a while without
    /// stroking. nil with the pointer elsewhere.
    var opensAt: TimeInterval? {
        arrived.map { min(moved + PetTuning.Hand.rests, max($0, stroked) + PetTuning.Hand.lingers) }
    }
}
