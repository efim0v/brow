// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// A small conversation about a boat, as Claude Code 2.1.357 would have written it, for
/// `CopyRehearsal`. It has one of everything a conversation can lose when it is copied: every
/// `ConversationPart`.
struct MadeUpConversation {
    static let session = "0a11ce00-0000-4000-8000-000000000001"
    static let title = "Harbor lights"

    /// Where it lies.
    let transcript: String

    /// In Claude Code's own order: it knows some records by how their line begins.
    private typealias Fields = KeyValuePairs<String, Any>
    private var lines: [String] = []
    private var last: String?
    private let cwd: String
    private let version: String

    /// Writes it into the account folder `account`, as a session that ran in `cwd`.
    init(in account: String, cwd: String, version: String) throws {
        transcript = "\(account)/projects/\(ClaudeService.mangle(cwd))/\(Self.session).jsonl"
        (self.cwd, self.version) = (cwd, version)
        let beside = String(transcript.dropLast(".jsonl".count))
        let backup = "b0a7b0a7b0a7b0a7@v1"

        point(at: say("Paint the boat blue."), files: [:])
        use("Write", ["file_path": cwd + "/boat.txt", "content": "blue"], result: "File created successfully at: \(cwd)/boat.txt")
        use("CronCreate", ["cron": "7 3 * * *", "recurring": true, "prompt": "Look at the tide."],
            result: "Scheduled recurring job 0b0a7001 (Every day at 3:07 AM).")
        point(at: say("Now paint it green."),
              files: ["boat.txt": ["backupFileName": backup, "version": 1, "backupTime": Self.time(0), "realParentDir": cwd] as Fields])
        use("Bash", ["command": "tide --all"],
            result: "<persisted-output>\nOutput too large (39KB). Full output saved to: \(beside)/tool-results/tide.txt\n</persisted-output>")
        use("Agent", ["description": "Count the gulls", "prompt": "Count the gulls.", "subagent_type": "general-purpose"], result: "Twelve gulls.")
        write(["type": "custom-title", "customTitle": Self.title, "sessionId": Self.session])
        add("attachment", "attachment", ["type": "goal_status", "met": false, "sentinel": true, "condition": "The boat is green."])
        answer(["type": "text", "text": "The boat is nearly green."])

        try save(lines.joined(separator: "\n") + "\n", to: transcript)
        try save(String(repeating: "high water, low water\n", count: 1_800), to: beside + "/tool-results/tide.txt")
        try save(#"{"isSidechain":true,"agentId":"a0b0a7","type":"user","message":{"role":"user","content":"Count the gulls."}}"# + "\n",
                 to: beside + "/subagents/agent-a0b0a7.jsonl")
        try save(#"{"agentType":"general-purpose","description":"Count the gulls"}"#, to: beside + "/subagents/agent-a0b0a7.meta.json")
        try save("blue", to: "\(account)/file-history/\(Self.session)/\(backup)")
    }

    // MARK: - Its records

    @discardableResult
    private mutating func add(_ type: String, _ name: String, _ content: Fields) -> String {
        let id = "0a11ce00-0000-4000-8000-" + String(format: "%012d", 100 + lines.count)
        write(["parentUuid": last ?? NSNull(), "isSidechain": false, "type": type, name: content, "uuid": id, "timestamp": Self.time(lines.count),
               "userType": "external", "entrypoint": "cli", "cwd": cwd, "sessionId": Self.session, "version": version])
        last = id
        return id
    }

    private mutating func say(_ content: Any) -> String { add("user", "message", ["role": "user", "content": content]) }

    private mutating func answer(_ block: Fields) {
        add("assistant", "message", ["model": "claude-haiku-5-5", "id": "msg_\(lines.count)", "type": "message", "role": "assistant",
                                     "content": [block], "usage": ["input_tokens": 1, "output_tokens": 1] as Fields])
    }

    private mutating func use(_ tool: String, _ input: Fields, result: String) {
        let call = "toolu_\(lines.count)"
        answer(["type": "tool_use", "id": call, "name": tool, "input": input])
        _ = say([["type": "tool_result", "tool_use_id": call, "content": result] as Fields])
    }

    /// What `/rewind` goes back to: the files as they were when the message was sent.
    private mutating func point(at message: String, files: Fields) {
        write(["type": "file-history-snapshot", "messageId": message,
               "snapshot": ["messageId": message, "trackedFileBackups": files, "timestamp": Self.time(0)] as Fields, "isSnapshotUpdate": false])
    }

    private mutating func write(_ record: Fields) { lines.append(Self.json(record)) }

    private static func time(_ second: Int) -> String { String(format: "2026-12-01T09:00:%02d.000Z", second) }

    private static func json(_ value: Any) -> String {
        if let fields = value as? Fields { return "{" + fields.map { json($0.key) + ":" + json($0.value) }.joined(separator: ",") + "}" }
        if let list = value as? [Any] { return "[" + list.map(json).joined(separator: ",") + "]" }
        let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        return String(decoding: data ?? Data("null".utf8), as: UTF8.self)
    }

    private func save(_ text: String, to path: String) throws { try PrivateFile.write(Data(text.utf8), to: URL(fileURLWithPath: path)) }
}
