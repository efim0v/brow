// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveCore
import SwiftUI

/// What a session has left for the user in the host's Questions tab.
public struct SessionQuestionCount: Equatable, Sendable {
    public let count: Int
    /// It stands still until they are answered.
    public let holdsUp: Bool

    public init(count: Int, holdsUp: Bool) {
        self.count = count
        self.holdsUp = holdsUp
    }
}

/// "2 questions ›" at the end of a session card's account line: cream while the session stands
/// still for them, quiet otherwise. Opens that session's cards.
struct SessionQuestionsPill: View {
    let questions: SessionQuestionCount
    let open: () -> Void
    @Environment(\.groveAccent) private var accent

    var body: some View {
        Button(action: open) {
            HStack(spacing: 4) {
                Text(questions.count == 1 ? "1 question" : "\(questions.count) questions")
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold))
            }
            .font(.system(size: 11, weight: .semibold)).monospacedDigit().lineLimit(1)
            .foregroundStyle(questions.holdsUp ? SessionColors.ink : accent)
            .padding(.horizontal, 9).frame(height: 20)
            .background(Capsule().fill(accent.opacity(questions.holdsUp ? 1 : 0.13)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(questions.holdsUp ? "It stands still until you answer" : "They can wait")
    }
}

/// Somebody waited while questions are off: said once, where he was looking anyway. It is not a
/// project and not a session, so it is dashed like a suggestion.
struct QuestionsIntroCard: View {
    @ObservedObject var state: AppState
    let session: ProjectSessionRow
    @Environment(\.groveAccent) private var accent
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.renderContrast) private var renderContrast
    private var increased: Bool { (renderContrast ?? systemContrast) == .increased }

    var body: some View {
        let title = "\(session.title) waited \(Self.wait(Date().timeIntervalSince(session.lastActivity))) for you."
        HStack(spacing: 10) {
            SessionStatusGlyph(status: .asksYou, size: 14).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle).help(title)
                Text("Claude can leave questions in Brow and go on with the rest.")
                    .font(.system(size: 11)).foregroundStyle(PanelWhite.secondary(increased))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Button { state.turnOnQuestions?() } label: {
                Text("Turn on").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(SessionColors.ink)
                    .padding(.horizontal, 12).frame(height: 22)
                    .background(Capsule().fill(accent))
            }
            .buttonStyle(.plain)
            Button { state.dismissQuestionsIntro() } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    .foregroundStyle(PanelWhite.tertiary(increased))
                    .frame(width: 18, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Not for me").accessibilityLabel("Don't show this again")
        }
        .padding(.horizontal, 8).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(accent.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
        .accessibilityElement(children: .contain)
    }

    /// "40 min", "3 h", "2 days".
    static func wait(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes) min" }
        return minutes < 48 * 60 ? "\(minutes / 60) h" : "\(minutes / 1440) days"
    }
}

extension AppState {
    /// How long a session has to wait for an answer in its terminal before the card says so.
    static let introAfter: TimeInterval = 600
    private static let introKey = "brow:questions"

    /// The session that has waited longest, while questions are off and the host can turn them on.
    func questionsIntro(now: Date = Date()) -> ProjectSessionRow? {
        guard turnOnQuestions != nil, !config.dismissedSuggestions.contains(Self.introKey) else { return nil }
        return recentSessionsByProject.values.joined()
            .filter { $0.state == .asksYou && now.timeIntervalSince($0.lastActivity) > Self.introAfter }
            .min { $0.lastActivity < $1.lastActivity }
    }

    func dismissQuestionsIntro() {
        config.dismissedSuggestions.append(Self.introKey)
        persist()
    }
}
