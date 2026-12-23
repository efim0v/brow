// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

// MARK: - brow session <id>

private struct TokensJSON: Encodable {
    let written: Int
    let newInput: Int
    let cacheRead: Int

    init(_ tokens: TokenCount) {
        written = tokens.written
        newInput = tokens.newInput
        cacheRead = tokens.cacheRead
    }
}

private struct SpanJSON: Encodable {
    struct Model: Encodable {
        let id: String
        let share: Double
        let tokens: TokensJSON
    }

    let total: TokensJSON
    let bySubagents: TokensJSON
    let models: [Model]

    init(_ span: SessionUsage.Span) {
        total = TokensJSON(span.total)
        bySubagents = TokensJSON(span.bySubagents)
        models = span.models.map { Model(id: $0.id, share: ($0.share * 10_000).rounded() / 10_000, tokens: TokensJSON($0.tokens)) }
    }
}

private struct SessionUsageJSON: Encodable {
    struct Working: Encodable {
        let id: String
        let description: String?
        let model: String?
        let startedAt: Date?
        let byWorkflow: Bool
        let tokens: TokensJSON
    }

    struct Subagents: Encodable {
        let started: Int
        let startedBySession: Int
        let startedByWorkflows: Int
        let workflows: Int
        let working: [Working]
    }

    let id: String
    let running: Bool
    let startedAt: Date?
    let contextTokens: Int?
    let today: SpanJSON
    let sevenDays: SpanJSON
    let all: SpanJSON
    let subagents: Subagents
    /// False: the transcripts look different from what this version reads. Don't rely on the numbers.
    let trustworthy: Bool

    init(id: String, running: Bool, usage: SessionUsage) {
        self.id = id
        self.running = running
        startedAt = usage.startedAt
        contextTokens = usage.contextTokens
        today = SpanJSON(usage.today)
        sevenDays = SpanJSON(usage.sevenDays)
        all = SpanJSON(usage.all)
        subagents = Subagents(
            started: usage.subagents.started, startedBySession: usage.subagents.startedBySession,
            startedByWorkflows: usage.subagents.startedByWorkflows, workflows: usage.subagents.workflows,
            working: usage.subagents.working.map {
                Working(id: $0.id, description: $0.description, model: $0.model, startedAt: $0.startedAt,
                        byWorkflow: $0.startedByWorkflow, tokens: TokensJSON($0.tokens))
            })
        trustworthy = usage.isTrustworthy
    }
}

/// Every Claude Code folder on this Mac: `~/.claude` and the ones under `~/.claude-accounts`.
private func claudeFolders() -> [String] {
    let root = NSHomeDirectory() + "/.claude-accounts"
    let others = ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    return [NSHomeDirectory() + "/.claude"] + others.map { root + "/" + $0 }
}

private func shortCount(_ tokens: Int) -> String {
    for (unit, name) in [(1e9, "B"), (1e6, "M"), (1e3, "K")] where Double(tokens) >= unit {
        let value = Double(tokens) / unit
        return String(format: value < 10 ? "%.1f" : "%.0f", value) + name
    }
    return String(tokens)
}

private func describe(_ usage: SessionUsage) -> String {
    func row(_ name: String, _ value: (SessionUsage.Span) -> Int) -> String {
        ([usage.today, usage.sevenDays, usage.all].map(value).map(shortCount))
            .reduce(name.padding(toLength: 24, withPad: " ", startingAt: 0)) { line, text in
                line + String(repeating: " ", count: max(1, 10 - text.count)) + text
            }
    }
    var lines = [
        "tokens                       today    7 days       all",
        row("written") { $0.total.written },
        row("  by subagents") { $0.bySubagents.written },
        row("new input") { $0.total.newInput },
        row("read again from cache") { $0.total.cacheRead },
    ]
    let models = usage.all.models.filter { $0.share >= 0.005 }.map { "\($0.id) \(Int(($0.share * 100).rounded()))%" }
    if !models.isEmpty { lines.append("models    " + models.joined(separator: " · ")) }
    let agents = usage.subagents
    lines.append("subagents \(agents.working.count) working · \(agents.started) started"
        + (agents.workflows > 0 ? " (\(agents.startedBySession) by the session, \(agents.startedByWorkflows) in \(agents.workflows) workflow\(agents.workflows == 1 ? "" : "s"))" : ""))
    for agent in agents.working {
        let minutes = agent.startedAt.map { "\(max(0, Int(Date().timeIntervalSince($0) / 60))) min" }
        lines.append("  " + [agent.description ?? agent.id, agent.model, minutes, shortCount(agent.tokens.written)]
            .compactMap { $0 }.joined(separator: " · "))
    }
    var end = ["context   " + (usage.contextTokens.map(shortCount) ?? "not known until the next reply")]
    if let start = usage.startedAt { end.append("started " + start.formatted(date: .abbreviated, time: .omitted)) }
    lines.append(end.joined(separator: " · "))
    return lines.joined(separator: "\n")
}

func cmdSession(_ rest: [String]) async -> Int32 {
    guard let parsed = parseArgs(rest, flagNames: ["--json"], optionNames: []), parsed.positionals.count == 1 else {
        eprint("usage: \(toolName) session <id> [--json]")
        return 2
    }
    let id = parsed.positionals[0].lowercased()
    let folders = claudeFolders()
    let record = folders.lazy.flatMap { SessionRegistry.sessions(configDir: $0) }.first { $0.sessionId.lowercased() == id }
    let counter = SessionUsageCounter(sessionId: id, configDirs: folders, qos: .userInitiated)
    let showsProgress = isatty(STDERR_FILENO) == 1
    do {
        let usage = try await counter.count(runningSince: record.map { $0.startedAt ?? .distantPast }) { progress in
            guard showsProgress else { return }
            FileHandle.standardError.write(Data("\rcounting \(Int(progress.fraction * 100))%".utf8))
        }
        if showsProgress { FileHandle.standardError.write(Data("\r\u{1B}[K".utf8)) }
        if parsed.flags.contains("--json") {
            printJSON(SessionUsageJSON(id: id, running: record != nil, usage: usage))
        } else if usage.isTrustworthy {
            print(describe(usage))
        } else {
            eprint("this session's transcript is written in a way this version cannot count")
            return 1
        }
        return 0
    } catch {
        eprint("session failed: \(error)")
        return 1
    }
}
