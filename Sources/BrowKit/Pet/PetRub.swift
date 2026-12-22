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

    /// The pointer moved to `point`; `feet` and `scale` are where the pet stands.
    mutating func move(to point: CGPoint, feet: CGPoint, scale: Double, at t: TimeInterval) -> Bool {
        let reach = PetTuning.Rub.reach
        let half = PetBodyGeometry.restHalfWidth, tall = PetBodyGeometry.restHeight + PetBodyGeometry.restFeet
        // In points at scale 1 from the feet, y up, so the strip's pet and the panel's are one.
        let here = CGPoint(x: Double(point.x - feet.x) / scale, y: Double(feet.y - point.y) / scale)
        defer { previous = here }
        let box = CGRect(x: -half - reach, y: -reach, width: 2 * (half + reach), height: tall + 2 * reach)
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

/// How much rubbing the pet has had: heat that each stroke adds to and time takes away. Remembered a
/// while after the hand stops, so a hand that comes back to a pet it has just annoyed finds it annoyed.
struct PetRub: Sendable, Equatable {
    private var heat = 0.0
    private(set) var last: TimeInterval?

    mutating func stroke(at t: TimeInterval) {
        let rested = last.map { max(0, t - $0) } ?? 0
        heat = min(PetTuning.Rub.maximum, max(0, heat - rested * PetTuning.Rub.cooling) + 1)
        last = t
    }

    /// When the hand will have stopped, if no other stroke comes.
    var endsAt: TimeInterval? { last.map { $0 + PetTuning.Rub.stops } }

    func isOn(at t: TimeInterval) -> Bool { endsAt.map { t < $0 - 1e-9 } ?? false }

    var stage: PetRubStage {
        heat >= PetTuning.Rub.furious ? .furious : heat >= PetTuning.Rub.annoyed ? .annoyed : .ticklish
    }
}
