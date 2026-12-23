// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
@testable import GroveCore

/// Made-up accounts with made-up sessions in a temporary folder, in the layout and the words
/// Claude Code 2.1 writes. Every text in them is invented.
final class UsageWorld {
    let root: URL
    let accounts: [String]
    var state: URL { root.appendingPathComponent("state") }
    /// Tuesday, 15 September 2026, 12:00 UTC.
    static let noon = Date(timeIntervalSince1970: 1_789_473_600)
    static let folder = "-Users-demo-Code-harbor"

    init(accounts: [String] = ["one", "two"]) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID().uuidString)")
        self.accounts = accounts.map { [root] in root.appendingPathComponent($0).path }
        for account in self.accounts {
            try FileManager.default.createDirectory(atPath: account + "/projects/" + Self.folder, withIntermediateDirectories: true)
        }
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    static func id(_ number: Int) -> String { String(format: "00000000-0000-4000-8000-%012x", number) }
    static func agent(_ number: Int) -> String { String(format: "a%016x", number) }

    func transcript(_ session: String, account: Int = 0, project: String = folder) -> String {
        accounts[account] + "/projects/\(project)/\(session).jsonl"
    }

    func agentStem(_ agent: String, of session: String, workflow: String? = nil, account: Int = 0) -> String {
        accounts[account] + "/projects/\(Self.folder)/\(session)/subagents/"
            + (workflow.map { "workflows/\($0)/" } ?? "") + "agent-\(agent)"
    }

    /// A counter with its own memory, as a new page or a restarted app has.
    func counter(_ session: String, keeps: Bool = true) -> SessionUsageCounter {
        SessionUsageCounter(sessionId: session, configDirs: accounts, folder: keeps ? state : nil)
    }

    static let utc: Calendar = calendar("GMT")
    static func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    // MARK: - records

    /// One for all records: making it costs more than a record does.
    private static let iso: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func time(_ date: Date) -> String { iso.string(from: date) }

    static func json(_ object: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }

    /// A record of a message Claude wrote. `written`, `input`, `created`, `cached` as in `usage`.
    static func reply(_ message: String, written: Int, input: Int = 0, created: Int = 0, cached: Int = 0,
                      at date: Date = noon, model: String = "claude-opus-5-5", sidechain: Bool = false,
                      stop: String? = "tool_use", content: [[String: Any]] = [["type": "text", "text": "Done."]],
                      more: [String: Any] = [:]) -> String {
        var object: [String: Any] = [
            "parentUuid": NSNull(), "isSidechain": sidechain, "type": "assistant", "uuid": UUID().uuidString,
            "timestamp": time(date), "requestId": "req_" + message,
            "message": [
                "id": message, "type": "message", "role": "assistant", "model": model, "content": content,
                "stop_reason": stop as Any? ?? NSNull(),
                "usage": ["input_tokens": input, "cache_creation_input_tokens": created, "cache_read_input_tokens": cached,
                          "output_tokens": written, "service_tier": "standard",
                          "cache_creation": ["ephemeral_1h_input_tokens": created, "ephemeral_5m_input_tokens": 0],
                          "iterations": [["type": "message", "output_tokens": written, "input_tokens": input]]] as [String: Any],
            ] as [String: Any],
        ]
        for (key, value) in more { object[key] = value }
        return json(object)
    }

    static func prompt(_ text: String, at date: Date = noon) -> String {
        json(["parentUuid": NSNull(), "isSidechain": false, "type": "user", "uuid": UUID().uuidString,
              "timestamp": time(date), "message": ["role": "user", "content": text]])
    }

    static func derived(_ session: String, from: [(id: String, via: String)]) -> String {
        json(["type": "derived-from", "v": 1, "sessionId": session,
              "sessions": from.map { ["type": "claude_code_session", "id": $0.id, "via": $0.via] }])
    }

    static func compaction(at date: Date = noon) -> String {
        json(["type": "system", "subtype": "compact_boundary", "timestamp": time(date), "uuid": UUID().uuidString,
              "compactMetadata": ["trigger": "auto", "preTokens": 900_000, "postTokens": 20_000]])
    }

    // MARK: - files

    /// `born`: when the file was made; with `written`, when it was last written.
    func write(_ lines: [String], to path: String, born: Date? = nil, written: Date? = nil) throws {
        try write(raw: Data((lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")).utf8), to: path)
        try stamp(path, born: born, written: written)
    }

    func write(raw: Data, to path: String) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try raw.write(to: URL(fileURLWithPath: path))
    }

    func stamp(_ path: String, born: Date? = nil, written: Date? = nil) throws {
        if let written { try FileManager.default.setAttributes([.modificationDate: written], ofItemAtPath: path) }
        if let born { try FileManager.default.setAttributes([.creationDate: born], ofItemAtPath: path) }
    }

    func append(_ text: String, to path: String) throws { try append(raw: Data(text.utf8), to: path) }

    func append(raw: Data, to path: String) throws {
        let file = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        try file.seekToEnd()
        try file.write(contentsOf: raw)
        try file.close()
    }

    func sidecar(_ stem: String, description: String, model: String = "opus", finished: Bool = false, fork: Bool = false,
                 parent: String? = nil, written: Date? = nil) throws {
        var object: [String: Any] = ["agentType": "general-purpose", "description": description, "model": model, "spawnDepth": 1]
        if finished { object["finished"] = true }
        if fork { object["isFork"] = true }
        if let parent { object["parentAgentId"] = parent }
        try write(raw: Data(Self.json(object).utf8), to: stem + ".meta.json")
        try stamp(stem + ".meta.json", written: written)
    }
}
