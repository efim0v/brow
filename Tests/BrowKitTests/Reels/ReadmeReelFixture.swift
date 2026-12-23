// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import SwiftUI
import XCTest
import DemoFixture
import GroveCore
@testable import BrowKit

/// The README's demo accounts for the README reels (`ReadmeReelTests`), built the way
/// `DemoScreenshotTests` builds them for the still screenshots, so a frame of a reel and the README's
/// `brow-panel.png` are the same picture: the same fictional accounts, plans, limits, resets and
/// renewals, on the same 14" display. Nothing real is read: the accounts are handed to the store as a
/// scan would find them, the "Keychain" is a canned reader, every directory is a temporary one, and no
/// network request or command ever runs.
@MainActor
enum ReadmeReelFixture {
    /// The 14" MacBook Pro of the README renders: 1512 x 982 pt, a 185 pt notch, 32 pt tall.
    static let screen = ScreenMetrics(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                      topLeftArea: CGRect(x: 0, y: 950, width: 663.5, height: 32),
                                      topRightArea: CGRect(x: 848.5, y: 950, width: 663.5, height: 32),
                                      menuBarHeight: 33, notchHeight: 32)

    /// Sunday 20 December 2026, 09:40:30 in the zone the render runs in: the README's day (its calendar
    /// rings the 20th), half a minute before its 09:41, so that every countdown and age the README prints
    /// ("resets in 3 h 19 min", "Updated just now") still reads the same 30 s into a reel whose clock runs.
    static func demoNow() -> Date {
        var components = DateComponents(year: 2026, month: 12, day: 20, hour: 9, minute: 40, second: 30)
        components.calendar = Calendar.current
        components.timeZone = TimeZone.current
        return components.date!
    }

    /// A clock the reel moves; the store, the panel and the pet all read it.
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Date
        init(_ date: Date) { value = date }
        var date: Date {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    /// One account's numbers where a reel changes them; nil keeps the README's.
    struct Numbers {
        var fiveHour: Double?
        var weekly: Double?
        /// Seconds before `base` the reading was fetched (the README's: 25).
        var age: TimeInterval = 25
    }

    final class DemoCredentials: CredentialsReading, @unchecked Sendable {
        let expiries: [String: Date]
        init(_ expiries: [String: Date]) { self.expiries = expiries }
        /// Each folder its own token, so a scripted fetcher can answer each account on its own.
        func token(configDir: String) -> ClaudeToken? {
            expiries[configDir].map { ClaudeToken(value: "tok-" + configDir, expiresAt: $0) }
        }
        func invalidate(configDir: String) {}
        func grant(configDir: String) -> CredentialsAccess { access(configDir: configDir) }
    }

    /// Never asked in a preview store: no refresh cycle runs there.
    struct NoNetwork: UsageFetching {
        func fetch(_ request: URLRequest) async throws -> (Data, Int) { throw URLError(.notConnectedToInternet) }
    }

    struct NoCommands: CommandRunning {
        func run(_ executable: String, _ args: [String], cwd: String?, env: [String: String]?,
                 timeout: TimeInterval) async throws -> ProcessResult {
            ProcessResult(exitCode: 1, stdout: "", stderr: "reel: commands are not run")
        }
    }

    /// A reset `seconds` after `base`, on the hour as the real ones are, as the endpoint writes it.
    static func resetString(_ base: Date, in seconds: Double) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let at = (base.addingTimeInterval(seconds).timeIntervalSince1970 / 3600).rounded() * 3600
        return iso.string(from: Date(timeIntervalSince1970: at))
    }

    /// The snapshot `DemoScreenshotTests` gives `account`, with `numbers` laid over it. Resets are
    /// counted from `base`, so every data state of one reel resets at the same instants.
    static func snapshot(_ account: DemoAccount, base: Date, numbers: Numbers = Numbers()) -> LimitSnapshot {
        func window(_ used: Double, in seconds: Double) -> CapturedWindow {
            CapturedWindow(usedPercentage: used, resetsAt: resetString(base, in: seconds))
        }
        return LimitSnapshot(
            organizationUuid: account.organizationUUID, fetchedAt: base.addingTimeInterval(-numbers.age),
            fiveHour: window(numbers.fiveHour ?? account.fiveHour, in: account.fiveHourResetHours * 3600),
            sevenDay: window(numbers.weekly ?? account.weekly, in: account.weeklyResetDays * 86_400),
            weeklyScoped: account.opusWeekly.map { window($0, in: account.weeklyResetDays * 86_400) },
            weeklyScopedModel: account.opusWeekly == nil ? nil : "Opus")
    }

    /// The subscription facts behind "renews ~29 Dec": started 3 months minus N days ago.
    static func subscriptions(base: Date) -> [String: SubscriptionInfo] {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        var out: [String: SubscriptionInfo] = [:]
        for account in DemoAccounts.all {
            guard let days = account.renewsInDays else { continue }
            let renewal = utc.date(byAdding: .day, value: days, to: base)!
            out[account.organizationUUID] = SubscriptionInfo(
                organizationUuid: account.organizationUUID, status: "active", billingType: "stripe_subscription",
                createdAt: utc.date(byAdding: .month, value: -3, to: renewal), fetchedAt: base)
        }
        return out
    }

    static func settings(showCalendar: Bool) -> BrowSettings {
        var settings = BrowSettings()
        for account in DemoAccounts.all {
            settings.accounts[account.organizationUUID] = AccountOverride(name: account.name, hidden: false)
        }
        settings.workspaces.groveSetup = true
        settings.showCalendar = showCalendar
        return settings
    }

    /// The README's store, as `DemoScreenshotTests.makeStore` makes it: the three demo accounts handed
    /// over as a scan would find them (`preview`), their snapshots and subscriptions in a temporary
    /// app-support directory, no refresh cycle ever. `numbers` changes an account's figures by name.
    static func previewStore(clock: Clock, base: Date, appDir: String, showCalendar: Bool,
                             numbers: [String: Numbers] = [:]) throws -> LimitsStore {
        var discovered: [DiscoveredAccount] = []
        var expiries: [String: Date] = [:]
        var snapshots: [String: LimitSnapshot] = [:]
        for account in DemoAccounts.all {
            let dir = DemoAccounts.home + "/" + account.folder
            let expiry = base.addingTimeInterval(account.tokenHours * 3600)
            expiries[dir] = expiry
            discovered.append(DiscoveredAccount(organizationUuid: account.organizationUUID, email: account.email,
                                                tier: account.tier, configDir: dir, aliasDirs: [],
                                                tokenExpiresAt: expiry))
            snapshots[account.organizationUUID] = snapshot(account, base: base, numbers: numbers[account.name] ?? Numbers())
        }
        try LimitSnapshotStore(directory: appDir)
            .saveFile(LimitsFile(snapshots: snapshots, accounts: [], subscriptions: subscriptions(base: base)))
        try BrowSettingsStore(directory: appDir).save(settings(showCalendar: showCalendar))
        let credentials = DemoCredentials(expiries)
        let client = OAuthUsageClient(fetcher: NoNetwork(), userAgent: nil, credentials: credentials)
        let keeper = TokenKeeper(runner: NoCommands(), credentials: credentials, claudePath: "claude",
                                 allowPromptFallback: { false }, now: { clock.date })
        let store = LimitsStore(deps: .init(directory: AccountDirectory(home: DemoAccounts.home, credentials: credentials),
                                            keeper: keeper, client: client,
                                            snapshotStore: LimitSnapshotStore(directory: appDir),
                                            settingsStore: BrowSettingsStore(directory: appDir),
                                            now: { clock.date }))
        store.preview(accounts: discovered)
        store.setClaudeDetection(.found("/opt/homebrew/bin/claude"))
        XCTAssertEqual(store.rows.map(\.name), DemoAccounts.all.map(\.name))
        return store
    }

    // MARK: - An expired sign-in

    /// The usage endpoint as the store's refresh cycle meets it: each account's bearer answered from a
    /// script, nothing on the network.
    final class ScriptedEndpoint: UsageFetching, @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [String: (Data, Int)] = [:]
        func answer(_ dir: String, _ response: (Data, Int)) { lock.withLock { answers["Bearer tok-" + dir] = response } }
        func fetch(_ request: URLRequest) async throws -> (Data, Int) {
            let bearer = request.value(forHTTPHeaderField: "Authorization") ?? ""
            return lock.withLock { answers[bearer] ?? (Data(), 500) }
        }
    }

    /// `api/oauth/usage`'s answer for `account` with the README's numbers.
    static func usageBody(_ account: DemoAccount, base: Date) -> Data {
        let five = resetString(base, in: account.fiveHourResetHours * 3600)
        let week = resetString(base, in: account.weeklyResetDays * 86_400)
        var body: [String: Any] = [
            "five_hour": ["utilization": account.fiveHour, "resets_at": five],
            "seven_day": ["utilization": account.weekly, "resets_at": week],
        ]
        if let opus = account.opusWeekly {
            body["limits"] = [["kind": "weekly_scoped", "percent": opus, "is_active": true, "resets_at": week,
                               "scope": ["model": ["display_name": "Opus"]]]]
        }
        return try! JSONSerialization.data(withJSONObject: body)
    }

    /// `claude` as the token keeper runs it: `doctor` in a folder whose login is dead says so, as Claude
    /// Code does; nothing else runs.
    struct ScriptedCLI: CommandRunning {
        let deadLogins: Set<String>
        func run(_ executable: String, _ args: [String], cwd: String?, env: [String: String]?,
                 timeout: TimeInterval) async throws -> ProcessResult {
            if args == ["doctor"], let dir = env?["CLAUDE_CONFIG_DIR"], deadLogins.contains(dir) {
                return ProcessResult(exitCode: 1, stdout: "", stderr: "Login expired · Please run /login")
            }
            return ProcessResult(exitCode: 1, stdout: "", stderr: "reel: commands are not run")
        }
    }

    /// The README's accounts after two real refresh cycles in which the endpoint refused Team's token
    /// (401) and answered the other two, and the token keeper's `claude doctor` in Team's folder said the
    /// login is dead: Team keeps the reading it had from two minutes before, the row says why, and its
    /// sign-in button is lit, as the app shows it. A 401 alone does not light it: the first cycle marks
    /// the token rejected, the second spends the keeper's forced attempt on it. The cycles are the store's
    /// own; only the endpoint, the CLI's answer and the "Keychain" are scripted. The accounts live in a
    /// temporary home, listed in the panel's order as extra folders: a scan walks `~/.claude-accounts` in
    /// name order, which would put Team above Work.
    static func expiredSignInStore(clock: Clock, base: Date, root: URL, showCalendar: Bool) async throws -> LimitsStore {
        let fm = FileManager.default
        let home = root.appendingPathComponent("home").path
        let appDir = root.appendingPathComponent("app").path
        try fm.createDirectory(atPath: appDir, withIntermediateDirectories: true)
        var dirs: [String] = []
        var expiries: [String: Date] = [:]
        var snapshots: [String: LimitSnapshot] = [:]
        var dead: Set<String> = []
        let endpoint = ScriptedEndpoint()
        for account in DemoAccounts.all {
            let dir = home + "/accounts/" + account.name.lowercased()
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let identity = try JSONSerialization.data(withJSONObject: ["oauthAccount": [
                "organizationUuid": account.organizationUUID, "emailAddress": account.email,
                "organizationRateLimitTier": account.tier]])
            try identity.write(to: URL(fileURLWithPath: dir + "/.claude.json"))
            dirs.append(dir)
            expiries[dir] = base.addingTimeInterval(account.tokenHours * 3600)
            let expired = account == DemoAccounts.team
            snapshots[account.organizationUUID] = snapshot(account, base: base, numbers: Numbers(age: expired ? 120 : 25))
            endpoint.answer(dir, expired ? (Data(), 401) : (usageBody(account, base: base), 200))
            if expired { dead.insert(dir) }
        }
        var settings = settings(showCalendar: showCalendar)
        settings.extraDirs = dirs
        try LimitSnapshotStore(directory: appDir)
            .saveFile(LimitsFile(snapshots: snapshots, accounts: [], subscriptions: subscriptions(base: base)))
        try BrowSettingsStore(directory: appDir).save(settings)
        let credentials = DemoCredentials(expiries)
        // No pacing: the cycle is forced and every account goes out, as after the user pressed ⟳.
        let client = OAuthUsageClient(fetcher: endpoint, appVersion: "reel", cacheSeconds: 30, backoffCap: 300,
                                      minInterval: 0, burstCapacity: 100, credentials: credentials)
        let keeper = TokenKeeper(runner: ScriptedCLI(deadLogins: dead), credentials: credentials, claudePath: "claude",
                                 allowPromptFallback: { false }, now: { clock.date })
        let store = LimitsStore(deps: .init(directory: AccountDirectory(home: home, credentials: credentials),
                                            keeper: keeper, client: client,
                                            snapshotStore: LimitSnapshotStore(directory: appDir),
                                            settingsStore: BrowSettingsStore(directory: appDir),
                                            now: { clock.date }))
        store.setClaudeDetection(.found("/opt/homebrew/bin/claude"))
        await store.refresh(force: true)
        await store.refresh(force: true)
        XCTAssertEqual(store.rows.map(\.name), DemoAccounts.all.map(\.name))
        XCTAssertEqual(store.rows.last?.status, .error("Anthropic rejected the token"))
        XCTAssertEqual(store.rows.last?.needsSignIn, true, "the keeper's word: Team's login is dead")
        XCTAssertEqual(store.rows.filter(\.needsSignIn).map(\.name), ["Team"])
        XCTAssertNil(store.footerError)
        return store
    }
}
