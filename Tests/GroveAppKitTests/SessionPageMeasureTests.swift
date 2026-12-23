// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import XCTest
@testable import GroveCore
@testable import GroveAppKit

/// What the session page costs on a real transcript, which is only read; what it keeps goes
/// into a folder of the test. It prints numbers and nothing else. Skipped unless asked for:
///
///     SESSION_PAGE_TRANSCRIPT=<file> SESSION_PAGE_SECONDS=60 … -XCTest GroveAppKitTests.SessionPageMeasureTests
@MainActor
final class SessionPageMeasureTests: XCTestCase {
    func testWhatThePageCosts() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["SESSION_PAGE_TRANSCRIPT"], !path.isEmpty else {
            throw XCTSkip("set SESSION_PAGE_TRANSCRIPT to measure the session page")
        }
        let seconds = Double(environment["SESSION_PAGE_SECONDS"] ?? "") ?? 30
        let id = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let folder = HarnessFolder(root: try FixtureLite.tempDir("session-page-measure"))
        let live = LiveProcess(pid: 1, sessionId: id, cwd: "/", status: "busy", accountName: "work", startedAt: Date().addingTimeInterval(-3_600))

        let idle = Self.processor()
        try await Task.sleep(for: .seconds(10))
        print(String(format: "this process with nothing open: processor %.3f %%", (Self.processor() - idle) / 10 * 100))
        for round in ["first time", "again"] {
            let model = SessionPageModel(), began = Date(), before = Self.processor()
            // A claude service of its own: nothing is in its cache, as after Brow has started.
            let reader = SessionPageReader(id: id, cwd: nil, transcript: path, accounts: [], claude: ClaudeService(), folder: folder)
            let following = Task { await model.follow(id, reader: reader) { live } }
            var messages: Double?, saysCounting: Double?, known: Double?, numbers: Double?
            while numbers == nil, Date().timeIntervalSince(began) < 240 {
                try await Task.sleep(for: .milliseconds(2))
                let passed = Date().timeIntervalSince(began) * 1_000
                if messages == nil, model.page?.hasTranscript == true { messages = passed }
                if saysCounting == nil, case .counting? = model.page?.count { saysCounting = passed }
                if known == nil, model.page?.known != nil { known = passed }
                if model.page?.usage != nil { numbers = passed }
            }
            print(String(format: "%@: messages %.0f ms, counting said %.0f ms, all but the tokens %.0f ms, numbers %.0f ms, processor %.2f s", round,
                         messages ?? -1, saysCounting ?? -1, known ?? -1, numbers ?? -1, Self.processor() - before))
            print("exchanges \(model.exchanges.count), trusted \(model.page?.usage != nil), subagents \(model.page?.usage?.subagents.started ?? 0), working \(model.page?.usage?.subagents.working.count ?? 0)")

            var changes = 0
            var written: [Int] = []
            let watch = model.$page.dropFirst().sink { page in
                changes += 1
                if let now = page?.usage?.all.total.written, now != written.last { written.append(now) }
            }
            let open = Self.processor()
            try await Task.sleep(for: .seconds(seconds))
            print(String(format: "open for %.0f s: processor %.2f %%, published %d times, %d of them other tokens", seconds, (Self.processor() - open) / seconds * 100, changes, written.count))
            watch.cancel()
            following.cancel()
            await following.value
            let closed = Self.processor()
            try await Task.sleep(for: .seconds(10))
            print(String(format: "closed for 10 s: processor %.3f %%", (Self.processor() - closed) / 10 * 100))
        }
    }

    /// The processor time of this process, seconds.
    private static func processor() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }
}
