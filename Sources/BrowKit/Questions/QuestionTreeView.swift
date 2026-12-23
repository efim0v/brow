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

    private var canvas: TreeCanvasModel { section.canvas }

    var body: some View {
        TreePage(model: canvas, close: section.goBack) { question in
            AnswerForm(model: AnswerFormModel(question: question))
        } strip: { EmptyView() }
        .onAppear {
            canvas.onSession = { [weak section] in section?.open(.session($0)) }
            canvas.load(parts)
            if let at { canvas.go(to: at) }
            section.takesKeys(on: .tree(at: at), canvas.press, escape: canvas.escape)
        }
        .onChange(of: at) { _, now in
            if let now { canvas.go(to: now) }
            section.takesKeys(on: .tree(at: now), canvas.press, escape: canvas.escape)
        }
        .onChange(of: parts) { _, now in canvas.load(now) }
    }

    private var parts: QuestionTree.Parts { QuestionTree.Parts(trees: model.trees, questions: model.open) }
}

/// The tree's own controls stand above its canvas (`TreePage`), where they have the whole width.
struct QuestionTreeControls: View {
    let section: QuestionsSection
    @ObservedObject var model: QuestionsModel

    var body: some View { EmptyView() }
}
