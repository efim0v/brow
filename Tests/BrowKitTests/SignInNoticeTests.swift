// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI
import XCTest
import GroveAppKit
import GroveCore
@testable import BrowKit

/// The end of an account's sign-in on the page with the limits, and what Workspaces is told of
/// it and of the usage credits.
@MainActor
final class SignInNoticeTests: XCTestCase {
    private let now = MadeUpLimits.morning()

    private func store(_ hours: [Int: Double], credits: [Int: UsageCredits] = [:]) throws -> LimitsStore {
        try MadeUpLimits.store(signInEnds: hours, credits: credits, now: now, appDir: try Fixture.tempDir("sign-in-notice").path)
    }
    private func notch(_ store: LimitsStore, screen: ScreenMetrics = MadeUpLimits.screen14) throws -> NotchRender {
        try NotchRender.open(store: store, clock: PanelClock(now: { [now] in now }), screen: screen)
    }

    func testWorkspacesGetsTheCreditsAndTheCommandForTheFolderItAsksAbout() throws {
        let paying = UsageCredits(isOn: true, spent: 12, limit: 50, currency: "USD")
        let store = try store([:], credits: [0: paying])
        let account = store.rows[0].account
        // Two folders are two sign-ins, though one account to Anthropic.
        store.preview(accounts: [DiscoveredAccount(organizationUuid: account.organizationUuid, email: nil, tier: nil, configDir: account.configDir,
                                                   aliasDirs: ["/x/work again"], tokenExpiresAt: nil,
                                                   signInEnds: [account.configDir: now.addingTimeInterval(9_000_000), "/x/work again": now.addingTimeInterval(3_600)])])
        let limits = try XCTUnwrap(store.limits(forConfigDirs: ["/x/work again/"]))
        XCTAssertEqual(limits.credits, paying)
        XCTAssertEqual(limits.signIn, .init(endsAt: now.addingTimeInterval(3_600), command: AddAccountFlow.launchCommand(dir: "/x/work again") + " auth login"))
        XCTAssertTrue(limits.signIn!.command.contains("CLAUDE_CONFIG_DIR='/x/work again'"), limits.signIn!.command)
        XCTAssertEqual(store.limits(forConfigDirs: [account.configDir])?.signIn?.endsAt, now.addingTimeInterval(9_000_000))
        XCTAssertNil(store.rows[0].signIn, "the card is about the folder in front")
    }

    /// The card has the line in the last two days and no room for it before; the panel's height
    /// follows, as it does for everything that is in the rows.
    func testACardSaysItInTheLastTwoDays() throws {
        let ending = try store([0: 47, 1: 49, 2: 24 * 20])
        XCTAssertEqual(ending.rows.map { $0.signIn != nil }, [true, false, false])
        let width = NotchGeometry.contentWidth
        let render = try notch(ending), quiet = try notch(try store([1: 49, 2: 24 * 20]))
        XCTAssertEqual(render.controller.measuredLimitsHeight(width: width), quiet.controller.measuredLimitsHeight(width: width) + 18, accuracy: 6)
    }

    /// Written with `LIMITS_RENDERS_DIR`, as the page's other pictures are.
    func testTheCardsAsTheyLook() throws {
        guard let dir = ProcessInfo.processInfo.environment["LIMITS_RENDERS_DIR"], !dir.isEmpty else { throw XCTSkip("set LIMITS_RENDERS_DIR") }
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, screen) in [("14-inch", MadeUpLimits.screen14), ("no-notch", MadeUpLimits.externalScreen)] {
            let render = try notch(try store([0: 36, 2: 5]), screen: screen)
            try RenderKit.write(RenderKit.scene([AnyView(render.view())], caption: "Limits: two sign-ins that end soon"),
                                to: folder.appendingPathComponent("sign-in-\(name).png"))
        }
    }
}
