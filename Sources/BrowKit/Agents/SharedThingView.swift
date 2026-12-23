// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveAppKit
import SwiftUI

/// One thing sessions share: who has it now, who is next, who had it before.
struct SharedThingView: View {
    let section: AgentsSection
    @ObservedObject var model: AgentsModel
    let name: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScopeHeader(title: name, onBack: { section.goBack() })
            Spacer(minLength: 0)
        }
    }
}
