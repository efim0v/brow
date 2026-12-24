// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import ServiceManagement
import XCTest
import GroveAppKit
import GroveCore
@testable import BrowKit

/// The one Settings window: an account card meets its Workspaces account by config
/// folder; the panel's links land on the right tab; launch at login reads back.
final class SettingsJoinTests: XCTestCase {
    private func discovered(_ dir: String, aliases: [String] = []) -> DiscoveredAccount {
        DiscoveredAccount(organizationUuid: "org", email: "a@example.com", tier: nil, configDir: dir,
                          aliasDirs: aliases, tokenExpiresAt: nil)
    }

    func testAnAccountMeetsItsWorkspacesAccountByFolder() {
        let home = NSHomeDirectory()
        let accounts = [AccountConfig(name: "default", configDir: "~/.claude"),
                        AccountConfig(name: "work", configDir: "~/.claude-accounts/work/")]
        XCTAssertEqual(WorkspacesAccountJoin.match(discovered(home + "/.claude-accounts/work"), in: accounts)?.name, "work",
                       "tilde and a trailing slash do not keep them apart")
        XCTAssertEqual(WorkspacesAccountJoin.match(discovered(home + "/.claude"), in: accounts)?.name, "default")
        XCTAssertNil(WorkspacesAccountJoin.match(discovered(home + "/.claude-accounts/other"), in: accounts))
    }

    /// One login in two folders is one account on both sides: an alias on either side
    /// is enough to meet.
    func testAliasesOnEitherSideJoin() {
        let accounts = [AccountConfig(name: "work", configDir: "/x/main", aliasDirs: ["/x/second"])]
        XCTAssertEqual(WorkspacesAccountJoin.match(discovered("/x/second"), in: accounts)?.name, "work")
        XCTAssertEqual(WorkspacesAccountJoin.match(discovered("/x/third", aliases: ["/x/main"]), in: accounts)?.name, "work")
        XCTAssertEqual(WorkspacesAccountJoin.match(accounts[0], in: [discovered("/x/second")])?.configDir, "/x/second")
    }

    /// A Workspaces account no card shows still gets a section of its own: a second
    /// folder of an organisation the notch shows once, and a folder with no sign-in.
    func testWorkspacesAccountsWithoutACardAreListedOnTheirOwn() {
        let accounts = [AccountConfig(name: "default", configDir: "/x/main"),
                        AccountConfig(name: "same-login", configDir: "/x/second"),
                        AccountConfig(name: "never-signed-in", configDir: "/x/empty")]
        // The scan folded /x/main and /x/second, one organisation, into one card.
        let cards = [discovered("/x/main", aliases: ["/x/second"])]
        XCTAssertEqual(WorkspacesAccountJoin.match(cards[0], in: accounts)?.name, "default")
        XCTAssertEqual(WorkspacesAccountJoin.unmatched(accounts, cards: cards).map(\.name),
                       ["same-login", "never-signed-in"])
        XCTAssertEqual(WorkspacesAccountJoin.unmatched(accounts, cards: []).map(\.name),
                       ["default", "same-login", "never-signed-in"], "no cards yet: every account")
        XCTAssertTrue(WorkspacesAccountJoin.unmatched([], cards: cards).isEmpty)
    }

    /// An account that signed in after the others' status lines were captured is offered the
    /// same. Nothing is offered before anything was captured, for an account the user turned
    /// off, for one no card shows, or for one whose folder is gone.
    func testAnAccountAddedAfterTheOthersIsOfferedTheirCapture() {
        var captured = AccountConfig(name: "default", configDir: "/x/main")
        captured.monitoring = true
        var refused = AccountConfig(name: "refused", configDir: "/x/refused")
        refused.monitoringDisabledByUser = true
        let added = AccountConfig(name: "added", configDir: "/x/added")
        let unseen = AccountConfig(name: "unseen", configDir: "/x/unseen")
        let gone = AccountConfig(name: "gone", configDir: "/x/gone")
        let cards = ["/x/main", "/x/refused", "/x/added", "/x/gone"].map { discovered($0) }
        func offered(_ accounts: [AccountConfig]) -> [String] {
            WorkspacesAccountJoin.awaitingCapture(accounts, cards: cards, isGone: { $0.name == "gone" }).map(\.name)
        }
        XCTAssertEqual(offered([captured, refused, added, unseen, gone]), ["added"])
        XCTAssertEqual(offered([refused, added]), [], "nobody chose capturing here")
        XCTAssertEqual(offered([captured]), [])
    }

    /// An account is gone only when every folder of it is: Settings then offers to take it
    /// out of Workspaces, since nothing re-creates a deleted folder any more.
    func testAnAccountIsGoneWhenEveryFolderOfItIs() {
        let account = AccountConfig(name: "work", configDir: "/x/main/", aliasDirs: ["/x/second"])
        XCTAssertTrue(WorkspacesAccountJoin.isGone(account, exists: { _ in false }))
        XCTAssertFalse(WorkspacesAccountJoin.isGone(account, exists: { $0 == "/x/second" }), "one folder left")
        XCTAssertFalse(WorkspacesAccountJoin.isGone(account, exists: { $0 == "/x/main" }),
                       "compared without the trailing slash")
        XCTAssertFalse(WorkspacesAccountJoin.isGone(AccountConfig(name: "tmp", configDir: NSTemporaryDirectory())))
    }

    /// The card's launch command leaves CLAUDE_CONFIG_DIR unset for the default account of
    /// the home the accounts were found in — set even to ~/.claude, it selects another
    /// Keychain item — whatever home the process itself has.
    @MainActor
    func testTheLaunchCommandKnowsTheDefaultAccountOfItsHome() {
        XCTAssertTrue(AddAccountFlow.launchCommand(dir: "/Users/demo/.claude", home: "/Users/demo")
                        .hasPrefix("env -u CLAUDE_CONFIG_DIR"))
        XCTAssertTrue(AddAccountFlow.launchCommand(dir: "/Users/demo/.claude-accounts/work", home: "/Users/demo")
                        .hasPrefix("CLAUDE_CONFIG_DIR='/Users/demo/.claude-accounts/work'"))
        XCTAssertTrue(AddAccountFlow.launchCommand(dir: "/Users/demo/.claude", home: "/Users/other")
                        .hasPrefix("CLAUDE_CONFIG_DIR="))
    }

    func testThePanelsLinksLandOnTheirTabs() {
        XCTAssertEqual(SettingsPane(.workspaces), .workspaces)
        XCTAssertEqual(SettingsPane(.accounts), .accounts)
        XCTAssertEqual(SettingsPane.allCases.map(\.title), ["General", "Accounts", "Claude", "Workspaces", "About"])
    }

    /// brow#8: the toggle is on only when macOS says so. Waiting for approval is off,
    /// with a line saying where to approve it; a failed change says why.
    func testLaunchAtLoginReadsWhatMacOSSays() {
        XCTAssertTrue(LaunchAtLogin.isOn(.enabled))
        XCTAssertFalse(LaunchAtLogin.isOn(.requiresApproval))
        XCTAssertFalse(LaunchAtLogin.isOn(.notRegistered))
        XCTAssertFalse(LaunchAtLogin.isOn(.notFound))
        XCTAssertNotNil(LaunchAtLogin.note(status: .requiresApproval, failure: nil))
        XCTAssertNil(LaunchAtLogin.note(status: .enabled, failure: nil))
        XCTAssertEqual(LaunchAtLogin.note(status: .notRegistered, failure: "denied"), "macOS did not change it: denied")
    }
}
