// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import GroveCore
import Metal

/// Draws the canvas with the graphics processor. Everything a node is made of lies in one buffer
/// that changes only with the tree itself; where the nodes stand lies in a small one, with the
/// way they are on. A frame of a drag, a pinch or a fold is therefore the same few calls and one
/// block of numbers, whether the tree has forty leaves or two thousand.
///
/// Measured against the two other ways (400 and 2,000 leaves, everything unfolded): a view that draws
/// its nodes again for each frame, and a layer for each node. The numbers are in
/// `TreeCanvasPerformanceTests`.
final class TreeRenderer: @unchecked Sendable {
    /// Where text is laid out and letters are drawn: never the main thread.
    static let workshop = DispatchQueue(label: "dev.artemefimov.brow.tree", qos: .userInitiated)
    /// Made once, on `workshop`; nil on a Mac without Metal (a virtual one).
    static let shared: TreeRenderer? = MTLCreateSystemDefaultDevice().flatMap(TreeRenderer.init(device:))

    /// Makes the drawing program ready, so that the first picture does not wait for it.
    static func prepare() { workshop.async { _ = shared } }

    // MARK: - What the program reads

    struct Frame {
        var viewport = SIMD2<Float>.zero
        var offset = SIMD2<Float>.zero
        var zoom: Float = 1
        var backing: Float = 2
        var moves: Float = 1
        var tells: Float = 1
        var glyphScale: Float = 2
        var isExact: Int32 = 1
        var selected: Int32 = -1
        var hovered: Int32 = -1
        var wasSelected: Int32 = -1
        var wasHovered: Int32 = -1
        var selecting: Float = 1
        var hovering: Float = 1
        var mapOrigin = SIMD2<Float>.zero
        var mapScale = SIMD2<Float>.zero
        var map = SIMD4<Float>.zero
        var window = SIMD4<Float>.zero
        var mapShows: Float = 1
    }

    /// Where a node stands, and where it comes from.
    struct Node: Equatable {
        var from = SIMD2<Float>.zero
        var to = SIMD2<Float>.zero
        var size = SIMD2<Float>.zero
        var alphaFrom: Float = 0
        var alphaTo: Float = 0
        var litFrom: Float = 1
        var litTo: Float = 1
        /// 1 open, 0 folded, -1 nothing to open.
        var openFrom: Float = 0
        var openTo: Float = 0

        init() {}

        init(_ place: TreeLayout.Place) {
            to = SIMD2(Float(place.frame.minX), Float(place.frame.minY))
            size = SIMD2(Float(place.frame.width), Float(place.frame.height))
            alphaTo = place.isShown ? 1 : 0
            litTo = place.isLit ? 1 : 0
            openTo = place.opens ? place.isOpen ? 1 : 0 : -1
            (from, alphaFrom, litFrom, openFrom) = (to, alphaTo, litTo, openTo)
        }

        /// It starts from where `other` is at `part` of its way.
        mutating func leave(_ other: Node, at part: Float) {
            from = other.from + (other.to - other.from) * part
            alphaFrom = min(1, max(0, other.alphaFrom + (other.alphaTo - other.alphaFrom) * part))
            litFrom = min(1, max(0, other.litFrom + (other.litTo - other.litFrom) * part))
            openFrom = min(1, max(-1, other.openFrom + (other.openTo - other.openFrom) * part))
        }
    }

    /// A tree made ready to be drawn.
    struct Scene: @unchecked Sendable {
        let tree: QuestionTree
        let faces: [TreeFace]
        /// Nodes the tree no longer has: they fade where they stood. After the others, by the index
        /// they had.
        let gone: [Int]
        let marks: MTLBuffer
        let markCount: Int
        /// A child and its parent.
        let wires: MTLBuffer
        let wireCount: Int
        let colors: MTLBuffer
        private(set) var page: TreeGlyphs.Page
        /// Something in it says something else than before.
        let tells: Bool

        /// The same with letters for another zoom; those that lack some of its signs are of no use.
        func with(_ page: TreeGlyphs.Page) -> Scene {
            guard page.count >= self.page.count else { return self }
            var scene = self
            scene.page = page
            return scene
        }
    }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let ground, wire, mark, map, plate: MTLRenderPipelineState
    private let faces = TreeFaces()

    init?(device: MTLDevice) {
        guard let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: TreeShaders.source, options: nil) else { return nil }
        func pipeline(_ vertex: String, _ fragment: String, blends: Bool = true) -> MTLRenderPipelineState? {
            let description = MTLRenderPipelineDescriptor()
            description.vertexFunction = library.makeFunction(name: vertex)
            description.fragmentFunction = library.makeFunction(name: fragment)
            let color = description.colorAttachments[0]!
            color.pixelFormat = .bgra8Unorm
            color.isBlendingEnabled = blends
            color.sourceRGBBlendFactor = .one
            color.sourceAlphaBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try? device.makeRenderPipelineState(descriptor: description)
        }
        guard let ground = pipeline("groundVertex", "groundFragment", blends: false), let wire = pipeline("wireVertex", "wireFragment"),
              let mark = pipeline("markVertex", "markFragment"), let map = pipeline("mapVertex", "dashFragment"),
              let plate = pipeline("mapPlateVertex", "dashFragment") else { return nil }
        (self.device, self.queue) = (device, queue)
        (self.ground, self.wire, self.mark, self.map, self.plate) = (ground, wire, mark, map, plate)
    }

    // MARK: - Making a scene (on `workshop`)

    /// The scale letters are drawn for at a zoom. Below a quarter they are strokes.
    static func pageScale(zoom: CGFloat, backing: CGFloat) -> CGFloat { max(zoom, 0.25) * backing }

    /// `before` is what is on the canvas now: what differs comes in, the rest is left alone.
    func scene(of tree: QuestionTree, after before: Scene?, scale: CGFloat, now: Date = Date()) -> Scene? {
        dispatchPrecondition(condition: .onQueue(Self.workshop))
        let made = faces.faces(of: tree, now: now)
        var gone: [Int] = []
        var changed: [Int: Int] = [:]
        if let before {
            for (index, node) in before.tree.nodes.enumerated() {
                guard let next = tree.index(of: node.id) else { gone.append(index); continue }
                if before.faces[index].marks != made[next].marks { changed[next] = index }
            }
        }
        var marks: [TreeMark] = []
        marks.reserveCapacity(made.reduce(0) { $0 + $1.marks.count })
        func add(_ face: [TreeMark], to node: Int, kind: UInt32 = 0) {
            for mark in face {
                var mark = mark
                mark.node = UInt32(node)
                mark.kind |= kind << 8
                marks.append(mark)
            }
        }
        for (place, index) in gone.enumerated() { add(before!.faces[index].marks, to: tree.nodes.count + place) }
        // The last ones first: what comes out of a branch comes from behind it.
        for index in tree.nodes.indices.reversed() {
            guard let old = changed[index].map({ before!.faces[$0].marks }) else { add(made[index].marks, to: index); continue }
            let (still, new, over) = Self.compare(old, made[index].marks)
            add(still, to: index)
            add(over, to: index, kind: 2)
            add(new, to: index, kind: 1)
        }
        var wires: [SIMD2<UInt32>] = tree.nodes.enumerated().compactMap { index, node in
            node.parent.map { SIMD2(UInt32(index), UInt32($0)) }
        }
        for (place, index) in gone.enumerated() {
            guard let parent = before!.tree.nodes[index].parent.flatMap({ tree.index(of: before!.tree.nodes[$0].id) }) else { continue }
            wires.append(SIMD2(UInt32(tree.nodes.count + place), UInt32(parent)))
        }
        var colors = tree.nodes.map { node -> UInt32 in
            if let leaf = node.leaf { return leaf.state == .ask || leaf.state == .work ? TreeInk.of(leaf).packed : TreeInk(0x4A4A4E).packed }
            return node.tally.important > 0 ? TreeInk.important.packed : node.tally.open > 0 ? TreeInk.ask.packed : TreeInk(0x6A6A6E).packed
        }
        colors += gone.map { _ in 0 }
        guard let page = page(scale: scale, atLeast: before?.page),
              let markBuffer = buffer(marks), let wireBuffer = buffer(wires.isEmpty ? [.zero] : wires), let colorBuffer = buffer(colors) else { return nil }
        return Scene(tree: tree, faces: made, gone: gone, marks: markBuffer, markCount: marks.count, wires: wireBuffer, wireCount: wires.count,
                     colors: colorBuffer, page: page, tells: !changed.isEmpty)
    }

    /// The letters for a zoom, or `known` when it has them all.
    func page(scale: CGFloat, atLeast known: TreeGlyphs.Page? = nil) -> TreeGlyphs.Page? {
        dispatchPrecondition(condition: .onQueue(Self.workshop))
        if let known, known.scale == scale, known.count == faces.glyphs.count { return known }
        return faces.glyphs.page(scale: scale, device: device)
    }

    /// What stays, what comes and what goes. A bar is the same bar with another length.
    static func compare(_ old: [TreeMark], _ new: [TreeMark]) -> (still: [TreeMark], new: [TreeMark], over: [TreeMark]) {
        var left = old
        var still: [TreeMark] = [], fresh: [TreeMark] = []
        for mark in new {
            if let same = left.firstIndex(of: mark) {
                left.remove(at: same)
                still.append(mark)
            } else if mark.kind == TreeMark.Kind.bar.rawValue || mark.kind == TreeMark.Kind.body.rawValue,
                      let same = left.firstIndex(where: { $0.kind == mark.kind && $0.fill == mark.fill && $0.origin == mark.origin }) {
                var mark = mark
                mark.from = left.remove(at: same).to
                still.append(mark)
            } else { fresh.append(mark) }
        }
        return (still, fresh, left)
    }

    private func buffer<T>(_ values: [T]) -> MTLBuffer? {
        values.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }
    }

    /// The nodes' places for the program. A new buffer each time: the last frame may still read the old one.
    func places(_ nodes: [Node]) -> MTLBuffer? { nodes.isEmpty ? nil : buffer(nodes) }

    // MARK: - Drawing

    func draw(_ scene: Scene?, places: MTLBuffer?, frame: Frame, into texture: MTLTexture, commands: MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        var frame = frame
        let length = MemoryLayout<Frame>.stride
        encoder.setVertexBytes(&frame, length: length, index: 0)
        encoder.setFragmentBytes(&frame, length: length, index: 0)
        encoder.setRenderPipelineState(ground)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        if let scene, let places {
            encoder.setVertexBuffer(places, offset: 0, index: 1)
            if scene.wireCount > 0 {
                encoder.setRenderPipelineState(wire)
                encoder.setVertexBuffer(scene.wires, offset: 0, index: 2)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 58, instanceCount: scene.wireCount)
            }
            encoder.setRenderPipelineState(mark)
            encoder.setVertexBuffer(scene.marks, offset: 0, index: 2)
            encoder.setVertexBuffer(scene.page.table, offset: 0, index: 3)
            encoder.setFragmentTexture(scene.page.texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: scene.markCount)
            if frame.map.z > 0, frame.mapShows > 0 {
                encoder.setRenderPipelineState(plate)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 1)
                encoder.setRenderPipelineState(map)
                encoder.setVertexBuffer(scene.colors, offset: 0, index: 2)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: scene.tree.nodes.count)
                encoder.setRenderPipelineState(plate)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 1, baseInstance: 1)
            }
        }
        encoder.endEncoding()
    }

    func commands() -> MTLCommandBuffer? { queue.makeCommandBuffer() }

    /// The canvas as a picture, for a render without a window.
    func image(_ scene: Scene?, places: MTLBuffer?, frame: Frame) -> CGImage? {
        let width = Int((frame.viewport.x * frame.backing).rounded()), height = Int((frame.viewport.y * frame.backing).rounded())
        let description = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        description.usage = .renderTarget
        description.storageMode = .shared
        guard width > 0, height > 0, let texture = device.makeTexture(descriptor: description), let commands = commands() else { return nil }
        draw(scene, places: places, frame: frame, into: texture, commands: commands)
        commands.commit()
        commands.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
