// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Combine
import Foundation
import GroveCore

/// Keeps the Agents section in the notch while there is something in it, and its number in the
/// switch.
@MainActor
public final class AgentsHost {
    public let model: AgentsModel
    private(set) lazy var section = AgentsSection(model: model)
    private var watch: AnyCancellable?
    private var bus: BusAgents?
    private var switches: McpSwitches?
    private var accounts: AnyCancellable?
    private var lookedInto: [String] = []

    public init(model: AgentsModel? = nil) { self.model = model ?? AgentsModel() }

    public weak var notch: NotchPresenting? {
        didSet {
            section.notch = notch
            sync()
            // A turn later: the model publishes what is about to be set.
            watch = model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
                MainActor.assumeIsolated { self?.sync() }
            }
        }
    }

    func sync() {
        guard let notch else { return }
        let mark = model.isShown && model.isOn ? model.mark : NotchMark()
        if notch.badges.agents != mark { notch.badges.agents = mark }
        if model.isShown { notch.sections.register(.agents, section) } else { notch.sections.unregister(.agents) }
    }

    // MARK: - In the app

    /// The host of the running app: everything through the bus on this Mac.
    static func live() -> AgentsHost {
        let bus = BusAgents()
        let host = AgentsHost(model: AgentsModel(source: bus))
        host.bus = bus
        host.switches = McpSwitches()
        return host
    }

    /// Starts to follow Brow's accounts: their names and colours, and whether one of them has
    /// Brow's tools. Until one has, there is nothing to show and no section.
    func start(store: LimitsStore) {
        let look = { [weak self, weak store] in
            guard let self, let store else { return }
            self.take(accounts: store.rows)
        }
        look()
        // Published before the values change, and in bursts.
        accounts = store.objectWillChange.debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { _ in MainActor.assumeIsolated { look() } }
        model.onTurnOn = { [weak self] in
            guard let self, let switches = self.switches else { return }
            Task {
                do { try await Task.detached { try switches.set(.messages, on: true) }.value } catch {
                    self.model.isOn = false
                    self.model.say(error.localizedDescription)
                }
            }
        }
    }

    private func take(accounts rows: [AccountRow]) {
        bus?.setAccounts(Self.accounts(rows))
        lookInto(rows.map(\.account.configDir))
    }

    static func accounts(_ rows: [AccountRow]) -> [String: AgentSession.Account] {
        var found: [String: AgentSession.Account] = [:]
        for (index, row) in rows.enumerated() {
            for dir in [row.account.configDir] + row.account.aliasDirs {
                found[NotchBadges.key(dir)] = AgentSession.Account(name: row.name, colorIndex: index)
            }
        }
        return found
    }

    /// A look into each account's own file, away from the main thread, when there are other
    /// accounts than before.
    private func lookInto(_ dirs: [String]) {
        guard dirs != lookedInto, let switches else { return }
        lookedInto = dirs
        Task { [weak self] in
            let (isIn, isOn) = await Task.detached(priority: .utility) {
                let installer = McpInstaller(command: "")
                let isIn = dirs.contains {
                    switch installer.state(configDir: $0) {
                    case .installed, .otherVersion: return true
                    case .missing, .someoneElses, .unreadable: return false
                    }
                }
                return (isIn, switches.isOn(.messages))
            }.value
            guard let self else { return }
            if self.model.isOn != isOn { self.model.isOn = isOn }
            if self.model.isShown != isIn { self.model.isShown = isIn }
            // The number on the tab is there before the panel is opened for the first time.
            if isIn, isOn { self.model.refresh() }
        }
    }

    /// After somebody put Brow's tools into an account or switched them.
    func toolsChanged() {
        let dirs = lookedInto
        lookedInto = []
        lookInto(dirs)
    }
}
