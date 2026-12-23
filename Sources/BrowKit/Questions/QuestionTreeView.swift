// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveAppKit
import GroveCore
import SwiftUI

/// The question tree on its canvas. It has the stage (`NotchSection.wantsStage`): its size is the
/// stage's from the first frame, the panel's black uncovers it.
struct QuestionTreeView: View {
    let section: QuestionsSection
    @ObservedObject var model: QuestionsModel
    /// The question or the branch to move to; nil: it stays where it was left.
    let at: String?

    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(NotchTheme.card())
            .overlay {
                Text(model.trees.isEmpty ? "No tree yet." : "\(model.trees.flatMap(\.items).count) pieces of work")
                    .font(.system(size: 13)).foregroundStyle(NotchTheme.secondary())
            }
            .onChange(of: at, initial: true) { section.arrived() }
    }
}

/// The tree's own controls, in the switch row: filters, search, the way back.
struct QuestionTreeControls: View {
    let section: QuestionsSection
    @ObservedObject var model: QuestionsModel

    var body: some View {
        Button { section.goBack() } label: { NotchIconLabel(symbol: "arrow.down.right.and.arrow.up.left") }
            .buttonStyle(.plain)
            .help("Back (esc)")
            .accessibilityLabel("Back")
    }
}
