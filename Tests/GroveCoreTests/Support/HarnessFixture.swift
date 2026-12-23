// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import XCTest
@testable import GroveCore

/// A folder of its own for one test's questions, and the clock they live by.
final class HarnessFixture {
    let root: URL
    let folder: HarnessFolder
    let start = Date(timeIntervalSince1970: 1_790_000_000)

    init() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("harness-\(UUID().uuidString)")
        folder = HarnessFolder(root: root.appendingPathComponent("state"))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func store() throws -> HarnessStore { try HarnessStore(folder: folder) }

    func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    static func choice(_ title: String = "Raise the size limit for video?", holds: Bool = false, minutes: Int? = nil,
                       options: [String] = ["200 MB for video only", "Keep 25 MB"], advice: Question.Advice? = .option("1"),
                       default action: NewQuestion.Default? = nil) -> NewQuestion {
        NewQuestion(title: title, why: "A clip is about 90 MB.",
                    parts: [.init(options: options.enumerated().map { .init(key: "\($0.offset + 1)", text: $0.element) }, advice: advice)],
                    holds: holds, minutes: minutes, withoutAnswer: action)
    }

    /// The `brow` built next to this test bundle.
    static func tool() throws -> URL {
        let tool = Bundle(for: HarnessFixture.self).bundleURL.deletingLastPathComponent().appendingPathComponent("brow")
        guard FileManager.default.isExecutableFile(atPath: tool.path) else {
            throw NSError(domain: "HarnessFixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(tool.path) is not built"])
        }
        return tool
    }

    /// Starts `brow` on this fixture's store.
    func launch(_ arguments: [String], input: String? = nil) throws -> (process: Process, output: Pipe) {
        let process = Process()
        process.executableURL = try Self.tool()
        process.arguments = arguments
        // Nothing of the session this test may run in: Foundation asks for the home folder by
        // the second name.
        process.environment = ["BROW_STATE_DIR": folder.root.path, "HOME": root.path, "CFFIXED_USER_HOME": root.path, "PATH": "/usr/bin:/bin"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        if let input {
            let pipe = Pipe()
            process.standardInput = pipe
            try process.run()
            pipe.fileHandleForWriting.write(Data(input.utf8))
            try pipe.fileHandleForWriting.close()
        } else {
            process.standardInput = FileHandle.nullDevice
            try process.run()
        }
        return (process, output)
    }

    func run(_ arguments: [String], input: String? = nil) throws -> (status: Int32, output: String) {
        let (process, output) = try launch(arguments, input: input)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

func jsonObject(_ text: String) throws -> [String: Any] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], text)
}
