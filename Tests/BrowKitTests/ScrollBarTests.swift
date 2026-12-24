// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import SwiftUI
import XCTest
@testable import GroveAppKit
import GroveCore
@testable import BrowKit

/// Every scrolling page of the open notch in a real window, off every screen, where its
/// `ScrollView` is AppKit's own — with the scroll bars of a Mac that has a trackpad, and with
/// the wide ones of one that has a mouse or "always show scroll bars". Neither lies on the
/// page, and neither takes any of its width. Drawn from made-up data (`SessionsWorld`): the
/// section's refresh is called off before it starts, and no command is run.
///
/// With `SCROLL_RENDERS_DIR` set, each page is also written there as a picture.
@MainActor
final class ScrollBarTests: XCTestCase {
    private let now = MadeUpLimits.morning()
    private var kept: [Any] = []
    private var worlds: [SessionsWorld] = []

    private struct Page {
        let name: String
        var tab = NotchTab.projects
        var prepare: (SessionsWorld) -> Void = { _ in }
    }

    private var pages: [Page] {
        func project(_ tab: MainTab) -> (SessionsWorld) -> Void {
            { world in
                world.state.route = .project(world.shopID)
                world.state.selectedTab = tab
            }
        }
        return [
            Page(name: "limits", tab: .limits),
            Page(name: "projects"),
            Page(name: "project", prepare: project(.workspaces)),
            Page(name: "graph", prepare: project(.graph)),
            Page(name: "stats", prepare: project(.stats)),
            Page(name: "other-folders") { $0.state.route = .otherSessions },
            Page(name: "new-workspace") { $0.state.route = .createWorkspace($0.shopID) },
            Page(name: "project-settings") { $0.state.route = .projectSettings($0.shopID) },
            Page(name: "stats-settings") { $0.state.route = .statsSettings($0.shopID) },
            Page(name: "launch") { world in
                guard let row = world.state.recentSessionsByProject[world.shopID]?.first else { return }
                world.state.beginResume(row)
            },
        ]
    }

    func testNoScrollBarLiesOnAPageOrNarrowsIt() throws {
        _ = NSApplication.shared
        let pages = try pages.map { (name: $0.name, panel: try open($0)) }
        var widths: [String: [CGFloat]] = [:]
        for (style, name) in [(NSScroller.Style.overlay, "trackpad"), (.legacy, "mouse")] {
            prefer(style)
            XCTAssertEqual(NSScroller.preferredScrollerStyle, style)
            // All the pages at once: they settle and scroll together.
            let windows = pages.map { window(of: $0.panel) }
            defer { for window in windows { window.close() } }
            scroll(windows)
            for (page, window) in zip(pages, windows) {
                let scrolls = Self.scrollViews(in: window.contentView!).filter { $0.frame.height > 60 }
                XCTAssertFalse(scrolls.isEmpty, "\(page.name): no scroll view")
                XCTAssertTrue(scrolls.contains { ($0.documentView?.frame.height ?? 0) > $0.frame.height + 1 },
                              "\(page.name): nothing to scroll")
                for scroll in scrolls {
                    let bar = scroll.verticalScroller
                    let shows = scroll.hasVerticalScroller && bar?.isHidden == false && (bar?.frame.width ?? 0) > 0
                    XCTAssertFalse(shows, "\(page.name), \(name): a scroll bar on the page")
                    XCTAssertEqual(scroll.contentView.frame.width, scroll.frame.width, "\(page.name), \(name): narrowed")
                }
                widths[page.name, default: []].append(scrolls.first?.documentView?.frame.width ?? 0)
                try write(window, name: "\(page.name)-\(name)")
            }
        }
        XCTAssertEqual(widths.count, pages.count)
        for (page, widths) in widths { XCTAssertEqual(widths.first, widths.last, "\(page): as wide with either") }
    }

    override func tearDown() async throws {
        if let ownStyle { method_setImplementation(Self.preferredStyle, ownStyle) }
        ownStyle = nil
    }

    /// The bars of such a Mac, before a page is laid out: SwiftUI gives a page the width they
    /// leave. AppKit reads the setting once in a process, so its answer is replaced.
    private func prefer(_ style: NSScroller.Style) {
        let answer: @convention(block) (AnyObject) -> Int = { _ in style.rawValue }
        let previous = method_setImplementation(Self.preferredStyle, imp_implementationWithBlock(answer))
        if ownStyle == nil { ownStyle = previous }
    }

    private var ownStyle: IMP?
    private static let preferredStyle = class_getClassMethod(NSScroller.self,
                                                             #selector(getter: NSScroller.preferredScrollerStyle))!

    private func open(_ page: Page) throws -> NotchPanelController {
        // Five accounts and seven more projects: more than any page has room for.
        let world = try SessionsWorld.make(now: now, SessionsWorld.Options(many: true, accounts: 6))
        world.state.cmuxOverride = CmuxService(runner: NoCommands(), cmuxPath: "/nowhere/cmux")
        world.state.liveReadShown = .max        // the made-up sessions stay: what really runs is not shown
        page.prepare(world)
        let notch = try NotchRender.open(store: world.store, clock: PanelClock(now: { [now] in now }), tab: page.tab,
                                         screen: Self.lowScreen, host: world.host, ownWindow: false)
        notch.controller.sections.section(.projects)?.visibilityChanged(false)
        kept += [world.host, notch.controller]
        worlds.append(world)
        return notch.controller
    }

    /// The panel drawn anew: a page finds out as it is laid out what bars this Mac has.
    private func window(of panel: NotchPanelController) -> NSWindow {
        panel.model.scrolls.clear()
        let size = panel.model.frames.expanded.size
        let view = NotchRootView(model: panel.model).environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        window.layoutIfNeeded()
        return window
    }

    /// The pages scrolled a little, as their bars show themselves then.
    private func scroll(_ windows: [NSWindow]) {
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        for scroll in windows.flatMap({ Self.scrollViews(in: $0.contentView!) }) {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 60))
            scroll.reflectScrolledClipView(scroll.contentView)
            scroll.flashScrollers()
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        for window in windows { window.displayIfNeeded() }
        for world in worlds { XCTAssertFalse(world.state.isPanelOpen, "nothing refreshes from this Mac") }
    }

    /// No page fits on it.
    private static let lowScreen = ScreenMetrics(frame: CGRect(x: 0, y: 0, width: 1512, height: 380),
                                                 topLeftArea: CGRect(x: 0, y: 348, width: 663.5, height: 32),
                                                 topRightArea: CGRect(x: 848.5, y: 348, width: 663.5, height: 32),
                                                 menuBarHeight: 33, notchHeight: 32,
                                                 visibleFrame: CGRect(x: 0, y: 70, width: 1512, height: 277))

    private struct NoCommands: CommandRunning {
        func run(_ executable: String, _ args: [String], cwd: String?, env: [String: String]?,
                 timeout: TimeInterval) async throws -> ProcessResult {
            XCTFail("no command is run")
            throw CancellationError()
        }
    }

    private static func scrollViews(in view: NSView) -> [NSScrollView] {
        ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
    }

    private func write(_ window: NSWindow, name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["SCROLL_RENDERS_DIR"], !path.isEmpty else { return }
        let view = try XCTUnwrap(window.contentView)
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2), pixelsHigh: Int(view.bounds.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        let out = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: out.appendingPathComponent(name + ".png"))
    }
}
