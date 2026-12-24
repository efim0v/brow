// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveAppKit
import GroveCore
import SwiftUI

/// The question tree on its canvas. It has the stage (`NotchSection.wantsStage`): its size is the
/// stage's from the first frame, the panel's black uncovers it. The section fills the canvas while
/// its tab is in view (`QuestionsSection.visibilityChanged`).
struct QuestionTreeView: View {
    let section: QuestionsSection
    @ObservedObject var model: QuestionsModel
    /// The question or the branch to move to; nil: it stays where it was left.
    let at: String?

    private var canvas: TreeCanvasModel { section.canvas }

    var body: some View {
        TreePage(model: canvas, problem: model.problem, close: section.goBack, change: section.change) { question in
            AnswerForm(model: section.form(for: question), later: question.state == .open ? section.later(question) : [])
                .onChange(of: question.id, initial: true) { _, id in model.forget(id) }
        } strip: {
            QuestionTroubles(model: model) { section.lookAgain($0) }
            LeavingStrip(model: model) { section.cameBack($0) }
        }
        .onAppear { [weak section] in
            canvas.onSession = { [weak section] in section?.open(.session($0)) }
            section?.takesKeys(on: .tree(at: nil), { [weak section] key in
                guard let section else { return false }
                return section.canvas.press(key, form: section.canvas.question.map(section.form(for:)))
            }, escape: canvas.escape)
        }
        .onChange(of: at, initial: true) { _, now in
            if let now { canvas.go(to: now) }
            section.arrived()
        }
    }
}
