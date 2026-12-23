// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveAppKit
import GroveCore
import SwiftUI

/// One question: what it asks, the answers to choose from, and the session that waits for it.
struct QuestionCardView: View {
    let section: QuestionsSection
    @ObservedObject var model: QuestionsModel
    let id: String

    var body: some View {
        let question = model.open.first { $0.id == id }
        VStack(alignment: .leading, spacing: 0) {
            ScopeHeader(title: question?.title ?? "This question is not open any more.", subtitle: question?.topic,
                        onBack: { section.goBack() }) {
                if let session = question?.session {
                    Button("Session") { section.open(.session(session)) }
                        .buttonStyle(.plain).font(.system(size: 11.5))
                        .foregroundStyle(NotchTheme.secondary())
                }
            }
            Spacer(minLength: 0)
        }
    }
}
