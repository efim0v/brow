// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import CoreGraphics
import GroveCore

/// Where every node of the tree stands on the canvas, in points from its top-left corner, y down:
/// a column for each depth, a row for each node that has nothing open under it, and a parent in
/// the middle of its open children. Pure: the same tree, folds and filter give the same places.
struct TreeLayout: Equatable, Sendable {
    /// A node's width by its depth. A leaf is as wide as the last one wherever it hangs.
    static let widths: [CGFloat] = [230, 330, 280, 260]
    static let leafWidth: CGFloat = 440
    static let gap: CGFloat = 46
    static let row: CGFloat = 36

    struct Place: Equatable, Sendable {
        var frame: CGRect
        /// On the canvas. A node that is not waits, unseen, where it would come out of its parent.
        var isShown: Bool
        /// Meant by the filter, or on the way to one that is.
        var isLit: Bool
        var isOpen = false
        /// There is something under it to open.
        var opens = false
    }

    /// One for each node of the tree, by its index.
    private(set) var places: [Place] = []
    private(set) var size = CGSize.zero

    static func width(depth: Int, isLeaf: Bool) -> CGFloat { isLeaf ? leafWidth : widths[min(depth, widths.count - 1)] }
    static func height(depth: Int, isLeaf: Bool) -> CGFloat { depth == 0 ? 38 : depth == 1 && !isLeaf ? 34 : 30 }
    /// The left edge of a depth: after the branches of every depth before it, so that a wire is
    /// as long everywhere.
    static func column(_ depth: Int) -> CGFloat { (0..<depth).reduce(0) { $0 + width(depth: $1, isLeaf: false) + gap } }

    init() {}

    init(_ tree: QuestionTree, open: Set<String>, filter: QuestionTree.Filter? = nil) {
        let (shown, lit) = tree.sight(under: filter)
        let nodes = tree.nodes
        places = nodes.indices.map { index in
            let node = nodes[index]
            let size = CGSize(width: Self.width(depth: node.depth, isLeaf: node.leaf != nil),
                              height: Self.height(depth: node.depth, isLeaf: node.leaf != nil))
            return Place(frame: CGRect(origin: CGPoint(x: Self.column(node.depth), y: 0), size: size), isShown: false, isLit: lit[index])
        }
        var bottom: CGFloat = 0
        /// Places a node and what is open under it; its middle.
        func place(_ index: Int) -> CGFloat {
            let children = nodes[index].children.filter { shown[$0] }
            places[index].isShown = true
            places[index].opens = !children.isEmpty
            places[index].isOpen = !children.isEmpty && open.contains(nodes[index].id)
            let middle: CGFloat
            if places[index].isOpen {
                let first = place(children[0])
                middle = (first + children.dropFirst().reduce(first) { _, child in place(child) }) / 2
            } else {
                middle = bottom + Self.row / 2
                bottom += Self.row
            }
            places[index].frame.origin.y = middle - places[index].frame.height / 2
            size.width = max(size.width, places[index].frame.maxX)
            return middle
        }
        _ = place(0)
        size.height = bottom
        for index in nodes.indices where !places[index].isShown {
            guard let parent = nodes[index].parent else { continue }
            // Half behind its parent's right edge; deeper ones wait at the same spot.
            let from = places[parent].isShown ? CGPoint(x: places[parent].frame.maxX - 40, y: places[parent].frame.midY)
                : CGPoint(x: places[parent].frame.minX, y: places[parent].frame.midY)
            places[index].frame.origin = CGPoint(x: from.x, y: from.y - places[index].frame.height / 2)
        }
    }

    /// The node at a point of the canvas.
    func node(at point: CGPoint) -> Int? { places.firstIndex { $0.isShown && $0.frame.contains(point) } }

    var shown: [Int] { places.indices.filter { places[$0].isShown } }

    // MARK: - Walking with the arrows

    enum Step { case up, down, left, right }

    /// Where an arrow leads from `index`: up and down to the nearest one in the same column, ← to
    /// the parent, → to the middle of the children. nil: nowhere (→ on a folded branch opens it).
    func step(_ step: Step, from index: Int, in tree: QuestionTree) -> Int? {
        guard places.indices.contains(index), places[index].isShown else { return shown.first }
        let here = places[index].frame
        switch step {
        case .left:
            return tree.nodes[index].parent
        case .right:
            let children = tree.nodes[index].children.filter { places[$0].isShown }
            return children.min { abs(places[$0].frame.midY - here.midY) < abs(places[$1].frame.midY - here.midY) }
        case .up, .down:
            let sign: CGFloat = step == .down ? 1 : -1
            return places.indices.filter {
                places[$0].isShown && places[$0].frame.minX == here.minX && (places[$0].frame.midY - here.midY) * sign > 0
            }.min { abs(places[$0].frame.midY - here.midY) < abs(places[$1].frame.midY - here.midY) }
        }
    }
}
