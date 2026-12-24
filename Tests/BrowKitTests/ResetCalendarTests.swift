// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
import GroveCore
@testable import BrowKit

final class ResetCalendarTests: XCTestCase {
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.firstWeekday = 2                                    // Monday, as the owner's locale has it
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }
    private func date(_ iso: String) -> Date { parseISODate(iso)! }
    private let now = Date(timeIntervalSince1970: 1_789_689_600)   // 2026-09-18T00:00:00Z (Friday)

    private func row(_ id: String, name: String, weekly: String?, fable: String?, renews: Date? = nil) -> AccountRow {
        let account = DiscoveredAccount(organizationUuid: id, email: name, tier: "default_claude_max_20x",
                                        configDir: "/x/\(id)", aliasDirs: [], tokenExpiresAt: nil)
        let snapshot = LimitSnapshot(organizationUuid: id, fetchedAt: now,
                                     fiveHour: CapturedWindow(usedPercentage: 1, resetsAt: nil),
                                     sevenDay: weekly.map { CapturedWindow(usedPercentage: 50, resetsAt: $0) },
                                     weeklyScoped: fable.map { CapturedWindow(usedPercentage: 20, resetsAt: $0) },
                                     weeklyScopedModel: fable == nil ? nil : "Fable")
        return AccountRow(account: account, name: name, snapshot: snapshot, status: .ok, tokenStatus: "fresh", renewsAt: renews)
    }

    func testSeptember2026LaysOutAsFiveMondayFirstWeeks() {
        let weeks = ResetCalendar.weeks(inMonthOf: date("2026-09-18T12:00:00Z"), calendar: utc)
        XCTAssertEqual(weeks.count, 5)
        XCTAssertNil(weeks[0][0], "September 2026 starts on a Tuesday: Monday is blank")
        XCTAssertEqual(weeks[0][1].map { utc.component(.day, from: $0) }, 1)
        XCTAssertEqual(weeks[4][2].map { utc.component(.day, from: $0) }, 30)
        XCTAssertNil(weeks[4][3])
        XCTAssertEqual(ResetCalendar.weekdaySymbols(calendar: utc).first, "M")
    }

    func testMarksCarryEveryWeeklyWindowAndTheRenewalInRowOrder() {
        let rows = [row("a", name: "gmail", weekly: "2026-09-22T02:00:00Z", fable: "2026-09-22T02:00:00Z",
                        renews: date("2026-10-10T14:31:29Z")),
                    row("b", name: "icloud", weekly: "2026-09-23T00:00:00Z", fable: nil)]
        let marks = ResetCalendar.marks(rows: rows)
        XCTAssertEqual(marks.map(\.kind), [.weekly("Weekly"), .weekly("Fable"), .renewal, .weekly("Weekly")])
        XCTAssertEqual(marks.map(\.colorIndex), [0, 0, 0, 1])
        XCTAssertEqual(ResetCalendar.nextMarkedDay(marks, now: now, calendar: utc), date("2026-09-22T02:00:00Z"))
    }

    func testDayDetailIsOneCardPerAccountWithARowPerWindow() {
        let rows = [row("a", name: "gmail", weekly: "2026-09-22T02:00:00Z", fable: "2026-09-22T02:00:00Z"),
                    row("b", name: "icloud", weekly: "2026-09-22T05:30:00Z", fable: "2026-09-22T07:00:00Z")]
        let marks = ResetCalendar.marks(rows: rows)
        let day = ResetCalendar.dayDetail(for: date("2026-09-22T00:00:00Z"), marks: marks, now: now, calendar: utc)
        XCTAssertEqual(day.title, "Tuesday 22 September")
        XCTAssertEqual(day.accounts.map(\.name), ["gmail", "icloud"])
        XCTAssertEqual(day.accounts[0].rows, [
            .init(label: "Weekly", time: "02:00", remaining: "in 4 d 2 h", estimated: false),
            .init(label: "Fable", time: "02:00", remaining: "in 4 d 2 h", estimated: false)])
        XCTAssertEqual(day.accounts[1].rows.map(\.time), ["05:30", "07:00"])
        let empty = ResetCalendar.dayDetail(for: date("2026-09-25T00:00:00Z"), marks: marks, now: now, calendar: utc)
        XCTAssertEqual(empty.title, "Friday 25 September")
        XCTAssertTrue(empty.accounts.isEmpty)
    }

    /// Two windows of one account resetting the same day are ONE dot; the renewal is
    /// its own diamond.
    func testOneDotPerAccountPerDay() {
        let rows = [row("a", name: "gmail", weekly: "2026-09-22T02:00:00Z", fable: "2026-09-22T02:00:00Z",
                        renews: date("2026-09-22T14:31:29Z")),
                    row("b", name: "icloud", weekly: "2026-09-22T05:30:00Z", fable: nil)]
        let dots = ResetCalendar.dots(on: date("2026-09-22T00:00:00Z"), marks: ResetCalendar.marks(rows: rows), calendar: utc)
        XCTAssertEqual(dots, [.init(colorIndex: 0, renewal: false), .init(colorIndex: 0, renewal: true),
                              .init(colorIndex: 1, renewal: false)])
    }

    func testDayDetailReadsARenewalAsAnEstimate() {
        let rows = [row("a", name: "gmail", weekly: nil, fable: nil, renews: date("2026-10-10T14:31:29Z"))]
        let day = ResetCalendar.dayDetail(for: date("2026-10-10T00:00:00Z"), marks: ResetCalendar.marks(rows: rows),
                                          now: now, calendar: utc)
        XCTAssertEqual(day.title, "Saturday 10 October")
        XCTAssertEqual(day.accounts[0].rows, [.init(label: "Renewal", time: "~14:31", remaining: "in 22 d 14 h", estimated: true)])
    }

    /// The endpoint's `18:59:59.641069+00:00` is the 19:00 boundary claude.ai shows; a
    /// mark a fraction before midnight belongs to the day it is really about.
    func testResetInstantsRoundToTheMinuteTheyMean() {
        XCTAssertEqual(RateLimitModel.resetInstant("2026-09-22T18:59:59.641069+00:00"), date("2026-09-22T19:00:00Z"))
        XCTAssertEqual(RateLimitModel.resetInstant("2026-09-20T19:59:58.959273+00:00"), date("2026-09-20T20:00:00Z"))
        XCTAssertEqual(RateLimitModel.resetInstant("2026-09-22T11:00:00+00:00"), date("2026-09-22T11:00:00Z"))
        XCTAssertNil(RateLimitModel.resetInstant(nil))
        let rows = [row("a", name: "icloud", weekly: "2026-09-22T23:59:59.641069+00:00", fable: "2026-09-22T23:59:59.641268+00:00")]
        let marks = ResetCalendar.marks(rows: rows)
        XCTAssertEqual(marks.map(\.at), [date("2026-09-23T00:00:00Z"), date("2026-09-23T00:00:00Z")])
        XCTAssertEqual(ResetCalendar.dots(on: date("2026-09-23T12:00:00Z"), marks: marks, calendar: utc).count, 1)
        XCTAssertTrue(ResetCalendar.dots(on: date("2026-09-22T12:00:00Z"), marks: marks, calendar: utc).isEmpty)
    }

    /// 98 on the account page and from the endpoint, 97 in the next statusline
    /// header, 98 again a turn later: the capture's figure is a step behind. The same
    /// window never ticks down on screen; a new window does start from the capture.
    func testACaptureLowerThanTheReadingForTheSameWindowDoesNotPullTheBarDown() {
        let base = LimitSnapshot(organizationUuid: "a", fetchedAt: now,
                                 fiveHour: CapturedWindow(usedPercentage: 62, resetsAt: "2026-09-18T15:00:00Z"),
                                 sevenDay: CapturedWindow(usedPercentage: 98, resetsAt: "2026-09-21T21:00:00Z"),
                                 weeklyScoped: nil, weeklyScopedModel: nil)
        let lower = base.merging(StatuslineReading(readAt: now.addingTimeInterval(60),
                                                   fiveHour: CapturedWindow(usedPercentage: 59, resetsAt: "2026-09-18T15:00:00Z"),
                                                   sevenDay: CapturedWindow(usedPercentage: 97, resetsAt: "2026-09-21T21:00:00Z")))
        XCTAssertEqual(lower.sevenDay?.usedPercentage, 98)
        XCTAssertEqual(lower.fiveHour?.usedPercentage, 62)
        XCTAssertEqual(lower.fetchedAt, now.addingTimeInterval(60), "the date still moves: the number was checked")
        let higher = base.merging(StatuslineReading(readAt: now.addingTimeInterval(120), fiveHour: nil,
                                                    sevenDay: CapturedWindow(usedPercentage: 99, resetsAt: "2026-09-21T21:00:00Z")))
        XCTAssertEqual(higher.sevenDay?.usedPercentage, 99)
        XCTAssertEqual(higher.fiveHour?.usedPercentage, 62, "a window the capture lacks is kept")
        let reset = base.merging(StatuslineReading(readAt: now.addingTimeInterval(180),
                                                   fiveHour: CapturedWindow(usedPercentage: 3, resetsAt: "2026-09-18T20:00:00Z"),
                                                   sevenDay: nil))
        XCTAssertEqual(reset.fiveHour?.usedPercentage, 3, "a new window starts from the capture")
    }

    func testNextRenewalIsTheFirstMonthlyAnniversaryAfterNow() {
        let info = SubscriptionInfo(organizationUuid: "a", status: "active", billingType: "stripe_subscription",
                                    createdAt: date("2026-09-10T14:31:29Z"), fetchedAt: now)
        XCTAssertEqual(info.nextRenewal(after: now), date("2026-10-10T14:31:29Z"))
        XCTAssertEqual(info.nextRenewal(after: date("2026-10-10T14:31:30Z")), date("2026-11-10T14:31:29Z"))
        let endOfMonth = SubscriptionInfo(organizationUuid: "a", status: "active", billingType: "stripe_subscription",
                                          createdAt: date("2026-01-31T10:00:00Z"), fetchedAt: now)
        XCTAssertEqual(endOfMonth.nextRenewal(after: date("2026-02-15T00:00:00Z")), date("2026-02-28T10:00:00Z"))
        let cancelled = SubscriptionInfo(organizationUuid: "a", status: "cancelled", billingType: "stripe_subscription",
                                         createdAt: date("2026-09-10T14:31:29Z"), fetchedAt: now)
        XCTAssertNil(cancelled.nextRenewal(after: now))
    }

    func testLimitsFileWithoutSubscriptionsStillLoads() throws {
        let json = #"{"snapshots":{},"accounts":[]}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let file = try decoder.decode(LimitsFile.self, from: Data(json.utf8))
        XCTAssertEqual(file.subscriptions, [:])
    }

    func testTierTagCarriesTheRenewalEstimate() {
        // The day is this Mac's.
        let noon = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 10, day: 10, hour: 12))
        XCTAssertEqual(PanelText.accountTag(tier: "default_claude_max_20x", snapshot: nil, status: .ok,
                                            renewsAt: noon, now: now),
                       "Ultra · renews ~10 Oct")
    }
}
