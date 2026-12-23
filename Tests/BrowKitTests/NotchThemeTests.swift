// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import SwiftUI
import XCTest
@testable import BrowKit

@MainActor
final class NotchThemeTests: XCTestCase {
    /// The greys the pages take without a word about it follow Increase Contrast.
    func testGreyTextAndLinesGetStrongerWithIncreaseContrast() {
        func alpha(_ color: Color) -> CGFloat { NSColor(color).usingColorSpace(.sRGB)?.alphaComponent ?? 0 }
        XCTAssertEqual(alpha(NotchTheme.White(0.58, increased: 0.80, isIncreased: { false })[nil]), 0.58, accuracy: 0.005)
        XCTAssertEqual(alpha(NotchTheme.White(0.58, increased: 0.80, isIncreased: { true })[nil]), 0.80, accuracy: 0.005)
        XCTAssertEqual(alpha(NotchTheme.White(0.58, increased: 0.80, isIncreased: { false })[true]), 0.80, accuracy: 0.005, "a view that knows says so itself")

        // On this Mac, whatever its setting is.
        let increased = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        for grey in [NotchTheme.secondary, NotchTheme.tertiary, NotchTheme.hairline, NotchTheme.card, NotchTheme.cardEdge, NotchTheme.track] {
            XCTAssertEqual(alpha(grey(nil)), alpha(grey(increased)), accuracy: 0.005)
            XCTAssertGreaterThan(alpha(grey(true)), alpha(grey(false)) + 0.03)
        }
    }
}
