// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import CoreGraphics
import Foundation
import GroveCore
import SwiftUI

/// Everything that moves on the canvas, as a function of time: where one looks, the way of the
/// nodes to their places, what comes and goes, and the light on a node. No clock of its own and
/// no view, so that a frame can be asked for at any moment, and the view knows when to stop.
struct TreeMotion {
    /// Nodes to their places, and the camera with them when one of them has to stay where it is.
    static let folding = Spring(response: 0.4, dampingRatio: 0.86)
    /// The camera on its own.
    static let flying = Spring(response: 0.5, dampingRatio: 0.98)
    /// How fast a thrown canvas gets slower: a second third of its speed is left after this long.
    static let glide: TimeInterval = 0.32
    static let light: TimeInterval = 0.14
    static let telling: TimeInterval = 0.32
    /// The overview comes and goes.
    static let mapping: TimeInterval = 0.25

    private struct Flight {
        var from, to: TreeCamera
        var middle: CGPoint
        var start: TimeInterval
        var spring: Spring
    }

    private(set) var camera = TreeCamera()
    private(set) var nodes: [TreeRenderer.Node] = []
    /// Nothing slides or flies: the camera is there at once, and a node fades in where it is to be.
    var reducesMotion = false

    private var flight: Flight?
    private var throwing: (from: TreeCamera, speed: CGSize, start: TimeInterval, tree: CGSize, room: CGRect)?
    private var movesFrom: TimeInterval?
    private var tellsFrom: TimeInterval?
    private var hovered: (now: Int, before: Int, from: TimeInterval) = (-1, -1, -.infinity)
    private var selected: (now: Int, before: Int, from: TimeInterval) = (-1, -1, -.infinity)
    private var mapped: (now: Bool, from: TimeInterval) = (true, -.infinity)

    init(camera: TreeCamera = TreeCamera()) { self.camera = camera }

    // MARK: - The camera

    /// By hand: at once, and whatever it was doing by itself ends.
    mutating func look(_ camera: TreeCamera) {
        flight = nil
        throwing = nil
        self.camera = camera
    }

    /// Flies there. `folding`: on the nodes' own spring, so that one of them can stay where it is.
    mutating func fly(to camera: TreeCamera, middle: CGPoint, folding: Bool = false, at now: TimeInterval) {
        throwing = nil
        guard camera != self.camera else { flight = nil; return }
        if reducesMotion { look(camera); return }
        flight = Flight(from: self.camera, to: camera, middle: middle, start: now, spring: folding ? Self.folding : Self.flying)
    }

    /// Where it will be once it stands still.
    var destination: TreeCamera { flight?.to ?? camera }

    /// Let go in the middle of a drag, `speed` in points a second.
    mutating func throwCanvas(_ speed: CGSize, tree: CGSize, room: CGRect, at now: TimeInterval) {
        guard !reducesMotion, hypot(speed.width, speed.height) > 40 else { return }
        flight = nil
        throwing = (camera, speed, now, tree, room)
    }

    // MARK: - The nodes

    /// Sends every node to its place in `layout`. `before`: for each node its index among those
    /// that stand now, nil for a new one; `gone`: those that have no place any more. Without
    /// `before` the tree is the same.
    mutating func move(to layout: TreeLayout, before: [Int?]? = nil, gone: [Int] = [], at now: TimeInterval) {
        let part = movesPart(now)
        let old = nodes
        var next = layout.places.map(TreeRenderer.Node.init)
        for index in next.indices {
            let earlier = before.map { $0[index] } ?? (old.indices.contains(index) ? index : nil)
            if let earlier, old.indices.contains(earlier) {
                next[index].leave(old[earlier], at: part)
                // It was not to be seen: it comes from where its parent is now, not from where it
                // was folded away.
                if next[index].alphaFrom == 0 {
                    next[index].litFrom = next[index].litTo
                    next[index].openFrom = next[index].openTo
                }
                if reducesMotion, next[index].from != next[index].to { next[index].alphaFrom = 0 }
            } else if !old.isEmpty { next[index].alphaFrom = 0 }
            if reducesMotion { next[index].from = next[index].to }
        }
        // The scene is drawn with one place for each of them, whether it was ever seen or not.
        let leaving = before == nil ? Array(old.indices.dropFirst(next.count)) : gone
        for index in leaving {
            guard old.indices.contains(index) else { next.append(TreeRenderer.Node()); continue }
            var node = old[index]
            node.leave(old[index], at: part)
            (node.to, node.alphaTo, node.litTo, node.openTo) = (node.from, 0, node.litFrom, node.openFrom)
            next.append(node)
        }
        guard next != old else { return }
        nodes = next
        movesFrom = old.isEmpty ? nil : now
    }

    /// Something a node says has changed.
    mutating func tell(at now: TimeInterval) { tellsFrom = now }

    mutating func hover(_ index: Int?, at now: TimeInterval) {
        guard hovered.now != index ?? -1 else { return }
        hovered = (index ?? -1, hovered.now, now)
    }

    mutating func select(_ index: Int?, at now: TimeInterval) {
        guard selected.now != index ?? -1 else { return }
        selected = (index ?? -1, selected.now, now)
    }

    var showsMap: Bool { mapped.now }

    mutating func showMap(_ shows: Bool, at now: TimeInterval) {
        guard mapped.now != shows else { return }
        mapped = (shows, now)
    }

    /// The nodes have other numbers now.
    mutating func renumber(selected: Int?, hovered: Int?) {
        self.selected = (selected ?? -1, -1, -.infinity)
        self.hovered = (hovered ?? -1, -1, -.infinity)
    }

    // MARK: - A moment

    private func movesPart(_ now: TimeInterval) -> Float {
        guard let movesFrom else { return 1 }
        let time = max(0, now - movesFrom)
        if reducesMotion { return Float(min(1, time / 0.2)) }
        return time >= Self.rest(Self.folding) ? 1 : Float(Self.folding.value(target: 1.0, time: time))
    }

    private static func rest(_ spring: Spring) -> TimeInterval { spring.response * 2.2 }

    private static func ramp(_ from: TimeInterval, _ now: TimeInterval, _ length: TimeInterval) -> Float {
        let part = Float(min(1, max(0, (now - from) / length)))
        return part * (2 - part)
    }

    /// Goes on to `now`. False when nothing moves any more: the picture stays as it is.
    mutating func advance(to now: TimeInterval) -> Bool {
        var moves = false
        if let flight {
            let time = max(0, now - flight.start)
            if time >= Self.rest(flight.spring) {
                camera = flight.to
                self.flight = nil
            } else {
                camera = .between(flight.from, flight.to, at: CGFloat(flight.spring.value(target: 1.0, time: time)), middle: flight.middle)
                moves = true
            }
        }
        if let throwing {
            let left = exp(-max(0, now - throwing.start) / Self.glide)
            let way = CGSize(width: throwing.speed.width * Self.glide * (1 - left), height: throwing.speed.height * Self.glide * (1 - left))
            camera = throwing.from.moved(by: way).kept(throwing.tree, in: throwing.room)
            if hypot(throwing.speed.width, throwing.speed.height) * left < 12 { self.throwing = nil } else { moves = true }
        }
        if movesFrom != nil {
            if movesPart(now) == 1, now - movesFrom! >= (reducesMotion ? 0.2 : Self.rest(Self.folding)) {
                movesFrom = nil
                for index in nodes.indices { nodes[index].leave(nodes[index], at: 1) }
            } else { moves = true }
        }
        if let from = tellsFrom {
            if now - from >= Self.telling { tellsFrom = nil } else { moves = true }
        }
        if now - hovered.from < Self.light || now - selected.from < Self.light || now - mapped.from < Self.mapping { moves = true }
        return moves
    }

    /// Neither the zoom nor a node is on its way: letters can stand on whole pixels.
    var isSteady: Bool { movesFrom == nil && (flight == nil || flight!.from.zoom == flight!.to.zoom) }

    /// The numbers a frame at `now` is drawn with.
    func frame(size: CGSize, backing: CGFloat, glyphScale: CGFloat, map: TreeMap?, window: CGRect, at now: TimeInterval) -> TreeRenderer.Frame {
        var frame = TreeRenderer.Frame()
        frame.viewport = SIMD2(Float(size.width), Float(size.height))
        frame.backing = Float(backing)
        frame.zoom = Float(camera.zoom)
        // On whole pixels, or a slow drag would blur the letters.
        frame.offset = SIMD2(Float((camera.offset.x * backing).rounded() / backing), Float((camera.offset.y * backing).rounded() / backing))
        frame.moves = movesPart(now)
        frame.tells = tellsFrom.map { Self.ramp($0, now, Self.telling) } ?? 1
        frame.glyphScale = Float(glyphScale)
        frame.isExact = isSteady && abs(glyphScale - camera.zoom * backing) < 0.0001 ? 1 : 0
        (frame.selected, frame.wasSelected) = (Int32(selected.now), Int32(selected.before))
        (frame.hovered, frame.wasHovered) = (Int32(hovered.now), Int32(hovered.before))
        frame.selecting = Self.ramp(selected.from, now, Self.light)
        frame.hovering = Self.ramp(hovered.from, now, Self.light)
        if let map {
            func four(_ rect: CGRect) -> SIMD4<Float> { SIMD4(Float(rect.minX), Float(rect.minY), Float(rect.width), Float(rect.height)) }
            frame.map = four(map.frame)
            frame.window = four(window)
            frame.mapOrigin = SIMD2(Float(map.origin.x), Float(map.origin.y))
            frame.mapScale = SIMD2(Float(map.scale.width), Float(map.scale.height))
            let part = Self.ramp(mapped.from, now, Self.mapping)
            frame.mapShows = mapped.now ? part : 1 - part
        }
        return frame
    }
}
