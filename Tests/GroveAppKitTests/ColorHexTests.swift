// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
import SwiftUI
@testable import GroveAppKit

final class ColorHexTests: XCTestCase {
    func testColorHexParsing() {
        XCTAssertNotNil(Color(hex: "#0A84FF"))
        XCTAssertNotNil(Color(hex: "0A84FF"))
        XCTAssertEqual(Color(hex: "#F00"), Color(.sRGB, red: 1, green: 0, blue: 0))   // shorthand
        XCTAssertNil(Color(hex: "nothex"))
        XCTAssertNil(Color(hex: "#12"))
    }
}
