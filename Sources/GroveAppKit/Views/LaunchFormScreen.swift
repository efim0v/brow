// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI
import GroveCore

/// New session / Resume with options, as a screen of its own pushed over the one it was
/// asked from: which account (the host's, in its order, each with its limits), where it
/// opens, the model, the effort, and whether permission prompts are skipped. Cancel and
/// Esc go back; Start session launches and hands the user to it.
struct LaunchFormScreen: View {
    @ObservedObject var state: AppState
    @ObservedObject private var queues: SessionQueues
    @State private var request: LaunchRequest?
    @State private var isEmpty = false
    @Environment(\.groveAccent) private var accent
    @Environment(\.isSnapshotRender) private var isSnapshotRender

    init(state: AppState) {
        _state = ObservedObject(wrappedValue: state)
        _queues = ObservedObject(wrappedValue: state.queues)
    }

    private var current: LaunchRequest? { request ?? state.launchRequest }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let current {
                ScopeHeader(title: current.isResume ? "Resume session" : "New session",
                            subtitle: placeLine(current), onBack: { state.cancelLaunch() })
                FadingScrollView {
                    form(current)
                        .padding(.bottom, 10)
                }
            } else {
                ScopeHeader(title: "New session", onBack: { state.cancelLaunch() })
                Spacer()
            }
        }
        .onAppear { if request == nil { request = state.launchRequest } }
        .onChange(of: state.launchRequest) { _, new in if let new, new.id != request?.id { request = new } }
    }

    /// "acme-shop › checkout-redesign": the project, then where the session runs.
    private func placeLine(_ request: LaunchRequest) -> String {
        let place = (request.cwd as NSString).lastPathComponent
        guard let project = state.owningProject(forCwd: request.cwd) else { return place }
        return project.name == place ? project.name : "\(project.name) › \(place)"
    }

    private func form(_ current: LaunchRequest) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                SectionCaption(title: "ACCOUNTS, IN THE ORDER YOU CLICK THEM")
                accountList(current)
                Text(Self.hint(order(current).accounts.map(state.displayName(forAccountNamed:)), alarm: alarm(current)))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 3).padding(.top, 3)
            }
            options(current)
            HStack(spacing: 8) {
                Spacer()
                Button { state.cancelLaunch() } label: {
                    Text("Cancel").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white)
                        .padding(.horizontal, 14).frame(height: 28)
                        .background(Capsule().fill(.white.opacity(0.10)))
                }
                .buttonStyle(.plain)
                Button { start() } label: {
                    HStack(spacing: 6) {
                        Text("Start session").font(.system(size: 12.5, weight: .semibold))
                        Image(systemName: "return").font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(Color(red: 0x2A / 255, green: 0x22 / 255, blue: 0x18 / 255))
                    .padding(.horizontal, 14).frame(height: 28)
                    .background(Capsule().fill(accent))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
                .disabled(order(current).accounts.isEmpty)
                .opacity(order(current).accounts.isEmpty ? 0.4 : 1)
            }
        }
    }

    func start() {
        guard let request = current, !order(request).accounts.isEmpty else { return }
        Task { await state.confirmLaunch(request) }
    }

    // MARK: - Accounts

    /// The accounts clicked so far. None is a state of its own: every account has been clicked
    /// away, and the first click names the one to start on.
    private func order(_ current: LaunchRequest) -> QueueOrder {
        isEmpty ? QueueOrder([]) : QueueOrder([current.account] + current.nextAccounts, endsOnCredits: current.endsOnCredits)
    }

    private func choose(_ order: QueueOrder, in current: LaunchRequest) {
        var next = current
        isEmpty = order.accounts.isEmpty
        next.hasNewOrder = true
        next.endsOnCredits = order.endsOnCredits
        if let first = order.accounts.first {
            next.account = first
            next.nextAccounts = Array(order.accounts.dropFirst())
        }
        request = next
    }

    private func accountList(_ current: LaunchRequest) -> some View {
        QueueList(order: order(current), isSplit: false, rows: { rows($0, current) }, toggle: { account in
            var order = order(current)
            if account == QueueListRow.credits { order.toggleCredits() } else { order.toggle(account) }
            choose(order, in: current)
        }, move: { account, index in
            var order = order(current)
            order.move(account, to: index)
            choose(order, in: current)
        })
            .onChange(of: current.skipPermissions, initial: true) { queues.readObstacles(in: current.cwd, skipsPermissions: current.skipPermissions) }
    }

    private func rows(_ order: QueueOrder, _ current: LaunchRequest) -> [QueueListRow] {
        let projectDefault = state.owningProject(forCwd: current.cwd)?.defaultAccount
        let models = current.sessionId.map(state.models(of:)) ?? []
        let now = queues.now()
        let accounts = Dictionary(state.accounts.map { ($0.config.name, $0) }) { first, _ in first }
        func row(_ account: WorkspacesAccount, position: Int?) -> QueueListRow {
            QueueListRow(account, position: position, tag: account.config.name == projectDefault ? "project default" : nil,
                         standing: queues.standing(of: account, for: current.sessionId, runningAs: nil, folder: current.cwd, models: models,
                                                   skipsPermissions: current.skipPermissions, opensTerminal: true), now: now)
        }
        let used = order.accounts.enumerated().compactMap { index, name in accounts[name].map { row($0, position: index + 1) } }
        let unused = state.accounts.filter { !order.accounts.contains($0.config.name) }.map { row($0, position: nil) }
        // Only a queue that has the step already shows it here: it is added in the editor.
        let stored = current.sessionId.map { queues.order(of: $0, runningAs: nil) }
        guard let stored, stored.endsOnCredits else { return used + unused }
        // Unchanged, the queue goes round from the account it starts on, and ends where it did.
        let last = current.hasNewOrder ? nil : stored.accounts.last.map(state.displayName(forAccountNamed:))
        let credits = QueueListRow(id: QueueListRow.credits, kind: .credits, position: order.endsOnCredits ? used.count + 1 : nil, dot: nil,
                                   name: "Usage credits", line: last.map { "after \($0), the last of its queue, for money" } ?? "after the last account, for money")
        return order.endsOnCredits ? used + [credits] + unused : used + unused + [credits]
    }

    /// "Starts on Work. Next in its queue: Personal, then Team." `alarm`: what the copy it starts
    /// as would lack.
    static func hint(_ names: [String], alarm: String? = nil) -> String {
        guard let first = names.first else { return "Click the account to start on." }
        let next = names.dropFirst()
        return "Starts on \(first)." + (next.isEmpty ? "" : " Next in its queue: \(next.joined(separator: ", then ")).")
            + (alarm.map { " " + $0 } ?? "")
    }

    /// Only a session that goes to another account is copied.
    private func alarm(_ current: LaunchRequest) -> String? {
        current.isResume && order(current).accounts.first != current.originAccount ? queues.alarm : nil
    }

    // MARK: - Options

    private func options(_ current: LaunchRequest) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return VStack(spacing: 0) {
            optionRow("Open in") {
                HStack(spacing: 2) {
                    ForEach(LaunchTarget.allCases, id: \.self) { target in
                        let on = current.target == target
                        Button { request?.target = target } label: {
                            Text(target.label).font(.system(size: 12, weight: on ? .semibold : .medium))
                                .foregroundStyle(on ? .white : .white.opacity(0.6))
                                .padding(.horizontal, 10).frame(height: 22)
                                .background { if on { Capsule().fill(accent.opacity(0.17)) } }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(Capsule().fill(.white.opacity(0.075)))
            }
            divider
            optionRow("Model") {
                ModelPicker(model: Binding(get: { request?.model ?? current.model },
                                           set: { request?.model = $0 }),
                            accounts: state.config.accounts, size: .small, alignment: .trailing)
            }
            divider
            optionRow("Effort") {
                EffortPicker(effort: Binding(get: { request?.effort ?? current.effort },
                                             set: { request?.effort = $0 }),
                             model: current.model, size: .small)
            }
            divider
            optionRow("Skip permission prompts") {
                Button { request?.skipPermissions.toggle() } label: {
                    ZStack(alignment: current.skipPermissions ? .trailing : .leading) {
                        Capsule().fill(current.skipPermissions ? accent : .white.opacity(0.18))
                        Circle().fill(.white).frame(width: 16, height: 16).padding(2)
                    }
                    .frame(width: 34, height: 20)
                }
                .buttonStyle(.plain)
                .help("Launch with --dangerously-skip-permissions for this session")
                .accessibilityLabel("Skip permission prompts")
                .accessibilityValue(current.skipPermissions ? "on" : "off")
            }
        }
        .background(shape.fill(.white.opacity(0.055)))
        .overlay(shape.strokeBorder(.white.opacity(0.07), lineWidth: 1))
    }

    private var divider: some View {
        Rectangle().fill(.white.opacity(0.07)).frame(height: 1).padding(.leading, 12)
    }

    private func optionRow<Control: View>(_ label: String, @ViewBuilder _ control: () -> Control) -> some View {
        HStack {
            Text(label).font(.system(size: 12.5))
            Spacer(minLength: 12)
            control()
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .frame(minHeight: 36)
    }
}
