// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import SwiftUI
import XCTest
import DemoFixture
@testable import GroveAppKit
@testable import GroveCore
@testable import BrowKit

/// The panel as VoiceOver reads it, and with Increase Contrast.
@MainActor
final class SpokenPagesTests: XCTestCase {
    /// Whatever can be pressed has a name that is a word, not the name of a symbol.
    ///
    ///     SPOKEN_PAGES_DIR=/path/to/lists … writes down what each page says.
    func testEverythingThatCanBePressedHasAName() throws {
        let out = ProcessInfo.processInfo.environment["SPOKEN_PAGES_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        for page in PanelPages.Page.allCases {
            let (world, notch) = try PanelPages.open(page, now: MadeUpLimits.morning())
            let size = notch.controller.model.frames.expanded.size
            let elements = Self.elements(of: NotchRootView(model: notch.controller.model), size: size) { PanelPages.fillBranches(world.state) }
            XCTAssertGreaterThan(elements.count, 5, "\(page) says nothing")
            for element in elements where element.isControl {
                XCTAssertFalse(element.name.isEmpty, "\(page): a \(element.role) at \(element.frame) has no name")
                XCTAssertFalse(element.name.contains(".") && !element.name.contains(" "), "\(page): “\(element.name)” is a symbol's name")
            }
            try out?.appendingPathComponent("\(page.rawValue).txt").write(elements.map(\.line).joined(separator: "\n"))
        }
    }

    /// The account cards offer each thing once.
    func testAnAccountsCardCopiesItsCommandInOnePlace() throws {
        let store = try MadeUpLimits.store(now: Date(), appDir: try Fixture.tempDir("settings-spoken").path)
        let tab = AccountsTab(store: store, addFlow: AddAccountFlow(store: store, home: DemoAccounts.home), drafts: SettingsDrafts(), workspaces: nil, claudePath: "claude")
        let copies = Self.elements(of: tab, size: CGSize(width: 640, height: 2400)).filter { $0.isControl && $0.name.localizedCaseInsensitiveContains("launch command") }
        XCTAssertEqual(copies.count, store.allRows.count, copies.map(\.line).joined(separator: "\n"))
    }

    /// A session is resumed with the word every other button has for it, and what is chosen there is said.
    func testTheFormResumesASession() throws {
        let (world, notch) = try PanelPages.open(.launch, now: MadeUpLimits.morning())
        let elements = Self.elements(of: NotchRootView(model: notch.controller.model), size: notch.controller.model.frames.expanded.size)
        let buttons = elements.filter(\.isControl).map(\.name)
        XCTAssertTrue(buttons.contains("Resume"), "\(buttons)")
        XCTAssertFalse(buttons.contains("Start session"))
        XCTAssertEqual(elements.filter { LaunchTarget.allCases.map(\.label).contains($0.name) && $0.isSelected }.map(\.name),
                       [try XCTUnwrap(world.state.launchRequest).target.label])
        XCTAssertEqual(ProjectsFooterStatus.line(host: world.host, state: world.state, now: Date()), "space add or remove · ↩ resume")
        XCTAssertEqual(LaunchFormScreen.button(isResume: false), "Start session")
    }

    /// The caption says once that Claude runs in these folders; a row says how many sessions, if more than one.
    func testASuggestedFolderSaysOnlyWhatIsNew() throws {
        let (_, notch) = try PanelPages.open(.projects, now: MadeUpLimits.morning())
        let words = Self.elements(of: NotchRootView(model: notch.controller.model), size: notch.controller.model.frames.expanded.size).map(\.said)
        XCTAssertTrue(words.contains { $0.contains("2 sessions") }, "\(words)")
        XCTAssertFalse(words.contains { $0.contains("claude sessions") || $0.contains("claude running") }, "\(words)")
    }

    /// A session that started no subagents has no section that says so.
    func testASessionWithoutSubagentsSaysNothingOfThem() throws {
        for started in [0, 3] {
            let (world, notch) = try PanelPages.open(.session, now: MadeUpLimits.morning())
            var page = MadeUpSessionPages.working("s-promo", Date())
            guard case .done(var usage) = page.count else { return XCTFail("the page has no numbers") }
            usage.subagents = .init(startedBySession: started)
            page.count = .done(usage)
            world.state.sessionPage.show(page, now: Date())
            let words = Self.elements(of: NotchRootView(model: notch.controller.model), size: notch.controller.model.frames.expanded.size).map(\.said)
            XCTAssertTrue(words.contains("TOKENS"), "\(words)")
            XCTAssertEqual(words.contains("SUBAGENTS"), started > 0)
        }
    }

    /// The greys the pages take without a word about it follow Increase Contrast.
    func testGreyTextAndLinesGetStrongerWithIncreaseContrast() throws {
        let greys: [(String, Color)] = [("secondary", NotchTheme.secondary()), ("tertiary", NotchTheme.tertiary()), ("hairline", NotchTheme.hairline()),
                                        ("card", NotchTheme.card()), ("cardEdge", NotchTheme.cardEdge()), ("track", NotchTheme.track())]
        func alpha(_ color: Color, _ appearance: NSAppearance.Name) throws -> CGFloat {
            var alpha: CGFloat = 0
            try XCTUnwrap(NSAppearance(named: appearance)).performAsCurrentDrawingAppearance {
                alpha = NSColor(color).usingColorSpace(.sRGB)?.alphaComponent ?? 0
            }
            return alpha
        }
        for (name, grey) in greys {
            XCTAssertGreaterThan(try alpha(grey, .accessibilityHighContrastDarkAqua), try alpha(grey, .darkAqua) + 0.03, name)
        }
        XCTAssertEqual(try alpha(NotchTheme.secondary(), .darkAqua), 0.58, accuracy: 0.005)
        XCTAssertEqual(try alpha(NotchTheme.secondary(true), .darkAqua), 0.80, accuracy: 0.005, "a view that knows says so itself")
    }

    // MARK: - Reading

    struct Element {
        let role: String, name: String, value: String, isSelected: Bool, frame: CGRect
        var isControl: Bool { ["AXButton", "AXCheckBox", "AXPopUpButton", "AXMenuButton", "AXRadioButton", "AXSwitch"].contains(role) }
        /// A text says its words as its value.
        var said: String { name.isEmpty ? value : name }
        var line: String { "\(role.replacingOccurrences(of: "AX", with: ""))  \(name)\(value.isEmpty ? "" : "  = " + value)" }
    }

    static func elements<V: View>(of view: V, size: CGSize, settle: () -> Void = {}) -> [Element] {
        // SwiftUI makes these elements only for somebody who listens, and after the first question.
        NSApplication.shared.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true as NSNumber, with: "AXEnhancedUserInterface")
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height, alignment: .top)
            .environment(\.colorScheme, .dark).environment(\.accessibilityEnabled, true))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        defer { window.close() }
        window.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        settle()
        _ = host.accessibilityChildren()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        var found: [Element] = []
        func read(_ object: Any, _ depth: Int) {
            guard depth < 60, let element = object as? any NSAccessibilityProtocol else { return }
            if element.isAccessibilityElement(), let role = element.accessibilityRole() {
                let title = [element.accessibilityLabel(), element.accessibilityTitle()].compactMap { $0 }.first { !$0.isEmpty } ?? ""
                found.append(Element(role: role.rawValue, name: title, value: element.accessibilityValue().map { "\($0)" } ?? "",
                                     isSelected: element.isAccessibilitySelected(), frame: element.accessibilityFrame()))
            }
            for child in element.accessibilityChildren() ?? [] { read(child, depth + 1) }
        }
        read(host, 0)
        return found
    }
}

private extension URL {
    func write(_ text: String) throws { try text.write(to: self, atomically: true, encoding: .utf8) }
}
