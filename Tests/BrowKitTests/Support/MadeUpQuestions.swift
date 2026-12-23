// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
@testable import GroveCore
@testable import BrowKit

/// Invented questions of invented sessions, for the tests and the renders of the Questions
/// section and of the tree.
@MainActor
enum MadeUpQuestions {
    static let first = "q-video"

    static func model() -> QuestionsModel {
        let model = QuestionsModel()
        model.isOn = true
        model.open = [
            question(first, "Keep the 25 MB limit, or raise it for video?", session: "s-promo", topic: "media-upload",
                     options: ["Raise to 200 MB for video only", "Keep 25 MB, compress on the phone", "Raise it for everything"]),
            question("q-breaks", "What happens to an upload that breaks off?", session: "s-promo", topic: "media-upload",
                     options: ["It goes on where it stopped", "It starts again"]),
            question("q-address", "Keep the old address format?", session: nil, topic: "checkout-redesign",
                     options: ["Yes, for a year", "No"]),
        ]
        model.standing = 2
        return model
    }

    static func question(_ id: String, _ title: String, session: String?, topic: String, options: [String]) -> Question {
        var question = Question(id: id, kind: .choice, title: title, revision: "1")
        question.session = session
        question.topic = topic
        question.parts = [Question.Part(title: nil, options: options.enumerated().map { Question.Option(key: "\($0.offset + 1)", text: $0.element) },
                                        advice: nil)]
        return question
    }
}
