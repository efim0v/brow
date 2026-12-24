// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import SwiftUI
import XCTest
@testable import GroveAppKit
import GroveCore
@testable import BrowKit

/// Every page the panel shows, on the made-up world of `SessionsWorld` with what a used project
/// brings: a commit graph 46 lanes wide, branch names of 65 characters, repositories with long
/// names, projects whose folders are gone. Every name is invented.
@MainActor
enum PanelPages {
    enum Page: String, CaseIterable {
        case limits, projects, otherFolders, launch, workspaces, graph, stats, statsSettings, settings, createWorkspace
        case session, queue
        case questions, question, review, tree
        case agents, shared

        var tab: NotchTab {
            switch self {
            case .limits: return .limits
            case .questions, .question, .review, .tree: return .questions
            case .agents, .shared: return .agents
            default: return .projects
            }
        }
    }

    static let longBranch = "feature/PAY-2041-split-payments-with-partial-refunds-and-receipts"
    static let branches = ["main", "develop", longBranch,
                           "fix/webhooks-retry-with-exponential-backoff-and-a-dead-letter-que",
                           "release/2026.12-holiday-campaign-price-rules-and-translated-texts"]
    static let repositories = ["acme-storefront-web-client-with-the-design-system-and-storybook",
                               "acme-payments-and-subscriptions-gateway-service", "acme-server"]

    /// A model id somebody typed in.
    static let longModel = "acme-gateway/claude-opus-5-6-long-context-for-the-payments-monorepo"

    static func world(_ page: Page, now: Date) throws -> SessionsWorld {
        var options = SessionsWorld.Options()
        options.longNames = true
        let world = try SessionsWorld.make(now: now, options)
        let state = world.state
        let shop = world.shopID
        if let old = state.snapshots[shop] {
            var project = old.project
            project.baseBranchOverrides = [repositories[0]: longBranch]
            state.config.projects[0].baseBranchOverrides = project.baseBranchOverrides
            let repos = repositories.map { RepoInfo(path: project.path + "/" + $0, dirName: $0) }
            state.snapshots[shop] = ProjectSnapshot(project: project, repos: repos, workspaces: old.workspaces,
                                                    loose: old.loose, errors: old.errors)
        }
        state.graphRepoPath = state.snapshots[shop]?.repos.first?.path
        fillBranches(state)
        switch page {
        case .limits, .questions, .question, .review, .tree, .agents, .shared: break
        case .session:
            state.route = .session("s-promo")
            state.sessionPage.show(MadeUpSessionPages.crowded("s-promo", Date()), now: Date())
        case .queue: state.route = .queue("s-promo")
        case .projects: state.missingProjects = Set(state.config.projects.map(\.id)).subtracting([shop])
        case .otherFolders: state.route = .otherSessions
        case .launch:
            state.route = .project(shop)
            state.beginResume(try XCTUnwrap(state.recentSessionsByProject[shop]?.first { $0.sessionId == "s-promo" }))
            state.launchRequest?.model = longModel
        case .workspaces:
            state.route = .project(shop)
            state.selectedTab = .workspaces
        case .graph:
            state.route = .project(shop)
            state.selectedTab = .graph
            state.graphNodes = commits(lanes: 46, now: now)
            state.graphCanLoadMore = true
        case .stats:
            state.route = .project(shop)
            state.selectedTab = .stats
            for repo in state.repoStats[shop] ?? [] { state.selectedStatsBranchByRepo[repo.repoPath] = longBranch }
        case .statsSettings: state.route = .statsSettings(shop)
        case .settings:
            state.route = .projectSettings(shop)
            state.config.projects[0].defaultModel = longModel
            state.config.projects[0].seedFiles = [SeedFile(source: "CLAUDE.md", mode: .symlink, dest: .umbrella)]
            state.config.projects[0].postCreateHooks = [repositories[1]: "cp ../../shop/.env.local .env && make bootstrap"]
        case .createWorkspace:
            state.createPrefill = CreatePrefill(name: "loyalty-points")
            state.route = .createWorkspace(shop)
        }
        return world
    }

    /// What `git branch` would answer in each repository. A page drawn in a window asks git itself
    /// about folders that are not there, so a render fills them in again before it is taken.
    static func fillBranches(_ state: AppState) {
        // Only what is missing: each write lays the page out again.
        for repo in state.snapshots.values.flatMap(\.repos) where state.branchesByRepo[repo.path] != branches {
            state.branchesByRepo[repo.path] = branches
        }
    }

    private static func hasBranches(_ state: AppState) -> Bool {
        state.snapshots.values.flatMap(\.repos).allSatisfy { state.branchesByRepo[$0.path] == branches }
    }

    /// `lanes` branches open at once, newest first: a tip every few commits of the main line, each
    /// branch's older half under them all, and the fork points last. Laid out by the app's own
    /// `layoutLanes`.
    static func commits(lanes: Int, now: Date) -> [CommitNode] {
        let subjects = ["Retry a failed webhook with backoff and move it to the dead-letter queue after five attempts",
                        "Address step: validate inline", "Split a payment across two cards and refund each part on its own",
                        "Bump the payments SDK", "Receipts: show the tax line for every currency we support"]
        var raw: [RawCommit] = []
        func add(_ hash: String, _ parents: [String], _ refs: [String] = []) {
            let row = raw.count
            raw.append(RawCommit(hash: hash, parents: parents, author: ["Ada Demo", "Sam Sample", "Kit"][row % 3],
                                 date: now.addingTimeInterval(-Double(row) * 5_400), refs: refs,
                                 subject: subjects[row % subjects.count]))
        }
        add("m0", ["m1"], ["HEAD -> main", "origin/main", "tag: v2.6.0", "release/current"])
        for lane in 1..<max(2, lanes) {
            let name = lane % 3 == 0 ? "fix/short-\(lane)" : longBranch.replacingOccurrences(of: "2041", with: "\(2000 + lane)")
            add("t\(lane)", ["o\(lane)"], lane % 4 == 0 ? [] : lane % 2 == 0 ? [name] : [name, "origin/" + name])
            add("m\(lane)", ["m\(lane + 1)"])
        }
        for lane in 1..<max(2, lanes) { add("o\(lane)", ["root"]) }
        add("m\(max(2, lanes))", ["root"])
        add("root", [])
        return layoutLanes(raw)
    }

    /// The open panel on `page`; `ownWindow` as in `NotchRender.open`.
    static func open(_ page: Page, now: Date, screen: ScreenMetrics = MadeUpLimits.screen14, ownWindow: Bool = true)
        throws -> (world: SessionsWorld, notch: NotchRender) {
        let world = try world(page, now: now)
        let notch = try NotchRender.open(store: world.store, clock: PanelClock(now: { now }), tab: page.tab,
                                         screen: screen, host: world.host, pinned: true, ownWindow: ownWindow)
        addRooms(to: notch.controller)
        switch page {
        case .questions: notch.controller.openPinned(on: .questions)
        case .question: notch.controller.open(.question(MadeUpQuestions.first))
        case .review:
            notch.controller.openPinned(on: .questions)
            (notch.controller.sections.section(.questions) as? QuestionsSection)?.openReview("s-trail")
        case .tree: notch.controller.open(.tree(at: nil))
        case .agents: notch.controller.openPinned(on: .agents)
        case .shared: notch.controller.open(.shared(MadeUpAgents.first))
        default: break
        }
        notch.pose(expanded: notch.controller.model.tab == .limits)
        return (world, notch)
    }

    /// Questions and Agents with something in them. The hosts are gone when this returns; the
    /// sections stay registered with what they show.
    static func addRooms(to controller: NotchPanelController) {
        QuestionsHost(model: MadeUpQuestions.model()).notch = controller
        // Made at once: a render waits for no other queue.
        (controller.sections.section(.questions) as? QuestionsSection)?.canvas.loadNow(MadeUpTree.parts(), now: MadeUpTree.now)
        AgentsHost(model: MadeUpAgents.model()).notch = controller
    }

    /// The page alone, as its section draws it, and at the width it is given.
    static func screen(_ page: Page, world: SessionsWorld, notch: NotchPanelController) throws -> AnyView {
        switch page {
        case .questions, .question, .review, .tree:
            let section = try XCTUnwrap(notch.sections.section(.questions) as? QuestionsSection)
            switch section.page {
            case .home: return AnyView(QuestionsHomeView(section: section, model: section.model, search: section.search))
            case .question(let id): return AnyView(QuestionCardView(section: section, model: section.model, id: id))
            case .review(let id): return AnyView(QuestionsReviewView(section: section, model: section.model, id: id))
            case .decided: return AnyView(QuestionsDecidedView(section: section, model: section.model))
            case .closed: return AnyView(QuestionsClosedView(section: section, model: section.model))
            case .done: return AnyView(QuestionsDoneView(section: section, model: section.model))
            case .tree(let at): return AnyView(QuestionTreeView(section: section, model: section.model, at: at))
            }
        case .agents, .shared:
            let section = try XCTUnwrap(notch.sections.section(.agents) as? AgentsSection)
            switch section.page {
            case .home: return AnyView(AgentsHomeView(section: section, model: section.model))
            case .shared(let name): return AnyView(SharedThingView(section: section, model: section.model, name: name))
            }
        default: return AnyView(RootView(state: world.state).screen)
        }
    }

    /// The width a page takes when it is offered `granted`: more, if a row of it has no
    /// way to be that narrow, inside a scroll view too.
    static func neededWidth(_ state: AppState, screen: AnyView? = nil, granted: CGFloat, height: CGFloat = 600,
                            file: StaticString = #filePath, line: UInt = #line) -> CGFloat {
        let page = Placed(state, screen: screen, granted: granted, height: height)
        defer { page.close() }
        Placed.wait(for: [page], file: file, line: line)
        return page.neededWidth
    }

    /// A page at the width it is given. Its controls are the real ones, in an offscreen window, since a
    /// menu's width is AppKit's own.
    @MainActor
    final class Placed {
        private let state: AppState
        private let controller: NSHostingController<AnyView>
        private let window: NSWindow
        private let size: CGSize

        init(_ state: AppState, screen: AnyView? = nil, granted: CGFloat, height: CGFloat = 600) {
            _ = NSApplication.shared
            self.state = state
            size = CGSize(width: granted, height: height)
            controller = NSHostingController(rootView: AnyView((screen ?? AnyView(RootView(state: state).screen))
                .environment(\.groveHost, .notch(width: granted))
                .environment(\.colorScheme, .dark)))
            controller.sizingOptions = []
            window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = controller.view
            window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
            window.orderFrontRegardless()
        }

        /// Until the pages have done what they do when they appear: one wait for all of them.
        static func wait(for pages: [Placed], file: StaticString = #filePath, line: UInt = #line) {
            for page in pages { page.window.layoutIfNeeded() }
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            // A page's own question to git may be answered at any moment, with no branches: what is
            // measured has had them on screen all along.
            var filled = false
            for _ in 0..<40 where !filled {
                for page in pages { fillBranches(page.state) }
                RunLoop.current.run(until: Date().addingTimeInterval(0.15))
                filled = pages.allSatisfy { hasBranches($0.state) }
            }
            XCTAssertTrue(filled, "the pages' pickers have no long names to be measured with", file: file, line: line)
        }

        var neededWidth: CGFloat {
            window.layoutIfNeeded()
            return controller.sizeThatFits(in: size).width
        }

        func close() { window.close() }
    }

    /// `view` with its real controls — no offscreen stand-ins — in a window far off every screen,
    /// written @2x, or at `scale`. `settle` runs before it is taken, after the page's own tasks have.
    static func shoot<V: View>(_ view: V, size: CGSize, scale: CGFloat = 2, settle: () -> Void = {}, to url: URL) throws {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height, alignment: .top)
            .environment(\.colorScheme, .dark))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        defer { window.close() }
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        settle()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        window.displayIfNeeded()
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
    }
}
