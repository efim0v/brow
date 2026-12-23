// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import SwiftUI
import XCTest
@testable import BrowKit

@MainActor
final class NotchThemeTests: XCTestCase {
    /// The greys the pages take without a word about it follow Increase Contrast.
    func testGreyTextAndLinesGetStrongerWithIncreaseContrast() throws {
        let greys: [(String, Color)] = [("secondary", NotchTheme.secondary()), ("tertiary", NotchTheme.tertiary()), ("hairline", NotchTheme.hairline()),
                                        ("card", NotchTheme.card()), ("cardEdge", NotchTheme.cardEdge()), ("track", NotchTheme.track())]
        func alpha(_ color: Color, _ appearance: NSAppearance.Name) throws -> CGFloat {
            var alpha: CGFloat = 0
            try XCTUnwrap(NSAppearance(named: appearance)).performAsCurrentDrawingAppearance {
                alpha = NSColor(color).usingColorSpace(.sRGB)?.alphaComponent ?? 0
            }
            return alpha
        }
        for (name, grey) in greys {
            XCTAssertGreaterThan(try alpha(grey, .accessibilityHighContrastDarkAqua), try alpha(grey, .darkAqua) + 0.03, name)
        }
        XCTAssertEqual(try alpha(NotchTheme.secondary(), .darkAqua), 0.58, accuracy: 0.005)
        XCTAssertEqual(try alpha(NotchTheme.secondary(true), .darkAqua), 0.80, accuracy: 0.005, "a view that knows says so itself")
    }
}
