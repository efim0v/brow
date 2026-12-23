// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import SwiftUI
import XCTest
import GroveCore
@testable import GroveAppKit

/// The model picker keeps to the room a row of the panel has for it, whatever id was typed.
@MainActor
final class ModelPickerWidthTests: XCTestCase {
    private let longID = "acme-gateway/claude-opus-5-6-long-context-for-the-payments-monorepo"

    private func width(_ picker: ModelPicker, offered: CGFloat) -> CGFloat {
        _ = NSApplication.shared
        return NSHostingController(rootView: picker).sizeThatFits(in: CGSize(width: offered, height: 400)).width
    }

    func testALongIDDoesNotWidenThePicker() {
        XCTAssertLessThanOrEqual(width(ModelPicker(model: .constant(longID), accounts: []), offered: 260), CappedPicker<Int, Text>.maxWidth)
    }

    /// Beside the picker where there is room, under it where there is none.
    func testTheFieldForAnIDStaysInTheRoom() {
        let picker = ModelPicker(model: .constant(longID), accounts: []).typingAnID()
        XCTAssertLessThanOrEqual(width(picker, offered: 260), 260)
        XCTAssertGreaterThan(width(picker, offered: 600), 260)
    }
}
