// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest

/// What the panel and Settings take from one place, and never make for themselves.
final class OnePlaceTests: XCTestCase {
    /// What is written, what it does, and what to take.
    private let rules = [
        (" DateFormatter()", "made in a view's body or a tick it costs more than the drawing", "DateFormats"),
        ("NumberFormatter()", "the same", "SessionPageText.whole"),
        ("RelativeDateTimeFormatter()", "the same", "Formatting.age"),
        ("Color.accentColor", "the Mac's own colour, whatever the panel's tint", "the environment's groveAccent"),
        ("realpath(", "a folder spelled in two ways is two folders", "resolvedPath"),
        ("kern.bootsessionuuid", "there is a place for it", "AwakeTime.thisBoot"),
        ("+ Text(", "out of use since macOS 26", "one Text inside another, as Text.named"),
    ]

    func testTheSourcesTakeThemFromThere() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        var found: [String] = [], files = 0
        for module in ["BrowKit", "GroveAppKit"] {
            let walker = try XCTUnwrap(FileManager.default.enumerator(at: sources.appendingPathComponent(module), includingPropertiesForKeys: nil))
            for case let url as URL in walker where url.pathExtension == "swift" {
                files += 1
                let source = try String(contentsOf: url, encoding: .utf8)
                found += rules.filter { source.contains($0.0) }.map { "\(module)/\(url.lastPathComponent):\($0.0) (\($0.1)): take \($0.2)" }
            }
        }
        XCTAssertGreaterThan(files, 100, "the sources were found")
        XCTAssertEqual(found, [])
    }
}
