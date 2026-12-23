// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import SwiftUI
import XCTest
import DemoFixture
@testable import GroveAppKit
import GroveCore
@testable import BrowKit

/// The README's, the docs' and the website's screenshots, rendered from FICTIONAL accounts —
/// `DemoAccounts`, the same three everywhere, so the pictures agree. Nothing real is read:
/// the accounts are handed to the store as a scan would find them, in a home folder that
/// does not exist, the "Keychain" is a canned reader, the app-support directory is a
/// temp dir, and no refresh cycle ever runs (no network, no `claude`).
///
/// Skipped unless `DEMO_SCREENSHOTS_DIR` is set:
///
///     DEMO_SCREENSHOTS_DIR="$PWD/docs/screenshots" Scripts/test-in-empty-home.sh --filter DemoScreenshotTests
///
/// With `BROW_REVIEW_DIR` set as well, Settings' General and About tabs go there, for
/// review only: outside an app bundle General says the browser router is missing and
/// About shows a generic icon, neither of which the app does.
///
/// The notch and the panel are the real `EarsView` and `NotchPanelController`'s own outline
/// (`NotchRender`) through ImageRenderer; the strip of "desktop" behind them is a stand-in. The pet is the real layer posed from a
/// scripted state at a fixed instant (`demoPet`), so the images are reproducible. The panel's
/// other pages draw `DemoWorld`: one made-up morning, the same in all of them. Settings is the real `SettingsView` in an offscreen window (its `TabView`/`Form`
/// are AppKit-backed and do not survive ImageRenderer), one image per tab, with Workspaces hosted
/// on a fixture state.
///
/// A picture that changes gets a new file name: GitHub and browsers cache an image by its name.
final class DemoScreenshotTests: XCTestCase {

    func testRenderBrowDemoScreenshots() async throws {
        guard let dir = ProcessInfo.processInfo.environment["DEMO_SCREENSHOTS_DIR"], !dir.isEmpty else {
            throw XCTSkip("set DEMO_SCREENSHOTS_DIR to render the README screenshots")
        }
        try await renderAll(into: URL(fileURLWithPath: dir, isDirectory: true))
    }

    /// The plans in Settings are the ones Workspaces' screenshots print.
    func testTheDemoPlansAreThePanelsOwn() {
        for account in DemoAccounts.all {
            XCTAssertEqual(PanelText.planLabel(nil, tier: account.tier), account.plan)
        }
    }

    /// Settings › Workspaces in the README draws a setup Grove made — the safety net on,
    /// accounts capturing — so it says what a Grove setup is told, not that the safety
    /// net "starts off for a new setup" right above a safety net that is on.
    @MainActor
    func testTheWorkspacesRenderIsWordedForTheSetupItDraws() throws {
        let appDir = FileManager.default.temporaryDirectory.appendingPathComponent("brow-demo-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: appDir) }
        let host = makeWorkspaces(store: try makeStore(now: Self.demoNow(), appDir: appDir), appDir: appDir)
        let config = try XCTUnwrap(host.state?.config)
        XCTAssertTrue(config.transcriptMirror.enabled)
        XCTAssertTrue(config.accounts.contains(where: \.monitoring))
        XCTAssertTrue(host.isGroveSetup)
    }

    // MARK: - Fixture

    /// The demo's clock: today at 09:41, in the time zone the render runs in. The panel's
    /// calendar is drawn from it.
    private static func demoNow() -> Date {
        Calendar.current.date(bySettingHour: 9, minute: 41, second: 0, of: Date()) ?? Date()
    }

    private final class DemoCredentials: CredentialsReading, @unchecked Sendable {
        let expiries: [String: Date]
        init(_ expiries: [String: Date]) { self.expiries = expiries }
        func token(configDir: String) -> ClaudeToken? {
            expiries[configDir].map { ClaudeToken(value: "demo", expiresAt: $0) }
        }
        func invalidate(configDir: String) {}
        func grant(configDir: String) -> CredentialsAccess { access(configDir: configDir) }
    }

    /// Never called: no refresh cycle runs. Fails loudly if one ever does.
    private struct NoNetwork: UsageFetching {
        func fetch(_ request: URLRequest) async throws -> (Data, Int) { throw URLError(.notConnectedToInternet) }
    }
    private struct NoCommands: CommandRunning {
        func run(_ executable: String, _ args: [String], cwd: String?, env: [String: String]?,
                 timeout: TimeInterval) async throws -> ProcessResult {
            ProcessResult(exitCode: 1, stdout: "", stderr: "demo: commands are not run")
        }
    }

    @MainActor
    private func makeStore(now: Date, appDir: String) throws -> LimitsStore {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]

        var discovered: [DiscoveredAccount] = []
        var expiries: [String: Date] = [:]
        var snapshots: [String: LimitSnapshot] = [:]
        var subscriptions: [String: SubscriptionInfo] = [:]
        var settings = BrowSettings()
        for account in DemoAccounts.all {
            let dir = DemoAccounts.home + "/" + account.folder
            let expiry = now.addingTimeInterval(account.tokenHours * 3600)
            expiries[dir] = expiry
            discovered.append(DiscoveredAccount(organizationUuid: account.organizationUUID, email: account.email,
                                                tier: account.tier, configDir: dir, aliasDirs: [],
                                                tokenExpiresAt: expiry))

            func window(_ used: Double, in seconds: Double) -> CapturedWindow {
                // Resets land on the hour, as the real ones do.
                let at = (now.addingTimeInterval(seconds).timeIntervalSince1970 / 3600).rounded() * 3600
                return CapturedWindow(usedPercentage: used, resetsAt: iso.string(from: Date(timeIntervalSince1970: at)))
            }
            snapshots[account.organizationUUID] = LimitSnapshot(
                organizationUuid: account.organizationUUID, fetchedAt: now.addingTimeInterval(-25),
                fiveHour: window(account.fiveHour, in: account.fiveHourResetHours * 3600),
                sevenDay: window(account.weekly, in: account.weeklyResetDays * 86_400),
                weeklyScoped: account.opusWeekly.map { window($0, in: account.weeklyResetDays * 86_400) },
                weeklyScopedModel: account.opusWeekly == nil ? nil : "Opus")
            if let days = account.renewsInDays {
                // Started 3 months minus N days ago, so the next monthly anniversary is in N days.
                var utc = Calendar(identifier: .gregorian)
                utc.timeZone = TimeZone(identifier: "UTC")!
                let renewal = utc.date(byAdding: .day, value: days, to: now)!
                subscriptions[account.organizationUUID] = SubscriptionInfo(
                    organizationUuid: account.organizationUUID, status: "active", billingType: "stripe_subscription",
                    createdAt: utc.date(byAdding: .month, value: -3, to: renewal), fetchedAt: now)
            }
            settings.accounts[account.organizationUUID] = AccountOverride(name: account.name, hidden: false)
        }
        // Workspaces' renders draw a setup Grove made — status lines captured, the safety net
        // on — so Settings › Workspaces is worded for one (`WorkspacesHost.isGroveSetup`).
        settings.workspaces.groveSetup = true
        try LimitSnapshotStore(directory: appDir)
            .saveFile(LimitsFile(snapshots: snapshots, accounts: [], subscriptions: subscriptions))
        try BrowSettingsStore(directory: appDir).save(settings)

        let credentials = DemoCredentials(expiries)
        let client = OAuthUsageClient(fetcher: NoNetwork(), userAgent: nil, credentials: credentials)
        let keeper = TokenKeeper(runner: NoCommands(), credentials: credentials, claudePath: "claude",
                                 allowPromptFallback: { false }, now: { now })
        let store = LimitsStore(deps: .init(directory: AccountDirectory(home: DemoAccounts.home, credentials: credentials),
                                            keeper: keeper, client: client,
                                            snapshotStore: LimitSnapshotStore(directory: appDir),
                                            settingsStore: BrowSettingsStore(directory: appDir),
                                            now: { now }))
        // The accounts as a scan would hand them over, without one. `refresh` is never called.
        store.preview(accounts: discovered)
        store.setClaudeDetection(.found("/opt/homebrew/bin/claude"))
        XCTAssertEqual(store.rows.map(\.name), DemoAccounts.all.map(\.name))
        return store
    }

    /// Workspaces on a fixture: two projects and the three demo accounts — Personal the
    /// default account, the other two sharing sessions into it, two capturing their status
    /// line — with each account's Claude Code retention. A temp config file, so every
    /// folder the state could write is beside it; the default account is the demo home's
    /// `.claude`, as the cards have it.
    @MainActor
    private func makeWorkspaces(store: LimitsStore, appDir: String) -> WorkspacesHost {
        let config = URL(fileURLWithPath: appDir).appendingPathComponent("grove/config.json")
        let home = DemoAccounts.home
        var folders = WorkspacesFolders.beside(configFile: config)
        folders.canonicalDir = home + "/" + DemoAccounts.personal.folder
        let state = AppState(configStore: ConfigStore(url: config), folders: folders)
        // A render writes nothing: the safety net's pass, which the tab starts, stops at once.
        state.mayWrite = { false }
        state.config = GroveConfig(
            version: 1, workspacesRootTemplate: "~/Workspaces/{project}",
            projects: [ProjectConfig(name: "acme-shop", path: DemoAccounts.shopPath,
                                     defaultAccount: DemoAccounts.work.configName),
                       ProjectConfig(name: "field-notes", path: DemoAccounts.notesPath)],
            accounts: DemoAccounts.all.map { $0.accountConfig(root: home) },
            transcriptMirror: TranscriptMirrorSettings(enabled: true, maxDays: 30, maxMB: 500))
        state.transcriptRetention = [
            DemoAccounts.personal.configName: .init(days: 30, source: .claudeDefault),
            DemoAccounts.work.configName: .init(days: 14, source: .managedFile),
            DemoAccounts.team.configName: .init(days: 7, source: .accountSettings),
        ]
        // Two transcripts gone from Claude Code's folders that the safety net can put back.
        let mirror = home + "/.claude/grove/transcripts"
        state.restorableTranscripts = [
            (DemoAccounts.work.configName, home + "/Workspaces/acme-shop/checkout-redesign", 2.2, "2f6a9c41"),
            (DemoAccounts.personal.configName, DemoAccounts.notesPath, 9.6, "8d03b7e2"),
        ].map { account, cwd, daysAgo, id in
            let folder = ClaudeService.mangle(cwd)
            return RestorableTranscript(
                entry: VanishedTranscript(mirrorPath: "\(mirror)/demo/\(folder)/\(id).jsonl",
                                          livePath: "\(home)/.claude/projects/\(folder)/\(id).jsonl",
                                          accountKey: "demo", lastActivity: Date().addingTimeInterval(-daysAgo * 86_400)),
                accountName: account, cwd: cwd)
        }
        state.limitsProvider = store
        let host = WorkspacesHost(store: store, folders: state.folders,
                                  groveGuard: GroveAppGuard(runningBundleIdentifiers: { [] }),
                                  groveConfigExists: { false })
        host.preview(state: state, activation: .on)
        return host
    }

    // MARK: - Scenes

    @MainActor
    private func renderAll(into out: URL) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let appDir = fm.temporaryDirectory.appendingPathComponent("brow-demo-\(UUID().uuidString)").path
        defer { try? fm.removeItem(atPath: appDir) }
        let now = Self.demoNow()
        let store = try makeStore(now: now, appDir: appDir)

        // A 14" MacBook Pro: 1512 x 982 pt, a 185 pt notch, 32 pt tall.
        let screen = ScreenMetrics(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                   topLeftArea: CGRect(x: 0, y: 950, width: 663.5, height: 32),
                                   topRightArea: CGRect(x: 848.5, y: 950, width: 663.5, height: 32),
                                   menuBarHeight: 33, notchHeight: 32)

        // (1) Collapsed: the two readouts beside the notch, and the alternative placement, with
        // the pet at rest in its black. Drawn as the app draws it: the one outline, the strip
        // inside it, the pet's layer above.
        for placement in [EarsPlacement.beside, .below] {
            let frames = NotchGeometry.frames(for: screen, expandedHeight: 120, placement: placement)
            let model = NotchPanelModel(frames: frames, pet: Self.demoPet(frames: frames, aggregate: store.aggregate,
                                                                           expanded: false))
            model.ears = AnyView(EarsView(aggregate: store.aggregate, frames: frames, drawsBackground: false)
                .frame(width: frames.collapsed.width, height: frames.collapsed.height))
            try renderOnDesktop(NotchRootView(model: model), canvas: CGSize(width: 640, height: 84),
                                to: out.appendingPathComponent(placement == .beside
                                                               ? "brow-notch-collapsed-060.png"
                                                               : "brow-notch-collapsed-below-060.png"))
        }

        // (2) The open panel, page by page.
        try await renderTheOneWindow(into: out, now: now)

        // (3) Settings: Accounts, where each card carries its Workspaces section, and
        // Workspaces. General and About only for review (see the type's comment).
        let flow = AddAccountFlow(store: store, home: DemoAccounts.home)
        let workspaces = makeWorkspaces(store: store, appDir: appDir)
        let navigation = SettingsNavigation()
        var panes: [(SettingsPane, URL)] = [(.accounts, out.appendingPathComponent("brow-settings-accounts-060.png")),
                                            (.workspaces, out.appendingPathComponent("brow-settings-workspaces-060.png"))]
        if let review = ProcessInfo.processInfo.environment["BROW_REVIEW_DIR"], !review.isEmpty {
            let reviewDir = URL(fileURLWithPath: review, isDirectory: true)
            try fm.createDirectory(at: reviewDir, withIntermediateDirectories: true)
            panes += [(.general, reviewDir.appendingPathComponent("brow-settings-general.png")),
                      (.about, reviewDir.appendingPathComponent("brow-settings-about.png"))]
        }
        for (pane, url) in panes {
            navigation.pane = pane
            try renderInWindow(SettingsView(store: store, addFlow: flow, drafts: SettingsDrafts(),
                                            workspaces: workspaces, navigation: navigation),
                               title: "Brow Settings", to: url)
        }
        // Settings › Claude with the switch on, every account connected.
        do {
            let switches = McpSwitches(folder: appDir + "/claude")
            let access = ClaudeAccess(switches: switches, plugin: { InStepPlugin() })
            try switches.letClaudeIn(true)
            access.preview(folders: store.allRows.map(\.account.configDir),
                           statuses: Dictionary(uniqueKeysWithValues: store.allRows.map { ($0.account.configDir, .known(.inStep)) }))
            try RenderKit.renderInWindow(ClaudeSettingsTab(access: access, store: store).frame(width: 560, height: 640),
                                         to: out.appendingPathComponent("brow-settings-claude-060.png"))
        }
        try renderMoods(to: out.appendingPathComponent("brow-glim-moods-060.png"))
        // For review: Workspaces turned off, two status lines it captured still running
        // the wrapper — the switches that give them back stay in Accounts and Workspaces.
        if let review = ProcessInfo.processInfo.environment["BROW_REVIEW_DIR"], !review.isEmpty {
            let off = WorkspacesHost(store: store, folders: workspaces.folders,
                                     groveGuard: GroveAppGuard(runningBundleIdentifiers: { [] }),
                                     groveConfigExists: { false })
            off.preview(state: nil, activation: .off,
                        dormant: (workspaces.state?.config.accounts ?? []).filter(\.monitoring))
            for (pane, name) in [(SettingsPane.accounts, "brow-settings-accounts-off.png"),
                                 (.workspaces, "brow-settings-workspaces-off.png")] {
                navigation.pane = pane
                try renderInWindow(SettingsView(store: store, addFlow: flow, drafts: SettingsDrafts(),
                                                workspaces: off, navigation: navigation),
                                   title: "Brow Settings",
                                   to: URL(fileURLWithPath: review, isDirectory: true).appendingPathComponent(name))
            }
        }
    }

    /// The panel with everything on, from the one made-up morning (`DemoWorld`). Lists hang in the
    /// default panel, the calendar on; short screens in the panel without the calendar, at its 480 pt
    /// floor, so they are not drawn over a long run of empty black.
    @MainActor
    private func renderTheOneWindow(into out: URL, now: Date) async throws {
        // The hosts hold their notch weakly: everything a render draws is kept until it is written.
        var kept: [AnyObject] = []
        func world(short: Bool = false, queue: [Int] = [1, 0, 2]) throws -> DemoWorld {
            let world = try DemoWorld.make(now: now, calendar: !short, queue: queue)
            kept.append(world.base.host)
            return world
        }
        func notch(_ world: DemoWorld, on tab: NotchTab, pinned: Bool = false, screen: ScreenMetrics = MadeUpLimits.screen14, badges: Bool = true,
                   _ pose: (NotchPanelController) -> Void = { _ in }) throws -> NotchRender {
            let render = try NotchRender.open(store: world.store, clock: PanelClock(now: { now }), tab: tab == .questions || tab == .agents ? .projects : tab,
                                              screen: screen, host: world.base.host, pinned: pinned)
            world.addRooms(to: render.controller)
            if badges { world.base.host.syncBadges(live: world.state.liveSessions, state: world.state) }
            if tab == .questions || tab == .agents { render.controller.openPinned(on: tab) }
            pose(render.controller)
            if !pinned { render.controller.unpin() }
            render.pose(expanded: tab == .limits)
            kept.append(render.controller)
            return render
        }
        func draw(_ render: NotchRender, _ name: String, margin: CGFloat = 60, _ change: (AnyView) -> AnyView = { $0 }) throws {
            let width = render.controller.model.frames.expanded.width + margin
            try renderOnDesktop(change(AnyView(render.view())), canvas: CGSize(width: width, height: 0), to: out.appendingPathComponent(name))
        }

        // The limits, as they open: the calendar on, Glim in its header.
        do { try draw(try notch(try world(), on: .limits), "brow-panel-060.png") }

        // Projects: suggested folders, each project's sessions by their last exchange, what
        // needs you first; the pointer over a working session shows Go and its menu.
        do {
            try draw(try notch(try world(), on: .projects), "brow-panel-projects-060.png") { AnyView($0.environment(\.renderHoveredSession, DemoWorld.checkout)) }
        }

        // A project: its workspaces as a tree, one open with a worktree of each repository on
        // the workspace's branch and the sessions in it, the pointer over one.
        do {
            let world = try world()
            world.state.route = .project(world.base.shopID)
            world.state.selectedTab = .workspaces
            try draw(try notch(world, on: .projects), "brow-panel-project-060.png") {
                AnyView($0.environment(\.snapshotExpandedWorkspaces, ["media-upload"]).environment(\.renderScrollOffset, Self.workspaceScroll)
                    .environment(\.renderHoveredSession, DemoWorld.media))
            }
        }

        // Resume with options…: Brow's accounts in Brow's order, each with its limits.
        do {
            let world = try world()
            world.state.route = .project(world.base.shopID)
            let row = try XCTUnwrap(world.state.recentSessionsByProject[world.base.shopID]?.first { $0.sessionId == "s-promo" })
            world.state.beginResume(row)
            try draw(try notch(world, on: .projects, pinned: true), "brow-panel-resume-060.png")
        }

        // A project's own settings, pushed over the project.
        do {
            let world = try world()
            world.state.route = .projectSettings(world.base.shopID)
            try draw(try notch(world, on: .projects, pinned: true), "brow-panel-project-settings-060.png")
        }

        // New workspace, pushed over the project: a short form, in the short panel.
        do {
            let world = try world(short: true)
            world.state.createPrefill = CreatePrefill(name: "loyalty-points")
            world.state.route = .createWorkspace(world.base.shopID)
            try draw(try notch(world, on: .projects, pinned: true), "brow-panel-new-workspace-060.png")
        }

        // The project's Graph tab, in the short panel.
        do {
            let world = try world(short: true)
            world.state.route = .project(world.base.shopID)
            world.state.selectedTab = .graph
            try draw(try notch(world, on: .projects), "brow-panel-graph-060.png")
        }

        // The project's Stats tab. Its `.task` starts a scan of the fixture's made-up path when it
        // is drawn, which would put a spinner beside the files and, once done, empty numbers. A scan
        // already under way makes the tab's own wait for it instead: one is started and left to
        // wait off the main actor while the tab is drawn from the fixture's numbers.
        do {
            let world = try world()
            world.state.route = .project(world.base.shopID)
            world.state.selectedTab = .stats
            let scan = Task { await world.state.refreshCodeStats(projectID: world.base.shopID) }
            for _ in 0..<100 where !world.state.isStatsScanning { await Task.yield() }
            XCTAssertTrue(world.state.isStatsScanning, "the stand-in scan did not start")
            let render = try notch(world, on: .projects)
            world.state.isStatsScanning = false
            try draw(render, "brow-panel-stats-060.png")
            await scan.value
        }

        // What Projects says while Grove.app keeps Workspaces paused: nothing of the engine runs,
        // so no session is counted on the switch.
        do {
            let world = try world(short: true)
            world.base.host.preview(state: world.state, activation: .paused)
            try draw(try notch(world, on: .projects, badges: false), "brow-panel-paused-060.png")
        }

        // The tree over nearly the whole screen, everything unfolded, one question open beside it.
        do {
            let world = try world()
            try draw(try notch(world, on: .questions, pinned: true, screen: Self.closeScreen) { controller in
                controller.open(.tree(at: nil))
                guard let canvas = world.section(controller)?.canvas else { return }
                world.lookAtAll(canvas, room: Self.closeCanvas, panel: 350)
                canvas.go(to: DemoWorld.beside)
            }, "brow-panel-tree-060.png", margin: 40)
        }

        // The questions: what a morning finds, and the first of them.
        do { try draw(try notch(try world(), on: .questions, pinned: true), "brow-panel-questions-060.png") }
        do { try draw(try notch(try world(), on: .questions, pinned: true) { $0.open(.question(DemoWorld.first)) }, "brow-panel-question-060.png") }

        // Agents: who has the test server and who is next, and what the sessions wrote.
        do { try draw(try notch(try world(short: true), on: .agents, pinned: true), "brow-panel-agents-060.png") }

        // A session's own page.
        do {
            let world = try world()
            world.state.route = .session(DemoWorld.checkout)
            world.state.sessionPage.show(world.page(), now: Date())
            try draw(try notch(world, on: .projects, pinned: true), "brow-panel-session-060.png")
        }

        // The accounts of one session, in their order.
        do {
            let world = try world()
            world.state.route = .queue(DemoWorld.checkout)
            try draw(try notch(world, on: .projects, pinned: true), "brow-panel-accounts-060.png")
        }

        // The same session on its way to the next of them.
        do {
            let world = try world()
            world.state.suggestions = []
            world.state.queues.move(world.ref(), to: SessionsWorld.accountNames[0])
            world.state.queues.confirm(DemoWorld.checkout)
            for _ in 0..<2_000 where world.engine.asked.isEmpty { try await Task.sleep(nanoseconds: 2_000_000) }
            world.engine.say(.step(.starting))
            for _ in 0..<2_000 where world.state.queues.moves[DemoWorld.checkout]?.phase != .running(.starting) { try await Task.sleep(nanoseconds: 2_000_000) }
            XCTAssertEqual(world.state.queues.moves[DemoWorld.checkout]?.phase, .running(.starting))
            try draw(try notch(world, on: .projects, pinned: true), "brow-panel-moving-060.png")
        }
        _ = kept
    }

    /// The same 14" MacBook Pro at "Larger Text": the tree is as wide as this screen, and its words
    /// are read in a README at two thirds of their size.
    static let closeScreen = ScreenMetrics(frame: CGRect(x: 0, y: 0, width: 1147, height: 745),
                                                   topLeftArea: CGRect(x: 0, y: 721, width: 503.5, height: 24),
                                                   topRightArea: CGRect(x: 643.5, y: 721, width: 503.5, height: 24),
                                                   menuBarHeight: 25, notchHeight: 24, visibleFrame: CGRect(x: 0, y: 0, width: 1147, height: 720))

    /// What the canvas has on it.
    static let closeCanvas = CGSize(width: 1070, height: 575)

    /// How far the project's screen is scrolled for its picture: past the project folder's
    /// sessions, to the workspaces' tree with the open one.
    private static let workspaceScroll: CGFloat = 250

    /// The plugin is in each account and up to date; nothing is ever run.
    private struct InStepPlugin: ClaudePluginInstalling {
        func state(configDir: String) async throws -> ClaudePlugin.State { .inStep }
        func install(configDir: String) async throws -> ClaudePlugin.State { .inStep }
        func uninstall(configDir: String) async throws {}
    }

    /// Glim beside the notch in four moments, each the real rig at a fixed instant.
    @MainActor
    private func renderMoods(to url: URL) throws {
        let moods: [(String, PetFeeling, Double)] = [
            ("A question waits for you", .needsYou, 0.7), ("A weekly limit is new again", .renewal(PetRenewalShow(kind: .weekly, colors: [2])), 1.2),
            ("Rubbed for too long", .rubbed(.furious), 1.6), ("You were away for a day", .missedYou, 2.0),
        ]
        let frames = PetStage.frames(.beside)
        let aggregate = PetStage.aggregate(left: 58, right: 72)
        let strip = PetLayout.window(frames.collapsed, in: frames)
        let crop = CGRect(x: strip.minX - 12, y: 0, width: 150, height: 52)
        let scale: CGFloat = 2.6
        let cells = try moods.map { words, feeling, instant -> (CGImage, String) in
            let layer = PetLayer()
            layer.zones = PetStage.zones(frames, aggregate)
            layer.timeline = PetReelScript([(0, .idle(.content)), (9, .feeling(feeling))], hunger: 22).timeline
            layer.seed = 7
            layer.now = { 9 + instant }
            let model = NotchPanelModel(frames: frames, pet: layer)
            model.ears = AnyView(EarsView(aggregate: aggregate, frames: frames, drawsBackground: false)
                .frame(width: frames.collapsed.width, height: frames.collapsed.height))
            let view = NotchRootView(model: model, outlineProgress: 0).frame(width: frames.expanded.width, height: frames.expanded.height).offset(x: -crop.minX, y: 0)
                .frame(width: crop.width, height: crop.height, alignment: .topLeading).clipped().environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: view)
            renderer.scale = scale * 2
            return (try XCTUnwrap(renderer.cgImage), words)
        }
        let grid = Grid(horizontalSpacing: 20, verticalSpacing: 26) {
            ForEach(0..<2, id: \.self) { row in
                GridRow {
                    ForEach(0..<2, id: \.self) { column in
                        let cell = cells[row * 2 + column]
                        VStack(spacing: 0) {
                            Image(decorative: cell.0, scale: 2).frame(width: crop.width * scale, height: crop.height * scale)
                                .background(alignment: .top) { Color(red: 0xFA / 255, green: 0xF4 / 255, blue: 0xE7 / 255).frame(height: 33 * scale) }
                                .background(Color(red: 0xF3 / 255, green: 0xE8 / 255, blue: 0xD2 / 255))
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                            Text(cell.1).font(.system(size: 17, weight: .medium)).foregroundStyle(Color(white: 0.2)).padding(.top, 10)
                        }
                    }
                }
            }
        }
        .padding(26).background(Color.white)
        let renderer = ImageRenderer(content: grid)
        renderer.scale = 2
        try write(NSBitmapImageRep(cgImage: eightBit(try XCTUnwrap(renderer.cgImage))), to: url)
    }

    /// The pet at rest, content, at a fixed instant of a scripted timeline: the same picture on every
    /// run. In the panel it has landed in the header's stage.
    @MainActor
    static func demoPet(frames: NotchFrames, aggregate: LimitsAggregate, expanded: Bool) -> PetLayer {
        let layer = PetLayer()
        layer.zones = PetLayout.zones(frames: frames, aggregate: aggregate, showEars: true, fiveHour: nil)
        layer.timeline.segments = [PetSegment(start: 0, behaviour: .idle(.content))]
        layer.timeline.meter = [PetMeterKey(t: 0, value: 22, rate: 0)]
        layer.seed = 7
        if expanded { layer.dock.changes = [PetDockChange(t: 1, kind: .expand)] }
        // An instant with the eyes open: never mid-blink in a README.
        var t = 9.0
        while PetRigIdle.blinkOpen(at: t, seed: layer.seed) < 0.999 || PetRigIdle.blinkOpen(at: t - 0.2, seed: layer.seed) < 0.999 {
            t += 0.05
        }
        layer.now = { t }
        return layer
    }

    // MARK: - Rendering

    /// `content` hanging from the top edge of a stand-in desktop: plain cream under a lighter
    /// menu-bar band, both flat, the desktop of the animations and the website. Height 0 =
    /// as tall as the content plus a margin.
    @MainActor
    private func renderOnDesktop<V: View>(_ content: V, canvas: CGSize, to url: URL) throws {
        let menuBar: CGFloat = 33
        let desktop = ZStack(alignment: .top) {
            Color(red: 0xF3 / 255, green: 0xE8 / 255, blue: 0xD2 / 255)
            Rectangle().fill(Color(red: 0xFA / 255, green: 0xF4 / 255, blue: 0xE7 / 255)).frame(height: menuBar)
        }
        let body = VStack(spacing: 0) {
            content
            Spacer(minLength: canvas.height > 0 ? 0 : 28)
        }
        .frame(width: canvas.width, height: canvas.height > 0 ? canvas.height : nil, alignment: .top)
        .background(desktop)
        .environment(\.colorScheme, .dark)

        let renderer = ImageRenderer(content: body)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage, "no image for \(url.lastPathComponent)")
        try write(NSBitmapImageRep(cgImage: eightBit(image)), to: url)
    }

    /// `image` at 8 bits a channel, as the PNG stores it. With Brow's mark in it (an `NSImage`)
    /// ImageRenderer hands back half floats, which are dithered on the way into the PNG: the flat
    /// desktop comes out speckled a level or two off its colour. Drawn into an 8-bit context they
    /// are rounded instead.
    private func eightBit(_ image: CGImage) throws -> CGImage {
        guard image.bitsPerComponent != 8 else { return image }
        let context = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return try XCTUnwrap(context.makeImage(), "no 8-bit image")
    }

    /// The view as the content of a real window (ordered in far off-screen, never
    /// activated), and its scrollable form drawn @2x. For AppKit-backed SwiftUI that
    /// ImageRenderer cannot draw.
    @MainActor
    private func renderInWindow<V: View>(_ view: V, title: String, to url: URL) throws {
        let (window, host) = offscreenWindow(view, title: title)
        // The form's own scroll document, at its FULL height: every account card in one
        // image, rather than the height the window shows at a time. The tab strip above
        // it is Liquid Glass, which `cacheDisplay` cannot draw, so it is left out.
        func scrollViews(in view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? [] + view.subviews.flatMap(scrollViews)
        }
        let scroll = try XCTUnwrap(scrollViews(in: host).max { $0.frame.height < $1.frame.height },
                                   "no scroll view in the settings form")
        let target = try XCTUnwrap(scroll.documentView)
        try snapshot(target, in: window, to: url)
    }

    @MainActor
    private func offscreenWindow<V: View>(_ view: V, title: String) -> (NSWindow, NSView) {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let window = ActiveLookingWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = title
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        // Far off every screen and never activated: it only has to be in the window
        // server's list for AppKit-backed controls to draw themselves.
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        window.layoutIfNeeded()
        // Let SwiftUI finish its first layout passes.
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        window.displayIfNeeded()
        return (window, host)
    }

    @MainActor
    private func snapshot(_ target: NSView, in window: NSWindow, to url: URL) throws {
        let bounds = target.bounds
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * 2), pixelsHigh: Int(bounds.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = bounds.size
        // The window's own background, which the views do not paint.
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            NSRect(origin: .zero, size: bounds.size).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        target.cacheDisplay(in: bounds, to: rep)
        window.close()
        try write(rep, to: url)
    }

    /// Draws its controls as a key window would, without the test process ever taking
    /// focus from whatever the user is doing.
    private final class ActiveLookingWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    private func write(_ rep: NSBitmapImageRep, to url: URL) throws {
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try data.write(to: url)
        print("demo screenshot: \(url.path) \(rep.pixelsWide)x\(rep.pixelsHigh)")
    }
}
