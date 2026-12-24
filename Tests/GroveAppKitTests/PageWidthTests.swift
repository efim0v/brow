// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import SwiftUI
import XCTest
import GroveCore
@testable import GroveAppKit

/// What a page asks its host for, and what keeps its rows inside it.
final class PageWidthTests: XCTestCase {
    private func node(_ lane: Int) -> CommitNode {
        CommitNode(hash: "c\(lane)", parents: [], author: "Ada Demo", date: Date(timeIntervalSince1970: 0), refs: [],
                   subject: "", lane: lane)
    }

    // MARK: - Pages

    func testEachPageAsksForWhatItCanUse() {
        let id = UUID()
        func width(_ route: Route, _ tab: MainTab = .workspaces, lanes: Int = 1) -> CGFloat {
            route.preferredContentWidth(tab: tab, graph: (0..<lanes).map(node))
        }
        XCTAssertEqual(width(.projects), 432)
        XCTAssertEqual(width(.launch), 432)
        XCTAssertEqual(width(.statsSettings(id)), 432)
        XCTAssertEqual(width(.otherSessions), 560)
        XCTAssertEqual(width(.projectSettings(id)), 560)
        XCTAssertEqual(width(.createWorkspace(id)), 560)
        XCTAssertEqual(width(.project(id)), 560)
        XCTAssertEqual(width(.project(id), .stats), 720)
        // The tab behind a pushed page asks for nothing.
        XCTAssertEqual(width(.projects, .stats), 432)
        XCTAssertEqual(width(.projectSettings(id), .graph, lanes: 60), 560)
    }

    /// The commits beside the lanes have 440 pt however many lanes there are.
    func testTheGraphsTextKeepsItsRoom() {
        let id = UUID()
        for lanes in [0, 1, 4, 12, 19, 20, 46, 200] {
            let nodes = (0..<lanes).map(node)
            let width = Route.project(id).preferredContentWidth(tab: .graph, graph: nodes)
            XCTAssertGreaterThanOrEqual(width - GraphGutter(nodes).width, 440, "\(lanes) lanes")
            XCTAssertGreaterThanOrEqual(width, 560)
            XCTAssertLessThanOrEqual(width, 720)
        }
    }

    // MARK: - Lanes

    func testTheLanesCloseUpBeforeTheyAreCutOff() {
        XCTAssertEqual(GraphGutter(maxLane: 0), GraphGutter([]))
        XCTAssertEqual(GraphGutter(maxLane: 0).width, 32)
        XCTAssertEqual(GraphGutter(maxLane: 3).spacing, 14)
        XCTAssertEqual(GraphGutter(maxLane: 3).width, 74)

        let busy = GraphGutter(maxLane: 45)
        XCTAssertEqual(busy.width, 280, accuracy: 0.001)
        XCTAssertLessThan(busy.spacing, 14)
        XCTAssertEqual(GraphGutter.inset + 45 * busy.spacing, 280 - GraphGutter.inset, accuracy: 0.001, "the last lane is whole")

        let dozens = GraphGutter(maxLane: 120)
        XCTAssertEqual(dozens.width, 280)
        XCTAssertEqual(dozens.spacing, 5)
    }

    /// The lanes drawn in a row are its own commit's and every link's that passes through it.
    func testARowsLanesAreTheOnesDrawnInIt() {
        func raw(_ hash: String, _ parents: [String]) -> RawCommit {
            RawCommit(hash: hash, parents: parents, author: "Ada Demo", date: Date(timeIntervalSince1970: 0), refs: [],
                      subject: "")
        }
        // a branch from c to e, merged into the main line by b
        let nodes = layoutLanes([raw("a", ["b"]), raw("b", ["d", "c"]), raw("c", ["e"]), raw("d", ["e"]), raw("e", ["f"]),
                                 raw("f", ["beyond the page"])])
        XCTAssertEqual(nodes.map(\.lane), [0, 0, 1, 0, 0, 0])
        XCTAssertEqual(GraphGutter.topLanes(nodes), [0, 1, 1, 1, 1, 0])
        XCTAssertEqual(GraphGutter.topLanes([]), [])
    }

    /// The text stands beside the lanes of its own part of the graph, never over them, and moves
    /// between a few columns only.
    func testTheTextStartsBesideTheLanesOfItsOwnRows() {
        // 60 commits on the main line, then one tip after another, 46 lanes in all.
        var nodes = (0..<60).map { row in
            CommitNode(hash: "m\(row)", parents: ["m\(row + 1)"], author: "Ada Demo", date: Date(timeIntervalSince1970: 0),
                       refs: [], subject: "", lane: 0)
        }
        nodes += (1...45).map { lane in
            CommitNode(hash: "t\(lane)", parents: ["root"], author: "Ada Demo", date: Date(timeIntervalSince1970: 0),
                       refs: [], subject: "", lane: lane)
        }
        nodes.append(CommitNode(hash: "root", parents: [], author: "Ada Demo", date: Date(timeIntervalSince1970: 0), refs: [],
                                subject: "", lane: 0))
        let gutter = GraphGutter(nodes)
        let starts = gutter.textStarts(nodes)
        XCTAssertEqual(starts.count, nodes.count)
        XCTAssertEqual(starts[0], 94, "one lane here, and the widest place far below")
        XCTAssertEqual(starts.last, gutter.width)
        XCTAssertLessThanOrEqual(Set(starts).count, 4)
        for (lane, start) in zip(GraphGutter.topLanes(nodes), starts) {
            XCTAssertGreaterThanOrEqual(start, 2 * GraphGutter.inset + CGFloat(lane) * gutter.spacing - 0.001)
        }
        // A graph of a few lanes keeps one column, as wide as its lanes.
        let small = Array(nodes[58..<63])
        XCTAssertEqual(Set(GraphGutter(small).textStarts(small)), [GraphGutter(small).width])
        XCTAssertEqual(GraphGutter([]).textStarts([]), [])
    }

    // MARK: - Chips

    func testARowShowsTwoChipsAndFoldsTheRest() {
        let chips = refChips(["tag: v2.6.0", "origin/main", "HEAD -> main", "release/current"])
        let row = visibleRefChips(chips)
        XCTAssertEqual(row.shown.map(\.name), ["main", "release/current"])
        XCTAssertEqual(row.folded.map(\.name), ["origin/main", "v2.6.0"])
        let few = visibleRefChips(refChips(["origin/main"]))
        XCTAssertEqual(few.shown.map(\.name), ["origin/main"])
        XCTAssertTrue(few.folded.isEmpty)
    }

    func testALongNameIsCutInTheMiddle() {
        XCTAssertEqual(middleTruncated("main", limit: 16), "main")
        XCTAssertEqual(middleTruncated("exactly-sixteen!", limit: 16), "exactly-sixteen!")
        let cut = middleTruncated("feature/PAY-2041-split-payments-with-partial-refunds-and-receipts", limit: 16)
        XCTAssertEqual(cut, "feature/…eceipts")
        XCTAssertEqual(cut.count, 16)
    }

    // MARK: - Controls

    /// A menu picker is as wide as its longest option, on macOS 26 as the chosen one. Ours stops at
    /// 200 pt on both, and a short one is no wider than it was.
    @MainActor
    func testAPickerOfLongBranchesIsCapped() {
        let long = "feature/PAY-2041-split-payments-with-partial-refunds-and-receipts"
        func width(_ options: [String]) -> CGFloat {
            let picker = CappedPicker(text: options[0], selection: .constant(options[0])) {
                ForEach(options, id: \.self) { Text($0).tag($0) }
            }.controlSize(.small)
            return NSHostingController(rootView: picker).sizeThatFits(in: CGSize(width: 2_000, height: 100)).width
        }
        XCTAssertLessThanOrEqual(width(["main", long]), 200)
        XCTAssertLessThanOrEqual(width([long, "main"]), 200)
        XCTAssertGreaterThan(width([long, "main"]), 150, "as much of the name as there is room for")
        XCTAssertLessThan(width(["main", "develop"]), 130)
    }

    /// What a control does is said beside it, and under it where the row has no room for both.
    @MainActor
    func testACaptionMovesUnderItsControlInANarrowRow() {
        let row = LabeledRow(label: "Skip permission prompts", caption: "launch with --dangerously-skip-permissions") {
            Color.clear.frame(width: 60, height: 20)
        }
        func size(_ width: CGFloat) -> CGSize {
            NSHostingController(rootView: row).sizeThatFits(in: CGSize(width: width, height: 200))
        }
        XCTAssertGreaterThan(size(400).height, size(560).height + 8)
        XCTAssertLessThanOrEqual(size(400).width, 400)
    }
}
