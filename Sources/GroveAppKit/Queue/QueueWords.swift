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
    /// macOS shows no notices of Brow: it tells nobody. With the words of the link to where that is changed.
    static let silent = (text: "Notifications for Brow are off: only the session's card says it.", link: "Open System Settings")
    static func withoutQueue(on account: String, hasOthers: Bool = true) -> String {
        guard hasOthers else { return "There is no other account to go on with. You can add one in Settings › Accounts." }
        return "Click the accounts this session may go on with after \(account), in the order to use them."
    }
    static func credits(_ step: CreditsStep, on account: String) -> String {
        "All accounts are full. On \(account) it goes on with usage credits, for money" + (step.areOn ? "." : ", if they are on.")
    }

    /// "Spare: sign in again by Thursday. After that a session there stops."
    static func signIn(_ signIn: AccountLimits.SignIn, of account: String, now: Date) -> String? {
        signIn.words(now: now).map { "\(account): \($0)." + (signIn.endsAt > now ? " After that a session there stops." : "") }
    }

    /// Under "Usage credits", the step after the accounts. `account`: the last one, whose credits
    /// they are; `isNamed`: the list on the screen ends with another.
    static func creditsLine(_ credits: UsageCredits?, on account: String, isNamed: Bool = false) -> String {
        guard let credits else { return (isNamed ? "after \(account), the last of its queue" : "after the last account") + ", for money" }
        guard credits.canPay else { return (credits.isOn ? "used up" : "off") + " on \(account)" }
        return "on, after \(isNamed ? account : "the last account"), " + (credits.amounts ?? "for money")
    }
    /// And under the list, with the words of the link to Anthropic's page.
    static func creditsNote(_ credits: UsageCredits?, on account: String) -> (text: String, link: String) {
        guard let credits else {
            return ("There Anthropic charges for each token, if usage credits are on. Brow never turns them on.", "See them at Anthropic")
        }
        guard credits.isOn else { return ("Usage credits are off on \(account). Brow never turns them on.", "Turn them on at Anthropic") }
        guard credits.canPay else { return ("The usage credits of \(account) are used up for now.", "See them at Anthropic") }
        return ("There Anthropic charges for each token" + (credits.amounts.map { ": \($0) this month." } ?? "."), "See them at Anthropic")
    }
}

extension URL {
    /// Where macOS lets the user allow Brow's notices.
    public static let noticesInSystemSettings = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=dev.artemefimov.brow")!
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
