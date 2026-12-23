// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveCore
import SwiftUI

/// The accounts a session moves through (route `.queue(id)`), in their order: a click adds an
/// account or takes it out, the handle moves it. Each change is kept at once, for this session
/// alone.
struct AccountQueueScreen: View {
    @ObservedObject var state: AppState
    @ObservedObject var queues: SessionQueues
    let sessionID: String
    @Environment(\.groveAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Anthropic's page with the switch and the limit of usage credits.
    static let creditsPage = URL(string: "https://claude.ai/settings/usage")!

    init(state: AppState, sessionID: String) {
        _state = ObservedObject(wrappedValue: state)
        _queues = ObservedObject(wrappedValue: state.queues)
        self.sessionID = sessionID
    }

    var body: some View {
        let id = queues.current(of: sessionID)
        let ref = state.session(id: id) ?? state.session(id: sessionID)
        VStack(alignment: .leading, spacing: 0) {
            ScopeHeader(title: "Accounts for this session", subtitle: ref.map(place), onBack: { state.goBack() })
            if let ref {
                FadingScrollView { editor(ref).padding(.bottom, 10) }
                    .onAppear { queues.readObstacles(in: ref.cwd, skipsPermissions: state.effectiveSkipPermissions(cwd: ref.cwd)) }
            } else {
                Text("This session is not here any more.").font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 2)
                Spacer(minLength: 0)
            }
        }
    }

    /// "acme-shop › checkout-redesign".
    private func place(_ ref: SessionRef) -> String {
        let folder = (ref.cwd as NSString).lastPathComponent
        guard let project = state.owningProject(forCwd: ref.cwd), project.name != folder else { return folder }
        return "\(project.name) › \(folder)"
    }

    private func editor(_ ref: SessionRef) -> some View {
        let order = queues.order(of: ref.sessionId, runningAs: ref.accountName)
        return VStack(alignment: .leading, spacing: 0) {
            QueueList(order: order, isSplit: true, focus: queues.focus, rows: { rows($0, ref) },
                      toggle: { queues.toggle($0, in: ref) }, change: { queues.save($0, for: ref.sessionId) })
            notes(order, ref)
            HStack(spacing: 8) {
                Spacer()
                if ref.isLive, let next = next(order, ref) {
                    Button {
                        queues.move(ref, to: next)
                        state.goBack()
                    } label: {
                        Text("Move to \(state.displayName(forAccountNamed: next)) now")
                            .font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white).lineLimit(1).truncationMode(.middle)
                            .padding(.horizontal, 14).frame(height: 28)
                            .background(Capsule().fill(.white.opacity(0.10)))
                    }
                    .buttonStyle(.plain)
                    .transition(.opacity)
                }
                Button { state.goBack() } label: {
                    Text("Done").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(SessionColors.ink)
                        .padding(.horizontal, 14).frame(height: 28)
                        .background(Capsule().fill(accent))
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 12)
        }
        .animation(QueueStyle.motion(reduced: reduceMotion), value: order)
    }

    /// The first account after the current one that could take the session now.
    private func next(_ order: QueueOrder, _ ref: SessionRef) -> String? {
        guard queues.mover != nil, queues.moves[queues.card(of: ref.sessionId)]?.isUnderWay != true else { return nil }
        return order.upcoming.first { standing($0, ref)?.canTake == true }
    }

    private func standing(_ name: String, _ ref: SessionRef) -> AccountStanding? {
        state.workspacesAccount(named: name).map {
            queues.standing(of: $0, for: ref.sessionId, runningAs: ref.accountName, folder: ref.cwd, models: state.models(of: ref.sessionId))
        }
    }

    // MARK: - The rows

    private func rows(_ order: QueueOrder, _ ref: SessionRef) -> [QueueListRow] {
        let now = queues.now()
        func row(_ account: WorkspacesAccount, position: Int?) -> QueueListRow {
            let standing = standing(account.config.name, ref) ?? AccountStanding(place: .unread)
            return QueueListRow(account, position: position, tag: account.config.name == ref.accountName ? "now" : nil, standing: standing, now: now)
        }
        let accounts = Dictionary(state.accounts.map { ($0.config.name, $0) }) { first, _ in first }
        // An account the panel no longer shows keeps its place, by its name in Grove's config.
        let used = order.accounts.enumerated().map { index, name in
            row(accounts[name] ?? state.workspacesAccount(named: name)
                    ?? WorkspacesAccount(config: AccountConfig(name: name, configDir: ""), name: name, plan: nil, dot: nil),
                position: index + 1)
        }
        let unused = state.accounts.filter { !order.accounts.contains($0.config.name) }.map { row($0, position: nil) }
        let credits = QueueListRow(id: QueueListRow.credits, kind: .credits, position: order.endsOnCredits ? used.count + 1 : nil,
                                   dot: nil, name: "Usage credits",
                                   line: "after the last account, for money")
        return order.endsOnCredits ? used + [credits] + unused : used + unused + [credits]
    }

    // MARK: - What it all means

    @ViewBuilder private func notes(_ order: QueueOrder, _ ref: SessionRef) -> some View {
        let last = order.accounts.last.map { state.displayName(forAccountNamed: $0) } ?? ""
        VStack(alignment: .leading, spacing: 8) {
            Text(order.accounts.count > 1 ? QueueWords.whatHappens : QueueWords.withoutQueue(on: state.displayName(forAccountNamed: ref.accountName)))
                .foregroundStyle(.secondary)
            if order.endsOnCredits {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("Once \(last) is full, the session stays there and Anthropic charges for each token, if usage credits are on. Brow never turns them on. \(Text("[See them at Anthropic](\(Self.creditsPage.absoluteString))"))")
                        .foregroundStyle(.secondary).tint(accent)
                }
                .transition(.opacity)
            }
            let early = queues.spendsEarly(order)
            if !early.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(.orange)
                    Text("\(early.map { state.displayName(forAccountNamed: $0) }.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))) \(early.count == 1 ? "has" : "have") usage credits on: a turn there goes on for money before the session moves.")
                }
                .transition(.opacity)
            }
        }
        .font(.system(size: 11.5))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 3).padding(.top, 9)
    }
}

/// What the queue does, in words: the one place that says Brow only tells.
enum QueueWords {
    static let whatHappens = "At 95% Brow tells you, and one click moves the session to the next account. When all are full, it waits for the first reset."
    static func withoutQueue(on account: String) -> String {
        "Click the accounts this session may go on with after \(account), in the order to use them."
    }
}
