// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

enum Fixture {
    /// Unique directory under the system temporary directory, deleted when the test process ends.
    static func tempDir(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("brow-tests-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        Leftovers.add(url)
        return url
    }
}

/// The folders this run of the tests has made. They go when it ends: a full run would leave half a
/// gigabyte.
private enum Leftovers {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var folders: [URL] = []
    private static let atTheEnd: Void = { atexit { Leftovers.delete() } }()

    static func add(_ folder: URL) {
        _ = atTheEnd
        lock.withLock { folders.append(folder) }
    }

    private static func delete() {
        for folder in lock.withLock({ folders }) { try? FileManager.default.removeItem(at: folder) }
    }
}
