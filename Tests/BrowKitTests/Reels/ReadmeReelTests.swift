// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
import DemoFixture
import GroveAppKit
import GroveCore
@testable import BrowKit

/// The UI layer of the README's animations: transparent PNG frame sequences of Brow's real window,
/// drawn by the app's own views (`NotchRootView` with `EarsView`, the notch panel's `NotchShellView`
/// on its Limits section, and the pet's layer) through ImageRenderer, with a `frames.json` of what
/// each frame shows and where. Everything around the window (the desktop, the cursor, terminals,
/// camera moves) is composited later.
///
/// Skipped unless `README_REELS_DIR` names the output folder; each reel goes to a sub-folder:
///
///     README_REELS_DIR=/path/to/frames Scripts/test-in-empty-home.sh --filter ReadmeReelTests
///
/// `README_REELS_ONLY` (hero, calendar, signin, glim, glim-5h) renders only some of them.
/// `README_REELS_OPEN=pointer` opens the panel the instant the pointer enters the strip, as the app
/// does, instead of at the storyboard's times.
///
/// The panel reels run the app's own logic on a scripted clock: the pointer's path goes to the pet's
/// controller (`PetController`, with its brain, frame policy and words) and to a copy of
/// `NotchPanelController`'s hover and click rules (hot rects, the 0.5 s linger; a click inside pins
/// the panel, a click outside closes a pinned one at once), the outline follows the controller's
/// springs, the calendar's hover is the app's tracker, and the data comes from `LimitsStore`s of the
/// README's demo accounts. The window's size is the one `NotchPanelController` gives it. The pet's own glim reel compresses hours into seconds,
/// so it is a segment script for the real rig, like the pet's showreels.
@MainActor
final class ReadmeReelTests: XCTestCase {
    func testRenderReadmeReels() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["README_REELS_DIR"], !dir.isEmpty else {
            throw XCTSkip("set README_REELS_DIR to render the README reels")
        }
        let out = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let only = Set((env["README_REELS_ONLY"] ?? "").split(separator: ",")
            .map { String($0).trimmingCharacters(in: .whitespaces) })
        func wants(_ name: String) -> Bool { only.isEmpty || only.contains(name) }
        let rule = ReelOpenRule(rawValue: env["README_REELS_OPEN"] ?? "") ?? .storyboard
        if wants("hero") { try await hero(into: out.appendingPathComponent("hero"), rule: rule) }
        if wants("calendar") { try await calendar(into: out.appendingPathComponent("calendar"), rule: rule) }
        if wants("signin") { try await signin(into: out.appendingPathComponent("signin"), rule: rule) }
        if wants("glim") { try glim(into: out.appendingPathComponent("glim"), variant: .away) }
        if wants("glim-5h") { try glim(into: out.appendingPathComponent("glim-5h"), variant: .fiveHourLimit) }
    }

    /// The pointer's rest position, R.
    static let rest = CGPoint(x: 150, y: 300)
    /// Over the right part of the strip.
    static let strip = CGPoint(x: 120, y: 14)

    // MARK: - Reel 1: hero

    /// 14 s: a meal at 0.6 (Work's 5-hour window 78 → 80 %, the overall 58 → 59 %), the pointer comes up,
    /// the panel opens and the pet hops into its header, the pointer visits Work's weekly bar, Personal's
    /// 5-hour bar and Personal's copy button (the click at 6.45, which pins the panel), leaves for the
    /// desktop and clicks there, the panel closes and the pet hops home; the pointer rests, then goes back
    /// to R.
    func hero(into dir: URL, rule: ReelOpenRule) async throws {
        let base = ReadmeReelFixture.demoNow()
        let clock = ReadmeReelFixture.Clock(base)
        let before = try ReadmeReelFixture.previewStore(clock: clock, base: base, appDir: try Fixture.tempDir("reel-hero-a").path,
                                                        showCalendar: false)
        let after = try ReadmeReelFixture.previewStore(clock: clock, base: base, appDir: try Fixture.tempDir("reel-hero-b").path,
                                                       showCalendar: false,
                                                       numbers: ["Work": .init(fiveHour: 80, age: -0.6)])
        XCTAssertEqual(Int((before.aggregate.fiveHour ?? 0).rounded()), 58)
        XCTAssertEqual(Int((after.aggregate.fiveHour ?? 0).rounded()), 59)
        let reel = PanelReel(name: "hero", base: base, clock: clock, duration: 14, scale: 3, calendar: false, rule: rule)
        let layout = try reel.measure(after)
        var path = ReelPath(start: Self.rest)
        path.move(2.3, 2.8, to: Self.strip)
        path.move(3.4, 3.9, to: layout.bar("Work", "weekly").center)
        path.move(4.7, 5.2, to: layout.bar("Personal", "5h").center)
        path.move(5.9, 6.3, to: layout.block("Personal").copy.center)
        // "The desktop": (220, 420) is inside the open panel's window, where the app would keep it open, so
        // the pointer leaves sideways, to the right of the window, where the composite's terminal is.
        let desktop = try reel.desktop(CGPoint(x: 250, y: 380))
        path.move(6.8, 7.2, to: desktop)
        path.move(11.8, 13.6, to: Self.rest)
        reel.path = path
        reel.opens = [2.9]
        // The click on the copy button pins the panel, as every click inside does: the pointer leaving no
        // longer closes it. A click on the desktop does, at once.
        reel.clicks = [ReelClick(t: 6.45, target: "Personal copy-command button", at: layout.block("Personal").copy.center),
                       ReelClick(t: 7.25, target: "the desktop (closes the pinned panel)", at: desktop)]
        reel.states = [ReelState(t: 0, label: "the README's numbers: overall 58 % / 72 %", store: before),
                       ReelState(t: 0.6, label: "Work 5h 78 → 80 %: overall 5h 58 → 59 %", store: after)]
        // The README's pet: it ate 2 minutes ago ("Ate 3 % · 2 min ago"), so the meal at 0.6 is a nibble and a
        // lick, and its eyes are its own again before the panel opens. `README_REELS_HERO_LAST_MEAL=1500`
        // (seconds) makes it a full meal, followed by 3 s of `satisfied` with the eyes shut.
        reel.lastMealAgo = Double(ProcessInfo.processInfo.environment["README_REELS_HERO_LAST_MEAL"] ?? "") ?? 2 * 60
        reel.closedAt = [8.0, 13.9]
        reel.notes.append("the storyboard's (220, 420) is inside the open panel's window (\(Int(reel.width)) × \(Int(reel.height)) pt), where the app keeps the panel open; the pointer leaves sideways to \(Self.text(desktop)) instead")
        reel.notes.append("the click on the copy button pins the panel, so it closes on a click on the desktop at 7.25 rather than after the linger")
        try reel.render(into: dir)
    }

    // MARK: - Reel 2: calendar

    /// 10 s with the reset calendar: the panel opens, the pointer visits the marked days 22, 23, 24 and
    /// 29, then today, the detail column following the app's hover tracker; the pointer leaves, the panel
    /// closes after the linger, and the pointer goes back to R.
    func calendar(into dir: URL, rule: ReelOpenRule) async throws {
        let base = ReadmeReelFixture.demoNow()
        let clock = ReadmeReelFixture.Clock(base)
        let store = try ReadmeReelFixture.previewStore(clock: clock, base: base, appDir: try Fixture.tempDir("reel-calendar").path,
                                                       showCalendar: true)
        let reel = PanelReel(name: "calendar", base: base, clock: clock, duration: 10, scale: 3, calendar: true, rule: rule)
        let layout = try reel.measure(store)
        var path = ReelPath(start: Self.rest)
        path.move(0.0, 0.5, to: Self.strip)
        var t = 1.5
        for day in [22, 23, 24, 29, 20] {
            path.move(t, t + 0.25, to: layout.cell(day).center)
            t += 0.25 + 0.9
        }
        // (−100, 520) is inside the open panel (the calendar makes it 630 pt tall): sideways instead.
        let away = try reel.desktop(CGPoint(x: -290, y: 400))
        path.move(8.4, 8.8, to: away)
        path.move(9.4, 10.0, to: Self.rest)
        reel.path = path
        reel.opens = [0.55]
        reel.states = [ReelState(t: 0, label: "the README's numbers, the calendar on", store: store)]
        reel.lastMealAgo = 2 * 60
        reel.notes.append("the storyboard's (−100, 520) is inside the open panel's window (\(Int(reel.width)) × \(Int(reel.height)) pt), where the app keeps the panel open; the pointer leaves sideways to \(Self.text(away)) instead")
        reel.notes.append("the move away is read as starting at 8.4 and taking 0.4 s")
        reel.closedAt = [9.6]
        try reel.render(into: dir)
    }

    // MARK: - Reel 3: signin

    /// 12 s: Team's sign-in has expired (the endpoint refused it in the last refresh); the panel opens,
    /// the pointer clicks Team's sign-in button (which pins the panel), leaves and clicks on the desktop,
    /// which closes it, clicks in a browser window, comes back; at 5.3 Team's sign-in is fresh again, and
    /// the panel, opened once more, shows Team's row as normal.
    func signin(into dir: URL, rule: ReelOpenRule) async throws {
        let base = ReadmeReelFixture.demoNow()
        let clock = ReadmeReelFixture.Clock(base)
        let expired = try await ReadmeReelFixture.expiredSignInStore(clock: clock, base: base, root: try Fixture.tempDir("reel-signin-a"),
                                                                     showCalendar: false)
        let fresh = try ReadmeReelFixture.previewStore(clock: clock, base: base, appDir: try Fixture.tempDir("reel-signin-b").path,
                                                       showCalendar: false,
                                                       numbers: ["Team": .init(age: -5.3)])
        let reel = PanelReel(name: "signin", base: base, clock: clock, duration: 12, scale: 3, calendar: false, rule: rule)
        let layout = try reel.measure(expired)
        let key = layout.block("Team").signIn.center
        // (220, 400) and (220, 420) are inside the open panel's window: sideways instead, both times.
        let desktop = try reel.desktop(CGPoint(x: 250, y: 400))
        let desktop2 = desktop
        var path = ReelPath(start: Self.rest)
        path.move(0.6, 1.1, to: Self.strip)
        path.move(1.6, 2.1, to: key)
        path.move(2.25, 2.5, to: desktop)
        // The click on the key pinned the panel: the click on the desktop at 2.55 closes it. The pointer waits
        // there until 2.9, as in the earlier reel, and still reaches the browser at 4.5.
        path.move(2.9, 4.5, to: CGPoint(x: 60, y: 250))
        path.move(4.9, 5.4, to: desktop)
        path.move(5.6, 6.1, to: Self.strip)
        path.move(6.6, 7.0, to: layout.block("Team").rect.center)
        path.move(8.0, 8.4, to: desktop2)
        path.move(9.0, 11.5, to: Self.rest)
        reel.path = path
        reel.opens = [1.15, 6.15]
        reel.clicks = [ReelClick(t: 2.2, target: "Team sign-in button (person.badge.key)", at: key),
                       ReelClick(t: 2.55, target: "the desktop (closes the pinned panel)", at: desktop),
                       ReelClick(t: 4.7, target: "the browser window (composite)", at: CGPoint(x: 60, y: 250))]
        reel.states = [ReelState(t: 0, label: "Team's login dead: 401s for Team, and claude doctor in its folder says Please run /login", store: expired),
                       ReelState(t: 5.3, label: "Team signed in again: a fresh reading, its numbers as normal", store: fresh)]
        reel.lastMealAgo = 2 * 60
        reel.notes.append("the moves without a start time are read as 0.6 → 1.1 (to the strip), 2.25 → 2.5 (away, after the click) and 5.6 → 6.1 (to the strip)")
        reel.notes.append("the click on the key pins the panel, so it closes on a click on the desktop at 2.55 rather than after the linger; the move to the browser still starts at 2.9")
        reel.closedAt = [3.3, 4.7, 9.2]
        reel.notes.append("the storyboard's (220, 400) and (220, 420) are inside the open panel's window (\(Int(reel.width)) × \(Int(reel.height)) pt), where the app keeps the panel open; the pointer goes sideways to \(Self.text(desktop)) instead, every time")
        try reel.render(into: dir)
    }

    static func text(_ p: CGPoint) -> String {
        "(\(Self.number(p.x)), \(Self.number(p.y)))"
    }

    static func number(_ v: CGFloat) -> String {
        let r = (Double(v) * 100).rounded() / 100
        return r == r.rounded() ? String(Int(r)) : String(r)
    }

    // MARK: - Reel 4: glim

    enum GlimVariant { case away, fiveHourLimit }

    /// The pet's day at a glance, at 6x on the collapsed strip: idle, two meals, the person away and back,
    /// the weekly limit used up and its reset. A segment script for the real rig, as the pet's showreels
    /// are, played the way the brain plays its own (each action runs its length, `satisfied` follows a
    /// meal, the den waits for what is playing); it compresses hours into seconds, so the second meal
    /// comes sooner after the first than the brain's 40 s gap, and cuts the first `satisfied` short.
    func glim(into dir: URL, variant: GlimVariant) throws {
        let reel = GlimReel.make(variant)
        try reel.render(into: dir)
    }
}

// MARK: - The pointer

/// How the panel opens: at the storyboard's times, or the instant the pointer enters the strip's rect
/// (`NotchPanelController.mouseMoved`).
enum ReelOpenRule: String {
    case storyboard
    case pointer
}

/// The pointer's path in reel coordinates (points, origin at the top centre of the display, y down):
/// keyframes eased with cubic-bezier(0.32, 0.72, 0, 1), held still between equal ones.
struct ReelPath {
    struct Key { var t: Double; var p: CGPoint }
    private(set) var keys: [Key]

    init(start: CGPoint) { keys = [Key(t: 0, p: start)] }

    /// From where it is at `t0` to `p` at `t1`.
    mutating func move(_ t0: Double, _ t1: Double, to p: CGPoint) {
        let from = at(t0)
        if let last = keys.last, last.t < t0 - 1e-9 { keys.append(Key(t: t0, p: from)) }
        keys.append(Key(t: t1, p: p))
    }

    func at(_ t: Double) -> CGPoint {
        guard let first = keys.first else { return .zero }
        if t <= first.t { return first.p }
        for i in 0..<(keys.count - 1) {
            let a = keys[i], b = keys[i + 1]
            guard t < b.t else { continue }
            let span = b.t - a.t
            guard span > 1e-9 else { return b.p }
            let e = Self.ease((t - a.t) / span)
            return CGPoint(x: a.p.x + (b.p.x - a.p.x) * e, y: a.p.y + (b.p.y - a.p.y) * e)
        }
        return keys[keys.count - 1].p
    }

    /// cubic-bezier(0.32, 0.72, 0, 1).
    static func ease(_ u: Double) -> Double {
        guard u > 0 else { return 0 }
        guard u < 1 else { return 1 }
        let x1 = 0.32, y1 = 0.72, x2 = 0.0, y2 = 1.0
        func bx(_ s: Double) -> Double { 3 * (1 - s) * (1 - s) * s * x1 + 3 * (1 - s) * s * s * x2 + s * s * s }
        func by(_ s: Double) -> Double { 3 * (1 - s) * (1 - s) * s * y1 + 3 * (1 - s) * s * s * y2 + s * s * s }
        var lo = 0.0, hi = 1.0
        for _ in 0..<64 {
            let mid = (lo + hi) / 2
            if bx(mid) < u { lo = mid } else { hi = mid }
        }
        return by((lo + hi) / 2)
    }
}

struct ReelClick {
    var t: Double
    var target: String
    var at: CGPoint
}

/// One state of the data, from `t` on.
struct ReelState {
    var t: Double
    var label: String
    var store: LimitsStore
}

extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}

// MARK: - The panel's layout

/// Where the expanded panel's parts are, in window coordinates (origin at the window's top-left,
/// `frames.expanded`). The stack's positions come from the layout constants of the notch panel
/// (`NotchShellLayout`: the content inset from the black's edges, the content's top, the footer's
/// hairline, 33 pt row and 8 pt under it) and of the Limits section and `AccountBlockView` (spacing 10,
/// the 20 pt Overall line, the 18 pt header line, the bar's 52 / 36 / 120 pt columns, the 18 pt buttons
/// 2 pt apart), with every height the real views' own: each account block, the calendar and each text
/// measured by laying the view out in an `NSHostingView`. The 5-hour figure and the calendar's cells
/// are the frames the views themselves report through their preferences (the ones the app's pet and
/// hover tracker use), and the whole stack must add up to the section's laid-out height.
struct ReelPanelLayout {
    struct Bar { var kind: String; var rect: CGRect; var row: CGRect }
    struct Block {
        var name: String
        var rect: CGRect
        var headerLine: CGRect
        var bars: [Bar]
        var copy: CGRect
        var signIn: CGRect
        var globe: CGRect
        var keychain: CGRect?
    }

    var natural: CGFloat
    var header: CGRect
    var stage: CGRect
    var hungerLabel: CGRect
    var hunger: CGRect
    var overall: CGRect
    var fiveHour: CGRect
    var blocks: [Block]
    var calendar: CGRect?
    var detail: CGRect?
    var cells: [(day: Int, date: Date, rect: CGRect)]
    var footer: CGRect
    /// The footer's buttons, right to left from ⚙: each a 24 × 24 pt hit area, 2 pt apart.
    var footerButtons: [(name: String, rect: CGRect)]
    /// Window → reel: minus half the window's width.
    var half: CGFloat

    func block(_ name: String) -> Block { blocks.first { $0.name == name }!.shifted(-half) }
    func bar(_ name: String, _ kind: String) -> CGRect {
        blocks.first { $0.name == name }!.bars.first { $0.kind == kind }!.rect.offsetBy(dx: -half, dy: 0)
    }
    func cell(_ day: Int) -> CGRect { cells.first { $0.day == day }!.rect.offsetBy(dx: -half, dy: 0) }
}

extension ReelPanelLayout.Block {
    func shifted(_ dx: CGFloat) -> ReelPanelLayout.Block {
        var b = self
        b.rect = rect.offsetBy(dx: dx, dy: 0)
        b.headerLine = headerLine.offsetBy(dx: dx, dy: 0)
        b.bars = bars.map { .init(kind: $0.kind, rect: $0.rect.offsetBy(dx: dx, dy: 0), row: $0.row.offsetBy(dx: dx, dy: 0)) }
        b.copy = copy.offsetBy(dx: dx, dy: 0)
        b.signIn = signIn.offsetBy(dx: dx, dy: 0)
        b.globe = globe.offsetBy(dx: dx, dy: 0)
        b.keychain = keychain?.offsetBy(dx: dx, dy: 0)
        return b
    }
}

@MainActor
enum ReelMeasure {
    static func size<V: View>(_ view: V) -> CGSize {
        NSHostingView(rootView: view.environment(\.colorScheme, .dark)).fittingSize
    }

    static func panel(store: LimitsStore, frames: NotchFrames, hover: CalendarHoverTracker, now: Date) throws -> ReelPanelLayout {
        let shell = NotchShellLayout(frames: frames, showsSwitch: false, showEars: true)
        let width = frames.expanded.width
        let left = shell.contentInsetX
        let inner = shell.contentWidth
        // The notch's own model, open on its Limits section, laid out at the window's size: the frames the
        // views report (the "5h" figure for the pet, the calendar's cells for the hover tracker) are the app's.
        let words = PetPanelModel()
        var five: CGRect?
        words.fiveHourFrameChanged = { five = $0 }
        let model = NotchPanelModel(frames: frames, pet: nil)
        model.expanded = true
        model.shellLive = true
        let limits = LimitsSection(store: store, clock: PanelClock(now: { now }), hover: hover, pet: words,
                                   badges: model.badges, onRefresh: {})
        model.sections.register(.limits, limits)
        model.panel = AnyView(NotchShellView(model: model, sections: model.sections, badges: model.badges, store: store,
                                             actions: NotchShellActions()))
        let host = NSHostingView(rootView: NotchRootView(model: model).snapshotRender().environment(\.colorScheme, .dark))
        host.frame = CGRect(x: 0, y: 0, width: width, height: frames.expanded.height)
        host.layoutSubtreeIfNeeded()
        let fiveHour = try XCTUnwrap(five, "the Limits section reported no 5-hour frame")
        // The section's own height, unscrolled, as `NotchPanelController.measuredLimitsHeight` lays it out.
        let measuring = NSHostingController(rootView: AnyView(limits.measuringView(width: inner)))
        measuring.sizingOptions = []
        let content = measuring.sizeThatFits(in: CGSize(width: inner, height: 100_000)).height

        typealias P = PetTuning.Panel
        var y = shell.contentTop
        let top = y
        let header = CGRect(x: left, y: y, width: inner, height: P.rowHeight)
        let stage = CGRect(x: left, y: y, width: P.stageWidth, height: P.stageHeight)
        let hungerText = size(Text("Hunger").font(.system(size: P.detailSize)))
        let meterStack = hungerText.height + P.meterSpacing + P.meterHeight
        let meterTop = y + (P.rowHeight - meterStack) / 2
        let hungerLabel = CGRect(x: left + inner - hungerText.width, y: meterTop, width: hungerText.width, height: hungerText.height)
        let hunger = CGRect(x: left + inner - P.meterWidth, y: meterTop + hungerText.height + P.meterSpacing,
                            width: P.meterWidth, height: P.meterHeight)
        y += P.rowHeight + 10
        let overallHeight: CGFloat = 20
        let overall = CGRect(x: left, y: y, width: inner, height: overallHeight)
        let divider = size(VStack(spacing: 0) { Divider() }.frame(width: 100)).height
        // The header's hairline, then the body's 10 pt of padding.
        y += overallHeight + 10 + divider + 10
        var blocks: [ReelPanelLayout.Block] = []
        let showsCalendar = store.settings.showCalendar && !store.rows.isEmpty
        for (index, row) in store.rows.enumerated() {
            let h = size(AccountBlockView(row: row, now: now, claudePath: "claude", onGrant: {}).frame(width: inner)).height
            let line: CGFloat = 18
            let kinds = ["5h", "weekly"] + (row.snapshot?.weeklyScoped == nil ? [] : [(row.snapshot?.weeklyScopedModel ?? "model").lowercased()])
            let rowHeight = (h - line - 6 * CGFloat(kinds.count)) / CGFloat(kinds.count)
            var bars: [ReelPanelLayout.Bar] = []
            for (i, kind) in kinds.enumerated() {
                let barTop = y + line + 6 + CGFloat(i) * (rowHeight + 6)
                let trackX = left + 52 + 8
                let trackWidth = inner - 52 - 36 - 120 - 3 * 8
                bars.append(.init(kind: kind, rect: CGRect(x: trackX, y: barTop + (rowHeight - 6) / 2, width: trackWidth, height: 6),
                                  row: CGRect(x: left, y: barTop, width: inner, height: rowHeight)))
            }
            let right = left + inner
            let globe = CGRect(x: right - 18, y: y, width: 18, height: 18)
            let signIn = globe.offsetBy(dx: -20, dy: 0)
            let copy = signIn.offsetBy(dx: -20, dy: 0)
            let keychain = row.account.keychainLocked ? copy.offsetBy(dx: -20, dy: 0) : nil
            blocks.append(.init(name: row.name, rect: CGRect(x: left, y: y, width: inner, height: h),
                                headerLine: CGRect(x: left, y: y, width: inner, height: line), bars: bars,
                                copy: copy, signIn: signIn, globe: globe, keychain: keychain))
            y += h
            if index < store.rows.count - 1 || showsCalendar { y += 10 + divider + 10 }
        }
        var calendar: CGRect?, detail: CGRect?
        var cells: [(day: Int, date: Date, rect: CGRect)] = []
        if showsCalendar {
            let h = size(CalendarView(rows: store.rows, now: now, hover: CalendarHoverTracker(),
                                      maxDayCards: LimitsBody.maxDayCards).frame(width: inner)).height
            calendar = CGRect(x: left, y: y, width: inner, height: h)
            let grid = CalendarView.cell.width * 7
            detail = CGRect(x: left + grid + 14, y: y, width: inner - grid - 14, height: h)
            for (date, rect) in hover.frames {
                cells.append((Calendar.current.component(.day, from: date), date, rect))
            }
            cells.sort { $0.date < $1.date }
            XCTAssertGreaterThanOrEqual(cells.count, 28, "the calendar reported its cells")
            y += h
        }
        // The body's padding under it, then the gap above the footer's hairline.
        y += 10
        XCTAssertEqual(y - top, content, accuracy: 0.5, "the stack adds up to the laid-out Limits section")
        y += NotchShellLayout.contentBottomGap
        let footer = CGRect(x: left, y: y, width: inner, height: 1 + NotchShellLayout.footerRow)
        let row = CGRect(x: left, y: y + 1, width: inner, height: NotchShellLayout.footerRow)
        var footerButtons: [(name: String, rect: CGRect)] = []
        var x = row.maxX
        for name in ["settings", "refresh", "pin", "share"] {
            footerButtons.append((name, CGRect(x: x - 24, y: row.midY - 12, width: 24, height: 24)))
            x -= 24 + NotchFooter.spacing
        }
        y += NotchShellLayout.footerHeight
        XCTAssertEqual(y, frames.expanded.height, accuracy: 1, "the stack fills the window the controller sized")
        XCTAssertEqual(fiveHour.midY, overall.midY, accuracy: 0.5, "the 5-hour figure sits on the Overall line")
        _ = host
        return ReelPanelLayout(natural: y, header: header, stage: stage, hungerLabel: hungerLabel, hunger: hunger,
                               overall: overall, fiveHour: fiveHour, blocks: blocks, calendar: calendar, detail: detail,
                               cells: cells, footer: footer, footerButtons: footerButtons, half: width / 2)
    }

    /// The strip's readout texts, window coordinates: `EarsView` lays each ear out from `EarsMetrics`,
    /// the left one hugging the wing's outer edge (padding, dot, spacing, text), the right one the same
    /// mirrored; the text's own size is measured.
    static func readouts(frames: NotchFrames, left: String, right: String) -> (left: CGRect, right: CGRect) {
        typealias M = EarsMetrics
        let strip = PetLayout.window(frames.collapsed, in: frames)
        let l = size(Text(left).font(M.readoutFont))
        let r = size(Text(right).font(M.readoutFont))
        let leftX = strip.minX + frames.flare + M.padding + M.dotSize + M.dotSpacing
        let rightMaxX = strip.maxX - frames.flare - M.padding - M.dotSize - M.dotSpacing
        return (CGRect(x: leftX, y: strip.minY + (strip.height - l.height) / 2, width: l.width, height: l.height),
                CGRect(x: rightMaxX - r.width, y: strip.minY + (strip.height - r.height) / 2, width: r.width, height: r.height))
    }
}

// MARK: - A panel reel

/// One panel reel: the scripted pointer, the app's hover rule and springs, the pet's controller on a
/// scripted clock, the stores of each data state, and the renders.
@MainActor
final class PanelReel {
    let name: String
    let base: Date
    let clock: ReadmeReelFixture.Clock
    let duration: Double
    let scale: CGFloat
    let showCalendar: Bool
    let rule: ReelOpenRule
    var path = ReelPath(start: .zero)
    var opens: [Double] = []
    var clicks: [ReelClick] = []
    var states: [ReelState] = []
    /// How long before the reel the pet last ate, in its save.
    var lastMealAgo: TimeInterval = 120
    var notes: [String] = []
    /// Instants at which the storyboard has the panel closed: checked against the app's rule.
    var closedAt: [Double] = []

    private(set) var frames: NotchFrames
    private(set) var height: CGFloat = 0
    private(set) var layout: ReelPanelLayout?
    let hover = CalendarHoverTracker()
    static let fps = 30.0
    static let step = 1.0 / 120
    static let mono0: TimeInterval = 10_000

    init(name: String, base: Date, clock: ReadmeReelFixture.Clock, duration: Double, scale: CGFloat, calendar: Bool,
         rule: ReelOpenRule) {
        self.name = name
        self.base = base
        self.clock = clock
        self.duration = duration
        self.scale = scale
        self.showCalendar = calendar
        self.rule = rule
        frames = NotchGeometry.frames(for: ReadmeReelFixture.screen, expandedHeight: 200, placement: .beside)
    }

    /// The window as `NotchPanelController` sizes it: the real controller, never ordered in, renders once
    /// on the reel's display with `store` and a pet, and its frames are the reel's. Then the panel is laid
    /// out for the anchors.
    func measure(_ store: LimitsStore) throws -> ReelPanelLayout {
        let petDir = try Fixture.tempDir("reel-measure-\(name)")
        let sizingPet = PetController(store: store, petStore: PetStore(directory: petDir.path), senses: false,
                                      defaults: UserDefaults(suiteName: "brow-reel-measure-\(UUID().uuidString)")!)
        let now = clock.date
        let controller = NotchPanelController(store: store, clock: PanelClock(now: { now }), pet: sizingPet,
                                              onExpandedChange: { _ in }, onSettings: {})
        controller.drivesWindow = false
        controller.screen = { ReadmeReelFixture.screen }
        controller.now = { now }
        controller.show()
        frames = controller.model.frames
        height = frames.expanded.height
        controller.hide()
        XCTAssertEqual(frames.placement, .beside)
        XCTAssertFalse(controller.model.sections.showsSwitch, "Workspaces is off: the panel has no switch row")
        let measured = try ReelMeasure.panel(store: store, frames: frames, hover: hover, now: now)
        layout = measured
        shell = NotchShellLayout(frames: frames, showsSwitch: false, showEars: true)
        return measured
    }

    var width: CGFloat { frames.expanded.width }
    /// Where the Limits header's stage is, as the controller tells the pet.
    private(set) var shell: NotchShellLayout?
    var panelStage: CGPoint? { shell.map { CGPoint(x: $0.contentInsetX, y: $0.contentTop) } }

    var half: CGFloat { frames.expanded.width / 2 }
    var expandedRect: CGRect { CGRect(x: -half, y: 0, width: frames.expanded.width, height: frames.expanded.height) }
    var collapsedRect: CGRect { PetLayout.window(frames.collapsed, in: frames).offsetBy(dx: -half, dy: 0) }

    /// A point "on the desktop": outside the open panel's window, or the app keeps the panel open.
    func desktop(_ p: CGPoint) throws -> CGPoint {
        XCTAssertFalse(expandedRect.contains(p), "\(p) is inside the open panel's window \(expandedRect)")
        return p
    }

    // MARK: Running

    private var pet: PetController!
    private var petClock: PetTestClock!
    private var expanded = false
    private var collapseAt: Double?
    private var dock: [(t: Double, open: Bool)] = []
    private var stateIndex = 0
    private var wordsDue: Double?
    private var presenceDue: Double = 5
    private var openIndex = 0
    private var clickIndex = 0
    private var lastPointer: CGPoint?
    private var fiveHourSent = false
    private var events: [[String: Any]] = []
    private var enteredStrip = false
    /// A click inside pinned the panel: the pointer leaving does not close it.
    private var pinned = false
    /// After a close by a click outside the panel cannot open under the pointer until it has left the
    /// open panel's area (`NotchHoverLatch`).
    private var latched = false

    private var store: LimitsStore { states[stateIndex].store }

    private func set(_ t: Double) {
        petClock.now = PetTime(wall: base.addingTimeInterval(t), mono: Self.mono0 + t)
        clock.date = base.addingTimeInterval(t)
    }

    private func window(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + half, y: p.y) }

    private func log(_ t: Double, _ kind: String, _ extra: [String: Any] = [:]) {
        var e: [String: Any] = ["t": Self.round(t), "kind": kind]
        for (k, v) in extra { e[k] = v }
        events.append(e)
    }

    /// The pet's own timer, fired at each instant it was set for, as the app's strict timer does.
    private func petTimers(upTo t: Double) {
        var guardCount = 0
        while let due = pet.timerDue, due <= Self.mono0 + t + 1e-9, guardCount < 10_000 {
            set(due - Self.mono0)
            pet.timerFired()
            guardCount += 1
        }
    }

    private func setExpanded(_ value: Bool, at t: Double) {
        guard value != expanded else { return }
        expanded = value
        collapseAt = nil
        if !value {
            hover.update(pointer: nil)
            pinned = false
        }
        set(t)
        pet.dockChanged(expanded: value)
        if value, !fiveHourSent, let layout {
            // The Overall line's "5h" figure, reported by the Limits section once it is laid out: the food
            // source in the panel.
            pet.fiveHourFrame(changed: layout.fiveHour)
            fiveHourSent = true
        }
        dock.append((t, value))
        wordsDue = value ? t + 1 : nil
        log(t, value ? "open" : "close")
        logHop(at: t, expand: value)
    }

    private func logHop(at t: Double, expand: Bool) {
        guard let zones = pet.layer.zones, let strip = zones.strip else { return }
        let playing = pet.brain.timeline.segments.last { $0.start <= Self.mono0 + t + 1e-9 }?.behaviour ?? .idle(.content)
        let a = PetRigActions.restFeet(playing, zone: strip), b = zones.panel.anchor
        if PetRigDock.glides(playing) {
            log(t, expand ? "glide to header" : "glide home", ["ends": Self.round(t + PetTuning.Hop.glide)])
            return
        }
        let lands = expand ? PetTuning.Hop.crouch + PetLayout.flightTime(from: a, to: b) : PetTuning.Hop.collapseY
        log(t, expand ? "hop to header" : "hop home",
            ["lands": Self.round(t + lands), "settled": Self.round(t + PetRigDock.hopDuration(expand: expand, a: a, b: b))])
    }

    /// `NotchPanelController.pointerMoved`, for the pointer at `p` (reel coordinates) at `t`.
    private func pointerMoved(to p: CGPoint, at t: Double) {
        set(t)
        let w = window(p)
        pet.pointerMoved(to: w)
        if latched {
            guard !expandedRect.contains(p) else { return }
            latched = false
        }
        // The readouts are on: collapsed, the strip is what the pointer has to reach.
        let hot = expanded ? expandedRect : collapsedRect
        if expanded { hover.update(pointer: hot.contains(p) ? w : nil) }
        if !expanded, collapsedRect.contains(p), !enteredStrip {
            enteredStrip = true
            log(t, "pointer enters the strip", ["note": "the app opens here"])
        }
        if !collapsedRect.contains(p) { enteredStrip = false }
        // Pinned, the pointer leaving does not close it.
        guard !pinned else { return }
        if hot.contains(p) {
            collapseAt = nil
            if !expanded, rule == .pointer { setExpanded(true, at: t) }
        } else if expanded, collapseAt == nil {
            collapseAt = t + NotchPanelController.collapseDelay
            log(t, "pointer leaves the panel", ["closesAt": Self.round(t + NotchPanelController.collapseDelay)])
        }
    }

    private func advance(to t: Double) {
        petTimers(upTo: t)
        while stateIndex + 1 < states.count, states[stateIndex + 1].t <= t + 1e-9 {
            stateIndex += 1
            let at = states[stateIndex].t
            petTimers(upTo: at)
            set(at)
            // As the app hears a store publish: the panel controller's render lays the pet out again, then
            // the pet's controller reads the rows.
            pet.layout(frames: frames, aggregate: store.aggregate, showEars: true, panelStage: panelStage)
            pet.sensed(.readings(store.rows.map(PetAccount.init(row:))), at: petClock.now)
            log(at, "data", ["label": states[stateIndex].label])
        }
        if presenceDue <= t + 1e-9 {
            set(presenceDue)
            pet.sensed(.presence(PetPresence()), at: petClock.now)
            presenceDue += PetTuning.Presence.checkEvery
        }
        if let c = collapseAt, c <= t + 1e-9 {
            petTimers(upTo: c)
            setExpanded(false, at: c)
        }
        if rule == .storyboard, openIndex < opens.count, opens[openIndex] <= t + 1e-9 {
            let at = opens[openIndex]
            openIndex += 1
            petTimers(upTo: at)
            setExpanded(true, at: at)
        }
        // `NotchPanelController`'s click monitors: a click in the open panel goes to the pet's hit test (a
        // boop only if it lands on the pet) and pins the panel; a click anywhere else closes a pinned one.
        while clickIndex < clicks.count, clicks[clickIndex].t <= t + 1e-9 {
            let click = clicks[clickIndex]
            clickIndex += 1
            guard expanded else { continue }
            set(click.t)
            if expandedRect.contains(click.at) {
                if pet.click(at: window(click.at)) { log(click.t, "boop") }
                if !pinned {
                    pinned = true
                    collapseAt = nil
                    log(click.t, "pin", ["note": "a click inside pins the panel"])
                }
            } else if pinned {
                log(click.t, "click outside", ["note": "closes the pinned panel"])
                latched = true
                petTimers(upTo: click.t)
                setExpanded(false, at: click.t)
            }
        }
        if let due = wordsDue, due <= t + 1e-9 {
            set(due)
            pet.publishWords(at: petClock.now)
            wordsDue = due + 1
        }
        let p = path.at(t)
        if let last = lastPointer, hypot(p.x - last.x, p.y - last.y) > 1e-4 { pointerMoved(to: p, at: t) }
        lastPointer = p
        petTimers(upTo: t)
        set(t)
    }

    /// The outline's spring at `t`: open `NotchPanelController.openAnimation`, close `closeAnimation`, each
    /// from wherever the last one had got to.
    func progress(at t: Double) -> Double {
        typealias H = PetTuning.Hop
        var value = 0.0
        for (i, change) in dock.enumerated() where change.t <= t {
            let end = i + 1 < dock.count && dock[i + 1].t <= t ? dock[i + 1].t : t
            let tau = end - change.t
            let s = change.open ? PetLayout.springProgress(tau, response: H.openResponse, damping: H.openDamping)
                                : PetLayout.springProgress(tau, response: H.closeResponse, damping: H.closeDamping)
            value = value + ((change.open ? 1 : 0) - value) * s
        }
        return value
    }

    // MARK: Rendering

    func render(into dir: URL) throws {
        let started = Date()
        let fm = FileManager.default
        try? fm.removeItem(at: dir)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let layout, !states.isEmpty else { return XCTFail("measure first") }

        // The pet: its save (seed 7, as the README's pet; content, hunger 22), its controller on the reel's
        // clock, no senses (the reel sends what they would say).
        let petDir = try Fixture.tempDir("reel-pet-\(name)")
        var save = PetSave(seed: 7, bornAt: base.addingTimeInterval(-9 * 86_400))
        save.introDone = true
        save.hunger = 22
        save.savedAt = base.addingTimeInterval(-60)
        save.lastMealAt = base.addingTimeInterval(-lastMealAgo)
        save.lastMealPoints = 3
        try PetStore(directory: petDir.path).save(save)
        petClock = PetTestClock(PetTime(wall: base, mono: Self.mono0))
        set(0)
        pet = PetController(store: states[0].store, petStore: PetStore(directory: petDir.path), clock: { [unowned self] in self.petClock.now },
                            senses: false, defaults: UserDefaults(suiteName: "brow-reel-\(UUID().uuidString)")!)
        pet.layer.now = { [unowned self] in self.petClock.now.mono }
        pet.layout(frames: frames, aggregate: store.aggregate, showEars: true, panelStage: panelStage)
        pet.start()
        pet.sensed(.timeZone(.current), at: petClock.now)
        pet.sensed(.presence(PetPresence()), at: petClock.now)
        defer { pet.flush() }
        log(0, "data", ["label": states[0].label])
        for click in clicks {
            log(click.t, "click", ["target": click.target, "x": Self.round(click.at.x), "y": Self.round(click.at.y)])
        }
        lastPointer = path.at(0)

        let count = Int((duration * Self.fps).rounded())
        let stepsPerFrame = Int((1 / Self.fps / Self.step).rounded())
        var records: [[String: Any]] = []
        var thumbs: [(CGImage, String)] = []
        var renderSeconds = 0.0
        var lastImage: CGImage?
        for k in 0...(count * stepsPerFrame) {
            let t = Double(k) * Self.step
            advance(to: t)
            guard k % stepsPerFrame == 0, k / stepsPerFrame < count else { continue }
            let n = k / stepsPerFrame
            let p = progress(at: t)
            for check in closedAt where abs(check - t) < 0.5 / Self.fps {
                XCTAssertFalse(expanded, "\(name): the panel is still open at \(check) s")
                XCTAssertLessThan(p, 0.001, "\(name): the outline has not closed at \(check) s")
            }
            let begin = Date()
            let image = try renderFrame(t: t, progress: p)
            renderSeconds += Date().timeIntervalSince(begin)
            try ReelOutput.writePNG(image, to: dir.appendingPathComponent(String(format: "f%04d.png", n)))
            if n % 15 == 0 { thumbs.append((ReelOutput.thumbnail(image, width: 360), String(format: "f%04d  %.2f s", n, t))) }
            records.append(record(t: t, progress: p))
            if expanded, p > 0.999, lastImage == nil { lastImage = image }
        }
        if let open = lastImage { verifyBars(open, layout: layout) }
        let segments = playedSegments()
        try ReelOutput.writeJSON([
            "reel": name,
            "fps": Self.fps,
            "scale": Double(scale),
            "frameCount": count,
            "duration": duration,
            "crop": ReelOutput.rect(expandedRect),
            "collapsed": ReelOutput.rect(collapsedRect),
            "expanded": ReelOutput.rect(expandedRect),
            "notch": ReelOutput.rect(PetLayout.window(frames.notch!, in: frames).offsetBy(dx: -half, dy: 0)),
            "coordinates": "points; origin at the top centre of the display (the notch's centre is x 0, the display's top edge y 0), y down; frame pixels = (point - crop origin) × scale",
            "openRule": rule == .storyboard ? "the storyboard's open times" : "the pointer entering the strip's rect",
            "outlineSprings": ["open": ["response": PetTuning.Hop.openResponse, "dampingFraction": PetTuning.Hop.openDamping],
                               "close": ["response": PetTuning.Hop.closeResponse, "dampingFraction": PetTuning.Hop.closeDamping],
                               "linger": NotchPanelController.collapseDelay] as [String: Any],
            "pointerKeys": path.keys.map { ["t": Self.round($0.t), "x": Self.round($0.p.x), "y": Self.round($0.p.y)] },
            "frames": records,
            "events": events.sorted { ($0["t"] as! Double) < ($1["t"] as! Double) },
            "behaviours": segments,
            "anchors": anchors(layout),
            "notes": notes,
        ], to: dir.appendingPathComponent("frames.json"))
        let sheet = try ReelOutput.contactSheet(thumbs, columns: 6,
                                                title: "\(name): every 15th frame of \(count), \(Int(scale))x, over a checkerboard where it is transparent")
        try ReelOutput.writePNG(sheet, to: dir.appendingPathComponent("contact.png"))
        let total = Date().timeIntervalSince(started)
        print(String(format: "README reel %@: %d frames, %.1f s in all, %.1f s of it ImageRenderer (%.0f ms a frame)",
                     name, count, total, renderSeconds, 1000 * renderSeconds / Double(count)))
        for e in events.sorted(by: { ($0["t"] as! Double) < ($1["t"] as! Double) }) { print("  event \(e)") }
    }

    /// The window as `NotchPanelController` builds it: the model with the Limits section registered and
    /// `NotchShellView` installed as its panel, the strip's `EarsView`, the pet's layer, and the outline
    /// caught at `progress`. Drawn as an offscreen render (`snapshotRender`): the ⚙ menu as its icon, the
    /// section's scroll as the content at its place.
    private func renderFrame(t: Double, progress p: Double) throws -> CGImage {
        let model = NotchPanelModel(frames: frames, pet: pet.layer)
        model.expanded = expanded
        model.shellLive = expanded || p > 0
        model.pinned = pinned
        model.showEars = true
        model.ears = AnyView(EarsView(aggregate: store.aggregate, frames: frames, drawsBackground: false)
            .frame(width: frames.collapsed.width, height: frames.collapsed.height))
        let now = base.addingTimeInterval(t)
        let limits = LimitsSection(store: store, clock: PanelClock(now: { now }), hover: hover, pet: pet.panel,
                                   badges: model.badges, onRefresh: {})
        model.sections.register(.limits, limits)
        model.panel = AnyView(NotchShellView(model: model, sections: model.sections, badges: model.badges, store: store,
                                             actions: NotchShellActions()))
        return try ReelOutput.image(NotchRootView(model: model, outlineProgress: CGFloat(p)).snapshotRender(), scale: scale)
    }

    private func record(t: Double, progress p: Double) -> [String: Any] {
        let pointer = path.at(t)
        let mono = Self.mono0 + t
        let layer = pet.layer
        let posed = layer.rate.paused ? layer.frame(at: max(mono, layer.frozenAt ?? -.infinity)) : layer.frame(at: mono)
        let inHeader = layer.dock.changes.last { $0.t <= mono && ($0.kind == .expand || $0.kind == .collapse) }?.kind == .expand
        var petInfo: [String: Any] = ["inHeader": inHeader]
        if let posed, !posed.bodyBox.isNull {
            let box = posed.bodyBox.offsetBy(dx: -half, dy: 0)
            petInfo["x"] = Self.round(box.midX)
            petInfo["y"] = Self.round(box.midY)
            petInfo["box"] = ReelOutput.rect(box)
            petInfo["feet"] = ["x": Self.round(posed.pet.x - Double(half)), "y": Self.round(posed.pet.floorY)]
        }
        let segment = pet.brain.timeline.segments.last { $0.start <= mono + 1e-9 }
        petInfo["behaviour"] = segment.map { ReelOutput.name($0.behaviour) } ?? "none"
        petInfo["header"] = ["word": pet.panel.header.word, "detail": pet.panel.header.detail,
                             "meter": Self.round(pet.panel.meter)] as [String: Any]
        return [
            "t": Self.round(t),
            "pointer": ["x": Self.round(pointer.x), "y": Self.round(pointer.y)],
            "progress": Self.round(p, 4),
            "open": expanded,
            "pinned": pinned,
            "pet": petInfo,
            "readouts": ["fiveHour": Int((store.aggregate.fiveHour ?? 0).rounded()), "weekly": Int(store.aggregate.weekly.rounded())],
            "calendarHover": hover.hoveredDay.map { Calendar.current.component(.day, from: $0) as Any } ?? NSNull(),
        ]
    }

    /// Every behaviour the brain played in the reel, with its start in reel seconds.
    private func playedSegments() -> [[String: Any]] {
        pet.brain.timeline.segments
            .filter { $0.start - Self.mono0 <= duration + 1e-9 }
            .map { segment -> [String: Any] in
                var e: [String: Any] = ["t": Self.round(max(0, segment.start - Self.mono0)), "behaviour": ReelOutput.name(segment.behaviour)]
                if case .eat(let meal) = segment.behaviour {
                    let m = PetRigActions.timing(meal)
                    let s = segment.start - Self.mono0
                    e["meal"] = ["size": meal.size == .full ? "full" : "nibble", "chews": meal.chews, "points": Self.round(meal.points),
                                 "feast": meal.feast, "snap": Self.round(s + m.snap), "swallow": Self.round(s + m.swallowStart),
                                 "lightLands": Self.round(s + m.splash), "end": Self.round(s + meal.duration)] as [String: Any]
                }
                return e
            }
    }

    private func anchors(_ layout: ReelPanelLayout) -> [String: Any] {
        let dx = -half
        func r(_ rect: CGRect) -> [String: Double] { ReelOutput.rect(rect.offsetBy(dx: dx, dy: 0)) }
        var a: [String: Any] = [
            "method": "the stack's positions from NotchShellLayout's, the Limits section's and AccountBlockView's layout constants, every height measured from the real views laid out in an NSHostingView; the 5-hour figure and the calendar cells are the frames the views report through their own preferences; the bar tracks are checked against the rendered pixels",
            "panelHeight": ["window": Double(height), "laidOutContent": Double(layout.natural)],
            "headerRow": r(layout.header),
            "petStage": r(layout.stage),
            "hungerLabel": r(layout.hungerLabel),
            "hungerMeter": r(layout.hunger),
            "overallLine": r(layout.overall),
            "overallFiveHourFigure": r(layout.fiveHour),
            "footer": r(layout.footer),
            "footerButtons": layout.footerButtons.map { ["name": $0.name, "rect": r($0.rect)] as [String: Any] },
            "rows": layout.blocks.map { b -> [String: Any] in
                var row: [String: Any] = [
                    "account": b.name, "block": r(b.rect), "headerLine": r(b.headerLine),
                    "bars": b.bars.map { ["kind": $0.kind, "track": r($0.rect), "row": r($0.row)] as [String: Any] },
                    "copyCommandButton": r(b.copy), "signInButton": r(b.signIn), "browserButton": r(b.globe),
                ]
                if let k = b.keychain { row["keychainKeyButton"] = r(k) }
                return row
            },
        ]
        if let calendar = layout.calendar, let detail = layout.detail {
            a["calendar"] = r(calendar)
            a["calendarDetailColumn"] = r(detail)
            a["calendarCells"] = layout.cells.map { ["day": $0.day, "rect": r($0.rect)] as [String: Any] }
        }
        let strip = ReelMeasure.readouts(frames: frames, left: PanelText.earsText(store.aggregate.leftEar, hasData: true),
                                         right: PanelText.earsText(store.aggregate.rightEar, hasData: true))
        a["stripLeftReadoutText"] = r(strip.left)
        a["stripRightReadoutText"] = r(strip.right)
        return a
    }

    /// The bar tracks where the layout puts them, against the pixels of a fully open frame: a capsule
    /// starts just inside each end, and black just outside.
    private func verifyBars(_ image: CGImage, layout: ReelPanelLayout) {
        let pixels = ReelOutput.Pixels(image)
        for block in layout.blocks {
            for bar in block.bars {
                let y = bar.rect.midY
                let inside = [bar.rect.minX + 4, bar.rect.maxX - 3].map { pixels.brightness(x: $0, y: y, scale: scale) }
                let outside = [bar.rect.minX - 3, bar.rect.maxX + 3].map { pixels.brightness(x: $0, y: y, scale: scale) }
                XCTAssertTrue(inside.allSatisfy { $0 > 0.06 } && outside.allSatisfy { $0 < 0.03 },
                              "\(name): \(block.name) \(bar.kind) track not where the layout says: inside \(inside), outside \(outside)")
            }
        }
    }

    static func round(_ v: Double, _ places: Int = 3) -> Double {
        let k = pow(10, Double(places))
        return (v * k).rounded() / k
    }

    static func round(_ v: CGFloat) -> Double { round(Double(v)) }
}

// MARK: - The glim reel

/// The pet's day on the collapsed strip at 6x, a segment script for the real rig drawn in the real
/// window (`NotchRootView` collapsed, `EarsView`, the pet's layer).
@MainActor
struct GlimReel {
    var name: String
    var duration: Double
    var script: PetReelScript
    /// What the strip's readouts say at `t`.
    var readouts: (Double) -> (left: Double, right: Double)
    var events: [[String: Any]]
    var notes: [String]
    static let scale: CGFloat = 6
    static let crop = CGRect(x: -260, y: 0, width: 520, height: 60)

    static func make(_ variant: ReadmeReelTests.GlimVariant) -> GlimReel {
        typealias B = PetTuning.Behaviour
        let first = PetReelScript.meal(.full, chews: 2, points: 2)
        let second = PetReelScript.meal(.nibble, chews: 1, points: 1)
        var s = PetReelScript([
            (0.00, .idle(.content)),
            (1.00, .eat(first)),
            (1.00 + first.duration, .satisfied(.meal)),
            (3.20, .eat(second)),
            (3.20 + second.duration, .satisfied(.lick)),
            (3.20 + second.duration + PetTuning.Meal.lick, .idle(.content)),
        ], hunger: 22)
        // Each meal's drop lands on the meter at its swallow: 6 per point.
        s.meter(1.00 + first.swallowStart, 22 - 6 * 2)
        s.meter(3.20 + second.swallowStart, 22 - 6 * 3)
        var events: [[String: Any]] = [
            ["t": 1.0, "kind": "data", "label": "5h 58 → 60 %"],
            ["t": 1.0, "kind": "meal", "size": "full", "chews": 2, "points": 2.0,
             "snap": PanelReel.round(1.0 + PetRigActions.timing(first).snap), "end": PanelReel.round(1.0 + first.duration)],
            ["t": 3.2, "kind": "data", "label": "5h 60 → 61 %"],
            ["t": 3.2, "kind": "meal", "size": "nibble", "chews": 1, "points": 1.0,
             "snap": PanelReel.round(3.2 + PetRigActions.timing(second).snap), "end": PanelReel.round(3.2 + second.duration)],
        ]
        var notes = [
            "a segment script for the real rig (as the pet's showreels are), played as the brain plays its own: the second meal comes 2.2 s after the first, where the brain waits 40 s between meals and lets a meal cut `satisfied` only after 1.5 s of it",
        ]
        switch variant {
        case .away:
            // Away (input idle 600 s, compressed): the doze-in, then the doze, on which the app stops
            // drawing; back: the welcome back. The weekly limit used up while it stretches: the den waits for
            // the action to end. The reset with fresh numbers in the same instant: straight out of the den.
            let back = 7.5
            let denAt = back + B.welcomeBack
            let resetAt = denAt + B.enterDen + 2.5
            s.add(5.0, .dozeIn)
            s.add(5.0 + B.dozeIn, .doze)
            s.add(back, .welcomeBack)
            s.add(denAt, .enterDen(retreat: false))
            s.add(denAt + B.enterDen, .hibernating)
            s.add(resetAt, .leaveDen(stretch: true))
            s.add(resetAt + B.leaveDen, .idle(.content))
            events += [
                ["t": 5.0, "kind": "away", "label": "the person goes away (input idle, compressed): doze-in"],
                ["t": 5.0 + B.dozeIn, "kind": "doze", "label": "dozing: the app stops drawing frames, the pet holds its dozing pose"],
                ["t": back, "kind": "back", "label": "the person is back: welcome back (a blink, a small stretch)"],
                ["t": 9.0, "kind": "data", "label": "weekly 72 → 100 %"],
                ["t": denAt, "kind": "enterDen", "label": "into the den (waited for the welcome back to end)", "end": PanelReel.round(denAt + B.enterDen)],
                ["t": resetAt, "kind": "data", "label": "weekly reset 100 → 3 %, fresh numbers"],
                ["t": resetAt, "kind": "leaveDen", "peekOut": PanelReel.round(resetAt + B.leaveDenPeek),
                 "out": PanelReel.round(resetAt + B.leaveDenPeek + B.leaveDenOut), "end": PanelReel.round(resetAt + B.leaveDen)],
            ]
            notes.append("the person away is what the app does: a 2 s doze-in, then the doze with its frames stopped (no Zzz), and back after 10 minutes or more a welcome back; asleep with Zzz and the one-eyed wake are the 5-hour limit's (see glim-5h)")
            let duration = ((resetAt + B.leaveDen + 0.6) * 30).rounded(.up) / 30
            return GlimReel(name: "glim", duration: duration, script: s, readouts: { t in
                (t < 1.0 ? 58 : t < 3.2 ? 60 : 61, t < 9.0 ? 72 : t < resetAt ? 100 : 3)
            }, events: events, notes: notes)
        case .fiveHourLimit:
            // The 5-hour limit used up instead: the meal that fills the window (a time-lapse jump to 100 %),
            // straight into the yawn, the droop and the curl, asleep with Zzz; the reset and fresh numbers:
            // the wake (one eye, the stretch, the shake).
            let last = PetReelScript.meal(.nibble, chews: 1, points: 3)
            let full = 5.0
            let asleepAt = full + last.duration + B.fallAsleep
            let wakeAt = asleepAt + 2.4
            let denAt = wakeAt + B.wake
            let resetAt = denAt + B.enterDen + 2.5
            s.add(full, .eat(last))
            s.add(full + last.duration, .fallAsleep)
            s.add(asleepAt, .asleep)
            s.add(wakeAt, .wake)
            s.add(denAt, .enterDen(retreat: false))
            s.add(denAt + B.enterDen, .hibernating)
            s.add(resetAt, .leaveDen(stretch: true))
            s.add(resetAt + B.leaveDen, .idle(.content))
            s.meter(full + last.swallowStart, 22 - 6 * 6)
            events += [
                ["t": full, "kind": "data", "label": "5h 61 → 100 % (time-lapse)"],
                ["t": full, "kind": "meal", "size": "nibble", "chews": 1, "points": 3.0, "label": "the meal that fills the window"],
                ["t": full + last.duration, "kind": "fallAsleep", "label": "the yawn, the droop, the curl"],
                ["t": asleepAt, "kind": "asleep", "label": "asleep, Zzz"],
                ["t": wakeAt, "kind": "data", "label": "5h reset 100 → 2 %, fresh numbers"],
                ["t": wakeAt, "kind": "wake", "label": "one eye, the stretch, the shake", "end": PanelReel.round(wakeAt + B.wake)],
                ["t": denAt - 0.3, "kind": "data", "label": "weekly 72 → 100 %"],
                ["t": denAt, "kind": "enterDen", "end": PanelReel.round(denAt + B.enterDen)],
                ["t": resetAt, "kind": "data", "label": "weekly reset 100 → 3 %, fresh numbers"],
                ["t": resetAt, "kind": "leaveDen", "peekOut": PanelReel.round(resetAt + B.leaveDenPeek),
                 "out": PanelReel.round(resetAt + B.leaveDenPeek + B.leaveDenOut), "end": PanelReel.round(resetAt + B.leaveDen)],
            ]
            notes.append("the variant where the pet sleeps as the app makes it sleep: at the 5-hour limit (the strip reads 100 %), waking at its reset")
            let duration = ((resetAt + B.leaveDen + 0.6) * 30).rounded(.up) / 30
            return GlimReel(name: "glim-5h", duration: duration, script: s, readouts: { t in
                (t < 1.0 ? 58 : t < 3.2 ? 60 : t < full ? 61 : t < wakeAt ? 100 : 2,
                 t < denAt - 0.3 ? 72 : t < resetAt ? 100 : 3)
            }, events: events, notes: notes)
        }
    }

    func aggregate(at t: Double) -> LimitsAggregate {
        let r = readouts(t)
        return PetStage.aggregate(left: r.left, right: r.right)
    }

    func render(into dir: URL) throws {
        let started = Date()
        let fm = FileManager.default
        try? fm.removeItem(at: dir)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let frames = NotchGeometry.frames(for: ReadmeReelFixture.screen, expandedHeight: 427, placement: .beside)
        let half = frames.expanded.width / 2
        let layer = PetLayer()
        layer.seed = 7
        layer.timeline = script.timeline
        let count = Int((duration * PanelReel.fps).rounded())
        var records: [[String: Any]] = []
        var thumbs: [(CGImage, String)] = []
        var renderSeconds = 0.0
        for n in 0..<count {
            let t = Double(n) / PanelReel.fps
            let aggregate = aggregate(at: t)
            layer.zones = PetLayout.zones(frames: frames, aggregate: aggregate, showEars: true, fiveHour: nil)
            layer.now = { t }
            // The doze is drawn as the app leaves it: the frames stop, on the pose it has settled into.
            let playing = script.timeline.segments.last { $0.start <= t + 1e-9 }
            if let playing, playing.behaviour == .doze {
                layer.rate = .paused
                layer.frozenAt = playing.start + PetController.settle
            } else {
                layer.rate = .fps(30)
                layer.frozenAt = nil
            }
            let model = NotchPanelModel(frames: frames, pet: layer)
            model.showEars = true
            model.ears = AnyView(EarsView(aggregate: aggregate, frames: frames, drawsBackground: false)
                .frame(width: frames.collapsed.width, height: frames.collapsed.height))
            let view = ZStack(alignment: .topLeading) {
                NotchRootView(model: model, outlineProgress: 0)
                    .frame(width: frames.expanded.width, height: frames.expanded.height)
                    .offset(x: -half - Self.crop.minX, y: -Self.crop.minY)
            }
            .frame(width: Self.crop.width, height: Self.crop.height, alignment: .topLeading)
            .clipped()
            let begin = Date()
            let image = try ReelOutput.image(view, scale: Self.scale)
            renderSeconds += Date().timeIntervalSince(begin)
            try ReelOutput.writePNG(image, to: dir.appendingPathComponent(String(format: "f%04d.png", n)))
            if n % 15 == 0 { thumbs.append((ReelOutput.thumbnail(image, width: 520), String(format: "f%04d  %.2f s", n, t))) }
            let posed = layer.frame()
            var petInfo: [String: Any] = ["inHeader": false, "behaviour": playing.map { ReelOutput.name($0.behaviour) } ?? "none"]
            if let posed, !posed.bodyBox.isNull {
                let box = posed.bodyBox.offsetBy(dx: -half, dy: 0)
                petInfo["x"] = PanelReel.round(box.midX)
                petInfo["y"] = PanelReel.round(box.midY)
                petInfo["box"] = ReelOutput.rect(box)
                petInfo["feet"] = ["x": PanelReel.round(posed.pet.x - Double(half)), "y": PanelReel.round(posed.pet.floorY)]
            }
            let r = readouts(t)
            records.append(["t": PanelReel.round(t), "pointer": NSNull(), "progress": 0, "open": false, "pet": petInfo,
                            "readouts": ["fiveHour": Int(r.left.rounded()), "weekly": Int(r.right.rounded())]])
        }
        var anchors: [String: Any] = ["method": "EarsView's layout from EarsMetrics, each readout text measured in its font; the left one hugs the wing's outer edge, the right one likewise"]
        for (label, left, right) in [("58 / 72", "58%", "72%"), ("61 / 100", "61%", "100%"), ("61 / 3", "61%", "3%"),
                                     ("100 / 72", "100%", "72%"), ("2 / 100", "2%", "100%")] {
            let r = ReelMeasure.readouts(frames: frames, left: left, right: right)
            anchors[label] = ["stripLeftReadoutText": ReelOutput.rect(r.left.offsetBy(dx: -half, dy: 0)),
                              "stripRightReadoutText": ReelOutput.rect(r.right.offsetBy(dx: -half, dy: 0))]
        }
        let behaviours = script.timeline.segments.map { ["t": PanelReel.round($0.start), "behaviour": ReelOutput.name($0.behaviour)] as [String: Any] }
        try ReelOutput.writeJSON([
            "reel": name,
            "fps": PanelReel.fps,
            "scale": Double(Self.scale),
            "frameCount": count,
            "duration": PanelReel.round(Double(count) / PanelReel.fps),
            "crop": ReelOutput.rect(Self.crop),
            "collapsed": ReelOutput.rect(PetLayout.window(frames.collapsed, in: frames).offsetBy(dx: -half, dy: 0)),
            "expanded": ReelOutput.rect(CGRect(x: -half, y: 0, width: frames.expanded.width, height: frames.expanded.height)),
            "notch": ReelOutput.rect(PetLayout.window(frames.notch!, in: frames).offsetBy(dx: -half, dy: 0)),
            "coordinates": "points; origin at the top centre of the display (the notch's centre is x 0, the display's top edge y 0), y down; frame pixels = (point - crop origin) × scale",
            "frames": records,
            "events": events.map { e -> [String: Any] in
                var e = e
                e["t"] = PanelReel.round(e["t"] as! Double)
                return e
            }.sorted { ($0["t"] as! Double) < ($1["t"] as! Double) },
            "behaviours": behaviours,
            "anchors": anchors,
            "notes": notes,
        ], to: dir.appendingPathComponent("frames.json"))
        let sheet = try ReelOutput.contactSheet(thumbs, columns: 3,
                                                title: "\(name): every 15th frame of \(count), 6x, over a checkerboard where it is transparent")
        try ReelOutput.writePNG(sheet, to: dir.appendingPathComponent("contact.png"))
        let total = Date().timeIntervalSince(started)
        print(String(format: "README reel %@: %d frames, %.1f s in all, %.1f s of it ImageRenderer (%.0f ms a frame)",
                     name, count, total, renderSeconds, 1000 * renderSeconds / Double(count)))
    }
}

// MARK: - Output

@MainActor
enum ReelOutput {
    static func image<V: View>(_ view: V, scale: CGFloat) throws -> CGImage {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark))
        renderer.scale = scale
        renderer.isOpaque = false
        return try XCTUnwrap(renderer.cgImage, "nothing rendered")
    }

    static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }

    static func writeJSON(_ object: [String: Any], to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url)
    }

    static func rect(_ r: CGRect) -> [String: Double] {
        ["x": PanelReel.round(r.minX), "y": PanelReel.round(r.minY), "w": PanelReel.round(r.width), "h": PanelReel.round(r.height)]
    }

    static func name(_ b: PetBehaviour) -> String {
        guard case .eat(let meal) = b else { return "\(b)" }
        return meal.size == .full ? (meal.feast ? "eat(feast)" : "eat(full)") : "eat(nibble)"
    }

    /// `image` scaled to `width` pixels wide.
    static func thumbnail(_ image: CGImage, width: Int) -> CGImage {
        let height = Int((Double(image.height) * Double(width) / Double(image.width)).rounded())
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    /// The thumbnails in a labelled grid, each over a checkerboard so the transparent desktop shows.
    static func contactSheet(_ thumbs: [(CGImage, String)], columns: Int, title: String) throws -> CGImage {
        let w = CGFloat(thumbs.map { $0.0.width }.max() ?? 1)
        let h = CGFloat(thumbs.map { $0.0.height }.max() ?? 1)
        let sheet = VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
            Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 12) {
                ForEach(0..<((thumbs.count + columns - 1) / columns), id: \.self) { row in
                    GridRow {
                        ForEach(0..<columns, id: \.self) { col in
                            let i = row * columns + col
                            if i < thumbs.count {
                                VStack(alignment: .leading, spacing: 4) {
                                    ZStack(alignment: .topLeading) {
                                        Checker().frame(width: w, height: h)
                                        Image(decorative: thumbs[i].0, scale: 1)
                                    }
                                    .frame(width: w, height: h, alignment: .topLeading)
                                    Text(thumbs[i].1).font(.system(size: 12, weight: .medium).monospacedDigit())
                                        .foregroundStyle(Color(white: 0.85))
                                }
                            } else {
                                Color.clear.frame(width: w, height: 1)
                            }
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(Color(white: 0.1))
        let renderer = ImageRenderer(content: sheet)
        renderer.scale = 1
        return try XCTUnwrap(renderer.cgImage)
    }

    struct Checker: View {
        var body: some View {
            Canvas { context, size in
                let cell: CGFloat = 8
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.42)))
                var y: CGFloat = 0, row = 0
                while y < size.height {
                    var x: CGFloat = row % 2 == 0 ? 0 : cell
                    while x < size.width {
                        context.fill(Path(CGRect(x: x, y: y, width: cell, height: cell)), with: .color(Color(white: 0.52)))
                        x += 2 * cell
                    }
                    y += cell
                    row += 1
                }
            }
        }
    }

    /// An image's pixels, for reading back what was drawn.
    struct Pixels {
        let width: Int, height: Int
        let data: [UInt8]

        init(_ image: CGImage) {
            width = image.width
            height = image.height
            var buffer = [UInt8](repeating: 0, count: width * height * 4)
            let (w, h) = (width, height)
            buffer.withUnsafeMutableBytes { bytes in
                let context = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            data = buffer
        }

        /// The brightest channel at a point (window points, y down), 0 ... 1.
        func brightness(x: CGFloat, y: CGFloat, scale: CGFloat) -> Double {
            let px = Int(x * scale), py = Int(y * scale)
            guard px >= 0, py >= 0, px < width, py < height else { return 0 }
            let i = (py * width + px) * 4
            return Double(max(data[i], data[i + 1], data[i + 2])) / 255
        }

        /// Opacity at a point.
        func alpha(x: CGFloat, y: CGFloat, scale: CGFloat) -> Double {
            let px = Int(x * scale), py = Int(y * scale)
            guard px >= 0, py >= 0, px < width, py < height else { return 0 }
            return Double(data[(py * width + px) * 4 + 3]) / 255
        }
    }
}
