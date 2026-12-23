// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveCore

/// One change of a session's queue. It is made on the queue as it is on disk, which the
/// command-line tool may have changed since the screen last read it.
enum QueueEdit: Equatable, Sendable {
    /// A click on an account: at the end of the queue, or out of it.
    case toggle(String)
    case toggleCredits
    case move(String, to: Int)
    /// All of it, whatever was there: the launch form's.
    case set(QueueOrder)

    func applied(to order: QueueOrder) -> QueueOrder {
        var order = order
        switch self {
        case .toggle(let account): order.toggle(account)
        case .toggleCredits: order.toggleCredits()
        case .move(let account, let index): order.move(account, to: index)
        case .set(let whole): order = whole
        }
        return order
    }
}

/// The accounts by their folders, which the queues on disk name, and by their names in Grove's
/// config, which the screens do. How the queues spell each folder is worked out once, here: a
/// list of cards asks thousands of times for one drawing.
final class QueueNames: Sendable {
    let accounts: [AccountConfig]
    private let names: [String: String]

    init(accounts: [AccountConfig]) {
        self.accounts = accounts
        names = accounts.reduce(into: [:]) { names, account in
            for folder in account.allConfigDirs.map(AccountQueue.key) where names[folder] == nil { names[folder] = account.name }
        }
    }

    func name(ofFolder folder: String) -> String? { names[folder] }

    func folders(_ names: [String]) -> [String] {
        names.compactMap { name in accounts.first { $0.name == name }?.configDir }
    }

    func order(_ queue: AccountQueue?, current: String?) -> QueueOrder {
        guard let queue else { return QueueOrder([], current: current) }
        return QueueOrder(queue.accounts.compactMap(name(ofFolder:)), endsOnCredits: queue.endsOnCredits, current: current)
    }

    /// One account alone is no queue.
    func queue(_ order: QueueOrder) -> AccountQueue? {
        order.isQueue ? AccountQueue(folders(order.accounts), endsOnCredits: order.endsOnCredits) : nil
    }

    func changed(_ queue: AccountQueue?, by edit: QueueEdit, runningAs current: String?) -> AccountQueue? {
        self.queue(edit.applied(to: order(queue, current: current)))
    }
}
