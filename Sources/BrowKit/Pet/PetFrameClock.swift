// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import Combine
import QuartzCore

/// When the pet layer draws: a display link from the notch window's hosting view, firing at the rate
/// `PetFramePolicy` asks for and not at all while it asks for none. Each firing bumps `ticks`, which only
/// the layer's frame view observes, so a tick poses and draws the pet and nothing else.
///
/// Not a `TimelineView`. An unpaused one makes the view hosting it run a whole display cycle (update,
/// constraints, layout, a Core Animation commit) at every refresh of the display, 120 times a second on
/// ProMotion, whatever its `minimumInterval`: only its content follows the interval. At 10 frames a
/// second 11 of every 12 of those cycles changed nothing on screen, and the pet cost six to ten times
/// its budget (`PetTuning.Budget.idleCPU`). A link at the pet's own rate wakes the main thread as often
/// as the pet moves.
@MainActor
final class PetFrameClock: ObservableObject {
    /// Bumped at every firing of the link.
    @Published private(set) var ticks = 0
    /// What the link runs at: `PetLayer.rate`.
    var rate: PetFrameRate = .paused {
        didSet { if rate != oldValue { apply() } }
    }
    /// The display link; nil until `attach(to:)`. For the tests.
    private(set) var link: CADisplayLink?

    init() {}

    /// Takes the frames from `view`'s display. The link follows the view's window from screen to screen
    /// and does not fire while the view is hidden or on no display.
    func attach(to view: NSView) {
        link?.invalidate()
        let link = view.displayLink(target: PetFrameClockTarget(self), selector: #selector(PetFrameClockTarget.fire(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        apply()
    }

    private func apply() {
        guard let link else { return }
        switch rate {
        case .paused:
            link.isPaused = true
        case .fps(let fps):
            // Exactly this rate, not a range the system may move within (`PetFrameRate.fps`).
            let f = Float(fps)
            link.preferredFrameRateRange = CAFrameRateRange(minimum: f, maximum: f, preferred: f)
            link.isPaused = false
        case .native:
            link.preferredFrameRateRange = .default
            link.isPaused = false
        }
    }

    fileprivate func fire() {
        ticks &+= 1
    }

    // A link keeps its target, and the run loop keeps the link, until it is invalidated.
    isolated deinit {
        link?.invalidate()
    }
}

/// The link's target, holding the clock weakly: a display link retains its target, and the clock holds the
/// link.
private final class PetFrameClockTarget: NSObject {
    weak var clock: PetFrameClock?

    init(_ clock: PetFrameClock) {
        self.clock = clock
    }

    @objc func fire(_ link: CADisplayLink) {
        // Added to the main run loop, so always on the main thread.
        MainActor.assumeIsolated { clock?.fire() }
    }
}
