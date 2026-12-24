// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import GroveCore
import Metal
import QuartzCore
import SwiftUI

/// The canvas on the screen: takes the pointer, the trackpad and the keys, and draws a frame for
/// each refresh of the display as long as something moves. When nothing does, nothing runs.
final class TreeCanvasView: NSView, TreeCanvas, CAMetalDisplayLinkDelegate {
    private let model: TreeCanvasModel
    private(set) var motion: TreeMotion
    private let sheet = CAMetalLayer()
    /// It brings a free drawable with each refresh. Asking the layer for one waits for it on the main
    /// thread, and after one late frame every following one does: 8 ms in each, for nothing.
    private var link: CAMetalDisplayLink?
    private var places: MTLBuffer?
    private var placesAreOld = true
    var reducesMotion = false { didSet { motion.reducesMotion = reducesMotion } }
    /// Off while the panel is closed around it.
    var isShowing = true { didSet { if isShowing != oldValue { isShowing ? wake() : rest() } } }
    /// The node under the pointer that has more to say than fits, once the pointer rests on it.
    var onHint: (TreeHint?) -> Void = { _ in }
    var onZoom: (CGFloat) -> Void = { _ in }
    /// What a frame cost, for the measuring test: the main thread's part and the graphics processor's.
    var onFrame: ((_ main: TimeInterval, _ commands: MTLCommandBuffer) -> Void)?
    /// Off in the tests: a virtual Mac, such as GitHub's, keeps what it is given to show for seconds, and
    /// after three frames none is free for the next refresh.
    static var presents = true

    private var hasPlace = false
    private var hovered: Int?
    private var hint: DispatchWorkItem?
    private var press: Press?
    /// Letters are being drawn for another zoom.
    private var isLettering = false

    init(model: TreeCanvasModel) {
        self.model = model
        model.keepCamera()
        motion = TreeMotion(camera: model.camera ?? TreeCamera())
        hasPlace = model.camera != nil
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        sheet.device = TreeRenderer.shared?.device
        sheet.pixelFormat = .bgra8Unorm
        sheet.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        sheet.framebufferOnly = true
        sheet.isOpaque = true
        sheet.backgroundColor = .black
        model.canvas = self
        if model.isReady {
            motion.move(to: model.layout, before: model.tree.nodes.map { _ in nil }, gone: model.scene?.gone ?? [], at: now)
            motion.select(model.selected.flatMap(model.tree.index(of:)), at: -1)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func makeBackingLayer() -> CALayer { sheet }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private var now: TimeInterval { CACurrentMediaTime() }
    private var backing: CGFloat { window?.backingScaleFactor ?? 2 }
    var camera: TreeCamera? { hasPlace ? motion.destination : nil }

    /// What of the canvas the side panel leaves free.
    private var room: CGRect { CGRect(x: 0, y: 0, width: max(200, bounds.width - model.covered(in: bounds.width)), height: bounds.height) }
    /// The room without the row of buttons at the bottom.
    private var clear: CGRect { CGRect(x: 0, y: 0, width: room.width, height: max(100, room.height - 44)) }
    private var middle: CGPoint { CGPoint(x: clear.midX, y: clear.midY) }

    // MARK: - Size, window

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { keep(); return }
        guard sheet.device != nil else { return }
        let link = CAMetalDisplayLink(metalLayer: sheet)
        link.delegate = self
        link.isPaused = true
        link.add(to: .main, forMode: .common)
        self.link = link
        fitSheet()
        window?.makeFirstResponder(self)
    }

    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); fitSheet() }

    override func setFrameSize(_ size: NSSize) {
        let before = bounds.size
        super.setFrameSize(size)
        guard size != before else { return }
        fitSheet()
        // The first size it gets is the one it is to be seen in.
        if !hasPlace || before == .zero { settleCamera() }
    }

    private func fitSheet() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let size = CGSize(width: (bounds.width * backing).rounded(), height: (bounds.height * backing).rounded())
        sheet.contentsScale = backing
        if sheet.drawableSize != size { sheet.drawableSize = size }
        wake()
    }

    private func settleCamera() {
        guard model.isReady, bounds.width > 0 else { return }
        if hasPlace { motion.look(motion.camera.kept(model.layout.size, in: clear)) } else {
            motion.look(opening)
            hasPlace = true
        }
        // The first picture comes with the next refresh, like every other one: once a link brings the
        // drawables, asking the layer for one of its own is an exception.
        wake()
        // Not from inside the layout that gave it its size.
        DispatchQueue.main.async { [weak self] in self.map { $0.onZoom($0.motion.camera.zoom) } }
        letters(soon: false)
    }

    private var whole: TreeCamera { .whole(model.layout.size, in: clear) }
    private var opening: TreeCamera { .opening(model.layout.size, nodes: model.meant, first: model.first, in: clear) }
    /// The smallest zoom by hand: a tree that needs a smaller one to be seen whole can have it.
    private var least: CGFloat { min(TreeCamera.zooms.lowerBound, whole.zoom) }

    // MARK: - What the model says

    func perform(_ move: TreeMove) {
        let time = now
        switch move {
        case .scene(let before, let gone):
            let wasEmpty = motion.nodes.isEmpty
            motion.move(to: model.layout, before: before, gone: gone, at: time)
            motion.renumber(selected: model.selected.flatMap(model.tree.index(of:)), hovered: nil)
            hovered = nil
            if model.scene?.tells == true { motion.tell(at: time) }
            placesAreOld = true
            if wasEmpty { settleCamera() } else { stayAtTheTree() }
            letters(soon: true)
        case .nodes(let keeps):
            if let keeps, motion.nodes.indices.contains(keeps), model.layout.places.indices.contains(keeps) {
                // It stays under the pointer while the others make room.
                let was = motion.nodes[keeps].to, camera = motion.destination
                let next = model.layout.places[keeps].frame.origin
                motion.fly(to: camera.moved(by: CGSize(width: 0, height: (CGFloat(was.y) - next.y) * camera.zoom)), middle: middle, folding: true, at: time)
            }
            motion.move(to: model.layout, at: time)
            placesAreOld = true
            stayAtTheTree()
        case .select:
            motion.select(model.selected.flatMap(model.tree.index(of:)), at: time)
        case .show(let index):
            let next = shown(index, from: motion.destination)
            if next != motion.destination { fly(to: next) }
        case .opening: fly(to: opening)
        case .whole: fly(to: whole)
        case .zoom(let factor): fly(to: motion.destination.zoomed(to: motion.destination.zoom * factor, about: middle, least: least).kept(model.layout.size, in: clear))
        }
        tellVoiceOver(move)
        wake()
    }

    private func shown(_ index: Int, from camera: TreeCamera) -> TreeCamera {
        let places = model.layout.places
        let children = places[index].isOpen ? model.tree.nodes[index].children.filter { places[$0].isShown }.map { places[$0].frame } : []
        return camera.showing(places[index].frame, with: children.reduce(nil) { $0?.union($1) ?? $1 }, in: clear)
    }

    /// A smaller tree may have left the part one looks at.
    private func stayAtTheTree() {
        let kept = motion.destination.kept(model.layout.size, in: clear)
        if hasPlace, kept != motion.destination { fly(to: kept) }
    }

    private func fly(to camera: TreeCamera) {
        motion.fly(to: camera, middle: middle, at: now)
        showMap()
        wake()
    }

    // MARK: - Frames

    /// It draws with every refresh of the display.
    var isRunning: Bool { link?.isPaused == false }

    /// Draws at the next refresh, and goes on while something moves.
    private func wake() { if isShowing { link?.isPaused = false } }

    private func rest() {
        link?.isPaused = true
        mapping?.cancel()
        setHint(nil)
        keep()
    }

    /// Not the way a page was left that another one has followed already.
    private func keep() { if model.canvas === self { model.rememberNow() } }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        let start = now, time = update.targetPresentationTimestamp
        let zoom = motion.camera.zoom
        let moves = motion.advance(to: time)
        draw(at: time, on: update.drawable, since: start)
        if motion.camera.zoom != zoom { zoomed() }
        guard !moves else { return }
        link.isPaused = true
        placesAreOld = true
        letters(soon: false)
        model.remember()
        settleMap()
        // What moved away from under the pointer is not what it points at any more.
        if press == nil { hover(pointer) }
    }

    // MARK: The overview

    /// It lies over the tree: when everything stands still and there are nodes under it, it goes, and is
    /// back as soon as something moves or the pointer comes near.
    private var mapping: DispatchWorkItem?

    private var coversNodes: Bool {
        let under = motion.camera.inTree(map.frame)
        return model.layout.places.contains { $0.isShown && $0.frame.intersects(under) }
    }
    private var isAtMap: Bool { pointer.map(map.frame.insetBy(dx: -24, dy: -24).contains) ?? false }

    private func showMap() {
        mapping?.cancel()
        guard !motion.showsMap else { return }
        motion.showMap(true, at: now)
        wake()
    }

    private func settleMap() {
        mapping?.cancel()
        guard motion.showsMap, coversNodes, !isAtMap else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isShowing, !self.isRunning, self.coversNodes, !self.isAtMap else { return }
            self.motion.showMap(false, at: self.now)
            self.wake()
        }
        mapping = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    private func zoomed() {
        onZoom(motion.camera.zoom)
        // Far from what the letters were drawn for: others on the way, not only at the end of it.
        let ratio = TreeRenderer.pageScale(zoom: motion.camera.zoom, backing: backing) / (model.scene?.page.scale ?? 2)
        if ratio > 1.7 || ratio < 0.4 { letters(soon: false) }
    }

    private func draw(at time: TimeInterval, on drawable: CAMetalDrawable, since start: TimeInterval) {
        guard bounds.width > 0, let renderer = TreeRenderer.shared else { return }
        if placesAreOld {
            places = renderer.places(motion.nodes)
            placesAreOld = false
        }
        guard let commands = renderer.commands() else { return }
        renderer.draw(drawn, places: places, frame: frame(at: time), into: drawable.texture, commands: commands)
        if Self.presents { commands.present(drawable) }
        commands.commit()
        onFrame?(now - start, commands)
    }

    /// The canvas as a picture, for a render: ImageRenderer draws no layer. `sharp`: with letters drawn
    /// for the zoom it has.
    static func picture(of model: TreeCanvasModel, size: CGSize, sharp: Bool = true) -> CGImage? {
        guard size.width > 0, size.height > 0, let renderer = TreeRenderer.shared else { return nil }
        let view = still(of: model, size: size)
        let scale = TreeRenderer.pageScale(zoom: view.motion.camera.zoom, backing: 2)
        if sharp, let page = TreeRenderer.workshop.sync(execute: { renderer.page(scale: scale) }) { model.take(page) }
        return renderer.image(view.drawn, places: renderer.places(view.motion.nodes), frame: view.frame(at: view.now))
    }

    /// The same for a picture of the whole window, where the layer is left out. On the screen nobody asks
    /// for this: `layerContentsRedrawPolicy`.
    override func draw(_ dirty: NSRect) {
        guard let renderer = TreeRenderer.shared, bounds.width > 0,
              let image = renderer.image(drawn, places: renderer.places(motion.nodes), frame: frame(at: now)) else { return }
        NSImage(cgImage: image, size: bounds.size).draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
    }

    static func zoom(of model: TreeCanvasModel, size: CGSize) -> CGFloat { still(of: model, size: size).motion.camera.zoom }

    private static func still(of model: TreeCanvasModel, size: CGSize) -> TreeCanvasView {
        let view = TreeCanvasView(model: model)
        view.frame.size = size
        if let index = model.selected.flatMap(model.tree.index(of:)) { view.motion.look(view.shown(index, from: view.motion.camera)) }
        if view.coversNodes { view.motion.showMap(false, at: -1) }
        return view
    }

    /// A root with nothing under it is no tree: the page says so in words.
    private var drawn: TreeRenderer.Scene? { model.tree.isEmpty ? nil : model.scene }

    private func frame(at time: TimeInterval) -> TreeRenderer.Frame {
        let map = model.isReady && !model.tree.isEmpty ? self.map : nil
        return motion.frame(size: bounds.size, backing: backing, glyphScale: model.scene?.page.scale ?? 2, map: map,
                            window: map?.window(motion.camera, room: room) ?? .zero, at: time)
    }

    private var map: TreeMap { TreeMap(tree: model.layout.size, room: CGRect(origin: .zero, size: bounds.size)) }

    /// Draws the letters for the zoom it has now, away from the main thread. `soon`: when the zoom has
    /// stood for a moment. One page at a time: a pinch passes through many sizes, and only the one it
    /// has when a page is done counts.
    private func letters(soon: Bool) {
        let scale = TreeRenderer.pageScale(zoom: motion.camera.zoom, backing: backing)
        guard !isLettering, let page = model.scene?.page, page.scale != scale else { return }
        isLettering = true
        TreeRenderer.workshop.asyncAfter(deadline: .now() + (soon ? 0.08 : 0)) { [weak self] in
            let page = TreeRenderer.shared?.page(scale: scale)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isLettering = false
                guard let page else { return }
                self.model.take(page)
                // The frame this asks for is also the one that sees whether the zoom has gone on.
                self.wake()
            }
        }
    }

    // MARK: - Pointer

    /// The button is down.
    private struct Press {
        enum What { case canvas, map }
        var what: What
        var from: CGPoint
        var last: CGPoint
        var moved = false
        /// The last places of the pointer, for the speed it is let go with.
        var trail: [(point: CGPoint, time: TimeInterval)] = []
    }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = point(event)
        pointer = point
        setHint(nil)
        var press = Press(what: map.frame.contains(point) ? .map : .canvas, from: point, last: point)
        press.trail = [(point, event.timestamp)]
        self.press = press
        if press.what == .map { lookAt(map.inTree(point)) } else { motion.look(motion.camera) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard var press else { return }
        let point = point(event)
        pointer = point
        if press.what == .map { lookAt(map.inTree(point)); return }
        if !press.moved, hypot(point.x - press.from.x, point.y - press.from.y) < 4 { return }
        if !press.moved { NSCursor.closedHand.set() }
        press.moved = true
        drag(by: CGSize(width: point.x - press.last.x, height: point.y - press.last.y))
        press.last = point
        press.trail = press.trail.suffix(8) + [(point, event.timestamp)]
        self.press = press
    }

    override func mouseUp(with event: NSEvent) {
        guard let press else { return }
        self.press = nil
        guard press.what == .canvas else { return }
        if press.moved {
            // Held still before it was let go: it stays.
            let recent = press.trail.filter { event.timestamp - $0.time < 0.09 }
            if let first = recent.first, let last = recent.last, last.time > first.time {
                let time = last.time - first.time
                motion.throwCanvas(CGSize(width: (last.point.x - first.point.x) / time, height: (last.point.y - first.point.y) / time),
                                   tree: model.layout.size, room: clear, at: now)
                wake()
            }
            cursor(at: press.last)
            return
        }
        let point = motion.camera.inTree(press.from)
        guard let index = model.layout.node(at: point) else {
            if event.clickCount == 2 { fly(to: whole) } else if event.clickCount == 1 { model.choose(nil) }
            return
        }
        if let session = session(of: index, at: point) { model.onSession(session) } else { model.click(index) }
    }

    /// The session whose chip is at a point of the tree.
    private func session(of index: Int, at point: CGPoint) -> String? {
        guard let faces = model.scene?.faces, let chip = faces[index].session else { return nil }
        let origin = model.layout.places[index].frame.origin
        return chip.insetBy(dx: -3, dy: -5).contains(CGPoint(x: point.x - origin.x, y: point.y - origin.y)) ? model.tree.nodes[index].session?.id : nil
    }

    private func drag(by way: CGSize) {
        motion.look(motion.camera.moved(by: way).kept(model.layout.size, in: clear))
        showMap()
        wake()
    }

    private func lookAt(_ point: CGPoint) {
        let camera = motion.camera
        motion.look(TreeCamera(zoom: camera.zoom, offset: CGPoint(x: middle.x - point.x * camera.zoom, y: middle.y - point.y * camera.zoom)).kept(model.layout.size, in: clear))
        wake()
    }

    func zoom(by factor: CGFloat, about point: CGPoint) {
        motion.look(motion.camera.zoomed(to: motion.camera.zoom * factor, about: point, least: least).kept(model.layout.size, in: clear))
        showMap()
        wake()
    }

    override func scrollWheel(with event: NSEvent) {
        setHint(nil)
        let fine = event.hasPreciseScrollingDeltas
        if event.modifierFlags.contains(.command) {
            // What is left of a scroll before ⌘ was pressed is no zoom.
            guard event.momentumPhase.isEmpty else { return }
            zoom(by: exp(event.scrollingDeltaY * (fine ? 0.01 : 0.06)), about: point(event))
        } else {
            let step: CGFloat = fine ? 1 : 24
            // A wheel with one axis goes sideways with ⇧: the system has turned it already.
            drag(by: CGSize(width: event.scrollingDeltaX * step, height: event.scrollingDeltaY * step))
        }
    }

    override func magnify(with event: NSEvent) {
        setHint(nil)
        zoom(by: 1 + event.magnification, about: point(event))
    }

    /// Two fingers tapped twice: to a node's own size and back to the whole.
    override func smartMagnify(with event: NSEvent) {
        let point = point(event)
        fly(to: motion.camera.zoom < 0.95 ? motion.camera.zoomed(to: 1, about: point).kept(model.layout.size, in: clear) : whole)
    }

    // MARK: Hover

    /// Where the pointer is on the canvas, whatever moves under it.
    private var pointer: CGPoint?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        // The panel is not the active app's window: always.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { hover(point(event)) }
    override func mouseEntered(with event: NSEvent) { hover(point(event)) }
    override func mouseExited(with event: NSEvent) { hover(nil); NSCursor.arrow.set() }

    private func hover(_ point: CGPoint?) {
        // Its tracking area reaches under the side panel, where the pointer means the panel.
        let point = point.flatMap { room.contains($0) ? $0 : nil }
        pointer = point
        if isAtMap { showMap() } else { settleMap() }
        let onMap = point.map(map.frame.contains) ?? false
        let place = point.map(motion.camera.inTree)
        let index = onMap ? nil : place.flatMap(model.layout.node(at:))
        if let point { cursor(at: point) }
        guard index != hovered else { return }
        hovered = index
        motion.hover(index, at: now)
        wake()
        setHint(index)
    }

    private func cursor(at point: CGPoint) {
        if map.frame.contains(point) { NSCursor.arrow.set() } else if model.layout.node(at: motion.camera.inTree(point)) != nil { NSCursor.pointingHand.set() } else { NSCursor.openHand.set() }
    }

    private func setHint(_ index: Int?) {
        hint?.cancel()
        onHint(nil)
        guard let index, let face = model.scene?.faces[index] else { return }
        let node = model.tree.nodes[index]
        // Read from far away nothing can be read; else only what is not on the node anyway.
        let name = face.isCut || motion.camera.zoom < 0.6 ? node.name : nil
        guard name != nil || node.session != nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.hovered == index, self.press == nil else { return }
            self.onHint(TreeHint(name: name, session: node.session, frame: self.motion.camera.onScreen(self.model.layout.places[index].frame)))
        }
        hint = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    // MARK: - VoiceOver

    private var accessibilityIsOld = true
    /// By the node's id: VoiceOver stays on the element it is at while the tree changes around it.
    private var elements: [String: TreeNodeElement] = [:]
    /// The choice VoiceOver has heard of.
    private var told: String?
    /// What VoiceOver is told with; a test listens here.
    var tell: (Any, NSAccessibility.Notification) -> Void = NSAccessibility.post(element:notification:)

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .outline }
    override func accessibilityLabel() -> String? { "Tree of questions and work" }

    /// Made only when something asks for them, for the nodes that are open.
    override func accessibilityChildren() -> [Any]? {
        let shown = model.layout.shown.map(element)
        if accessibilityIsOld {
            accessibilityIsOld = false
            // Two connected folders may use the same id.
            elements = Dictionary(shown.map { ($0.id, $0) }) { first, _ in first }
        }
        return shown
    }

    override var accessibilityFocusedUIElement: Any? { spokenOf }

    /// The chosen node, or the canvas.
    private var spokenOf: Any {
        if let index = model.selected.flatMap(model.tree.index(of:)) { return element(index) }
        return self
    }

    private func element(_ index: Int) -> TreeNodeElement {
        let id = model.tree.nodes[index].id, place = model.layout.places[index]
        let element = elements[id] ?? TreeNodeElement(id: id) { [weak self] in
            guard let self, let index = self.model.tree.index(of: id) else { return }
            self.model.click(index)
        }
        if accessibilityIsOld || elements[id] == nil {
            element.setAccessibilityParent(self)
            element.setAccessibilityRole(.button)
            element.setAccessibilityLabel(model.tree.spoken(index, isOpen: place.opens ? place.isOpen : nil))
            element.setAccessibilitySelected(id == model.selected)
        }
        elements[id] = element
        let frame = camera.map { $0.onScreen(place.frame) } ?? .zero
        element.setAccessibilityFrameInParentSpace(CGRect(x: frame.minX, y: bounds.height - frame.maxY, width: frame.width, height: frame.height))
        return element
    }

    /// The arrows move the choice and not VoiceOver's own cursor: it has to be told, or it says nothing.
    private func tellVoiceOver(_ move: TreeMove) {
        accessibilityIsOld = true
        switch move {
        case .select:
            guard told != model.selected else { return }
            told = model.selected
            tell(spokenOf, .focusedUIElementChanged)
        case .nodes, .scene: tell(self, .layoutChanged)
        case .show, .opening, .whole, .zoom: break
        }
    }
}

final class TreeNodeElement: NSAccessibilityElement {
    let id: String
    private let press: () -> Void

    init(id: String, press: @escaping () -> Void) {
        self.id = id
        self.press = press
        super.init()
    }

    override func accessibilityPerformPress() -> Bool { press(); return true }
}

extension QuestionTree {
    /// A node in one sentence. `isOpen`: nil when there is nothing under it.
    func spoken(_ index: Int, isOpen: Bool? = nil) -> String {
        let node = nodes[index]
        var words = [node.name]
        if let leaf = node.leaf {
            switch leaf.state {
            case .ask: words.append(leaf.isCheck ? "check, waits for you" : "question, waits for you")
            case .answered: words.append("answered")
            case .work: words.append(leaf.item.percent.map { "in work, \($0) percent" } ?? "in work")
            case .todo: words.append("queued")
            case .later: words.append("later")
            case .done: words.append("done")
            case .dropped: words.append("dropped")
            }
            if leaf.state == .ask, leaf.item.holds { words.append("most important") }
        } else {
            if node.tally.open > 0 { words.append("\(node.tally.open) for you") }
            if node.tally.work > 0 { words.append("\(node.tally.work) in work") }
            if let session = node.session, let word = session.word() { words.append("session \(session.name), \(word)") }
            if let isOpen { words.append(isOpen ? "open" : "folded") }
        }
        return words.joined(separator: ", ")
    }
}

/// What the canvas says about the node the pointer rests on.
struct TreeHint: Equatable {
    /// Its whole name, where it does not fit.
    var name: String?
    var session: QuestionTree.Session?
    /// The node, on the canvas.
    var frame: CGRect
}
