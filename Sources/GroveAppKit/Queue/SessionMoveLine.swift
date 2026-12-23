// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveCore
import SwiftUI

/// A session's accounts, the same on its card and on its page: the account it runs on and the
/// ones after it, and below what there is to say about them.
struct SessionAccounts<Trailing: View>: View {
    let state: AppState
    let ref: SessionRef
    /// The model families the session uses.
    let models: Set<ModelFamily>
    /// "add a queue", beside the account of a session that has none.
    var offersQueue = false
    /// The head above says what it waits for.
    var waitIsSaid = false
    /// At the end of the accounts' own line: a card's questions.
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                AccountQueueStrip(state: state, ref: ref, models: models, offersQueue: offersQueue)
                Spacer(minLength: 0)
                trailing()
            }
            SessionMoveLine(state: state, ref: ref, models: models, waitIsSaid: waitIsSaid)
        }
    }
}

extension SessionAccounts where Trailing == EmptyView {
    init(state: AppState, ref: SessionRef, models: Set<ModelFamily>, offersQueue: Bool = false, waitIsSaid: Bool = false) {
        self.init(state: state, ref: ref, models: models, offersQueue: offersQueue, waitIsSaid: waitIsSaid) { EmptyView() }
    }
}

/// What a session's accounts have to say, under their line: a move that is asked about, goes
/// on, is done or did not work out; an account that is nearly full, with the one click that
/// moves the session; a queue that waits. Nothing most of the time.
struct SessionMoveLine: View {
    @ObservedObject var state: AppState
    @ObservedObject var queues: SessionQueues
    let ref: SessionRef
    let models: Set<ModelFamily>
    let waitIsSaid: Bool
    @Environment(\.groveAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(state: AppState, ref: SessionRef, models: Set<ModelFamily>, waitIsSaid: Bool = false) {
        _state = ObservedObject(wrappedValue: state)
        _queues = ObservedObject(wrappedValue: state.queues)
        self.ref = ref
        self.models = models
        self.waitIsSaid = waitIsSaid
    }

    private var card: String { queues.card(of: ref.sessionId) }

    var body: some View {
        let kind = kind
        ZStack(alignment: .topLeading) {
            if let kind {
                content(kind)
                    .padding(.top, 4)
                    .id(kind.identity)
                    .transition(transition(kind))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(QueueStyle.motion(reduced: reduceMotion), value: kind)
    }

    /// The words before leave first. What came of a move waits for the names to change places.
    private func transition(_ kind: Kind) -> AnyTransition {
        let away = AnyTransition.opacity.animation(.easeOut(duration: 0.1))
        let delay = kind.identity == "moved" ? 0.3 : 0.12
        guard !reduceMotion else { return .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.15).delay(0.1)), removal: away) }
        return .asymmetric(insertion: .opacity.combined(with: .offset(y: -4)).animation(QueueStyle.slide.delay(delay)), removal: away)
    }

    enum Kind: Equatable {
        case move(SessionMove)
        case advice(QueueAdvice)

        /// Steps change in place; anything else slides in.
        var identity: String {
            switch self {
            case .move(let move):
                switch move.phase {
                case .asking: return "asking"
                case .running, .arrived: return "running"
                case .returning: return "returning"
                case .moved: return "moved"
                case .failed, .lost: return "failed"
                }
            case .advice: return "advice"
            }
        }
    }

    private var kind: Kind? {
        if let move = queues.moves[card], !(move.isMoved && (queues.hiddenNotes.contains(card) || isOld(move))) { return .move(move) }
        let advice = queues.advice(for: ref, models: models)
        if waitIsSaid, case .waits = advice { return nil }
        return advice == .none ? nil : .advice(advice)
    }

    /// Long enough for whoever comes back in the morning.
    private func isOld(_ move: SessionMove) -> Bool {
        if case .moved(let at, _, _) = move.phase { queues.now().timeIntervalSince(at) > 12 * 3600 } else { false }
    }

    private func name(_ account: String) -> String { state.displayName(forAccountNamed: account) }

    @ViewBuilder private func content(_ kind: Kind) -> some View {
        switch kind {
        case .move(let move):
            switch move.phase {
            case .asking(let question):
                VStack(alignment: .leading, spacing: 6) {
                    sentence(question)
                    HStack(spacing: 8) {
                        button("Move to \(name(move.to))", isMain: true) { queues.confirm(card) }.help("Move it (↩)")
                        button("Cancel") { queues.dismiss(card) }.help("Leave it where it is (Esc)")
                    }
                }
                .accessibilityElement(children: .contain)
            case .running, .arrived:
                // One view for both: the last step gets its tick in place.
                MoveSteps(steps: move.steps, step: move.step, from: name(move.from), to: name(move.to))
            case .returning:
                note("Going back to \(name(move.from))…", color: accent)
            case .moved(let at, let pause, let left):
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    note(SessionMove.movedText(from: name(move.from), at: at, pause: pause, now: queues.now()) + (left.map { ". \($0)" } ?? ""),
                         color: accent, lines: left == nil ? 1 : 5)
                    if left != nil { close }
                }
            case .failed(let reason, let inNewTab):
                problem(reason) {
                    if inNewTab { button("Open in a new tab") { queues.move(ref, to: move.to, newTab: true) } }
                }
            case .lost(let reason):
                problem(reason) {
                    button("Resume on \(name(move.from))", isMain: true) {
                        queues.dismiss(card)
                        guard let account = state.config.accounts.first(where: { $0.name == move.from }) else { return }
                        Task { await state.resume(ref, on: account) }
                    }
                }
            }
        case .advice(let advice):
            switch advice {
            case .none: EmptyView()
            case .move(let account):
                HStack(spacing: 8) {
                    note(fullness, color: PanelWhite.secondary(false))
                    Spacer(minLength: 4)
                    button("Move to \(name(account))", isMain: true) { queues.move(ref, to: account) }
                        .help("Ends the session on \(name(ref.accountName)) and goes on with it on \(name(account)), in the same place (⌘↩)")
                }
            case .credits(let step):
                VStack(alignment: .leading, spacing: 6) {
                    sentence(QueueWords.credits(step, on: name(step.account)))
                    HStack(spacing: 8) {
                        button("Move to \(name(step.account)), on credits", isMain: true) { queues.move(ref, to: step.account, onCredits: true) }
                            .help("Goes on with the session on \(name(step.account)), where Anthropic charges for each token (⌘↩)")
                        if let first = step.firstFree, let at = step.freeAt {
                            note("or wait for \(name(first)), \(QueueClock.time(at, now: queues.now()))", color: PanelWhite.secondary(false))
                        }
                    }
                }
                .accessibilityElement(children: .contain)
            case .waits(let account, let until):
                note("Waits for \(name(account)), \(QueueClock.time(until, now: queues.now()))", color: PanelWhite.secondary(false))
            case .spendsCredits(let areOn):
                note("\(name(ref.accountName)) is full: from here on it spends usage credits" + (areOn ? "" : ", if they are on"),
                     color: PanelWhite.secondary(false))
            case .stuck:
                note(fullness + ", and no other account has room", color: PanelWhite.secondary(false))
            }
        }
    }

    /// "Nearly full", "Full until Fri 12:00": the line above names the account and the number.
    private var fullness: String {
        guard let own = state.workspacesAccount(named: ref.accountName) else { return "Full" }
        let standing = queues.standing(of: own, for: ref.sessionId, runningAs: ref.accountName, folder: ref.cwd, models: models)
        if let used = standing.meter?.used, used < 99.5 { return "Nearly full" }
        let reason = standing.reason(name: "", now: queues.now()) ?? "full"
        return reason.prefix(1).uppercased() + reason.dropFirst()
    }

    // MARK: - Pieces

    private func note(_ text: String, color: Color, lines: Int = 1) -> some View {
        Text(text).font(.system(size: 11)).monospacedDigit().foregroundStyle(color)
            .lineLimit(lines).truncationMode(.tail).fixedSize(horizontal: false, vertical: lines > 1).help(text)
    }

    private func sentence(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(Color.white.opacity(0.9))
            .lineLimit(8).fixedSize(horizontal: false, vertical: true).help(text)
    }

    private func problem<Fix: View>(_ text: String, @ViewBuilder fix: () -> Fix) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(.orange).padding(.top, 2)
                sentence(text).textSelection(.enabled)
                Spacer(minLength: 0)
                close
            }
            fix()
        }
        .accessibilityElement(children: .contain)
    }

    private var close: some View {
        Button { queues.dismiss(card) } label: {
            Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                .frame(width: 18, height: 18).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Dismiss").accessibilityLabel("Dismiss")
    }

    private func button(_ title: String, isMain: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(isMain ? SessionColors.ink : Color.white)
                .padding(.horizontal, 10).frame(height: 20)
                .background(Capsule().fill(isMain ? AnyShapeStyle(accent) : AnyShapeStyle(Color.white.opacity(0.12))))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .layoutPriority(1)
    }
}

/// "✓ Check › ✓ End on Work › Start on Personal › Go on": the step it is on is bright, the ones
/// behind it ticked.
private struct MoveSteps: View {
    let steps: [SessionMove.Step]
    /// nil: all of them are behind it.
    let step: SessionMove.Step?
    let from: String
    let to: String
    @Environment(\.groveAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 5) {
            ForEach(steps, id: \.self) { item in
                let isDone = step.map { item.rawValue < $0.rawValue } ?? true, isNow = item == step
                if item != .checking { Text("›").foregroundStyle(Color.white.opacity(0.36)).fixedSize() }
                HStack(spacing: 3) {
                    if isDone {
                        Image(systemName: "checkmark").font(.system(size: 7.5, weight: .bold)).foregroundStyle(accent)
                            .transition(reduceMotion ? .opacity : .scale(scale: 0.2).combined(with: .opacity))
                    }
                    Text(SessionMove.words(item, from: from, to: to))
                        .fontWeight(isNow ? .semibold : .regular)
                        .foregroundStyle(isNow ? accent : Color.white.opacity(isDone ? 0.58 : 0.36))
                        .lineLimit(1).truncationMode(.tail)
                }
                .layoutPriority(isNow ? 1 : 0)
            }
        }
        .font(.system(size: 11))
        .frame(height: 14)
        .animation(QueueStyle.motion(reduced: reduceMotion), value: step)
        .geometryGroup()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Moving to \(to): \(step.map { SessionMove.words($0, from: from, to: to) } ?? "done")")
    }
}
