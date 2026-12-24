// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import SwiftUI

// What changes by itself in the open panel, without the app waking for each frame of it. An
// `.animation` schedule that is not paused runs the window's whole display cycle at every refresh
// of the display, 120 a second on a ProMotion MacBook, however long its interval is.

/// Every so many seconds while the screens are showing, and never otherwise: ages, mostly.
public struct WhileShowing: TimelineSchedule {
    let interval: TimeInterval
    let isShowing: Bool

    public init(every interval: TimeInterval, _ isShowing: Bool) {
        self.interval = interval
        self.isShowing = isShowing
    }

    public func entries(from start: Date, mode: Mode) -> UnfoldFirstSequence<Date> {
        let (interval, isShowing) = (interval, isShowing)
        return sequence(first: start) { isShowing ? $0.addingTimeInterval(interval) : nil }
    }
}

extension ContentTransition {
    /// For a number or a line that says something else now. Not `.numericText`: each frame of it
    /// draws every digit in a size of its own, and CoreGraphics keeps the picture of each one for
    /// as long as the app runs. One line that has changed thirty times has taken 300 MB (macOS 27.2).
    public static let changes = ContentTransition.interpolate
}

/// Three quarters of a circle, turning once every 1.6 s. Core Animation turns it, not the app.
struct TurningArc: NSViewRepresentable {
    let color: Color
    let isTurning: Bool

    func makeNSView(context: Context) -> TurningArcView { TurningArcView() }

    func updateNSView(_ view: TurningArcView, context: Context) {
        view.color = NSColor(color)
        view.isTurning = isTurning
    }
}

final class TurningArcView: NSView {
    static let period: TimeInterval = 1.6
    let arc = CAShapeLayer()

    var color = NSColor.white { didSet { if color != oldValue { arc.strokeColor = color.cgColor } } }
    var isTurning = false { didSet { if isTurning != oldValue { sync() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        arc.fillColor = nil
        arc.strokeColor = color.cgColor
        arc.lineWidth = 1.8
        arc.lineCap = .round
        layer?.addSublayer(arc)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("made in code only") }

    override func layout() {
        super.layout()
        guard arc.frame != bounds || arc.path == nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arc.frame = bounds
        let path = CGMutablePath()
        // Clockwise from the top.
        path.addArc(center: CGPoint(x: bounds.midX, y: bounds.midY), radius: min(bounds.width, bounds.height) / 2,
                    startAngle: .pi / 2, endAngle: -.pi, clockwise: true)
        arc.path = path
        CATransaction.commit()
    }

    /// A layer that has left its window comes back without its animation.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        sync()
    }

    private func sync() {
        guard isTurning, window != nil else { return arc.removeAnimation(forKey: "turn") }
        guard arc.animation(forKey: "turn") == nil else { return }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = -2 * Double.pi
        turn.duration = Self.period
        turn.repeatCount = .infinity
        turn.isRemovedOnCompletion = false
        // All arcs stand at the same angle, whenever each of them began.
        turn.timeOffset = CACurrentMediaTime().truncatingRemainder(dividingBy: Self.period)
        // A 12 pt arc looks no smoother at 120.
        turn.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 60, preferred: 30)
        arc.add(turn, forKey: "turn")
    }
}
