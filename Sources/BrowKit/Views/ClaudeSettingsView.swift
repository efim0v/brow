// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import GroveCore
import SwiftUI

/// Settings › Claude: whether Claude may use Brow, in which accounts, and for what.
struct ClaudeSettingsTab: View {
    @ObservedObject var access: ClaudeAccess
    @ObservedObject var store: LimitsStore
    /// The groups that have tools. A switch for nothing is not shown.
    var groups = Set(McpTools.all.map(\.group))
    /// nil where there is no Questions tab (tests): no folder can be connected to it.
    var questions: QuestionsModel?
    @State private var hasDeletedMessages = false

    var body: some View {
        Form {
            Section("Claude and Brow") {
                Toggle("Let Claude use Brow", isOn: Binding(get: { access.isOn }, set: { access.turn(on: $0) }))
                note(Self.explanation(isOn: access.isOn))
                if let problem = access.problem { warning(problem) }
                ForEach(access.leftIn, id: \.folder) { left in
                    HStack {
                        warning("Still in \((left.folder as NSString).abbreviatingWithTildeInPath). \(left.why)")
                        Spacer()
                        Button("Try again") { access.tryAgain([left.folder]) }.controlSize(.small)
                    }
                }
            }
            if access.isOn {
                Section {
                    ForEach(store.allRows) { account($0) }
                } header: {
                    Text("Accounts")
                } footer: {
                    note("Sessions that are open get it within a few seconds, and hear of answers and messages once they have finished a turn. After an update of Brow, an open session goes on with the version it started with until you restart it. Once you switch this off, open sessions can no longer use it; they forget it when you restart them or type /reload-plugins.")
                }
                Section("What Claude may do") {
                    if groups.contains(.limits) {
                        allow(.limits, "See the limits and wait for a reset", "Only of the account the session runs on, and of the next one in its queue.")
                    }
                    if groups.contains(.questions) {
                        allow(.questions, "Ask you questions and show its progress", "A question waits here while the session goes on with other work. The answer goes back to it by itself.")
                    }
                    if groups.contains(.messages) {
                        allow(.messages, "Write to other sessions and take turns with what they share", "Also between accounts. A message is never your permission for anything.")
                        VStack(alignment: .leading, spacing: 2) {
                            Toggle("Also between sessions that ask for permission and sessions that don't",
                                   isOn: Binding(get: { access.crossesModes }, set: access.setCrossesModes))
                                .disabled(!access.isOn(.messages))
                            note("Off: such a message waits until you let it through.")
                        }
                        .padding(.leading, 16)
                        HStack {
                            note("What sessions write to each other is deleted after 7 days.")
                            Spacer()
                            Button(hasDeletedMessages ? "Deleted" : "Delete now") { Task { hasDeletedMessages = await access.deleteMessages() } }
                                .controlSize(.small)
                                .disabled(hasDeletedMessages)
                        }
                        .padding(.leading, 16)
                    }
                    if groups.contains(.moving) {
                        allow(.moving, "Move itself to the next account in its queue", "Claude Code still asks you each time, unless you have allowed it there.")
                    }
                }
            }
            if let questions { WorkTreesSection(questions: questions) }
        }
        .formStyle(.grouped)
        .onAppear { access.refresh() }
    }

    /// Which accounts, one sees below once it is on.
    static func explanation(isOn: Bool) -> String {
        "Your sessions can then look at your limits before a big job, leave questions for you here, and take turns with what they share. They know how by themselves: nothing has to be explained to them. "
            + (isOn ? "Brow adds a plugin called “brow” to the accounts below, with Claude Code's own command. Switch this off and it is taken out again."
                : "Brow adds a plugin called “brow” to your accounts, with Claude Code's own command. You can leave an account out.")
    }

    @ViewBuilder private func account(_ row: AccountRow) -> some View {
        let folders = ClaudeAccess.folders(of: row.account)
        let line = Self.line(folders.map { access.statuses[$0] }, isTicked: access.isTicked(folders))
        HStack {
            Toggle(row.name, isOn: Binding(get: { access.isTicked(folders) }, set: { access.tick(folders, $0) }))
                .toggleStyle(.checkbox)
            Spacer()
            if line.isWorking { ProgressView().controlSize(.small) }
            Text(line.short).font(.caption).foregroundStyle(line.long == nil ? .secondary : Color.orange)
            if line.canTryAgain { Button("Try again") { access.tryAgain(folders) }.controlSize(.small) }
        }
        if let long = line.long { warning(long) }
    }

    /// What an account's line says; `long` is what the user should know or do.
    struct Line: Equatable {
        var short = ""
        var long: String?
        var isWorking = false
        var canTryAgain = false
    }

    /// The folders of one account say one thing: the one most in need of being told.
    static func line(_ statuses: [ClaudeAccess.Status?], isTicked: Bool) -> Line {
        let lines = statuses.map { line($0, isTicked: isTicked) }
        return lines.first { $0.isWorking } ?? lines.first { $0.long != nil } ?? lines.first { !$0.short.isEmpty } ?? Line()
    }

    private static func line(_ status: ClaudeAccess.Status?, isTicked: Bool) -> Line {
        switch status {
        case nil: return Line()
        case .working?: return Line(isWorking: true)
        case .failed(let why)?: return Line(short: isTicked ? "Not added" : "Not taken out", long: why, canTryAgain: true)
        case .known(.inStep)?: return Line(short: "Ready")
        case .known(.missing)?: return Line()
        case .known(.switchedOff)?:
            return Line(short: "Switched off", long: "You switched the plugin off in Claude Code. Type /plugin there to switch it on.")
        case .known(.otherVersion(let version))?:
            // As a rule Brow was updated while it ran: what sessions use is the new one's by then.
            return Line(short: "Another version",
                        long: "Sessions use Brow \(version), and this is still Brow \(BrowVersion.current). Quit Brow and open it again.")
        case .known(.broken(let why))?: return Line(short: "Does not work", long: why, canTryAgain: true)
        }
    }

    private func allow(_ group: McpGroup, _ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle(title, isOn: Binding(get: { access.isOn(group) }, set: { access.set(group, on: $0) }))
            note(text)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func warning(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }
}

/// The folders of published work trees. What such a folder's own page shows in the browser is the tree in
/// Questions then, whether or not Claude may use Brow.
struct WorkTreesSection: View {
    @ObservedObject var questions: QuestionsModel
    @State private var problem: String?

    var body: some View {
        Section {
            ForEach(questions.trees, id: \.folder) { tree in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text((tree.folder as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle).help(tree.folder)
                        if let unread = tree.problems.first { FailureNote(text: unread) } else {
                            Text(tree.sources.map(\.title).joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    Spacer()
                    Button("Disconnect") { Task { problem = await questions.disconnect(tree.folder) } }.controlSize(.small)
                }
            }
            Button("Connect a folder…", action: choose)
            if let problem { FailureNote(text: problem) }
        } header: {
            Text("Work trees")
        } footer: {
            Text("If your agents publish a tree of their work in a folder, Brow shows it in Questions. Your answers go into the same file as those you give on its page in the browser.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Connect"
        panel.message = "Pick the folder that has “sources” with the published trees in it."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { problem = await questions.connect(url.path) }
    }
}
