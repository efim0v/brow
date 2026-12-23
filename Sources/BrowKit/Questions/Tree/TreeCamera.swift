// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import CoreGraphics
import Foundation

/// Which part of the canvas is in sight: a point of the tree is drawn at `point * zoom + offset`.
struct TreeCamera: Equatable, Sendable, Codable {
    static let zooms: ClosedRange<CGFloat> = 0.08...1.6
    /// So much of the tree stays in sight, however far it is pushed.
    static let keeps: CGFloat = 80

    var zoom: CGFloat = 1
    var offset = CGPoint.zero

    func onScreen(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x * zoom + offset.x, y: point.y * zoom + offset.y) }
    func onScreen(_ rect: CGRect) -> CGRect {
        CGRect(origin: onScreen(rect.origin), size: CGSize(width: rect.width * zoom, height: rect.height * zoom))
    }
    func inTree(_ point: CGPoint) -> CGPoint { CGPoint(x: (point.x - offset.x) / zoom, y: (point.y - offset.y) / zoom) }
    func inTree(_ rect: CGRect) -> CGRect {
        CGRect(origin: inTree(rect.origin), size: CGSize(width: rect.width / zoom, height: rect.height / zoom))
    }

    /// The point under `anchor` stays under it.
    func zoomed(to value: CGFloat, about anchor: CGPoint) -> TreeCamera {
        let zoom = min(max(value, Self.zooms.lowerBound), Self.zooms.upperBound)
        let point = inTree(anchor)
        return TreeCamera(zoom: zoom, offset: CGPoint(x: anchor.x - point.x * zoom, y: anchor.y - point.y * zoom))
    }

    func moved(by delta: CGSize) -> TreeCamera {
        TreeCamera(zoom: zoom, offset: CGPoint(x: offset.x + delta.width, y: offset.y + delta.height))
    }

    /// No further than where a strip of the tree is still in `room`.
    func kept(_ tree: CGSize, in room: CGRect) -> TreeCamera {
        func clamp(_ value: CGFloat, _ length: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            let strip = min(Self.keeps, length)
            return min(max(value, low + strip - length), high - strip)
        }
        var kept = self
        kept.offset.x = clamp(offset.x, tree.width * zoom, room.minX, room.maxX)
        kept.offset.y = clamp(offset.y, tree.height * zoom, room.minY, room.maxY)
        return kept
    }

    /// All of the tree in the middle of `room`, at most at its own size (a little more than that
    /// when it is small). A tree too tall for the smallest zoom shows its top.
    static func whole(_ tree: CGSize, in room: CGRect, margin: CGFloat = 28) -> TreeCamera {
        guard tree.width > 0, tree.height > 0, room.width > 2 * margin, room.height > 2 * margin else { return TreeCamera() }
        let inner = room.insetBy(dx: margin, dy: margin)
        let zoom = min(max(min(inner.width / tree.width, inner.height / tree.height), zooms.lowerBound), 1.15)
        return TreeCamera(zoom: zoom, offset: CGPoint(x: inner.midX - tree.width * zoom / 2,
                                                      y: max(inner.minY, inner.midY - tree.height * zoom / 2)))
    }

    /// `frame` of the tree in sight in `room`, moving no more than it takes: not at all when it is
    /// there, to the middle when it is not. Never so small that it cannot be read. `more`: what
    /// belongs to it, taken along where there is room for both.
    func showing(_ frame: CGRect, with more: CGRect? = nil, in room: CGRect, margin: CGFloat = 24, readable: CGFloat = 0.6) -> TreeCamera {
        var camera = zoom >= readable ? self : zoomed(to: 1, about: onScreen(CGPoint(x: frame.midX, y: frame.midY)))
        let inner = room.insetBy(dx: margin, dy: margin)
        let own = camera.onScreen(frame), both = camera.onScreen(more.map(frame.union) ?? frame)
        let across = both.width <= inner.width ? both : own
        let down = both.height <= inner.height ? both : own
        if across.minX < inner.minX || across.maxX > inner.maxX {
            // Wider than the room: its beginning.
            camera.offset.x += across.width > inner.width ? inner.minX - across.minX : inner.midX - across.midX
        }
        if down.minY < inner.minY || down.maxY > inner.maxY { camera.offset.y += inner.midY - down.midY }
        return camera
    }

    /// On the way from one place to another: the zoom by its ratio, so that it feels even.
    static func between(_ from: TreeCamera, _ to: TreeCamera, at part: CGFloat, middle: CGPoint) -> TreeCamera {
        guard part != 1 else { return to }
        let zoom = from.zoom * pow(to.zoom / from.zoom, part)
        let start = from.inTree(middle), end = to.inTree(middle)
        // What is in the middle moves in the tree's own points; weighed by the zoom it does not
        // overshoot when both change.
        let ratio = to.zoom / from.zoom
        let share = abs(ratio - 1) < 0.001 ? part : (1 - pow(ratio, -part)) / (1 - 1 / ratio)
        let point = CGPoint(x: start.x + (end.x - start.x) * share, y: start.y + (end.y - start.y) * share)
        return TreeCamera(zoom: zoom, offset: CGPoint(x: middle.x - point.x * zoom, y: middle.y - point.y * zoom))
    }
}

/// The overview in the canvas's corner: the whole tree, each axis at its own scale when the tree
/// is much taller than wide, and the part in sight.
struct TreeMap: Equatable {
    static let size = CGSize(width: 150, height: 92)
    static let inset: CGFloat = 6

    /// The map's own place on the canvas.
    var frame: CGRect
    var scale: CGSize
    var origin: CGPoint

    init(tree: CGSize, room: CGRect) {
        frame = CGRect(x: room.minX + 14, y: room.maxY - Self.size.height - 14, width: Self.size.width, height: Self.size.height)
        let inner = frame.insetBy(dx: Self.inset, dy: Self.inset)
        let fits = CGSize(width: inner.width / max(1, tree.width), height: inner.height / max(1, tree.height))
        // As it is, or up to eight times wider or taller than that: a thread of a tree says nothing.
        let least = min(fits.width, fits.height)
        scale = CGSize(width: min(fits.width, least * 8), height: min(fits.height, least * 8))
        origin = CGPoint(x: inner.midX - tree.width * scale.width / 2, y: inner.midY - tree.height * scale.height / 2)
    }

    func onMap(_ rect: CGRect) -> CGRect {
        CGRect(x: origin.x + rect.minX * scale.width, y: origin.y + rect.minY * scale.height,
               width: rect.width * scale.width, height: rect.height * scale.height)
    }

    func inTree(_ point: CGPoint) -> CGPoint { CGPoint(x: (point.x - origin.x) / scale.width, y: (point.y - origin.y) / scale.height) }

    /// The part in sight, as far as it lies on the map.
    func window(_ camera: TreeCamera, room: CGRect) -> CGRect {
        let seen = onMap(camera.inTree(room)).intersection(frame.insetBy(dx: 1.5, dy: 1.5))
        return seen.isNull ? .zero : seen
    }
}
