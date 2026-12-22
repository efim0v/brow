// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import CoreGraphics
import GroveCore
import XCTest
@testable import BrowKit

/// When the pet feels something: the brain's side of `PetFeeling`, and the pure sensors that feed it.
final class PetFeelingsTests: XCTestCase {
    typealias F = PetTuning.Feelings

    private func feelings(_ pet: PetHarness, _ range: ClosedRange<TimeInterval>) -> [(at: Double, feeling: PetFeeling)] {
        pet.played(range).compactMap { segment in
            guard case .feeling(let feeling) = segment.behaviour else { return nil }
            return (segment.start, feeling)
        }
    }

    private func stroke(_ pet: inout PetHarness, from: Double, to: Double, every: Double = 0.18) {
        var t = from
        while t <= to {
            pet.send(.stroke, at: t)
            t += every
        }
    }

    // MARK: The hand

    /// Rubbed on and on: ticklish with the first stroke, then annoyed, then furious; when the hand stops,
    /// a sulk, and then as before.
    func testRubbingGoesFromTicklishToFuriousAndEndsInASulk() throws {
        var pet = PetHarness()
        pet.start()
        stroke(&pet, from: 10, to: 16)
        pet.run(to: 30)
        let played = feelings(pet, 0...30)
        XCTAssertEqual(played.map(\.feeling), [.rubbed(.ticklish), .rubbed(.annoyed), .rubbed(.furious), .sulk])
        XCTAssertEqual(played[0].at, 10, accuracy: 0.001, "it answers the hand at once")
        XCTAssertEqual(played[1].at, 11.1, accuracy: 0.5)
        XCTAssertEqual(played[2].at, 12.4, accuracy: 0.6)
        XCTAssertEqual(played[3].at, 16 + PetTuning.Rub.stops, accuracy: 0.2, "it sulks as soon as the hand has stopped")
        XCTAssertEqual(pet.behaviour(at: played[3].at + F.sulk + 0.1), .idle(.content))
    }

    /// A short tickle is only a tickle: no sulk after it.
    func testAShortTickleEndsWithoutASulk() {
        var pet = PetHarness()
        pet.start()
        stroke(&pet, from: 10, to: 10.6)
        pet.run(to: 20)
        XCTAssertEqual(feelings(pet, 0...20).map(\.feeling), [.rubbed(.ticklish)])
        XCTAssertEqual(pet.behaviour(at: 12), .idle(.content))
    }

    /// A click on a furious pet is still a boop, and after it the hand's strokes go on where they were.
    func testABoopGetsThroughTheRubbing() {
        var pet = PetHarness()
        pet.start()
        stroke(&pet, from: 10, to: 14)
        pet.send(.boop, at: 14.1)
        XCTAssertEqual(pet.behaviour(at: 14.1), .boop(giggle: false))
        stroke(&pet, from: 14.2, to: 15.2)
        XCTAssertEqual(pet.behaviour(at: 15.2), .feeling(.rubbed(.furious)))
    }

    /// Rubbing never takes a meal from it, and asleep it only opens an eye, at the pace a click may open it.
    func testRubbingLeavesMealsAndSleepAlone() throws {
        var pet = PetHarness()
        pet.accounts = [.init(id: "a", five: 10)]
        pet.start()
        pet.accounts[0].five = 20
        pet.run(to: 200)
        let meal = try XCTUnwrap(pet.played(0...200).first { if case .eat = $0.behaviour { return true }; return false })
        var rubbed = PetHarness()
        rubbed.accounts = [.init(id: "a", five: 10)]
        rubbed.start()
        rubbed.accounts[0].five = 20
        stroke(&rubbed, from: meal.start + 0.2, to: meal.start + 1.5)
        XCTAssertEqual(rubbed.behaviour(at: meal.start + 1.5), meal.behaviour, "still the meal")

        var asleep = PetHarness()
        asleep.accounts = [.init(id: "a", five: 100)]
        asleep.start()
        stroke(&asleep, from: 60, to: 64)
        XCTAssertTrue(feelings(asleep, 0...70).isEmpty)
        XCTAssertEqual(asleep.brain.timeline.cues.filter { $0.kind == .sleepyEye }.count, 4)
    }

    /// Back and forth over the pet is rubbing; passing over it, resting on it, trembling on it, moving
    /// beside it and coming back a second later are not.
    func testStrokesAreBackAndForthOverThePet() {
        let feet = CGPoint(x: 123, y: 28)
        func strokes(_ path: [(t: Double, x: Double, y: Double)], scale: Double = 1) -> Int {
            var strokes = PetStrokes(), count = 0
            for p in path where strokes.move(to: CGPoint(x: 123 + p.x * scale, y: 28 + p.y * scale), feet: feet, scale: scale, at: p.t) {
                count += 1
            }
            return count
        }
        func rub(hz: Double, reach: Double, x: Double = 0, y: Double = -11, up: Double = 0) -> [(t: Double, x: Double, y: Double)] {
            (0..<240).map { n in
                let t = Double(n) / 120
                return (t, x + reach * sin(2 * .pi * hz * t), y + up * sin(2 * .pi * hz * t))
            }
        }
        XCTAssertGreaterThanOrEqual(strokes(rub(hz: 3, reach: 10)), 9, "rubbed across, about twice a cycle")
        XCTAssertGreaterThanOrEqual(strokes(rub(hz: 3, reach: 10), scale: 2), 9, "the same in the panel, at twice the size")
        XCTAssertGreaterThanOrEqual(strokes(rub(hz: 3, reach: 0, up: 9)), 9, "up and down")
        XCTAssertGreaterThanOrEqual(strokes(rub(hz: 3, reach: 60)), 9, "wide sweeps over it")
        XCTAssertEqual(strokes((0..<60).map { (Double($0) / 120, -60 + 2 * Double($0), -11) }), 0, "passing by")
        XCTAssertEqual(strokes(rub(hz: 6, reach: 2)), 0, "a trembling hand")
        XCTAssertEqual(strokes(rub(hz: 3, reach: 10, x: 40)), 0, "beside it")
        XCTAssertEqual(strokes(rub(hz: 3, reach: 10, y: 20)), 0, "under it")
        XCTAssertEqual(strokes(rub(hz: 0.25, reach: 14)), 0, "over it and back seconds later")
    }

    // MARK: Limits that renew

    private func window(_ kind: PetLimitKind, account: String = "a", color: Int = 0, used: Double, reset: TimeInterval,
                        model: String? = nil, _ pet: PetHarness) -> PetLimitWindow {
        PetLimitWindow(account: account, color: color, kind: kind, model: model, used: used, resetAt: pet.t0.addingTimeInterval(reset))
    }

    private func renewals(_ pet: PetHarness, _ range: ClosedRange<TimeInterval>) -> [(at: Double, show: PetRenewalShow)] {
        feelings(pet, range).compactMap { item in
            guard case .renewal(let show) = item.feeling else { return nil }
            return (item.at, show)
        }
    }

    /// A weekly reset at its instant, in the account's colour, once, whatever the readings say afterwards;
    /// and the panel names the account for two hours.
    func testAWeeklyRenewalIsShownOnceInTheAccountsColour() {
        var pet = PetHarness()
        pet.start()
        let old = window(.weekly, color: 3, used: 60, reset: 1000, pet)
        pet.send(.limits([old]), at: 1)
        pet.run(to: 1001)
        XCTAssertEqual(pet.brain.renewedLines, [.renewed(account: "a", kind: .weekly, model: nil, others: 0)])
        pet.send(.limits([old]), at: 1060)                       // a stale reading of the week that is over
        pet.send(.limits([window(.weekly, color: 3, used: 1, reset: 1000 + 7 * 86_400, pet)]), at: 1300)
        pet.run(to: 1000 + 7100)
        let shows = renewals(pet, 0...9000)
        XCTAssertEqual(shows.map(\.show), [PetRenewalShow(kind: .weekly, colors: [3])])
        XCTAssertEqual(shows[0].at, 1000 + PetTuning.Renewal.gather, accuracy: 0.01)
        XCTAssertFalse(pet.brain.renewedLines.isEmpty)
        pet.run(to: 1000 + 7300)
        XCTAssertTrue(pet.brain.renewedLines.isEmpty, "two hours later the line is gone")
    }

    /// Several at once are one show: the biggest kind, every colour once.
    func testLimitsRenewingTogetherAreOneShow() {
        var pet = PetHarness()
        pet.start()
        pet.send(.limits([window(.fiveHour, account: "a", color: 0, used: 80, reset: 1000, pet), window(.weekly, account: "a", color: 0, used: 50, reset: 1000, pet),
                          window(.weekly, account: "b", color: 1, used: 50, reset: 1001, pet),
                          window(.weeklyModel, account: "c", color: 2, used: 50, reset: 1002, model: "Opus", pet)]), at: 1)
        pet.run(to: 1200)
        XCTAssertEqual(renewals(pet, 0...1200).map(\.show), [PetRenewalShow(kind: .weekly, colors: [0, 1, 2])])
    }

    /// A limit that was hardly used renews nothing; 5-hour windows ending one after another are shown at
    /// most every half hour.
    func testHardlyUsedAndTooOftenAreNotShown() {
        var pet = PetHarness()
        pet.start()
        pet.send(.limits([window(.fiveHour, account: "a", used: 10, reset: 500, pet), window(.weekly, account: "b", used: 3, reset: 600, pet),
                          window(.fiveHour, account: "c", used: 60, reset: 1000, pet), window(.fiveHour, account: "d", used: 60, reset: 2000, pet),
                          window(.fiveHour, account: "e", used: 60, reset: 3000, pet)]), at: 1)
        pet.run(to: 4000)
        XCTAssertEqual(renewals(pet, 0...4000).map { $0.at.rounded(.down) }, [1002, 3002])
    }

    /// A reset that came early is known only by the next reading.
    func testAnEarlyResetIsShownWithTheReadingThatTellsIt() {
        var pet = PetHarness()
        pet.start()
        pet.send(.limits([window(.weekly, used: 60, reset: 50_000, pet)]), at: 1)
        pet.send(.limits([window(.weekly, used: 0, reset: 700_000, pet)]), at: 300)
        pet.run(to: 60_000)
        XCTAssertEqual(renewals(pet, 0...60_000).map { $0.at.rounded(.down) }, [302], "and not again at the instant it would have been")
    }

    /// The Mac asleep over the reset: one show after it wakes and someone is there, and none a day later.
    func testARenewalSleptThroughIsShownOnceAfterWaking() {
        for (away, shown) in [(10_000.0, 1), (100_000, 0)] {
            var pet = PetHarness()
            pet.refreshEvery = nil
            pet.accounts = [.init(id: "a", fiveReset: nil, weekReset: nil)]
            pet.start()
            pet.send(.limits([window(.weekly, used: 60, reset: 1000, pet)]), at: 1)
            pet.send(.systemSleep, at: 500)
            pet.wallShift = away
            pet.send(.systemWake, at: 501)
            pet.refresh(at: 502)
            XCTAssertTrue(renewals(pet, 0...501).isEmpty)
            pet.run(to: 560)
            XCTAssertEqual(renewals(pet, 501...560).count, shown, "\(away) s")
        }
    }

    /// Brow quit across the reset: `pet.json` remembers, so the show is not lost, nor repeated.
    func testARestartAcrossTheResetNeitherLosesNorRepeatsTheShow() throws {
        var pet = PetHarness()
        pet.start()
        pet.send(.limits([window(.weekly, used: 60, reset: 1000, pet)]), at: 1)
        let data = try JSONEncoder().encode(pet.brain.save(at: pet.time(500)))
        func after(_ data: Data, at start: Double) throws -> PetHarness {
            var next = PetHarness()
            next.brain = PetBrain(restoring: try JSONDecoder().decode(PetSave.self, from: data))
            next.start(at: start)
            next.run(to: start + 30)
            return next
        }
        let second = try after(data, at: 2000)
        XCTAssertEqual(renewals(second, 2000...2030).count, 1)
        let third = try after(JSONEncoder().encode(second.brain.save(at: second.time(2030))), at: 3000)
        XCTAssertEqual(renewals(third, 3000...3030).count, 0)
    }

    /// A good week closes with the reset: one show for both, and its line stays.
    func testAGoodWeekIsPartOfTheWeeklyShow() {
        var pet = PetHarness()
        pet.accounts = [.init(id: "a", five: 10, week: 90, weekReset: 1000)]
        pet.start()
        pet.send(.limits([window(.weekly, used: 90, reset: 1000, pet)]), at: 1)
        pet.run(to: 1100)
        XCTAssertEqual(renewals(pet, 0...1100).count, 1)
        XCTAssertFalse(pet.played(0...1100).contains { $0.behaviour == .celebrate(.goodWeek) })
        XCTAssertEqual(pet.brain.moments.lines(at: pet.time(1100).wall, timeZone: TimeZone(identifier: "UTC")!).count, 1)
    }

    /// In the last hour of a week that was used, it looks forward three times; of one that was not, never.
    func testItLooksForwardInTheLastHour() {
        for (used, times) in [(80.0, [600.0, 2100, 3240]), (30, [])] {
            var pet = PetHarness()
            pet.start()
            pet.send(.limits([window(.weekly, color: 2, used: used, reset: 3600, pet)]), at: 1)
            pet.run(to: 3599)
            let seen = feelings(pet, 0...3599)
            XCTAssertEqual(seen.map { $0.at.rounded() }, times)
            XCTAssertTrue(seen.allSatisfy { $0.feeling == .lookingForward(color: 2) })
        }
    }

    // MARK: Closed too long

    /// Closed for days: tears from the first moment; by itself it calms down after a few seconds, once.
    func testClosedForDaysItCriesAndThenIsRelieved() {
        var pet = PetHarness()
        pet.brain.feelings.closedFor = 3 * 86_400
        pet.start()
        pet.run(to: 60)
        XCTAssertEqual(feelings(pet, 0...60).map(\.feeling), [.missedYou, .relieved])
        XCTAssertEqual(feelings(pet, 0...60)[1].at, PetTuning.Missed.atMost, accuracy: 0.01)
        XCTAssertEqual(pet.behaviour(at: 30), .idle(.content))
    }

    /// Noticed, it stops: by the pointer near, a click or the panel; but the tears are seen first.
    func testBeingNoticedStopsTheTears() {
        for (event, at, ends) in [(PetEvent.pointer(distance: 100), 3.0, 3.0), (.boop, 3, 3), (.panel(open: true), 3, 3),
                                  (.stroke, 3, 3), (.pointer(distance: 100), 0.2, PetTuning.Missed.atLeast),
                                  (.pointer(distance: 400), 3, PetTuning.Missed.atMost)] {
            var pet = PetHarness()
            pet.brain.feelings.closedFor = 3 * 86_400
            pet.start()
            pet.send(event, at: at)
            pet.run(to: 20)
            XCTAssertEqual(feelings(pet, 0...20).last?.at ?? 0, ends, accuracy: 0.01, "\(event) at \(at)")
        }
    }

    /// Under a day nobody was missed, nor by a pet that has not had its intro or is found asleep.
    func testWhoDoesNotCry() {
        var night = PetHarness()
        night.brain.feelings.closedFor = 14 * 3600
        night.start()
        night.run(to: 20)
        XCTAssertTrue(feelings(night, 0...20).isEmpty)
        var new = PetHarness(introDone: false)
        new.brain.feelings.closedFor = 3 * 86_400
        new.start()
        new.run(to: 20)
        XCTAssertTrue(feelings(new, 0...20).isEmpty)
        var asleep = PetHarness()
        asleep.accounts = [.init(id: "a", five: 100, fiveReset: 100)]
        asleep.brain.feelings.closedFor = 3 * 86_400
        asleep.start()
        asleep.run(to: 200)
        XCTAssertTrue(feelings(asleep, 0...200).isEmpty)
    }

    /// How long Brow was closed: by the clock nobody can set while the Mac has not restarted, by the date
    /// after a restart, and by the last sign of life when Brow ended without a word.
    func testHowLongBrowWasClosed() {
        let quit = Date(timeIntervalSince1970: 1_800_000_000), day = 86_400.0
        var save = PetSave(seed: 1, bornAt: quit)
        save.savedAt = quit
        save.closing = PetClosing(at: quit, uptime: PetUptime(boot: "one", seconds: 1000))
        func closed(_ save: PetSave, sign: Date? = nil, date: Double, boot: String, uptime: Double) -> Double {
            PetAbsence.closedFor(save, lastSign: sign, now: quit.addingTimeInterval(date), uptime: PetUptime(boot: boot, seconds: uptime))
        }
        XCTAssertEqual(closed(save, date: 2 * day, boot: "one", uptime: 1000 + 2 * day), 2 * day)
        XCTAssertEqual(closed(save, date: 30 * day, boot: "one", uptime: 1010), 10, "the date was changed, not the time")
        XCTAssertEqual(closed(save, date: 2 * day, boot: "two", uptime: 60), 2 * day, "the Mac was off")
        XCTAssertEqual(closed(save, date: -5 * day, boot: "two", uptime: 60), 0, "a date set back")
        save.closing = nil
        XCTAssertEqual(closed(save, date: 2 * day, boot: "one", uptime: 0), 2 * day)
        XCTAssertEqual(closed(save, sign: quit.addingTimeInterval(2 * day - 60), date: 2 * day, boot: "one", uptime: 0), 60,
                       "it crashed a minute ago")
        XCTAssertEqual(PetUptime.now().boot, PetUptime.now().boot)
        XCTAssertFalse(PetUptime.now().boot.isEmpty)
    }

    // MARK: The small ones

    /// A session that waits is told once it has waited a moment; answered at once, it is not.
    func testASessionThatNeedsYou() {
        var pet = PetHarness()
        pet.start()
        pet.send(.waitingSessions(1), at: 10)
        pet.send(.waitingSessions(0), at: 11)
        pet.run(to: 30)
        XCTAssertTrue(feelings(pet, 0...30).isEmpty)
        pet.send(.waitingSessions(1), at: 40)
        pet.run(to: 60)
        XCTAssertEqual(feelings(pet, 0...60).map(\.feeling), [.needsYou])
        XCTAssertEqual(feelings(pet, 0...60)[0].at, 40 + F.needsYouAfter, accuracy: 0.01)
    }

    /// Never two at once, quiet between them, and the same one not again for minutes.
    func testSmallFeelingsKeepTheirDistance() {
        var pet = PetHarness()
        pet.start()
        pet.send(.taskDone, at: 10)
        pet.send(.waitingSessions(1), at: 10)
        pet.send(.waitingSessions(2), at: 80)
        pet.send(.taskDone, at: 90)
        pet.run(to: 300)
        let played = feelings(pet, 0...300)
        XCTAssertEqual(played.map(\.feeling), [.taskDone, .needsYou])
        XCTAssertEqual(played[1].at, 10 + F.taskDone + F.quiet, accuracy: 0.01)
    }

    /// An account filling up is told once, at the moment it does.
    func testAnAccountThatFillsUp() {
        var pet = PetHarness()
        pet.start()
        pet.send(.limits([window(.weekly, color: 4, used: 98, reset: 90_000, pet)]), at: 10)
        pet.send(.limits([window(.weekly, color: 4, used: 100, reset: 90_000, pet)]), at: 20)
        pet.send(.limits([window(.weekly, color: 4, used: 100, reset: 90_000, pet)]), at: 400)
        pet.run(to: 800)
        XCTAssertEqual(feelings(pet, 0...800).map(\.feeling), [.accountFull(color: 4)])
        var full = PetHarness()
        full.start()
        full.send(.limits([window(.weekly, used: 100, reset: 90_000, full)]), at: 10)
        full.run(to: 100)
        XCTAssertTrue(feelings(full, 0...100).isEmpty, "found full: not news")
    }

    /// With the pet off nothing is felt, and nothing is made up for when it comes back.
    func testThePetTurnedOffFeelsNothing() {
        var pet = PetHarness()
        pet.start()
        pet.send(.limits([window(.weekly, used: 60, reset: 100, pet)]), at: 1)
        pet.send(.waitingSessions(1), at: 9)
        pet.send(.showPet(false), at: 10)
        stroke(&pet, from: 12, to: 14)
        XCTAssertNil(pet.brain.nextDeadline(after: pet.time(20)), "no wake-ups")
        pet.send(.taskDone, at: 50)
        pet.send(.showPet(true), at: 90)
        pet.run(to: 95)
        XCTAssertTrue(feelings(pet, 0...95).isEmpty)
    }

    /// At rest the feelings add no deadlines but the resets: an hour of a quiet pet wakes the brain as
    /// often as one that has no limits to watch.
    func testAtRestTheFeelingsAddNoWakeUps() {
        func ticks(_ prepare: (inout PetHarness) -> Void) -> Int {
            var pet = PetHarness()
            pet.presenceEvery = nil
            pet.refreshEvery = nil
            pet.start()
            prepare(&pet)
            pet.run(to: 30)
            var t = 30.0, count = 0
            while let next = pet.brain.nextDeadline(after: pet.time(t))?.mono, next < 1000 {
                t = next
                pet.run(to: t)
                count += 1
            }
            return count
        }
        let without = ticks { _ in }
        let with = ticks { pet in
            pet.send(.limits(PetLimitKind.allCases.map { self.window($0, used: 60, reset: 90_000, pet) }), at: 1)
            pet.send(.waitingSessions(0), at: 2)
        }
        XCTAssertEqual(with, without)
    }

    // MARK: The sessions

    func testTheSessionWatch() {
        func session(_ id: String, _ status: String, automated: Bool = false) -> LiveProcess {
            LiveProcess(pid: 1, sessionId: id, cwd: "/tmp/made-up", status: status, accountName: "made-up",
                        waitingFor: status == "waiting" ? "permission prompt" : nil, entrypoint: automated ? "sdk-ts" : "cli")
        }
        var watch = PetSessionWatch()
        XCTAssertEqual(watch.update([session("a", "busy"), session("b", "busy"), session("c", "busy", automated: true)], at: 0).waiting, 0)
        let asks = watch.update([session("a", "waiting"), session("b", "idle"), session("c", "waiting", automated: true)], at: 200)
        XCTAssertEqual(asks.waiting, 1)
        XCTAssertFalse(asks.finished, "b's task was a short one")
        _ = watch.update([session("a", "busy")], at: 210)
        XCTAssertTrue(watch.update([session("a", "idle")], at: 310).finished, "five minutes, the permission included")
        XCTAssertFalse(watch.update([session("a", "idle")], at: 400).finished)
        _ = watch.update([session("a", "busy")], at: 500)
        XCTAssertFalse(watch.update([], at: 900).finished, "closed, not finished")
    }

    // MARK: Its words

    func testTheWordsOfAFeeling() {
        func header(_ feeling: PetFeeling, closedFor: TimeInterval? = nil, moments: [PetMomentLine] = [],
                    names: [String: String] = [:]) -> PetText.Header {
            var status = PetStatus(situation: .awake(mood: .content), meter: 20, lastMeal: nil, lastMealPoints: nil, pace: 1, moments: moments)
            status.feeling = feeling
            status.closedFor = closedFor
            return PetText.header(status, now: Date(timeIntervalSince1970: 0), timeZone: .gmt,
                                  calendar: Calendar(identifier: .gregorian), names: names)
        }
        XCTAssertEqual(header(.rubbed(.furious)).word, "Furious")
        XCTAssertEqual(header(.missedYou, closedFor: 3 * 86_400).detail, "Brow was closed for 3 d")
        let names = ["a": "Work", "b": "Home"]
        let line = PetMomentLine.renewed(account: "a", kind: .weekly, model: nil, others: 2)
        XCTAssertEqual(header(.sulk, moments: [line], names: names).moment, "Fresh week: Work and 2 more")
        XCTAssertEqual(header(.sulk, moments: [line], names: ["a": "Work"]).moment, "Fresh week")
        XCTAssertEqual(header(.sulk, moments: [.renewed(account: "b", kind: .weeklyModel, model: "Opus", others: 0)], names: names).moment,
                       "Fresh Opus week: Home")
    }
}
