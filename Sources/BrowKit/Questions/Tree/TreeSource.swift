// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveCore

/// From what Brow knows to what the tree is made of. Used on the questions' own queue.
extension QuestionTree.Parts {
    init(_ state: QuestionsState, facts: [String: SessionFacts], around: QuestionSurroundings) {
        self = state.parts(sessions: state.inTree.sorted().compactMap { facts[$0] }.map { QuestionTree.Session($0, around: around) },
                           projects: around.projects.map { QuestionTree.Project(name: $0.value, folder: $0.key) }.sorted { $0.folder < $1.folder })
    }
}

extension QuestionTree.Session {
    init(_ facts: SessionFacts, around: QuestionSurroundings) {
        let works = facts.standing.works
        self.init(id: facts.id, name: facts.name, folder: facts.cwd,
                  // Its subagents go on while it is idle: then it works, for whoever waits for it.
                  state: works ? .working : facts.state,
                  color: facts.configDir.flatMap { around.colors[AccountQueue.key($0)] },
                  doing: facts.waitingFor ?? (works ? facts.prompt : facts.reply),
                  fullUntil: facts.standing.fullUntil)
    }
}
