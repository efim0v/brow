// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import CoreText
import GroveCore

/// The canvas's colours, as four bytes the drawing program takes, and for the views beside it.
struct TreeInk: Equatable, Sendable {
    let red, green, blue: UInt8
    var alpha: UInt8 = 255

    init(_ hex: UInt32, alpha: Double = 1) {
        red = UInt8(hex >> 16 & 255)
        green = UInt8(hex >> 8 & 255)
        blue = UInt8(hex & 255)
        self.alpha = UInt8((alpha * 255).rounded())
    }

    init(_ color: NSColor) {
        let rgb = color.usingColorSpace(.sRGB) ?? .white
        red = UInt8((min(max(rgb.redComponent, 0), 1) * 255).rounded())
        green = UInt8((min(max(rgb.greenComponent, 0), 1) * 255).rounded())
        blue = UInt8((min(max(rgb.blueComponent, 0), 1) * 255).rounded())
    }

    var packed: UInt32 { UInt32(red) | UInt32(green) << 8 | UInt32(blue) << 16 | UInt32(alpha) << 24 }

    static let text = TreeInk(0xF2F2F7)
    static let quiet = TreeInk(0xD1D1D6)
    static let faint = TreeInk(0x8E8E93)
    static let fainter = TreeInk(0x636366)
    static let line = TreeInk(0x242426)
    static let strongLine = TreeInk(0x2C2C2E)
    static let leaf = TreeInk(0x0B0B0C)
    static let branch = TreeInk(0x151517)
    static let black = TreeInk(0x000000)
    /// Everything hangs on it.
    static let important = TreeInk(0xFF375F)
    /// Waits for the user: `NotchTheme.needsYou`.
    static let ask = TreeInk(0xFFD05C)
    static let work = TreeInk(0x0A84FF)
    static let done = TreeInk(0x30D158)
    static let artifact = TreeInk(0xBF5AF2)
    static let thread = TreeInk(0x64D2FF)

    static func of(_ leaf: QuestionTree.Leaf) -> TreeInk {
        switch leaf.state {
        case .ask: return leaf.item.holds ? important : ask
        case .answered, .done: return done
        case .work: return work
        case .todo: return faint
        case .later, .dropped: return fainter
        }
    }
}

extension QuestionTree.Leaf {
    /// The sign in a leaf's box.
    var symbol: String {
        switch state {
        case .ask: return isCheck ? "square" : "questionmark"
        case .answered, .done: return "checkmark"
        case .work: return "arrow.clockwise"
        case .todo: return "circle"
        case .later: return "pause.fill"
        case .dropped: return "xmark"
        }
    }
}

extension QuestionTree.Session {
    /// Its state in a word or two; nil when nothing is known.
    func word(now: Date = Date()) -> String? {
        if let fullUntil, fullUntil > now { return "full until " + Self.clock.string(from: fullUntil) }
        switch state {
        case .working: return "working"
        case .needsPermission, .asksYou, .yourTurn: return "waits"
        case .closed: return "closed"
        case nil: return nil
        }
    }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
}

/// One thing a node is drawn with: a plate, a bar, a letter. In the node's own points, so that a
/// node moves without being made again. Read by `TreeShaders`.
struct TreeMark: Equatable {
    enum Kind: UInt32 { case body = 0, plate, bar, caret, letter, standIn }

    var origin = SIMD2<Float>.zero
    var size = SIMD2<Float>.zero
    /// A bar's part, before and now.
    var from: Float = 0
    var to: Float = 0
    var node: UInt32 = 0
    /// In the second byte: 1 it is new and comes in, 2 it is over and goes.
    var kind: UInt32 = 0
    var fill: UInt32 = 0
    var stroke: UInt32 = 0
    var radius: Float = 0
    var border: Float = 0
    var glyph: UInt32 = 0
    var pad: UInt32 = 0

    static func plate(_ kind: Kind, _ frame: CGRect, radius: CGFloat, fill: TreeInk, stroke: TreeInk = TreeInk(0, alpha: 0),
                      border: CGFloat = 0) -> TreeMark {
        TreeMark(origin: SIMD2(Float(frame.minX), Float(frame.minY)), size: SIMD2(Float(frame.width), Float(frame.height)),
                 kind: kind.rawValue, fill: fill.packed, stroke: stroke.packed, radius: Float(radius), border: Float(border))
    }
}

/// A node as it is drawn, and the parts of it that do something of their own.
struct TreeFace: Equatable {
    var marks: [TreeMark] = []
    /// The live session's chip.
    var session: CGRect?
    /// The name does not fit.
    var isCut = false
}

/// Turns nodes into marks. It keeps the faces it has made: a node that says the same costs nothing.
/// Used by one queue at a time (`TreeRenderer.workshop`).
final class TreeFaces {
    /// What a face is made of.
    private struct Words: Equatable {
        var name: String
        var width: CGFloat
        var depth: Int
        var tally: QuestionTree.Tally
        var leaf: QuestionTree.Leaf?
        var session: QuestionTree.Session?
        var word: String?
        var artifacts: Int
    }

    let glyphs = TreeGlyphs()
    private var made: [String: (words: Words, face: TreeFace)] = [:]

    private static func font(_ size: CGFloat, _ weight: NSFont.Weight, digits: Bool = false) -> CTFont {
        digits ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
    }
    private let titles = [font(16, .semibold), font(15, .semibold), font(14, .semibold)]
    private let plain = font(14, .regular)
    private let badge = font(11, .bold, digits: true)
    private let small = font(11.5, .regular, digits: true)

    /// The faces of a tree's nodes, by their index. Those made for nodes that are gone go too.
    func faces(of tree: QuestionTree, now: Date) -> [TreeFace] {
        var kept: [String: (words: Words, face: TreeFace)] = [:]
        kept.reserveCapacity(tree.nodes.count)
        let faces = tree.nodes.map { node -> TreeFace in
            let words = Words(name: node.name, width: TreeLayout.width(depth: node.depth, isLeaf: node.leaf != nil), depth: node.depth,
                              tally: node.tally, leaf: node.leaf, session: node.session, word: node.session?.word(now: now),
                              artifacts: node.artifacts.count)
            let entry = made[node.id].flatMap { $0.words == words ? $0 : nil } ?? (words: words, face: face(words))
            kept[node.id] = entry
            return entry.face
        }
        made = kept
        return faces
    }

    // MARK: - One face

    private func face(_ words: Words) -> TreeFace {
        let height = TreeLayout.height(depth: words.depth, isLeaf: words.leaf != nil)
        return words.leaf.map { face($0, words, height) } ?? branch(words, height)
    }

    private func branch(_ words: Words, _ height: CGFloat) -> TreeFace {
        var face = TreeFace()
        let isRoot = words.depth == 0
        face.marks.append(.plate(.body, CGRect(x: 0, y: 0, width: words.width, height: height), radius: isRoot ? 12 : 9,
                                 fill: isRoot ? .black : .branch, stroke: isRoot ? .strongLine : .line, border: 1))
        // Out of sight on a branch with nothing to open: `TreeRenderer.Node.open`.
        face.marks.append(.plate(.caret, CGRect(x: 11, y: height / 2 - 4, width: 8, height: 8), radius: 0, fill: .faint))
        let start: CGFloat = 26
        let font = titles[min(words.depth, 2)]
        let title = Self.line(words.name, font)
        let tally = words.tally

        /// From the right edge inwards; the first ones go first when there is no room for the name.
        var parts: [(width: CGFloat, draw: (inout TreeFace, CGFloat) -> Void)] = []
        var bars = 0
        for (percent, ink) in [(tally.workPercent, TreeInk.work), (tally.answersPercent, .ask)] {
            guard let percent else { continue }
            bars += 1
            parts.append((30, { face, x in face.marks.append(Self.bar(CGRect(x: x, y: height / 2 - 2, width: 30, height: 4), percent, ink)) }))
        }
        if words.artifacts > 0 {
            parts.append(chip(words.artifacts > 1 ? "\(words.artifacts)" : nil, symbol: "diamond.inset.filled", ink: .artifact, height))
        }
        if tally.work > 0 { parts.append(count(tally.work, fill: .work, ink: TreeInk(0xFFFFFF), height)) }
        if tally.open > 0 { parts.append(count(tally.open, fill: .ask, ink: .black, height)) }
        if tally.important > 0 { parts.append(count(tally.important, fill: .important, ink: TreeInk(0xFFFFFF), height)) }
        let must = parts.count - bars - (words.artifacts > 0 ? 1 : 0) - (tally.work > 0 ? 1 : 0)
        if let session = words.session, let word = words.word { parts.append(live(session, word, height)) }

        let gap: CGFloat = 7
        func room(_ parts: ArraySlice<(width: CGFloat, draw: (inout TreeFace, CGFloat) -> Void)>) -> CGFloat {
            words.width - 10 - start - parts.reduce(0) { $0 + $1.width + gap }
        }
        // The bars, the pages and the work are also in the side panel: the name matters more.
        var shown = parts[...]
        while shown.count > must, shown.count > 1, room(shown) < min(title.width, 118) {
            // The bars go together: one alone does not say whose it is.
            shown = shown.dropFirst(shown.count == parts.count ? max(bars, 1) : 1)
        }
        var right = words.width - 10
        for part in shown {
            right -= part.width
            part.draw(&face, right)
            right -= gap
        }
        write(words.name, title, font, at: start, width: right - start, height, .text, &face)
        return face
    }

    private func face(_ leaf: QuestionTree.Leaf, _ words: Words, _ height: CGFloat) -> TreeFace {
        var face = TreeFace()
        let ink = TreeInk.of(leaf)
        face.marks.append(.plate(.body, CGRect(x: 0, y: 0, width: words.width, height: height), radius: 9, fill: .leaf, stroke: .line, border: 1))
        face.marks.append(.plate(.plate, CGRect(x: 11, y: height / 2 - 9, width: 18, height: 18), radius: 5, fill: TreeInk(0, alpha: 0),
                                 stroke: ink, border: 1.4))
        sign(leaf.symbol, 9, .bold, middle: CGPoint(x: 20, y: height / 2), ink, &face)

        var right = words.width - 11
        func put(_ part: (width: CGFloat, draw: (inout TreeFace, CGFloat) -> Void)) {
            right -= part.width
            part.draw(&face, right)
            right -= 7
        }
        if !leaf.item.threads.isEmpty {
            put((8, { face, x in
                face.marks.append(.plate(.plate, CGRect(x: x, y: height / 2 - 4, width: 8, height: 8), radius: 4, fill: .thread))
            }))
        }
        if !leaf.item.links.isEmpty { put(chip(nil, symbol: "diamond.inset.filled", ink: .artifact, height)) }
        if leaf.state == .work, let percent = leaf.item.percent { put(note("\(percent)%", height)) }
        if leaf.state == .ask, let minutes = leaf.item.minutes { put(note("\(minutes) min", height)) }
        let isQuiet = leaf.state == .answered || leaf.state.isOver
        let title = Self.line(words.name, plain)
        write(words.name, title, plain, at: 38, width: right - 38, height, isQuiet ? .faint : .quiet, &face)
        if leaf.state == .dropped {
            face.marks.append(.plate(.plate, CGRect(x: 38, y: height / 2 + 0.5, width: min(title.width, right - 38), height: 1), radius: 0, fill: .faint))
        }
        return face
    }

    // MARK: - Parts

    private typealias Part = (width: CGFloat, draw: (inout TreeFace, CGFloat) -> Void)

    private static func bar(_ frame: CGRect, _ percent: Int, _ ink: TreeInk) -> TreeMark {
        var bar = TreeMark.plate(.bar, frame, radius: 2, fill: ink, stroke: .strongLine)
        bar.to = Float(percent) / 100
        bar.from = bar.to
        return bar
    }

    private func count(_ number: Int, fill: TreeInk, ink: TreeInk, _ height: CGFloat) -> Part {
        let line = Self.line("\(number)", badge)
        let width = max(18, line.width + 10)
        return (width, { [self] face, x in
            face.marks.append(.plate(.plate, CGRect(x: x, y: height / 2 - 9, width: width, height: 18), radius: 9, fill: fill))
            letters(line.line, at: CGPoint(x: x + (width - line.width) / 2, y: Self.baseline(height, badge)), ink, &face)
        })
    }

    private func note(_ text: String, _ height: CGFloat) -> Part {
        let line = Self.line(text, small)
        let width = max(18, line.width + 14)
        return (width, { [self] face, x in
            face.marks.append(.plate(.plate, CGRect(x: x, y: height / 2 - 9, width: width, height: 18), radius: 9, fill: .black, stroke: .strongLine, border: 1))
            letters(line.line, at: CGPoint(x: x + (width - line.width) / 2, y: Self.baseline(height, small)), .quiet, &face)
        })
    }

    private func chip(_ text: String?, symbol: String, ink: TreeInk, _ height: CGFloat) -> Part {
        let line = text.map { Self.line($0, badge) }
        let width = line.map { $0.width + 22 } ?? 18
        return (width, { [self] face, x in
            face.marks.append(.plate(.plate, CGRect(x: x, y: height / 2 - 9, width: width, height: 18), radius: 9, fill: TreeInk(0, alpha: 0), stroke: ink, border: 1))
            sign(symbol, 7.5, .semibold, middle: CGPoint(x: x + 9, y: height / 2), ink, &face)
            if let line { letters(line.line, at: CGPoint(x: x + 16, y: Self.baseline(height, badge)), ink, &face) }
        })
    }

    private func live(_ session: QuestionTree.Session, _ word: String, _ height: CGFloat) -> Part {
        let line = Self.line(word, small)
        let width = line.width + 27
        let color = session.color.map { TreeInk(NSColor(NotchTheme.account($0))) } ?? .faint
        return (width, { [self] face, x in
            let frame = CGRect(x: x, y: height / 2 - 9, width: width, height: 18)
            face.session = frame
            face.marks.append(.plate(.plate, frame, radius: 9, fill: .black, stroke: .line, border: 1))
            face.marks.append(.plate(.plate, CGRect(x: x + 8, y: height / 2 - 3.5, width: 7, height: 7), radius: 3.5,
                                     fill: session.state == .closed ? .fainter : color))
            letters(line.line, at: CGPoint(x: x + 20, y: Self.baseline(height, small)), session.state == .closed ? .faint : TreeInk(0xC7C7CC), &face)
        })
    }

    private func sign(_ symbol: String, _ size: CGFloat, _ weight: NSFont.Weight, middle: CGPoint, _ ink: TreeInk, _ face: inout TreeFace) {
        let extent = symbolSize(symbol, size, weight)
        var mark = TreeMark(kind: TreeMark.Kind.letter.rawValue, fill: ink.packed)
        mark.origin = SIMD2(Float(middle.x - extent.width / 2), Float(middle.y - extent.height / 2))
        mark.glyph = glyphs.number(of: symbol, size: size, weight: weight)
        face.marks.append(mark)
    }

    private var symbolSizes: [String: CGSize] = [:]
    private func symbolSize(_ symbol: String, _ size: CGFloat, _ weight: NSFont.Weight) -> CGSize {
        if let known = symbolSizes["\(symbol) \(size)"] { return known }
        let extent = TreeGlyphs.image(symbol, size: size, weight: weight)?.size ?? .zero
        symbolSizes["\(symbol) \(size)"] = extent
        return extent
    }

    // MARK: - Text

    private static func line(_ text: String, _ font: CTFont) -> (line: CTLine, width: CGFloat) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        return (line, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)).rounded(.up))
    }

    /// Where a line stands in the middle of a node.
    private static func baseline(_ height: CGFloat, _ font: CTFont) -> CGFloat {
        ((height + CTFontGetAscent(font) - CTFontGetDescent(font)) / 2).rounded()
    }

    private func write(_ text: String, _ title: (line: CTLine, width: CGFloat), _ font: CTFont, at x: CGFloat, width: CGFloat, _ height: CGFloat,
                       _ ink: TreeInk, _ face: inout TreeFace) {
        guard width > 8 else { face.isCut = true; return }
        face.isCut = title.width > width
        var line = title.line
        if face.isCut {
            line = CTLineCreateTruncatedLine(title.line, Double(width), .end, Self.line("…", font).line) ?? title.line
        }
        face.marks.append(.plate(.standIn, CGRect(x: x, y: height / 2 - 3, width: min(title.width, width), height: 6), radius: 3,
                                 fill: TreeInk(0x55555A, alpha: 0.75)))
        letters(line, at: CGPoint(x: x, y: Self.baseline(height, font)), ink, &face)
    }

    private func letters(_ line: CTLine, at pen: CGPoint, _ ink: TreeInk, _ face: inout TreeFace) {
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let count = CTRunGetGlyphCount(run)
            guard count > 0, let attributes = CTRunGetAttributes(run) as? [NSAttributedString.Key: Any], let used = attributes[.font] else { continue }
            let font = used as! CTFont
            var drawn = [CGGlyph](repeating: 0, count: count)
            var places = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(), &drawn)
            CTRunGetPositions(run, CFRange(), &places)
            for index in 0..<count {
                var mark = TreeMark(kind: TreeMark.Kind.letter.rawValue, fill: ink.packed)
                mark.origin = SIMD2(Float(pen.x + places[index].x), Float(pen.y - places[index].y))
                mark.glyph = glyphs.number(of: drawn[index], in: font)
                face.marks.append(mark)
            }
        }
    }
}
