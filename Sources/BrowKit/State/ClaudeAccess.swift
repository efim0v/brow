// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Combine
import Foundation
import GroveCore

/// What `ClaudeAccess` asks of an account; `ClaudePlugin` does it.
public protocol ClaudePluginInstalling: Sendable {
    func state(configDir: String) async throws -> ClaudePlugin.State
    func install(configDir: String) async throws -> ClaudePlugin.State
    func uninstall(configDir: String) async throws
}

extension ClaudePlugin: ClaudePluginInstalling {}

/// "Let Claude use Brow": the plugin in the accounts the user has ticked, and what Claude may
/// do with it. The switches are in `McpSwitches`; this makes the accounts follow them.
///
/// Claude Code is started for one account at a time, off the main thread, and only when there
/// is something to ask or change: at launch with the switch on, and at the user's click.
@MainActor
public final class ClaudeAccess: ObservableObject {
    public enum Status: Equatable, Sendable {
        case working
        case known(ClaudePlugin.State)
        case failed(String)
    }

    /// By account folder. Nothing: nobody has looked yet.
    @Published public private(set) var statuses: [String: Status] = [:]
    /// What keeps all of it from working.
    @Published public private(set) var problem: String?

    private let switches: McpSwitches
    private let plugin: () -> ClaudePluginInstalling
    private let isReady: () -> Bool
    private var folders: [String] = []
    private var work: Task<Void, Never>?
    private var accounts: AnyCancellable?

    /// `isReady`: this copy of the app has a plugin to give (`ClaudePluginLinks`).
    public init(switches: McpSwitches = McpSwitches(), isReady: @escaping () -> Bool = { true },
                plugin: @escaping () -> ClaudePluginInstalling) {
        self.switches = switches
        self.isReady = isReady
        self.plugin = plugin
    }

    // MARK: - What the user sees and sets

    public var isOn: Bool { switches.letsClaudeIn }

    public func turn(on: Bool) {
        guard !on || isReady() else {
            problem = "This copy of Brow has no plugin in it. Install Brow from its release."
            return
        }
        guard set({ try switches.letClaudeIn(on) }) else { return }
        if on {
            for folder in folders where wants(folder) { install(folder) }
        } else {
            let here = folders.filter { switches.account($0) != .out }
            // One that is signed out now has it as well.
            for folder in here + owed.filter({ !here.contains($0) }) { uninstall(folder) }
        }
    }

    private func wants(_ folder: String) -> Bool { switches.letsIn(folder) }

    /// Whether the user wants it in all folders of an account.
    public func isTicked(_ folders: [String]) -> Bool { folders.allSatisfy(wants) }

    public func tick(_ folders: [String], _ isIn: Bool) {
        for folder in folders {
            guard set({ try switches.set(account: folder, isIn ? nil : .leaving) }) else { return }
            if isIn { install(folder) } else { uninstall(folder) }
        }
    }

    public func isOn(_ group: McpGroup) -> Bool { switches.isOn(group) }
    public func set(_ group: McpGroup, on: Bool) { set { try switches.set(group, on: on) } }
    public var crossesModes: Bool { switches.crossesModes }
    public func setCrossesModes(_ on: Bool) { set { try switches.setCrossesModes(on) } }

    /// Deletes what sessions have written to each other so far. False: `problem` says why not.
    public func deleteMessages() async -> Bool {
        let folder = switches.folder
        do {
            try await Task.detached { try Bus.deleteMessages(in: folder) }.value
            problem = nil
            return true
        } catch {
            problem = "Brow could not delete the messages: \(Self.words(error))"
            return false
        }
    }

    @discardableResult
    private func set(_ change: () throws -> Void) -> Bool {
        objectWillChange.send()
        do {
            try change()
            problem = nil
            return true
        } catch {
            problem = "Brow could not save this: \(Self.words(error))"
            return false
        }
    }

    // MARK: - Keeping the accounts in step

    /// Follows the accounts Brow finds. A new one gets the plugin like the others.
    func follow(_ store: LimitsStore) {
        let folders = { [weak store] in store?.allRows.map(\.account).flatMap(Self.folders) ?? [] }
        // A store that says something else is new, as it does all day, is no reason to read a file.
        accounts = store.objectWillChange.receive(on: DispatchQueue.main).map { folders() }.prepend(folders()).removeDuplicates()
            .sink { [weak self] in self?.keep($0) }
    }

    static func folders(of account: DiscoveredAccount) -> [String] { [account.configDir] + account.aliasDirs }

    /// The accounts, signed in or not, that Brow still has to take the plugin out of.
    private var owed: [String] {
        let isOn = isOn
        return switches.accounts.filter { $0.value == .leaving || $0.value == .joined && !isOn }.keys.sorted()
    }

    /// With the switch off: the accounts the plugin could not be taken out of, and why.
    public var leftIn: [(folder: String, why: String)] {
        guard !isOn else { return [] }
        return statuses.sorted { $0.key < $1.key }.compactMap { folder, status in
            if case .failed(let why) = status { return (folder, why) }
            return nil
        }
    }

    /// Looks at the accounts it has not looked at since the launch.
    func keep(_ found: [String]) {
        let new = (found + owed).reduce(into: [String]()) { if !folders.contains($1), !$0.contains($1) { $0.append($1) } }
        guard !new.isEmpty else { return }
        folders += new
        for folder in new { follow(folder) }
    }

    /// Does for one account what the switches say.
    private func follow(_ folder: String) {
        switch (isOn, switches.account(folder)) {
        case (true, nil): install(folder)
        case (true, .joined?): check(folder)
        // It could not be taken out when the user said so.
        case (_, .leaving?), (false, .joined?): uninstall(folder)
        case (_, .out?), (false, nil): break
        }
    }

    /// Looks again: the user may have changed something in Claude Code since.
    public func refresh() {
        guard !isPreview else { return }
        for folder in folders where statuses[folder] != .working { follow(folder) }
    }

    public func tryAgain(_ folders: [String]) { folders.forEach(follow) }

    /// Until everything asked for so far is done.
    func settle() async { await work?.value }

    private func check(_ folder: String) {
        run(folder) { [switches] plugin in
            let state = try await plugin.state(configDir: folder)
            switch state {
            // Taken out in Claude Code: the same as the tick here, and not put in again.
            case .missing: try switches.set(account: folder, .out)
            case .broken, .otherVersion:
                // It may be taken out for it. Should the rest fail, that was not the user.
                try switches.set(account: folder, nil)
                let state = try await plugin.install(configDir: folder)
                try switches.set(account: folder, .joined)
                return state
            case .inStep, .switchedOff: break
            }
            return state
        }
    }

    private func install(_ folder: String) {
        run(folder) { [switches] plugin in
            // The user may have thought better of it while other accounts were at work.
            guard switches.letsClaudeIn, switches.letsIn(folder) else { return .missing }
            let state = try await plugin.install(configDir: folder)
            try switches.set(account: folder, .joined)
            return state
        }
    }

    private func uninstall(_ folder: String) {
        run(folder) { [switches] plugin in
            let wish = switches.account(folder)
            guard !switches.letsClaudeIn || wish == .leaving || wish == .out else { return try await plugin.state(configDir: folder) }
            try await plugin.uninstall(configDir: folder)
            if let wish { try switches.set(account: folder, wish == .joined ? nil : .out) }
            return .missing
        }
    }

    /// One account after the other: each step is a Claude Code of its own. What goes wrong in
    /// one is said there, and the next one has its turn.
    private func run(_ folder: String, _ step: @escaping @Sendable (ClaudePluginInstalling) async throws -> ClaudePlugin.State) {
        statuses[folder] = .working
        let (before, plugin) = (work, plugin())
        work = Task { [weak self] in
            await before?.value
            let status: Status
            do { status = .known(try await step(plugin)) } catch { status = .failed(Self.words(error)) }
            self?.statuses[folder] = status
        }
    }

    private nonisolated static func words(_ error: Error) -> String { (error as? LocalizedError)?.errorDescription ?? String(describing: error) }

    /// For renders: what stands here stays when the tab appears.
    private var isPreview = false
    func preview(folders: [String], statuses: [String: Status], problem: String? = nil) {
        isPreview = true
        (self.folders, self.statuses, self.problem) = (folders, statuses, problem)
    }
}
