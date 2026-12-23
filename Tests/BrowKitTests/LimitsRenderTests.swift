// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import SwiftUI
import XCTest
import DemoFixture
import GroveCore
@testable import BrowKit
@testable import GroveAppKit

/// Accounts with and without a 5-hour limit side by side, and the model and effort pickers,
/// from made-up accounts. Written only when `LIMITS_RENDERS_DIR` is set:
///
///     LIMITS_RENDERS_DIR=/path/to/dir swift test --filter LimitsRenderTests
@MainActor
final class LimitsRenderTests: XCTestCase {
    private let now = MadeUpLimits.morning()

    /// Which of the accounts have no 5-hour limit.
    private enum Without: String, CaseIterable {
        case none, some, all
        var caption: String {
            switch self {
            case .none: return "every account has a 5-hour limit"
            case .some: return "one account has none"
            case .all: return "no account has one"
            }
        }
        var accounts: Set<Int> {
            switch self {
            case .none: return []
            case .some: return [1]
            case .all: return [0, 1, 2]
            }
        }
    }

    private func store(_ without: Without, adjust: @escaping (inout BrowSettings) -> Void = { _ in }) throws -> LimitsStore {
        try MadeUpLimits.store(count: 3, noFiveHour: without.accounts, now: now,
                               appDir: try Fixture.tempDir("limits-render").path, settings: adjust)
    }

    private func notch(_ store: LimitsStore, screen: ScreenMetrics = MadeUpLimits.screen14) throws -> NotchRender {
        try NotchRender.open(store: store, clock: PanelClock(now: { [now] in now }), tab: .limits, screen: screen, host: nil, pinned: false)
    }

    func testWriteReviewImages() throws {
        guard let dir = ProcessInfo.processInfo.environment["LIMITS_RENDERS_DIR"], !dir.isEmpty else {
            throw XCTSkip("set LIMITS_RENDERS_DIR to write the limits review images")
        }
        let out = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        func file(_ name: String) -> URL { out.appendingPathComponent(name + ".png") }

        // The panel.
        for without in Without.allCases {
            try RenderKit.write(RenderKit.scene([AnyView(try notch(store(without)).view())], caption: "Limits: " + without.caption),
                                to: file("panel-\(without.rawValue)"))
        }

        // The readouts, in the three places they sit.
        var rows: [AnyView] = []
        for without in Without.allCases {
            let places: [(ScreenMetrics, EarsPlacement)] = [(MadeUpLimits.screen14, .beside), (MadeUpLimits.screen14, .below),
                                                            (MadeUpLimits.externalScreen, .beside)]
            let stills = try places.map { screen, ears in
                let render = try notch(store(without) { $0.earsPlacement = ears }, screen: screen)
                render.pose(expanded: false, at: 0)
                return try RenderKit.still(render.view(outlineProgress: 0))
            }
            rows.append(AnyView(RenderKit.labelled(without.caption, HStack(alignment: .top, spacing: 16) {
                ForEach(stills.indices, id: \.self) { stills[$0] }
            }.frame(height: 80, alignment: .top).clipped())))
        }
        try RenderKit.write(RenderKit.scene(rows, axis: .vertical, caption: "Readouts beside the notch, below it, and on a display without one"),
                            to: file("readouts"))

        // The week card.
        for without in [Without.some, .all] {
            for shape in [CardShape.wide, .square] {
                let model = try WeekCardFixture.model(store(without).rows, settings: BrowSettings(), shape: shape, now: now)
                try XCTUnwrap(WeekCardExport.png(model, shape: shape)).write(to: file("week-\(without.rawValue)-\(shape)"))
            }
        }

        // The pickers, live ones: an alias, a version with a newer one out, a model without
        // effort (and with one saved before it), a typed id, nothing chosen.
        let saved: [(String?, String?)] = [(nil, nil), ("opus", nil), ("claude-opus-4-8", "high"), ("claude-haiku-4-5", nil),
                                           ("claude-haiku-4-5", "max"), ("claude-opus-4-6", "xhigh"), ("made-up-model", nil)]
        try RenderKit.renderInWindow(Form {
            ForEach(saved.indices, id: \.self) { index in
                LabeledContent("Default model") {
                    ModelPicker(model: .constant(saved[index].0), accounts: [], offersNewer: true, alignment: .trailing)
                }
                LabeledContent("Default effort") { EffortPicker(effort: .constant(saved[index].1), model: saved[index].0) }
            }
        }.formStyle(.grouped).frame(width: 520, height: 800), to: file("pickers"))

        // Settings › Accounts: the plan, a default with a newer model out.
        let world = try SessionsWorld.make(now: now, .init())
        world.state.config.accounts.indices.forEach { world.state.config.accounts[$0].monitoring = $0 != 1 }
        world.state.config.accounts[0].defaultModel = "claude-opus-4-8"
        let navigation = SettingsNavigation()
        navigation.pane = .accounts
        try RenderKit.renderInWindow(SettingsView(store: world.store, addFlow: AddAccountFlow(store: world.store, home: DemoAccounts.home),
                                                  drafts: SettingsDrafts(), workspaces: world.host, navigation: navigation),
                                     to: file("settings-accounts"))
        // The offer to capture an account added later. On its own: the made-up folders do not
        // exist, and Settings offers nothing for an account whose folder is gone.
        try RenderKit.renderInWindow(Form {
            CaptureOffer(state: world.state, cards: world.store.rows.map(\.account), isGone: { _ in false })
        }.formStyle(.grouped).frame(width: 560, height: 110), to: file("settings-capture-offer"))

        // The same pickers in the panel: a project's defaults.
        let project = try XCTUnwrap(world.state.config.projects.firstIndex { $0.id == world.shopID })
        world.state.config.projects[project].defaultModel = "claude-opus-4-8"
        world.state.route = .projectSettings(world.shopID)
        let panel = try NotchRender.open(store: world.store, clock: PanelClock(now: { [now] in now }), tab: .projects,
                                         screen: MadeUpLimits.screen14, host: world.host, pinned: true)
        try RenderKit.write(RenderKit.scene([AnyView(panel.view())], caption: "Project settings: the default model and effort"),
                            to: file("project-settings"))

        // And a launch, which has no saved default to offer a newer model for.
        world.state.launchRequest = LaunchRequest(sessionId: nil, cwd: DemoAccounts.home + "/Desktop/acme.shop", title: "acme-shop",
                                                 account: world.state.config.accounts[0].name, model: "opus")
        world.state.route = .launch
        let launch = try NotchRender.open(store: world.store, clock: PanelClock(now: { [now] in now }), tab: .projects,
                                          screen: MadeUpLimits.screen14, host: world.host, pinned: true)
        try RenderKit.write(RenderKit.scene([AnyView(launch.view())], caption: "A launch: the model and the effort"),
                            to: file("launch"))
    }
}
