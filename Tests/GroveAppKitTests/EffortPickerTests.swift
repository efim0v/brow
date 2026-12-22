// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI
import XCTest
import GroveCore
@testable import GroveAppKit

@MainActor
final class EffortPickerTests: XCTestCase {
    private let catalog = ModelCatalog.builtIn

    func testTheModelsDefaultIsNamed() {
        XCTAssertEqual(EffortPicker.automatic(catalog.model("opus")), "(default: medium)")
        XCTAssertEqual(EffortPicker.automatic(catalog.model("claude-opus-4-7")), "(default: xhigh)")
        XCTAssertEqual(EffortPicker.automatic(nil), "(default)", "the account's own default, which Brow does not know")
    }

    /// The model's levels; every level for a model no list knows; a saved one in any case.
    func testTheLevelsAreTheModelsAndASavedOneStays() {
        let opus46 = catalog.model("claude-opus-4-6")
        XCTAssertEqual(EffortPicker.levels(opus46, saved: nil), ["low", "medium", "high", "max"])
        XCTAssertEqual(EffortPicker.levels(opus46, saved: "xhigh"), ["low", "medium", "high", "max", "xhigh"])
        XCTAssertEqual(EffortPicker.levels(nil, saved: "max"), ClaudeService.effortLevels)
    }

    /// Haiku 4.5 takes no effort. One saved before it was chosen is still in the config, so it
    /// is shown, with the picker that clears it.
    func testASavedLevelIsNotHiddenByAModelWithoutEfforts() {
        func size(_ effort: String?, model: String?) -> CGSize {
            NSHostingView(rootView: EffortPicker(effort: .constant(effort), model: model)).fittingSize
        }
        let picker = size(nil, model: "opus").height
        XCTAssertLessThan(size(nil, model: "claude-haiku-4-5").height, picker, "one line of text")
        XCTAssertEqual(size("max", model: "claude-haiku-4-5").height, picker)
        XCTAssertEqual(EffortPicker.levels(catalog.model("claude-haiku-4-5"), saved: "max"), ["max"])
    }
}
