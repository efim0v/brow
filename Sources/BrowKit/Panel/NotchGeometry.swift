// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// The subset of NSScreen the geometry needs, so the math is testable without a display.
public struct ScreenMetrics: Sendable, Equatable {
    public let frame: CGRect
    public let topLeftArea: CGRect?
    public let topRightArea: CGRect?
    public let menuBarHeight: CGFloat
    /// `NSScreen.safeAreaInsets.top`. 0 when the OS reports none, in which case the
    /// geometry falls back to the auxiliary area's height. Never the menu-bar height:
    /// on the 14" the notch is 32 pt where the menu bar is 33, and that one point is
    /// what made the collapsed strip stand proud of the notch.
    public let notchHeight: CGFloat
    /// `NSScreen.visibleFrame`: the screen without the menu bar and the Dock. nil: the
    /// whole frame (a test, or an OS that reports none). The open panel stops above its
    /// bottom edge, so the Dock never covers the panel's footer.
    public let visibleFrame: CGRect?

    public init(frame: CGRect, topLeftArea: CGRect?, topRightArea: CGRect?,
                menuBarHeight: CGFloat, notchHeight: CGFloat = 0, visibleFrame: CGRect? = nil) {
        self.frame = frame
        self.topLeftArea = topLeftArea
        self.topRightArea = topRightArea
        self.menuBarHeight = menuBarHeight
        self.notchHeight = notchHeight
        self.visibleFrame = visibleFrame
    }
}

public struct NotchFrames: Sendable, Equatable {
    public let collapsed: CGRect
    public let expanded: CGRect
    public let hasNotch: Bool
    public let earWidth: CGFloat
    /// Where the ears sit. Always `.beside` when there is no notch to sit below.
    public let placement: EarsPlacement
    /// The resolved notch height, 0 without a notch.
    public let notchHeight: CGFloat
    /// How far the expanded panel's content starts below the frame's top edge, so
    /// nothing is hidden under the notch.
    public let contentTopInset: CGFloat
    /// How much of each side of the frame `NotchShape`'s concave flares occupy; 0 for
    /// the pill, which is drawn square.
    public let flare: CGFloat
    /// The physical notch itself, in screen coordinates; nil without one. The hover
    /// hot-rect when the readouts are hidden, and the size the outline shrinks to.
    public let notch: CGRect?

    public init(collapsed: CGRect, expanded: CGRect, hasNotch: Bool, earWidth: CGFloat,
                placement: EarsPlacement, notchHeight: CGFloat, contentTopInset: CGFloat,
                flare: CGFloat, notch: CGRect? = nil) {
        self.collapsed = collapsed
        self.expanded = expanded
        self.hasNotch = hasNotch
        self.earWidth = earWidth
        self.placement = placement
        self.notchHeight = notchHeight
        self.contentTopInset = contentTopInset
        self.flare = flare
        self.notch = notch
    }
}

/// Pure frame math (Cocoa coordinates: origin bottom-left, y grows upward).
public enum NotchGeometry {
    /// The open panel's width on Limits and on every page that asks for no more
    /// (`NotchSection.preferredContentWidth`), and the least it is on any screen that has it.
    public static let expandedWidth: CGFloat = 460
    /// What `expandedWidth` leaves the content: 432.
    public static let contentWidth: CGFloat = expandedWidth - 2 * NotchShellLayout.side
    public static let pillWidth: CGFloat = 180
    public static let pillHeight: CGFloat = 24
    /// Each of the two wings the `beside` ears sit in.
    public static let wingWidth: CGFloat = 96
    /// The strip under the notch the `below` ears sit in.
    public static let belowStripHeight: CGFloat = 22
    /// `NotchShape`'s tuning knobs, in one place. Every notched frame is widened by
    /// `flare` on each side so the concave flares have room to be drawn; the visible
    /// black still starts at the notch/wing edge.
    public static let flare: CGFloat = 6
    /// 14, the value boring.notch settled on against the physical bezel (its
    /// `NotchShape` defaults: top 6, bottom 14).
    public static let collapsedBottomRadius: CGFloat = 14
    /// The open panel's continuous (squircle) corner. Larger than the strip's: a
    /// continuous corner of radius r starts turning about 1.5 r from the corner, so 24
    /// reads as one soft curve at the panel's size, where 18 read as a plain radius.
    public static let expandedBottomRadius: CGFloat = 24
    /// `EarsView` insets the pill by this much on each side (there is no notch to
    /// fill), so the two ears have `pillWidth - 2 * pillPadding` between them. Taking
    /// `pillWidth / 2` per ear asked for 200 pt inside a 180 pt window and clipped
    /// ~10 pt off each edge — exactly where the two status dots sit.
    public static let pillPadding: CGFloat = 10
    /// Last-resort notch height, for a screen that reports auxiliary areas but neither a
    /// safe-area inset, nor an area height, nor a menu bar. Same number `NotchPanel`
    /// floors the menu bar at.
    public static let fallbackNotchHeight: CGFloat = 24
    /// Breathing room between the notch and the first row of the expanded panel.
    private static let contentGap: CGFloat = 8
    /// One log line per process for the degenerate-screen fallback: `frames(for:)` runs
    /// on every render (every hover), and an error repeated at that rate is noise, not a
    /// signal.
    private static let degenerateReport = OneShot()

    /// `expandedWidth`: the open panel's width, the flares not counted: `panelWidth` for the
    /// page in front. The panel stays centred on the notch, whatever its width.
    public static func frames(for screen: ScreenMetrics, expandedHeight: CGFloat,
                              placement: EarsPlacement = .beside,
                              expandedWidth: CGFloat = NotchGeometry.expandedWidth) -> NotchFrames {
        let top = screen.frame.maxY
        if let left = screen.topLeftArea, let right = screen.topRightArea {
            let notchMinX = left.maxX, notchMaxX = right.minX
            let notchWidth = notchMaxX - notchMinX
            // Floored, like `NotchPanel.metrics()` floors the menu bar: the `beside`
            // collapsed height IS the notch height, so a screen that reports auxiliary
            // areas of height 0 (and no safe-area inset) gave a zero-height — invisible —
            // collapsed window. "The app did not launch" with nothing in the log to say
            // why is a far worse answer than a height that is wrong by a point.
            let reported = screen.notchHeight > 0 ? screen.notchHeight : max(left.height, right.height)
            let notchHeight = reported > 0
                ? reported
                : (screen.menuBarHeight > 0 ? screen.menuBarHeight : fallbackNotchHeight)
            if reported <= 0, Self.degenerateReport.fire() {
                BrowLog.panel.error("""
                    screen reports no notch height and auxiliary areas of height \
                    \(max(left.height, right.height), privacy: .public); \
                    falling back to \(notchHeight, privacy: .public) pt
                    """)
            }
            let collapsed: CGRect
            let earWidth: CGFloat
            switch placement {
            case .beside:
                // The notch plus a 96 pt wing on each side; the middle is left empty.
                collapsed = CGRect(x: notchMinX - wingWidth - flare, y: top - notchHeight,
                                   width: notchWidth + 2 * wingWidth + 2 * flare, height: notchHeight)
                earWidth = wingWidth
            case .below:
                // Exactly the notch's width, carrying the ear strip under it.
                collapsed = CGRect(x: notchMinX - flare, y: top - notchHeight - belowStripHeight,
                                   width: notchWidth + 2 * flare, height: notchHeight + belowStripHeight)
                earWidth = notchWidth / 2
            }
            let width = expandedWidth + 2 * flare
            let expanded = clamp(CGRect(x: (notchMinX + notchMaxX) / 2 - width / 2, y: top - expandedHeight,
                                        width: width, height: expandedHeight), in: screen.frame)
            return NotchFrames(collapsed: collapsed, expanded: expanded, hasNotch: true, earWidth: earWidth,
                               placement: placement, notchHeight: notchHeight,
                               contentTopInset: notchHeight + contentGap, flare: flare,
                               notch: CGRect(x: notchMinX, y: top - notchHeight, width: notchWidth, height: notchHeight))
        }
        // No notch: the pill, unchanged and square — `below` has nothing to sit below.
        let midX = screen.frame.midX
        let collapsed = CGRect(x: midX - pillWidth / 2, y: top - pillHeight, width: pillWidth, height: pillHeight)
        let expanded = clamp(CGRect(x: midX - expandedWidth / 2, y: top - expandedHeight,
                                    width: expandedWidth, height: expandedHeight), in: screen.frame)
        return NotchFrames(collapsed: collapsed, expanded: expanded, hasNotch: false,
                           earWidth: (pillWidth - 2 * pillPadding) / 2,
                           placement: .beside, notchHeight: 0, contentTopInset: contentGap, flare: 0)
    }

    // MARK: - The open panel's width

    /// How far from the screen's side edges the open panel stops.
    public static let sideMargin: CGFloat = 12

    /// The open panel's width (the flares not counted) for a page that wants `content` points:
    /// at least `expandedWidth`, and at most the room there is on both sides of the notch, so
    /// the panel never leaves the notch's axis to fit. Whole and even, so half of it is whole
    /// and the notch keeps its pixels at every width.
    public static func panelWidth(content: CGFloat, screen: ScreenMetrics) -> CGFloat {
        let axis = Self.axis(of: screen)
        let flares: CGFloat = screen.topLeftArea != nil && screen.topRightArea != nil ? 2 * flare : 0
        let side = min(axis - screen.frame.minX, screen.frame.maxX - axis) - sideMargin
        let room = 2 * (side - flares / 2).rounded(.down)
        let wanted = 2 * ((content + 2 * NotchShellLayout.side) / 2).rounded(.up)
        return max(expandedWidth, min(wanted, room))
    }

    // MARK: - The stage

    /// How far from the screen's side edges, or from a Dock at the side, a page that takes the
    /// stage stops.
    public static let stageMargin: CGFloat = 24

    /// The open panel for a page that wants nearly the whole screen: from the top edge down to
    /// `heightCap`, `stageMargin` from both sides, still centred on the notch. The visible black:
    /// the flares lie outside it, as at every width. Never smaller than the panel is anyway.
    public static func stage(on screen: ScreenMetrics) -> CGSize {
        let visible = screen.visibleFrame ?? screen.frame
        let axis = Self.axis(of: screen)
        let side = min(axis - visible.minX, visible.maxX - axis) - stageMargin
        return CGSize(width: max(expandedWidth, 2 * side.rounded(.down)), height: heightCap(for: screen))
    }

    /// Where the notch is, or would be: the middle of everything the panel draws.
    static func axis(of screen: ScreenMetrics) -> CGFloat {
        guard let left = screen.topLeftArea, let right = screen.topRightArea else { return screen.frame.midX }
        return (left.maxX + right.minX) / 2
    }

    // MARK: - The open panel's height

    /// How far above the visible frame's bottom edge (the Dock, or the screen's edge) the
    /// open panel stops.
    public static let bottomMargin: CGFloat = 12
    /// The open panel is at least this tall while it has sections (Workspaces is on): the
    /// Projects section needs room even when Limits shows one account and no calendar.
    public static let sectionsFloor: CGFloat = 480

    /// The tallest the open panel may be on `screen`: from the screen's top edge down to
    /// `bottomMargin` above the visible frame's bottom edge.
    public static func heightCap(for screen: ScreenMetrics) -> CGFloat {
        let bottom = (screen.visibleFrame ?? screen.frame).minY
        return max(120, screen.frame.maxY - bottom - bottomMargin)
    }

    /// The open panel's height: the Limits section's own laid-out height, at least `floor`
    /// (nil: none) and at most what the screen has (`heightCap`). Every section shares it,
    /// so switching sections never moves the outline.
    public static func panelHeight(natural: CGFloat, floor: CGFloat?, screen: ScreenMetrics) -> CGFloat {
        let cap = heightCap(for: screen)
        return min(max(natural.rounded(.up), floor ?? 0), cap)
    }

    private static func clamp(_ rect: CGRect, in bounds: CGRect) -> CGRect {
        var r = rect
        r.size.width = min(r.width, bounds.width)
        if r.minX < bounds.minX { r.origin.x = bounds.minX }
        if r.maxX > bounds.maxX { r.origin.x = bounds.maxX - r.width }
        return r
    }
}
