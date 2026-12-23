// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveCore
import SwiftUI

/// What the queue does, in words: the one place that says Brow only tells.
enum QueueWords {
    static func whatHappens(endsOnCredits: Bool, last: String) -> String {
        "At 95% Brow tells you, and one click moves the session to the next account. "
            + (endsOnCredits ? "When all are full, it goes on with usage credits on \(last), for money." : "When all are full, it waits for the first reset.")
    }
    static func withoutQueue(on account: String) -> String {
        "Click the accounts this session may go on with after \(account), in the order to use them."
    }
    static func credits(_ step: CreditsStep, on account: String) -> String {
        "All accounts are full. On \(account) it goes on with usage credits, for money" + (step.areOn ? "." : ", if they are on.")
    }
}

/// The same line for VoiceOver: a card is one element there, so what its accounts have to say
/// and the buttons under them are its own.
@MainActor
enum QueueSpeech {
    struct Action: Identifiable {
        let title: String
        let perform: @MainActor () -> Void
        var id: String { title }
    }

    static func line(for ref: SessionRef, state: AppState, models: Set<ModelFamily>) -> String? {
        func name(_ account: String) -> String { state.displayName(forAccountNamed: account) }
        let queues = state.queues, card = queues.card(of: ref.sessionId)
        if let move = queues.moves[card] {
            switch move.phase {
            case .asking(let question): return question
            case .running(let step): return SessionMove.words(step, from: name(move.from), to: name(move.to))
            case .returning: return "Going back to \(name(move.from))"
            case .failed(let reason, _), .lost(let reason): return reason
            case .moved(_, _, let note?) where !queues.hiddenNotes.contains(card): return note
            case .arrived, .moved: break
            }
        }
        switch queues.advice(for: ref, models: models) {
        case .none: return nil
        case .move(let account): return "Nearly full, and \(name(account)) has room"
        case .waits(let account, let until): return "Waits for \(name(account)), \(QueueClock.time(until, now: queues.now()))"
        case .credits(let step): return QueueWords.credits(step, on: name(step.account))
        case .spendsCredits: return "Full, and on usage credits from here on"
        case .stuck: return "Full, and no other account has room"
        }
    }

    static func actions(for ref: SessionRef, state: AppState) -> [Action] {
        func name(_ account: String) -> String { state.displayName(forAccountNamed: account) }
        let queues = state.queues, card = queues.card(of: ref.sessionId)
        let accounts = state.accounts.count > 1 ? [Action(title: "Accounts for this session") { state.openQueue(of: ref) }] : []
        if let move = queues.moves[card] {
            switch move.phase {
            case .asking: return [Action(title: "Move to \(name(move.to))") { queues.confirm(card) }, Action(title: "Cancel") { queues.dismiss(card) }] + accounts
            case .running, .returning, .arrived: return []
            case .failed, .lost: return [Action(title: "Dismiss") { queues.dismiss(card) }] + accounts
            case .moved(_, _, .some) where !queues.hiddenNotes.contains(card): return [Action(title: "Dismiss") { queues.dismiss(card) }] + accounts
            case .moved: break
            }
        }
        switch queues.advice(for: ref) {
        case .move(let account): return [Action(title: "Move to \(name(account))") { queues.move(ref, to: account) }] + accounts
        case .credits(let step):
            return [Action(title: "Move to \(name(step.account)), on credits") { queues.move(ref, to: step.account, onCredits: true) }] + accounts
        case .none, .waits, .spendsCredits, .stuck: return accounts
        }
    }
}
