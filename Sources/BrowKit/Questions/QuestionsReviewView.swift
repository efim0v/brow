// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveAppKit
import SwiftUI

/// The recommendations of one project that can be accepted together.
struct QuestionsReviewView: View {
    let section: QuestionsSection
    @ObservedObject var model: QuestionsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScopeHeader(title: "Recommendations", onBack: { section.goBack() })
            Spacer(minLength: 0)
        }
    }
}
