// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// Everything the user can see of the bus, at one moment: what `brow bus` and the tab Agents
/// show. A value; two readings between which nothing has happened are equal.
public struct BusReading: Sendable, Equatable {
    /// The things with their holders and lines, and the sessions' names: `board.name(of:)`.
    public let board: BusBoard
    /// The last turns of each thing that are over, the newest first.
    public let past: [String: [BusBoard.Past]]
    /// Who wrote to whom, the newest talk first.
    public let talks: [BusTalk]
    /// The messages that wait for the user, the oldest first: `Bus.deliver` and `Bus.drop`.
    public let held: [BusBoard.Message]
    /// The open sessions nobody can wake, by id.
    public let unreachable: [String: Unreachable]
    /// The wall clock at second 0 awake.
    private let zero: Date

    /// Why nobody can wake a session: what is written to it waits until it looks by itself.
    public enum Unreachable: Sendable {
        /// Brow is not in its account, so it cannot look either.
        case noPlugin
        case editor, desktopApp
        /// `claude -p`, or a program that uses Claude Code.
        case script
        /// It was there before Brow was let in, and has to be restarted, or told `/reload-plugins`.
        case restart
    }

    /// The wall clock's time at a second of the board, if the Mac does not sleep until then.
    public func date(at seconds: Int) -> Date { zero.addingTimeInterval(TimeInterval(seconds)) }

    fileprivate init(board: BusBoard, past: [String: [BusBoard.Past]], messages: [BusBoard.Message], unreachable: [String: Unreachable], zero: Date) {
        self.board = board
        self.past = past
        talks = BusTalk.of(messages, on: board)
        held = messages.filter { $0.state == .held }
        self.unreachable = unreachable
        self.zero = zero
    }
}

/// What two sessions wrote to each other in the last seven days. Without what the user holds
/// back or has dropped: nobody got that.
public struct BusTalk: Sendable, Equatable, Identifiable {
    public struct Line: Sendable, Equatable, Identifiable {
        public enum State: Sendable {
            case read
            /// It is there, and its receiver has not looked yet.
            case delivered
            /// A question that was not answered in time.
            case unanswered
        }

        public let id: String
        /// Written by `a`; otherwise by `b`.
        public let isFromA: Bool
        public let text: String
        public let at: Date
        public let state: State
    }

    /// The two by the ids they have today. Whoever wrote first is `a`.
    public let a: String
    public let b: String
    /// The oldest first.
    public fileprivate(set) var lines: [Line]

    public var id: String { [a, b].sorted().joined(separator: " ") }

    static func of(_ messages: [BusBoard.Message], on board: BusBoard) -> [BusTalk] {
        var talks: [String: BusTalk] = [:]
        for message in messages where message.state == .sent {
            let (from, to) = (board.current(message.from), board.current(message.to))
            var talk = BusTalk(a: from, b: to, lines: [])
            talk = talks[talk.id] ?? talk
            talk.lines.append(Line(id: message.id, isFromA: from == talk.a, text: message.text, at: message.sentAt,
                                   state: message.outcome == .late ? .unanswered : message.readAt == nil ? .delivered : .read))
            talks[talk.id] = talk
        }
        return talks.values.sorted { ($0.lines.last!.at, $0.id) > ($1.lines.last!.at, $1.id) }
    }
}

extension Bus {
    /// `records`: the sessions that are open now, in every account Brow knows. `most`: how many
    /// past turns of each thing.
    public func read(_ records: [RegisteredSession], most: Int = 20) throws -> BusReading {
        let (board, facts) = try look()
        let hearing = try store.hearing()
        let switches = McpSwitches(folder: store.db.folder.root.path)
        let sessions = switches.isOn(.messages) ? records.filter { $0.kind == nil || $0.kind == "interactive" } : []
        let isIn = Dictionary(uniqueKeysWithValues: Set(sessions.map(\.configDir)).map { ($0, switches.letsIn($0) && ClaudePlugin.isOn(configDir: $0)) })
        var unreachable: [String: BusReading.Unreachable] = [:]
        for record in sessions {
            switch record.entrypoint {
            case _ where isIn[record.configDir] != true: unreachable[record.sessionId] = .noPlugin
            case nil: break
            case "cli": if let process = ProcessIdentity(pid: record.pid), !hearing.contains(process) { unreachable[record.sessionId] = .restart }
            case "claude-vscode": unreachable[record.sessionId] = .editor
            case "claude-desktop": unreachable[record.sessionId] = .desktopApp
            default: unreachable[record.sessionId] = .script
            }
        }
        return BusReading(board: board, past: try board.things.keys.reduce(into: [:]) { $0[$1] = try past(of: $1, most: most) },
                          messages: try messages(), unreachable: unreachable, zero: facts.date(at: 0))
    }
}
