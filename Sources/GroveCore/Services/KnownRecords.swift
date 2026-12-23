// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// The names of what Claude Code writes into a conversation and beside it, as far as Brow has a
/// word for them. One that is not here is news: whoever adds it looks first at what it holds, and
/// whether a move has to take it along.
///
/// These are the only lists there are. The check that is run before a release reads them out of this
/// file, from the name of each to its closing quotes: `KnownRecordsTests` reads them the same way.
enum KnownRecords {
    /// The Claude Code they were last looked through with.
    static let asOf = "2.1.357"

    /// `type` of a record.
    static let records = words("""
        agent-color agent-name ai-title api-request api-request-blob api-request-route api-request-shape
        artifact-autoreact-ledger artifact-comment-monitor assistant atis-latch attachment call-started
        content-replacement continued-in cost-state custom-title data-flow-incomplete data-flow-records declined-call
        derived-from file-history-delta file-history-snapshot frame-link last-prompt mode permission-mode pr-link
        queue-operation relocated session-owner summary system tag tools-used user worktree-state
        """)

    /// `type` of what an `attachment` record holds.
    static let attachments = words("""
        agent_listing_delta auto_mode auto_mode_exit command_permissions compact_file_reference credential_org
        critical_system_reminder date date_change deferred_tools_delta deferred_tools_record diagnostics directory
        edited_text_file environment file goal_status hook_additional_context hook_blocking_error hook_cancelled
        hook_non_blocking_error hook_success hook_system_message instructions invoked_skills mcp_instructions_delta model
        nested_memory plan_file_reference plan_mode plan_mode_exit prompt_snapshot queued_command read_truncation_notice
        remote_session_change selected_lines_in_ide session_context session_cron_carry silent_turn_reminder skill_listing
        task_reminder task_status thinking_drop todo_reminder total_tokens_reminder ultra_effort_enter
        ultra_effort_exit ultrathink_effort
        """)

    /// What lies in the folder beside a transcript.
    static let beside = words("""
        custom-title.json mcp-tasks precompact.json subagents tool-results workflows
        """)

    private static func words(_ text: String) -> Set<String> { Set(text.split(whereSeparator: \.isWhitespace).map(String.init)) }

    // MARK: - What is not here

    /// How far from the end of a transcript news is looked for.
    private static let reach = 8 << 20

    /// What the conversation at `transcript` has that is not in the lists, and how often: "record
    /// x", "attachment x", "file x". Names Claude Code has given, and nothing of what is in them.
    static func unknown(in transcript: String) -> [String: Int] {
        var found: [String: Int] = [:]
        func look(_ kind: String, _ name: String?, _ known: Set<String>) {
            guard let name, !known.contains(name) else { return }
            found["\(kind) \(isName(name) ? name : "(another name)")", default: 0] += 1
        }
        if let tail = TranscriptTail.read(path: transcript, bytes: reach) {
            TranscriptTail.forEachLineFromTheEnd(of: tail.data, startsMidFile: tail.offset > 0) { line in
                // Of what is known as it stands there, nothing has to be parsed.
                if let name = TranscriptTail.type(of: line), name != "attachment", records.contains(name) { return true }
                if let object = (try? JSONSerialization.jsonObject(with: Data(buffer: line))) as? [String: Any] {
                    let type = object["type"] as? String
                    look("record", type ?? "", records)
                    if type == "attachment" { look("attachment", (object["attachment"] as? [String: Any])?["type"] as? String ?? "", attachments) }
                }
                return true
            }
        }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: String(transcript.dropLast(".jsonl".count)))) ?? [] {
            look("file", name, beside)
        }
        return found
    }

    /// Like the names Claude Code gives. Anything else may be a user's, and is only counted.
    private static func isName(_ name: String) -> Bool { name.count <= 40 && name.wholeMatch(of: #/[a-z][a-z_-]*(\.jsonl?)?/#) != nil }

    /// "record tide-table (3), file tides", for the notes of a move and for `brow doctor`.
    static func words(for unknown: [String: Int]) -> String {
        unknown.sorted { $0.key < $1.key }.map { $0.value > 1 ? "\($0.key) (\($0.value))" : $0.key }.joined(separator: ", ")
    }
}
