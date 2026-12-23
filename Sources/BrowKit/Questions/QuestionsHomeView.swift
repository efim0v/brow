// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveAppKit
import GroveCore
import SwiftUI

/// Questions, home: what waits for the user, the sessions that stand still first.
struct QuestionsHomeView: View {
    let section: QuestionsSection
    @ObservedObject var model: QuestionsModel

    var body: some View {
        FadingScrollView(remembersPlace: true) {
            VStack(alignment: .leading, spacing: 6) {
                if model.open.isEmpty {
                    Text("Nothing waits for you.").font(.system(size: 13)).foregroundStyle(NotchTheme.secondary())
                }
                ForEach(model.open) { question in
                    Button { section.open(.question(question.id)) } label: {
                        Text(question.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12).frame(height: 36)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(NotchTheme.card()))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 10)
        }
    }
}
