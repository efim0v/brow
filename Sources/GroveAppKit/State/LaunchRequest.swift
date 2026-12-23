// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// Where a (re)launch opens.
public enum LaunchTarget: String, CaseIterable, Sendable, Equatable {
    case cmux
    case terminal
    var label: String { self == .cmux ? "cmux" : "Terminal" }
}

/// A pending Resume/New launch, configured in the launch sheet before it runs.
/// `sessionId == nil` is a fresh session; otherwise it's `--resume <id>`.
public struct LaunchRequest: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public var sessionId: String?
    public var cwd: String
    public var title: String
    public var account: String        // CHOSEN account name (user can change in the sheet)
    /// The accounts after `account` in the session's queue; empty: it has none.
    public var nextAccounts: [String]
    /// The queue's last step is the usage credits of its last account.
    public var endsOnCredits = false
    /// The user has changed the accounts or their order in the form.
    public var hasNewOrder = false
    /// Every account has been clicked away: the first click names the one to start on.
    private var hasNoAccounts = false
    /// The account the session currently BELONGS to (== `account` for a new
    /// session). A resume as a different `account` opens a copy there.
    public var originAccount: String
    public var model: String?         // nil = (default)
    public var effort: String?        // nil = (default)
    /// Per-launch `--dangerously-skip-permissions`. Seeded from the project default
    /// but overridable in the sheet, so a single relaunch can opt in/out.
    public var skipPermissions: Bool
    public var target: LaunchTarget

    public init(sessionId: String?, cwd: String, title: String, account: String, nextAccounts: [String] = [],
                originAccount: String? = nil, model: String? = nil, effort: String? = nil,
                skipPermissions: Bool = false, target: LaunchTarget = .cmux) {
        self.sessionId = sessionId
        self.cwd = cwd
        self.title = title
        self.account = account
        self.nextAccounts = nextAccounts
        self.originAccount = originAccount ?? account
        self.model = model
        self.effort = effort
        self.skipPermissions = skipPermissions
        self.target = target
    }

    public var isResume: Bool { sessionId != nil }

    /// The accounts clicked so far.
    var order: QueueOrder {
        get { hasNoAccounts ? QueueOrder([]) : QueueOrder([account] + nextAccounts, endsOnCredits: endsOnCredits) }
        set {
            hasNoAccounts = newValue.accounts.isEmpty
            hasNewOrder = true
            endsOnCredits = newValue.endsOnCredits
            guard let first = newValue.accounts.first else { return }
            account = first
            nextAccounts = Array(newValue.accounts.dropFirst())
        }
    }

    /// A click on a row of its accounts.
    mutating func toggle(_ row: String) {
        if row == QueueListRow.credits { order.toggleCredits() } else { order.toggle(row) }
    }
}
