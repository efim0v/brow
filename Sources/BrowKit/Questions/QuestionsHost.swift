// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Combine
import Foundation
import GroveAppKit
import GroveCore

/// What the Questions section shows, in the store's own words (`HarnessStore`, `WorkTrees`).
/// Whoever reads the store fills it; the views only look.
@MainActor
public final class QuestionsModel: ObservableObject {
    /// Whether there is anything to show at all: agents may ask, or a folder of theirs is
    /// connected. The section is in the switch exactly while this is true.
    @Published public var isOn = false
    /// The open questions of every session, in the order to answer them.
    @Published public var open: [Question] = []
    /// How many sessions stand still until a question is answered.
    @Published public var standing = 0
    /// The trees the canvas draws.
    @Published public var trees: [WorkTree] = []

    public init() {}

    var mark: NotchMark { NotchMark(needsYou: standing, quiet: open.count) }
}

/// Keeps the Questions section in the notch while there is something in it, and its number in
/// the switch.
@MainActor
public final class QuestionsHost {
    public let model: QuestionsModel
    private(set) lazy var section = QuestionsSection(model: model)
    private var watch: AnyCancellable?

    public init(model: QuestionsModel? = nil) { self.model = model ?? QuestionsModel() }

    public weak var notch: NotchPresenting? {
        didSet {
            section.notch = notch
            sync()
            // A turn later: the model publishes what is about to be set.
            watch = model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
                MainActor.assumeIsolated { self?.sync() }
            }
        }
    }

    func sync() {
        guard let notch else { return }
        let mark = model.isOn ? model.mark : NotchMark()
        if notch.badges.questions != mark { notch.badges.questions = mark }
        if model.isOn { notch.sections.register(.questions, section) } else { notch.sections.unregister(.questions) }
    }
}
