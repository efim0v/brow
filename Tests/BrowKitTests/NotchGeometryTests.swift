// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import BrowKit

/// The fixture is the owner's MacBook Pro 14" (M1 Max) as `NSScreen` reports it:
/// frame 1512 × 982, `auxiliaryTopLeftArea` = (0, 950, 663.5, 32), `auxiliaryTopRightArea`
/// = (848.5, 950, 663.5, 32), `safeAreaInsets.top` = 32, menu bar 33 pt. The notch is
/// x 663.5…848.5 (185 pt wide) and **32** pt tall — one point shorter than the menu bar,
/// which is exactly why the menu-bar height must never stand in for it.
final class NotchGeometryTests: XCTestCase {
    private let notched = ScreenMetrics(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                        topLeftArea: CGRect(x: 0, y: 950, width: 663.5, height: 32),
                                        topRightArea: CGRect(x: 848.5, y: 950, width: 663.5, height: 32),
                                        menuBarHeight: 33,
                                        notchHeight: 32)
    private let plain = ScreenMetrics(frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                                      topLeftArea: nil, topRightArea: nil, menuBarHeight: 24, notchHeight: 0)

    // MARK: the black outline

    /// Readouts off: the black hides in the physical notch. Without a notch there is
    /// nothing to hide in, so nothing is drawn — no empty black pill at the top centre.
    func testWithTheReadoutsOffNothingIsDrawnWithoutANotch() {
        let pill = NotchGeometry.frames(for: plain, expandedHeight: 300)
        XCTAssertEqual(NotchRootView.outlineSize(frames: pill, expanded: false, showEars: false),
                       CGSize(width: NotchGeometry.pillWidth, height: 0))
        XCTAssertEqual(NotchRootView.outlineSize(frames: pill, expanded: false, showEars: true), pill.collapsed.size)
        XCTAssertEqual(NotchRootView.outlineSize(frames: pill, expanded: true, showEars: false), pill.expanded.size)

        let notch = NotchGeometry.frames(for: notched, expandedHeight: 300)
        XCTAssertEqual(NotchRootView.outlineSize(frames: notch, expanded: false, showEars: false),
                       CGSize(width: 185 + 2 * NotchGeometry.flare, height: 32))
        XCTAssertEqual(NotchRootView.outlineSize(frames: notch, expanded: false, showEars: true), notch.collapsed.size)
    }

    // MARK: beside

    func testBesideCollapsedIsTheNotchPlusTwoWingsPlusFlares() {
        let f = NotchGeometry.frames(for: notched, expandedHeight: 300, placement: .beside)
        XCTAssertTrue(f.hasNotch)
        XCTAssertEqual(f.placement, .beside)
        // 663.5 − 96 − 6 … 848.5 + 96 + 6, top flush, notch tall.
        XCTAssertEqual(f.collapsed, CGRect(x: 561.5, y: 950, width: 389, height: 32))
        XCTAssertEqual(f.collapsed.maxY, notched.frame.maxY)
        XCTAssertEqual(f.earWidth, NotchGeometry.wingWidth)
        XCTAssertEqual(f.flare, NotchGeometry.flare)
    }

    func testCollapsedHeightIsTheNotchNotTheMenuBar() {
        let f = NotchGeometry.frames(for: notched, expandedHeight: 300, placement: .beside)
        XCTAssertEqual(f.notchHeight, 32)
        XCTAssertEqual(f.collapsed.height, 32)
        XCTAssertNotEqual(f.collapsed.height, notched.menuBarHeight, "a 33 pt strip stands 1 pt proud of the notch")
    }

    func testBesideIsTheDefaultPlacement() {
        XCTAssertEqual(NotchGeometry.frames(for: notched, expandedHeight: 300).collapsed,
                       NotchGeometry.frames(for: notched, expandedHeight: 300, placement: .beside).collapsed)
    }

    // MARK: below

    func testBelowCollapsedIsNotchWidePlusFlaresAndTheStrip() {
        let f = NotchGeometry.frames(for: notched, expandedHeight: 300, placement: .below)
        XCTAssertEqual(f.placement, .below)
        // 663.5 − 6 … 848.5 + 6, notch height + the 22 pt ear strip.
        XCTAssertEqual(f.collapsed, CGRect(x: 657.5, y: 928, width: 197, height: 54))
        XCTAssertEqual(f.collapsed.height, f.notchHeight + NotchGeometry.belowStripHeight)
        XCTAssertEqual(f.collapsed.maxY, notched.frame.maxY, "still top flush")
        XCTAssertEqual(f.earWidth, 92.5, "the row splits the notch-wide strip in two")
    }

    // MARK: the notch height itself

    func testNotchHeightFallsBackToTheAuxiliaryAreaWhenThereIsNoSafeAreaInset() {
        let noInset = ScreenMetrics(frame: notched.frame, topLeftArea: notched.topLeftArea,
                                    topRightArea: notched.topRightArea, menuBarHeight: 33, notchHeight: 0)
        let f = NotchGeometry.frames(for: noInset, expandedHeight: 300)
        XCTAssertEqual(f.notchHeight, 32)
        XCTAssertEqual(f.collapsed.height, 32)
    }

    /// The `beside` collapsed height IS the notch height, so a degenerate report — a
    /// screen that hands back auxiliary areas but no safe-area inset and no area height —
    /// used to produce a zero-height, invisible window: the app looked like it had failed
    /// to launch, with nothing in the log to say otherwise. `NotchPanel.metrics()` has
    /// always floored the menu-bar height for the same reason; this is the other half.
    func testADegenerateNotchHeightFallsBackToTheMenuBarRatherThanVanishing() {
        let degenerate = ScreenMetrics(frame: notched.frame,
                                       topLeftArea: CGRect(x: 0, y: 982, width: 663.5, height: 0),
                                       topRightArea: CGRect(x: 848.5, y: 982, width: 663.5, height: 0),
                                       menuBarHeight: 33, notchHeight: 0)
        let f = NotchGeometry.frames(for: degenerate, expandedHeight: 300)
        XCTAssertEqual(f.notchHeight, 33, "wrong by one point beats invisible")
        XCTAssertEqual(f.collapsed.height, 33)
        XCTAssertEqual(f.contentTopInset, 41)
    }

    /// …and if even the menu bar is 0, a constant rather than nothing.
    func testAScreenWithNoHeightsAtAllStillGetsAVisibleStrip() {
        let nothing = ScreenMetrics(frame: notched.frame,
                                    topLeftArea: CGRect(x: 0, y: 982, width: 663.5, height: 0),
                                    topRightArea: CGRect(x: 848.5, y: 982, width: 663.5, height: 0),
                                    menuBarHeight: 0, notchHeight: 0)
        let f = NotchGeometry.frames(for: nothing, expandedHeight: 300)
        XCTAssertEqual(f.notchHeight, NotchGeometry.fallbackNotchHeight)
        XCTAssertGreaterThan(f.collapsed.height, 0)
    }

    // MARK: expanded

    func testExpandedIsCentredOnTheNotchFlushTopAndFlareWidened() {
        for placement in EarsPlacement.allCases {
            let f = NotchGeometry.frames(for: notched, expandedHeight: 300, placement: placement)
            XCTAssertEqual(f.expanded, CGRect(x: 520, y: 682, width: 472, height: 300), "\(placement)")
            XCTAssertEqual(f.expanded.midX, 756, "\(placement)")
            XCTAssertEqual(f.expanded.width, NotchGeometry.expandedWidth + 2 * NotchGeometry.flare, "\(placement)")
        }
    }

    /// Nothing may sit under the notch, so the panel's content starts below it.
    func testContentTopInsetClearsTheNotch() {
        let f = NotchGeometry.frames(for: notched, expandedHeight: 300)
        XCTAssertEqual(f.contentTopInset, 40)
        XCTAssertEqual(f.contentTopInset, f.notchHeight + 8)
    }

    // MARK: the pill (external display)

    func testPlainScreenUsesPill() {
        let f = NotchGeometry.frames(for: plain, expandedHeight: 300)
        XCTAssertFalse(f.hasNotch)
        XCTAssertEqual(f.collapsed.width, NotchGeometry.pillWidth)
        XCTAssertEqual(f.collapsed.height, NotchGeometry.pillHeight)
        XCTAssertEqual(f.collapsed.midX, 1280)
        XCTAssertEqual(f.collapsed.maxY, 1440)
        XCTAssertEqual(f.expanded.midX, 1280)
    }

    /// There is no notch to sit below, so the setting cannot reshape the pill: it stays
    /// the 180 × 24 pt rectangle with no flare and no inset to clear.
    func testPillIgnoresTheBelowPlacement() {
        let f = NotchGeometry.frames(for: plain, expandedHeight: 300, placement: .below)
        XCTAssertEqual(f.placement, .beside)
        XCTAssertEqual(f.flare, 0)
        XCTAssertEqual(f.notchHeight, 0)
        XCTAssertEqual(f.contentTopInset, 8)
        XCTAssertEqual(f.collapsed, NotchGeometry.frames(for: plain, expandedHeight: 300, placement: .beside).collapsed)
        XCTAssertEqual(f.expanded.width, NotchGeometry.expandedWidth)
    }

    /// The pill exists FOR external displays, and it was the one place the readouts
    /// were clipped: two fixed `earWidth` ears plus `EarsView`'s 10 pt horizontal
    /// padding needed 200 pt inside a 180 pt window, cutting ~10 pt off each edge —
    /// exactly where the two status dots sit. Fixed-width children cannot compress, so
    /// the padding has to come out of the ear width.
    func testPillEarsPlusPaddingFitInsideThePill() {
        let f = NotchGeometry.frames(for: plain, expandedHeight: 300)
        XCTAssertEqual(2 * f.earWidth + 2 * NotchGeometry.pillPadding, f.collapsed.width)
        XCTAssertEqual(f.earWidth, 80)
    }

    // MARK: clamping and multi-screen

    func testExpandedIsClampedInsideNarrowScreen() {
        let narrow = ScreenMetrics(frame: CGRect(x: 100, y: 0, width: 400, height: 800),
                                   topLeftArea: nil, topRightArea: nil, menuBarHeight: 24)
        let f = NotchGeometry.frames(for: narrow, expandedHeight: 300)
        XCTAssertGreaterThanOrEqual(f.expanded.minX, 100)
        XCTAssertLessThanOrEqual(f.expanded.maxX, 500)
    }

    // MARK: the open panel's width

    /// A page gets what it asks for on every screen Brow meets, the panel on the notch's axis
    /// and clear of the screen's edges; what the notch and its strip are does not depend on it.
    func testAPageGetsItsWidthOnEveryScreenAndTheNotchStaysWhereItIs() {
        for screen in PanelPagesTests.screens {
            let narrow = NotchGeometry.frames(for: screen, expandedHeight: 600)
            for content: CGFloat in [432, 560, 720] {
                let width = NotchGeometry.panelWidth(content: content, screen: screen)
                XCTAssertEqual(width, content + 28)
                let frames = NotchGeometry.frames(for: screen, expandedHeight: 600, expandedWidth: width)
                XCTAssertEqual(NotchShellLayout(frames: frames, showsSwitch: true, showEars: true).contentWidth, content)
                XCTAssertEqual(frames.expanded.midX, narrow.expanded.midX)
                XCTAssertEqual(frames.expanded.maxY, screen.frame.maxY)
                XCTAssertGreaterThanOrEqual(frames.expanded.minX, screen.frame.minX + NotchGeometry.sideMargin)
                XCTAssertLessThanOrEqual(frames.expanded.maxX, screen.frame.maxX - NotchGeometry.sideMargin)
                XCTAssertEqual(frames.collapsed, narrow.collapsed)
                XCTAssertEqual(frames.notch, narrow.notch)
            }
        }
    }

    /// Never narrower than Limits, and never wider than the screen allows on both sides of the
    /// notch — which is not always in its middle.
    func testThePanelsWidthIsBoundedByLimitsAndByTheScreen() {
        XCTAssertEqual(NotchGeometry.panelWidth(content: 100, screen: notched), NotchGeometry.expandedWidth)
        XCTAssertEqual(NotchGeometry.panelWidth(content: NotchGeometry.contentWidth, screen: notched), NotchGeometry.expandedWidth)
        XCTAssertEqual(NotchGeometry.panelWidth(content: 5_000, screen: notched), 1512 - 2 * 12 - 2 * NotchGeometry.flare)
        XCTAssertEqual(NotchGeometry.panelWidth(content: 5_000, screen: plain), 2560 - 2 * 12)
        let offCentre = ScreenMetrics(frame: CGRect(x: 0, y: 0, width: 1000, height: 700),
                                      topLeftArea: CGRect(x: 0, y: 668, width: 300, height: 32),
                                      topRightArea: CGRect(x: 500, y: 668, width: 500, height: 32),
                                      menuBarHeight: 33, notchHeight: 32)
        let width = NotchGeometry.panelWidth(content: 5_000, screen: offCentre)
        let frames = NotchGeometry.frames(for: offCentre, expandedHeight: 300, expandedWidth: width)
        XCTAssertEqual(frames.expanded.midX, 400)
        XCTAssertEqual(frames.expanded.minX, 12)
        XCTAssertEqual(NotchGeometry.panelWidth(content: 561.2, screen: notched), 590, "whole and even")
    }

    // MARK: the open panel's height

    /// The 14": 982 pt tall, the Dock taking the bottom 70. The panel stops 12 pt above it.
    func testTheHeightCapStopsAboveTheDock() {
        let screen = ScreenMetrics(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                   topLeftArea: nil, topRightArea: nil, menuBarHeight: 33,
                                   visibleFrame: CGRect(x: 0, y: 70, width: 1512, height: 879))
        XCTAssertEqual(NotchGeometry.heightCap(for: screen), 900)
        // A Dock on the side, or hidden: the screen's own bottom edge.
        let noDock = ScreenMetrics(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                   topLeftArea: nil, topRightArea: nil, menuBarHeight: 33,
                                   visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 949))
        XCTAssertEqual(NotchGeometry.heightCap(for: noDock), 970)
        // No visible frame reported: the whole screen.
        XCTAssertEqual(NotchGeometry.heightCap(for: notched), 970)
    }

    /// The content's own height, at least the floor, at most the cap.
    func testThePanelHeightIsTheContentsBetweenTheFloorAndTheCap() {
        let screen = ScreenMetrics(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                   topLeftArea: nil, topRightArea: nil, menuBarHeight: 33,
                                   visibleFrame: CGRect(x: 0, y: 70, width: 1512, height: 879))
        XCTAssertEqual(NotchGeometry.panelHeight(natural: 612.2, floor: nil, screen: screen), 613)
        XCTAssertEqual(NotchGeometry.panelHeight(natural: 400, floor: 480, screen: screen), 480)
        XCTAssertEqual(NotchGeometry.panelHeight(natural: 400, floor: nil, screen: screen), 400)
        XCTAssertEqual(NotchGeometry.panelHeight(natural: 1400, floor: 480, screen: screen), 900)
    }

    func testScreenOriginOffsetIsRespected() {
        let second = ScreenMetrics(frame: CGRect(x: 1512, y: 200, width: 1920, height: 1080),
                                   topLeftArea: nil, topRightArea: nil, menuBarHeight: 24)
        let f = NotchGeometry.frames(for: second, expandedHeight: 100)
        XCTAssertEqual(f.collapsed.maxY, 1280)
        XCTAssertEqual(f.collapsed.midX, 1512 + 960)
    }
}
