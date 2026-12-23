// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import SwiftUI
import XCTest
@testable import GroveAppKit

@MainActor
final class FadingRowTests: XCTestCase {
    /// Chips wider than their room go out towards its edge, and are whole before it.
    func testARowThatIsTooWideFadesAtItsEnd() throws {
        let row = FadingRow { Color.white.frame(width: 300, height: 10) }
            .frame(width: 100, height: 10).background(Color.black).environment(\.isSnapshotRender, true)
        let image = try XCTUnwrap(ImageRenderer(content: row).cgImage)
        XCTAssertEqual(image.width, 100)
        let pixels = NSBitmapImageRep(cgImage: image)
        func light(_ x: Int) -> CGFloat { pixels.colorAt(x: x, y: 5)?.usingColorSpace(.sRGB)?.brightnessComponent ?? -1 }
        XCTAssertGreaterThan(light(50), 0.98)
        XCTAssertLessThan(light(98), 0.35)
        XCTAssertGreaterThan(light(84), light(94))
    }
}
