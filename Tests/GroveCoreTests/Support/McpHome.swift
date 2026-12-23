// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
@testable import GroveCore

/// A home folder with made-up accounts, Brow's files in it, and a session that calls.
final class McpHome {
    static let parent: pid_t = 4242
    let home: String
    let brow: String
    let clock = TestClock(Date(timeIntervalSince1970: 1_797_955_200))     // 2026-12-22 16:00 UTC
    var environment = ["CLAUDE_CODE_SESSION_ID": "s-1", "CLAUDE_CODE_ENTRYPOINT": "cli"]
    var parent = McpHome.parent
    var next: String?

    init() throws {
        home = try Fixture.tempDir("mcp").path
        brow = home + "/Library/Application Support/Brow"
        try FileManager.default.createDirectory(atPath: brow, withIntermediateDirectories: true)
    }

    var context: McpContext {
        McpContext(home: home, browFolder: brow, environment: environment, parent: { [unowned self] in parent },
                   isLive: { $0.sessionId != "dead" }, now: { [clock] in clock.now },
                   timeZone: TimeZone(secondsFromGMT: 3 * 3600)!, captures: FileStatuslineCaptures(home: home),
                   nextInQueue: { [unowned self] _ in next })
    }

    /// Signs a folder in; "default" is `~/.claude`.
    @discardableResult
    func account(_ name: String, org: String, confirmed: Date? = nil) throws -> String {
        let dir = name == "default" ? home + "/.claude" : home + "/.claude-accounts/" + name
        try FileManager.default.createDirectory(atPath: dir + "/sessions", withIntermediateDirectories: true)
        var login: [String: Any] = ["organizationUuid": org, "emailAddress": "\(name)@example.com"]
        login["profileFetchedAt"] = confirmed.map { Int($0.timeIntervalSince1970 * 1000) }
        try write(["oauthAccount": login],
                  to: name == "default" ? home + "/.claude.json" : dir + "/.claude.json")
        return dir
    }

    /// The caller's own record, as Claude Code writes it.
    func session(_ id: String = "s-1", in dir: String, pid: pid_t = McpHome.parent) throws {
        try write(["pid": Int(pid), "sessionId": id, "cwd": "/tmp/shop"], to: "\(dir)/sessions/\(pid).json")
    }

    /// What Brow last wrote, `age` seconds ago. Resets are hours from now; nil: not started.
    func reading(org: String, five: (Double, Double?)? = nil, week: (Double, Double?)? = nil, fable: (Double, Double?)? = nil,
                 model: String = "Fable", age: TimeInterval = 14, noFive: Bool = false, order: Int = 0) throws {
        func window(_ value: (Double, Double?)?) -> CapturedWindow? {
            value.map { used, hours in
                CapturedWindow(usedPercentage: used, resetsAt: hours.map { ISO8601DateFormatter().string(from: clock.now.addingTimeInterval($0 * 3600)) })
            }
        }
        let store = LimitSnapshotStore(directory: brow)
        var file = store.loadFile()
        file.snapshots[org] = LimitSnapshot(organizationUuid: org, fetchedAt: clock.now.addingTimeInterval(-age),
                                            fiveHour: window(five), sevenDay: window(week), weeklyScoped: window(fable),
                                            weeklyScopedModel: fable.map { _ in model }, noFiveHourLimit: noFive)
        file.accounts.append(PersistedAccount(from: DiscoveredAccount(
            organizationUuid: org, email: "someone@example.com", tier: nil, configDir: "/x", aliasDirs: [], tokenExpiresAt: nil), order: order))
        try store.saveFile(file)
        try browWrote(ago: 20)
    }

    /// What the status line of session `id` in `dir` last said of the week.
    func capture(_ id: String = "s-1", in dir: String, week: Double, resetsIn hours: Double, age: TimeInterval) throws {
        let iso = ISO8601DateFormatter()
        let transcript = home + "/\(id).jsonl"
        try Data(#"{"type":"assistant","timestamp":"\#(iso.string(from: clock.now.addingTimeInterval(-age - 1)))","message":{"model":"x"}}"#.utf8 + [0x0A])
            .write(to: URL(fileURLWithPath: transcript))
        try FileManager.default.createDirectory(atPath: dir + "/grove/usage", withIntermediateDirectories: true)
        try write(["capturedAt": iso.string(from: clock.now.addingTimeInterval(-age)),
                   "raw": ["session_id": id, "transcript_path": transcript,
                           "rate_limits": ["seven_day": ["used_percentage": week, "resets_at": clock.now.timeIntervalSince1970 + hours * 3600]]] as [String: Any]],
                  to: dir + "/grove/usage/\(id).json")
    }

    func browWrote(ago: TimeInterval) throws {
        try FileManager.default.setAttributes([.modificationDate: clock.now.addingTimeInterval(-ago)], ofItemAtPath: brow + "/limits.json")
    }

    func write(_ object: [String: Any], to path: String) throws {
        try JSONSerialization.data(withJSONObject: object).write(to: URL(fileURLWithPath: path))
    }
}

/// Talks to a server the way Claude Code does.
extension McpServer {
    static func object(_ line: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] ?? [:]
    }

    static let modern: [String: Any] = [
        "io.modelcontextprotocol/protocolVersion": "2026-07-28",
        "io.modelcontextprotocol/clientCapabilities": ["extensions": ["io.modelcontextprotocol/tasks": [:] as [String: Any]]],
    ]

    func ask(_ method: String, _ params: [String: Any] = [:], id: Any = 1, meta: [String: Any]? = nil) -> [String: Any] {
        var params = params
        params["_meta"] = meta
        let line = try! JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        return receive(line).first.map(Self.object) ?? [:]
    }

    func result(_ method: String, _ params: [String: Any] = [:], meta: [String: Any]? = nil) -> [String: Any] {
        ask(method, params, meta: meta)["result"] as? [String: Any] ?? [:]
    }

    func call(_ tool: String, _ arguments: [String: Any] = [:], meta: [String: Any]? = nil) -> [String: Any] {
        result("tools/call", ["name": tool, "arguments": arguments], meta: meta)
    }
}

extension [String: Any] {
    var structured: [String: Any] { self["structuredContent"] as? [String: Any] ?? [:] }
    var text: String { ((self["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "" }
}
