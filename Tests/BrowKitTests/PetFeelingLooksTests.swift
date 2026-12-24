// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI
import XCTest
@testable import BrowKit

/// How a feeling looks: each unlike the pet at rest at the size it really has, itself without shaking under
/// Reduce Motion, and gone when it is over.
final class PetFeelingLooksTests: XCTestCase {
    private let zones = PetStage.zones(PetStage.frames(.beside), PetStage.aggregate(left: 41))

    func testAngerTearsAndTheAccountsLightShow() {
        let rig = PetRig()
        func pose(_ feeling: PetFeeling, _ elapsed: Double) -> PetFrame {
            PetZoneSweepTests.script(for: .feeling(feeling)).pose(rig, at: 5 + elapsed, zones: zones)
        }
        let rage = pose(.rubbed(.furious), 1.6)
        XCTAssertGreaterThan(rage.pet.flush, 0.8)
        XCTAssertGreaterThan(rage.pet.girth, 1.08)
        XCTAssertLessThan(rage.pet.browTiltL, -0.6)
        XCTAssertTrue(rage.particles.contains { $0.tint == .steam })
        let tears = pose(.missedYou, 2)
        XCTAssertGreaterThan(tears.pet.tears, 0.9)
        XCTAssertGreaterThan(tears.pet.browTiltL, 0.5)
        XCTAssertTrue(tears.particles.contains { $0.kind == .tear })
        let show = pose(.renewal(PetRenewalShow(kind: .weekly, colors: [2])), 1.2)
        XCTAssertEqual(show.pet.aura, .account(2))
        XCTAssertTrue(show.particles.contains { $0.kind == .confetti && $0.tint == .account(2) })
    }

    /// And it is drawn: red over the crown, blue on the cheeks, the account's colour around it, none of
    /// which a pet at rest has.
    @MainActor
    func testTheColoursOfTheFeelingsAreDrawn() throws {
        func count(_ behaviour: PetBehaviour, _ elapsed: Double, _ matches: (Int, Int, Int) -> Bool) throws -> Int {
            let frame = PetZoneSweepTests.script(for: behaviour).pose(PetRig(), at: 5 + elapsed, zones: zones)
            let bytes = [UInt8](try PetStage.bytes(PetStage.bitmap(PetCanvas(frame: frame).background(Color.black), scale: 2)))
            var found = 0
            for pixel in stride(from: 0, to: bytes.count, by: 4) where matches(Int(bytes[pixel]), Int(bytes[pixel + 1]), Int(bytes[pixel + 2])) { found += 1 }
            return found
        }
        let red = { (r: Int, g: Int, b: Int) -> Bool in r > 170 && r - g > 70 && r - b > 70 }
        let blue = { (r: Int, g: Int, b: Int) -> Bool in b > 170 && b - r > 70 }
        let green = { (r: Int, g: Int, b: Int) -> Bool in g > 120 && g - r > 60 && g - b > 60 }
        XCTAssertGreaterThan(try count(.feeling(.rubbed(.furious)), 1.6, red), 600, "the flush, beyond its light")
        XCTAssertGreaterThan(try count(.feeling(.missedYou), 2, blue), 180, "the streams, beyond the drops")
        XCTAssertGreaterThan(try count(.feeling(.renewal(PetRenewalShow(kind: .weekly, colors: [2]))), 1.5, green), 100)
        for colour in [red, blue, green] { XCTAssertLessThan(try count(.idle(.content), 3, colour), 10) }
    }

    /// With several accounts the light passes from one colour to the next, never in one frame, and only on a
    /// leap or a beat of the dance.
    func testTheAccountsColoursPassIntoEachOther() {
        for kind in [PetLimitKind.weekly, .fiveHour] {
            for count in 1...6 {
                let show = PetRenewalShow(kind: kind, colors: Array(0..<count))
                let tints = (0..<250).compactMap { PetRigFeelings.tint(show, at: Double($0) / 60) }
                var seen: [Int] = []
                for (a, b) in zip(tints, tints.dropFirst()) {
                    if case .account(let x) = a, case .account(let y) = b { XCTAssertEqual(x, y, "\(count) accounts: a jump") }
                }
                for case .account(let color) in tints where seen.last != color { seen.append(color) }
                XCTAssertEqual(seen, Array(0..<min(count, PetRigFeelings.colorBeats(kind).count + 1)))
            }
        }
    }

    /// Thrown in the strip, where there is no room above its head, the scraps open to both sides instead of
    /// lining up under the ceiling.
    func testTheConfettiOpensUnderTheStripsCeiling() throws {
        let strip = try XCTUnwrap(zones.strip)
        let script = PetZoneSweepTests.script(for: .feeling(.renewal(PetRenewalShow(kind: .weekly, colors: [1]))))
        for tau in [0.95, 1.05, 1.15, 1.25, 1.35] {
            let scraps = script.pose(PetRig(), at: 5 + tau, zones: zones).particles.filter { $0.kind == .confetti && $0.opacity > 0.3 }
            XCTAssertGreaterThanOrEqual(scraps.count, 6)
            let tops = scraps.map { Double($0.position.y) - $0.size - Double(strip.bounds.minY) }
            XCTAssertLessThanOrEqual(tops.filter { $0 < 2 }.count, 3, "\(tau) s: \(tops)")
            if tau > 1 { XCTAssertGreaterThan((tops.max() ?? 0) - (tops.min() ?? 0), 3, "\(tau) s: \(tops)") }
            let onTheFace = scraps.filter { abs($0.position.x - strip.anchor.x) < 6 * strip.scale }
            XCTAssertTrue(onTheFace.isEmpty, "\(tau) s: thrown clear of its face")
        }
    }

    /// Every feeling hands back a pet at rest: no flush, tears or colour left a second after it.
    func testNothingIsLeftBehind() {
        let rig = PetRig()
        for feeling in PetFeelingReels.kinds {
            var script = PetZoneSweepTests.script(for: .feeling(feeling))
            let end = 5 + (feeling.duration ?? 3)
            script.add(end, .idle(.content))
            let p = script.pose(rig, at: end + 1, zones: zones).pet
            for (name, value) in [("flush", p.flush), ("tears", p.tears), ("pool", p.pool), ("teeth", p.teeth), ("brows", p.browBold),
                                  ("light", p.auraLight)] {
                XCTAssertEqual(value, 0, accuracy: 0.01, "\(feeling): \(name)")
            }
        }
    }

    /// Reduce Motion: the face tells it, the body stays put.
    func testReduceMotionKeepsTheFaceAndDropsTheShaking() {
        let rig = PetRig()
        for feeling in PetFeelingReels.kinds {
            let script = PetZoneSweepTests.script(for: .feeling(feeling))
            var previous: PetBody?
            for n in 20..<60 {
                let p = script.pose(rig, at: 5 + Double(n) / 30, zones: zones, motion: PetMotion(reduceMotion: true)).pet
                XCTAssertEqual(p.lift, 0, accuracy: 0.01, "\(feeling)")
                XCTAssertEqual(p.tremor, 0, accuracy: 0.001, "\(feeling)")
                if let previous { XCTAssertLessThan(abs(p.x - previous.x), 0.3, "\(feeling)") }
                previous = p
            }
        }
        let rage = PetZoneSweepTests.script(for: .feeling(.rubbed(.furious)))
            .pose(rig, at: 6.6, zones: zones, motion: PetMotion(reduceMotion: true)).pet
        XCTAssertGreaterThan(rage.flush, 0.8)
    }

    /// The frames each feeling is drawn at: never more than an action's 60, less on battery and in Low
    /// Power Mode, and back to rest after it.
    func testFeelingsAreDrawnAsActions() {
        for feeling in PetFeelingReels.kinds {
            let timeline = PetTimeline(segments: [PetSegment(start: 0, behaviour: .feeling(feeling))])
            func rate(_ change: (inout PetFrameConditions) -> Void) -> PetFrameRate {
                var conditions = PetFrameConditions()
                change(&conditions)
                return PetFramePolicy.rate(timeline, at: 0.2, gates: PetFrameGates(), conditions: conditions)
            }
            XCTAssertEqual(rate { _ in }, .fps(60), "\(feeling)")
            XCTAssertEqual(rate { $0.lowPower = true }, .fps(30))
            XCTAssertEqual(rate { $0.reduceMotion = true }, .fps(30))
        }
    }
}
