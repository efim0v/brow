// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
@testable import BrowKit

/// Invented things that invented sessions share, for the tests and the renders of the Agents
/// section.
@MainActor
enum MadeUpAgents {
    static let first = "test-box"

    static func model() -> AgentsModel {
        let model = AgentsModel()
        model.isOn = true
        model.shared = [first, "staging", "mac-builds"]
        model.waiting = 1
        return model
    }
}
