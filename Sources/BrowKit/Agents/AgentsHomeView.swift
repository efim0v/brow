// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveAppKit
import SwiftUI

/// Agents, home: who has what and until when, and what the sessions tell each other.
struct AgentsHomeView: View {
    let section: AgentsSection
    @ObservedObject var model: AgentsModel

    var body: some View {
        FadingScrollView(remembersPlace: true) {
            VStack(alignment: .leading, spacing: 6) {
                SectionCaption(title: "SHARED")
                ForEach(model.shared, id: \.self) { name in
                    Button { section.open(.shared(name)) } label: {
                        Text(name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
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
