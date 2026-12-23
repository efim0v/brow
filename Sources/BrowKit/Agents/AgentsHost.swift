// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Combine
import Foundation
import GroveCore

/// Keeps the Agents section in the notch, and its number in the switch. It is there from the
/// first account on: until sessions may write to each other, its page says what it is for.
@MainActor
public final class AgentsHost {
    public let model: AgentsModel
    private(set) lazy var section = AgentsSection(model: model)
    private var watch: AnyCancellable?
    private var bus: BusAgents?
    private var isOn: (@Sendable () -> Bool)?
    private var accounts: AnyCancellable?
    private var notices: HeldNotices?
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
        return host
    }

    /// Starts to follow Brow's accounts, their names and colours.
    ///
    /// `isOn`: whether Claude may use Brow to write between sessions; it reads a file, so it is
    /// asked away from the main thread. `turnOn` makes it so, or throws a sentence for the user.
    /// `poster` takes the notices of messages that wait for him.
    func start(store: LimitsStore, isOn: @escaping @Sendable () -> Bool, turnOn: @escaping @MainActor () throws -> Void, poster: HeldNoticePosting) {
        self.isOn = isOn
        notices = HeldNotices(model: model, poster: poster, isAllowed: { [weak store] in store?.settings.notifyHeldMessages ?? false }) { [weak self] in
            // The messages are on its first page, whatever it was left on.
            self?.section.turn(to: .home)
            self?.notch?.openPinned(on: .agents)
        }
        let look = { [weak self, weak store] in
            guard let self, let store else { return }
            self.take(accounts: store.rows)
            self.notices?.look()
        }
        look()
        // Published before the values change, and in bursts.
        accounts = store.objectWillChange.debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { _ in MainActor.assumeIsolated { look() } }
        model.onTurnOn = { [weak self] in
            do { try turnOn() } catch {
                self?.model.isOn = false
                self?.model.say(error.localizedDescription)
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
                found[AccountQueue.key(dir)] = AgentSession.Account(name: row.name, colorIndex: index)
            }
        }
        return found
    }

    /// When there are other accounts than before.
    private func lookInto(_ dirs: [String]) {
        guard dirs != lookedInto, let isOn else { return }
        lookedInto = dirs
        Task { [weak self] in
            let isOn = await Task.detached(priority: .utility) { isOn() }.value
            // Meanwhile somebody may have asked again.
            guard let self, self.lookedInto == dirs else { return }
            if self.model.isOn != isOn { self.model.isOn = isOn }
            if self.model.isShown == dirs.isEmpty { self.model.isShown = !dirs.isEmpty }
            // The number on the tab is there before the panel is opened for the first time.
            if isOn, self.model.isShown { self.model.refresh() }
        }
    }

    /// After the user changed what Claude may do with Brow.
    func toolsChanged() {
        let dirs = lookedInto
        lookedInto = []
        lookInto(dirs)
    }
}
