// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI
import XCTest
@testable import BrowKit

/// Every feeling as a short looping reel: a second of the pet at rest, the feeling as the brain plays it,
/// and rest again. `PetShowreelTests` films them (`PET_SHOWREEL_ONLY=feelings`): on the strip at its real
/// size, close up, and the rubbing in the open panel too; and lays each out as a contact sheet.
enum PetFeelingReels {
    struct Feeling {
        var name: String
        var reel: PetReel
        /// The moments of the contact sheet.
        var stills: [Double]
        /// The panel's words at `t`.
        var words: (Double) -> PetText.Header?
    }

    /// One of each kind, with what it carries, for the sweeps.
    static let kinds: [PetFeeling] = [
        .rubbed(.ticklish), .rubbed(.annoyed), .rubbed(.furious), .sulk,
        .renewal(PetRenewalShow(kind: .weekly, colors: [1])), .renewal(PetRenewalShow(kind: .weeklyModel, colors: [5])),
        .renewal(PetRenewalShow(kind: .fiveHour, colors: [2])), .renewal(PetRenewalShow(kind: .weekly, colors: [0, 1, 2, 3])),
        .lookingForward(color: 1), .missedYou, .relieved, .needsYou, .taskDone, .accountFull(color: 3),
    ]

    /// The pointer drawn back and forth over the pet standing at `feet`, `rate` strokes a second.
    static func rub(_ script: inout PetReelScript, from: Double, to: Double, feet: CGPoint, scale: Double, rate: Double = 5.5) {
        var t = from
        while t <= to {
            let x = Double(feet.x) + 11 * scale * sin(.pi * rate * (t - from)) * min(1, (t - from) / 0.15)
            let y = Double(feet.y) - (11 + 2.5 * sin(2.3 * t)) * scale
            script.pointer.append(PetPointerSample(t: t, location: CGPoint(x: x, y: y)))
            t += 1.0 / 120
        }
    }

    static func reel(_ script: PetReelScript, _ duration: Double, left: Double = 41, right: Double = 63,
                     change: (at: Double, left: Double, right: Double)? = nil) -> PetReel {
        PetReel(script: script, duration: duration, frames: PetStage.frames(.beside), readouts: { t in
            if let change, t >= change.at { return PetStage.aggregate(left: change.left, right: change.right) }
            return PetStage.aggregate(left: left, right: right)
        })
    }

    static func rubbing(feet: CGPoint, scale: Double) -> Feeling {
        let on = 1.0, annoyed = on + 1.3, furious = annoyed + 1.3, off = furious + 3.0
        var script = PetReelScript([(0, .idle(.content)), (on, .feeling(.rubbed(.ticklish))),
                                    (annoyed, .feeling(.rubbed(.annoyed))), (furious, .feeling(.rubbed(.furious))),
                                    (off + 0.7, .feeling(.sulk)), (off + 0.7 + PetTuning.Feelings.sulk, .idle(.content))])
        script.pointerPath([(0.35, Double(feet.x) + 90, Double(feet.y) + 70), (0.8, Double(feet.x) + 6, Double(feet.y) - 8 * scale)])
        script.cue(0.6, .notice)
        rub(&script, from: 0.82, to: off, feet: feet, scale: scale)
        script.pointerPath([(off, Double(feet.x), Double(feet.y) - 10 * scale), (off + 0.6, Double(feet.x) + 130, Double(feet.y) + 100)])
        script.cue(off + 0.5, .release)
        return Feeling(name: "rubbed", reel: reel(script, off + 0.7 + PetTuning.Feelings.sulk + 0.8),
                       stills: [0.3, on + 0.35, on + 0.8, annoyed + 0.45, annoyed + 1.0, furious + 0.4, furious + 1.1, furious + 1.75,
                                off + 1.1, off + 2.4, off + 3.55, off + 4.4],
                       words: { t in
                           let (word, detail): (String, String)
                           switch t {
                           case ..<on: (word, detail) = ("Content", "Ate 3 % · 2 min ago")
                           case ..<annoyed: (word, detail) = ("Ticklish", "Hee hee")
                           case ..<furious: (word, detail) = ("Annoyed", "That is enough")
                           case ..<(off + 0.7): (word, detail) = ("Furious", "Hands off!")
                           case ..<(off + 0.7 + PetTuning.Feelings.sulk): (word, detail) = ("Sulking", "Give it a moment")
                           default: (word, detail) = ("Content", "Ate 3 % · 2 min ago")
                           }
                           return PetText.Header(word: word, detail: detail, moment: nil)
                       })
    }

    static func once(_ name: String, _ feeling: PetFeeling, stills: [Double], tail: Double = 0.7,
                     reel make: (PetReelScript, Double) -> PetReel = { reel($0, $1) }) -> Feeling {
        let length = feeling.duration ?? 3
        let script = PetReelScript([(0, .idle(.content)), (1, .feeling(feeling)), (1 + length, .idle(.content))])
        return Feeling(name: name, reel: make(script, 1 + length + tail), stills: stills.map { 1 + $0 }, words: { _ in nil })
    }

    @MainActor static var all: [Feeling] {
        let strip = PetStage.zones(PetStage.frames(.beside), PetStage.aggregate(left: 41)).strip!
        let tears = 4.5
        var missed = PetReelScript([(0, .feeling(.missedYou)), (tears, .feeling(.relieved)),
                                    (tears + PetTuning.Feelings.relieved, .idle(.content))])
        missed.pointerPath([(tears - 0.75, 330, 160), (tears - 0.1, 150, 62), (tears + 2.6, 152, 60), (tears + 3.3, 330, 170)])
        missed.cue(tears + 0.1, .notice)
        missed.cue(tears + 3.0, .release)
        return [
            rubbing(feet: strip.anchor, scale: Double(strip.scale)),
            once("weekly", .renewal(PetRenewalShow(kind: .weekly, colors: [1])),
                 stills: [0.2, 0.75, 0.95, 1.2, 1.6, 1.85, 2.4, 2.75, 3.1, 3.7]) { reel($0, $1, right: 96, change: (1, 41, 0)) },
            once("five-hour", .renewal(PetRenewalShow(kind: .fiveHour, colors: [2])),
                 stills: [0.2, 0.7, 0.95, 1.2, 1.5, 2.1]) { reel($0, $1, left: 88, change: (1, 0, 63)) },
            once("together", .renewal(PetRenewalShow(kind: .weekly, colors: [0, 1, 2, 3])),
                 stills: [0.75, 1.0, 1.6, 2.4, 2.8, 3.2]) { reel($0, $1, right: 96, change: (1, 41, 0)) },
            once("looking-forward", .lookingForward(color: 1), stills: [0.25, 0.5, 0.95, 1.4, 1.75, 2.1]) { reel($0, $1, right: 93) },
            Feeling(name: "missed-you", reel: reel(missed, tears + PetTuning.Feelings.relieved + 0.8),
                    stills: [0.35, 0.9, 1.6, 2.6, 3.6, 4.4, tears + 0.25, tears + 0.7, tears + 1.1, tears + 1.75, tears + 2.3, tears + 3.2],
                    words: { t in
                        t < tears ? PetText.Header(word: "In tears", detail: "Brow was closed for 3 days", moment: nil) : nil
                    }),
            once("needs-you", .needsYou, stills: [0.2, 0.45, 0.8, 1.1, 1.6, 2.1]),
            once("task-done", .taskDone, stills: [0.2, 0.45, 0.8, 1.2, 1.7, 2.1]),
            once("account-full", .accountFull(color: 3), stills: [0.2, 0.6, 1.1, 1.6, 2.1, 2.5]),
        ]
    }

    /// Close up on the pet's wing, and the strip at its real size.
    static let close = CGRect(x: 88, y: 0, width: 72, height: 40)
    static let real = CGRect(x: 236 - 170, y: 0, width: 340, height: 52)

    @MainActor static func sheet(_ feeling: Feeling) throws -> CGImage {
        let rig = PetRig()
        let cells = try feeling.stills.map { t in
            (try PetStage.image(feeling.reel.scene(rig, at: t, crop: close), scale: 5), String(format: "%.2f s", t))
        }
        let small = try feeling.stills.map { t in
            (try PetStage.image(feeling.reel.scene(rig, at: t, crop: close), scale: 2), "")
        }
        let columns = min(6, feeling.stills.count)
        let view = VStack(alignment: .leading, spacing: 0) {
            PetStage.Sheet(title: "\(feeling.name), 5x", cells: cells, columns: columns, labelSize: 15)
            PetStage.Sheet(title: "real size at 2x", cells: small, columns: feeling.stills.count, labelSize: 12)
        }.background(Color.black)
        return try PetStage.image(view, scale: 1)
    }
}
