// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveCore
import SwiftUI

/// What a session's accounts make of its state: while it moves it neither works nor is it
/// closed, and with every account full it stands still, whatever its last word was.
enum SessionHeadline: Hashable {
    case moving(to: String)
    /// A closed one, which comes up as another account.
    case opening(on: String)
    /// The account that has room first, and when.
    case waits(for: String, until: Date)

    func color(_ accent: Color) -> Color {
        switch self {
        case .moving, .opening: return accent
        case .waits: return SessionColors.needsYou
        }
    }

    struct Words: Equatable {
        /// In place of the state's own word.
        var state: String
        var detail: String?
    }

    func words(now: Date, timeZone: TimeZone = .current) -> Words {
        switch self {
        case .moving(let account): return Words(state: "Moving to \(account)…")
        case .opening(let account): return Words(state: "Opening on \(account)…")
        case .waits(let account, let until): return Words(state: "Waits for a reset", detail: "\(account), \(QueueClock.time(until, now: now, timeZone: timeZone))")
        }
    }
}

extension SessionQueues {
    func headline(for ref: SessionRef, state sessionState: SessionState, models: Set<ModelFamily>) -> SessionHeadline? {
        guard let state else { return nil }
        if let move = moves[card(of: ref.sessionId)], move.isUnderWay {
            let name = state.displayName(forAccountNamed: move.phase == .returning ? move.from : move.to)
            return move.wasClosed ? .opening(on: name) : .moving(to: name)
        }
        guard ref.isLive, sessionState == .working || sessionState == .yourTurn,
              case .waits(let account, let until) = advice(for: ref, models: models),
              // Nearly full, it still gets answers.
              let own = state.workspacesAccount(named: ref.accountName),
              standing(of: own, for: ref.sessionId, runningAs: ref.accountName, folder: ref.cwd, models: models).meter.map({ $0.used >= 99.5 }) == true
        else { return nil }
        return .waits(for: state.displayName(forAccountNamed: account), until: until)
    }
}

/// The mark in front of a session's state, and of what its accounts make of it.
struct SessionHeadGlyph: View {
    let state: SessionState
    let headline: SessionHeadline?

    var body: some View {
        switch headline {
        case .moving?, .opening?: SessionStatusGlyph(status: .working, size: 12)
        case .waits?:
            Circle().strokeBorder(SessionColors.needsYou, lineWidth: 1.5)
                .overlay {
                    Path { hands in
                        hands.move(to: CGPoint(x: 6, y: 3.4))
                        hands.addLine(to: CGPoint(x: 6, y: 6.2))
                        hands.addLine(to: CGPoint(x: 7.9, y: 7.3))
                    }
                    .stroke(SessionColors.needsYou, style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round))
                }
                .frame(width: 12, height: 12)
                .accessibilityHidden(true)
        case nil: SessionStatusGlyph(status: state, size: 12)
        }
    }
}
