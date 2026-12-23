// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Combine
import Foundation
import GroveAppKit

/// What the Agents section shows: what sessions tell each other, and the things they share.
/// Whoever reads the bus fills it; the views only look.
@MainActor
public final class AgentsModel: ObservableObject {
    /// Whether there is anything to show at all: sessions may write to each other. The section is
    /// in the switch exactly while this is true.
    @Published public var isOn = false
    /// How many messages wait for the user's word.
    @Published public var waiting = 0
    /// The things in use now, by name.
    @Published public var shared: [String] = []

    public init() {}

    var mark: NotchMark { NotchMark(needsYou: waiting, quiet: shared.count) }
}

/// Keeps the Agents section in the notch while there is something in it, and its number in the
/// switch.
@MainActor
public final class AgentsHost {
    public let model: AgentsModel
    private(set) lazy var section = AgentsSection(model: model)
    private var watch: AnyCancellable?

    public init(model: AgentsModel? = nil) { self.model = model ?? AgentsModel() }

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
        if notch.badges.agents != mark { notch.badges.agents = mark }
        if model.isOn { notch.sections.register(.agents, section) } else { notch.sections.unregister(.agents) }
    }
}
