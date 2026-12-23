// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import GroveAppKit
import GroveCore
import SwiftUI

/// The tree's page: the filters above, the canvas, its buttons, and the panel about the chosen
/// node at its right. `answer` is the form for a question that waits; `strip` lies over the canvas'
/// lower edge and says what can still be taken back.
struct TreePage<Answer: View, Strip: View>: View {
    @ObservedObject var model: TreeCanvasModel
    /// Why there is nothing newer to show, in the store's words.
    var problem: String?
    /// Goes back to where the page was opened from.
    let close: () -> Void
    @ViewBuilder let answer: (Question) -> Answer
    @ViewBuilder let strip: () -> Strip

    @State private var hint: TreeHint?
    @StateObject private var zoom = TreeZoom()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isSnapshotRender) private var isSnapshotRender

    private var selected: Int? { model.selected.flatMap(model.tree.index(of:)) }
    private var slide: Animation { reduceMotion ? .easeOut(duration: 0.18) : .spring(response: 0.35, dampingFraction: 0.88) }

    var body: some View {
        VStack(spacing: 10) {
            TreeFilterRow(model: model, close: close)
            GeometryReader { room in
                let width = model.panelWidth(in: room.size.width), covered = model.covered(in: room.size.width)
                ZStack(alignment: .topLeading) {
                    TreeCanvasSurface(model: model, zoom: zoom, hint: $hint)
                    if let hint { TreeHintView(hint: hint, room: CGSize(width: room.size.width - covered, height: room.size.height)).transition(.opacity) }
                    if model.tree.isEmpty { TreeEmpty(isReady: model.isReady, problem: problem ?? model.tree.problems.first).frame(maxWidth: .infinity, maxHeight: .infinity) } else {
                        TreeButtons(model: model, percent: isSnapshotRender ? TreeZoom.percent(TreeCanvasView.zoom(of: model, size: room.size)) : zoom.percent)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                            .padding(.trailing, covered + 6).padding(.bottom, 8)
                            // The tree goes out before it reaches the buttons.
                            .background(alignment: .bottomTrailing) { TreeButtonShade().padding(.trailing, covered) }
                        VStack(spacing: 0) { strip() }.frame(maxWidth: 460)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                            .padding(.trailing, covered).padding(.bottom, 46)
                        if let problem {
                            Text(problem).font(.system(size: 12)).foregroundStyle(NotchTheme.needsYou).lineLimit(2)
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(Capsule().fill(TreeInk.branch.color))
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.trailing, covered).padding(.top, 10)
                                .transition(.opacity)
                        }
                    }
                    if let selected {
                        TreeSidePanel(model: model, tree: model.tree, index: selected, answer: answer)
                            // One node's words go as the next one's come; the panel itself stays.
                            .id(model.selected)
                            .transition(.opacity)
                            .frame(width: width, height: room.size.height)
                            .background(Color(white: 0.052))
                            .overlay(alignment: .leading) {
                                Rectangle().fill(TreeInk.line.color).frame(width: 1)
                                if !isSnapshotRender {
                                    TreeDivider(width: width) { model.setPanelWidth($0, room: room.size.width) }.frame(width: 9).offset(x: -4)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                    }
                    if model.showsProblems {
                        TreeProblems(problems: model.tree.problems, isPartlyOld: model.tree.isPartlyOld)
                            .frame(maxWidth: .infinity, alignment: .trailing).padding(8)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97, anchor: .topTrailing)))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .animation(slide, value: selected == nil)
                .animation(.easeOut(duration: 0.15), value: model.selected)
                .animation(.easeOut(duration: 0.12), value: hint)
                .animation(.easeOut(duration: 0.15), value: model.showsProblems)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// The zoom as the buttons say it. Its own object: a pinch redraws one number and no page.
@MainActor
final class TreeZoom: ObservableObject {
    @Published var percent = 100

    static func percent(_ zoom: CGFloat) -> Int { Int((zoom * 100).rounded()) }
}

// MARK: - The canvas in SwiftUI

private struct TreeCanvasSurface: View {
    @ObservedObject var model: TreeCanvasModel
    let zoom: TreeZoom
    @Binding var hint: TreeHint?
    @Environment(\.isSnapshotRender) private var isSnapshotRender

    var body: some View {
        if isSnapshotRender {
            GeometryReader { room in
                if let image = TreeCanvasView.picture(of: model, size: room.size) { Image(decorative: image, scale: 2) }
            }
        } else { Live(model: model, zoom: zoom, hint: $hint) }
    }

    private struct Live: NSViewRepresentable {
        let model: TreeCanvasModel
        let zoom: TreeZoom
        @Binding var hint: TreeHint?
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.groveIsShowing) private var isShowing

        func makeNSView(context: Context) -> TreeCanvasView {
            let view = TreeCanvasView(model: model)
            view.onHint = { next in if hint != next { hint = next } }
            view.onZoom = { [zoom] next in
                let percent = TreeZoom.percent(next)
                if zoom.percent != percent { zoom.percent = percent }
            }
            return view
        }

        func updateNSView(_ view: TreeCanvasView, context: Context) {
            view.reducesMotion = reduceMotion
            view.isShowing = isShowing
        }
    }
}

// MARK: - Filters and search

private struct TreeFilterRow: View {
    @ObservedObject var model: TreeCanvasModel
    let close: () -> Void
    @FocusState private var isTyping: Bool
    @Environment(\.isSnapshotRender) private var isSnapshotRender

    var body: some View {
        HStack(spacing: 8) {
            chips
            Spacer(minLength: 0)
            if !model.tree.problems.isEmpty { problems.transition(.opacity) }
            if model.isSearching { search.transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .trailing))) } else {
                Button { model.beginSearch() } label: { NotchIconLabel(symbol: "magnifyingglass") }
                    .buttonStyle(.plain).help("Search (⌘F)").accessibilityLabel("Search")
                    .opacity(model.tree.isEmpty ? 0 : 1).disabled(model.tree.isEmpty)
            }
            Button(action: close) {
                HStack(spacing: 6) {
                    Text("Close")
                    Image(systemName: "arrow.down.right.and.arrow.up.left").font(.system(size: 9, weight: .bold)).opacity(0.7)
                }
            }
            .buttonStyle(QuestionButtonStyle()).fixedSize().help("Back (esc)")
        }
        .frame(height: 28)
        .animation(.easeOut(duration: 0.15), value: model.isSearching)
        .animation(.easeOut(duration: 0.15), value: model.tree.problems.isEmpty)
        .onChange(of: model.isSearching) { _, now in isTyping = now }
        .onChange(of: model.searchRequest) { _, _ in
            guard isTyping else { return }
            // It has the keys already: the words in it are selected, to be written over.
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
        }
    }

    private var problems: some View {
        Button { model.showsProblems.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 11))
                Text("Not all could be read")
            }
            .foregroundStyle(NotchTheme.needsYou)
        }
        .buttonStyle(QuestionButtonStyle()).fixedSize()
        .help(model.tree.problems.joined(separator: "\n"))
        .accessibilityHint("Shows which files")
    }

    @ViewBuilder
    private var chips: some View {
        let row = HStack(spacing: 12) {
            ForEach(model.tree.isEmpty ? [] : model.groups) { group in
                // Threads and trees can be many, and long: one button for all of them.
                if group.name == "Threads" || group.name == "Whose" { TreeFilterMenu(model: model, group: group) } else {
                    HStack(spacing: 6) { ForEach(group.items) { TreeFilterChip(model: model, item: $0) } }
                        .accessibilityElement(children: .contain).accessibilityLabel(group.name)
                }
            }
        }
        if isSnapshotRender { row.fixedSize().frame(minWidth: 0, maxWidth: .infinity, alignment: .leading).clipped() } else {
            ScrollView(.horizontal) { row.padding(.trailing, 20) }
                .scrollIndicators(.never)
                .mask {
                    HStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 20)
                    }
                }
        }
    }

    private var search: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(NotchTheme.secondary())
            // ImageRenderer draws no text field.
            if isSnapshotRender {
                Text(model.words.isEmpty ? "Search titles and texts" : model.words).font(.system(size: 12.5))
                    .foregroundStyle(model.words.isEmpty ? NotchTheme.secondary() : NotchTheme.primary())
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField("Search titles and texts", text: Binding(get: { model.words }, set: { model.words = $0 }))
                    .textFieldStyle(.plain).font(.system(size: 12.5))
                    .focused($isTyping)
                    .onSubmit { model.nextHit(); isTyping = true }
            }
            if !model.words.isEmpty {
                Text(model.found.isEmpty ? "Nothing" : "\(model.hit + 1) of \(model.found.count)")
                    .font(.system(size: 11.5)).monospacedDigit().foregroundStyle(NotchTheme.secondary()).fixedSize()
                    .contentTransition(.numericText())
            }
            Button { model.endSearch() } label: {
                Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(NotchTheme.tertiary()).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("Close search")
        }
        .padding(.horizontal, 10).frame(width: 260, height: 28)
        .background(Capsule().fill(Color.white.opacity(0.10)))
    }
}

private struct TreeFilterChip: View {
    @ObservedObject var model: TreeCanvasModel
    let item: TreeCanvasModel.FilterGroup.Item

    var body: some View {
        let isOn = model.filter == item.filter
        Button { model.set(item.filter) } label: {
            HStack(spacing: 6) {
                Circle().fill(item.filter.ink.color).frame(width: 7, height: 7)
                Text(item.name)
                Text("\(item.count)").monospacedDigit().opacity(0.55).contentTransition(.numericText(value: Double(item.count)))
            }
            .modifier(TreeChipShape(isOn: isOn))
        }
        .buttonStyle(.plain)
        .disabled(item.count == 0 && !isOn)
        .opacity(item.count == 0 && !isOn ? 0.45 : 1)
        .animation(.easeOut(duration: 0.15), value: isOn)
        .animation(.easeOut(duration: 0.2), value: item.count)
        .accessibilityLabel("\(item.name), \(item.count)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct TreeFilterMenu: View {
    @ObservedObject var model: TreeCanvasModel
    let group: TreeCanvasModel.FilterGroup
    @Environment(\.isSnapshotRender) private var isSnapshotRender

    var body: some View {
        let chosen = group.items.first { $0.filter == model.filter }
        let label = HStack(spacing: 6) {
            Text(chosen.map { "\($0.name)  \($0.count)" } ?? group.name).monospacedDigit().lineLimit(1).truncationMode(.middle)
            Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold)).opacity(0.6)
        }
        .frame(maxWidth: 220)
        .fixedSize()
        .modifier(TreeChipShape(isOn: chosen != nil))
        if isSnapshotRender { label } else {
            Menu {
                ForEach(group.items) { item in
                    Toggle(isOn: Binding(get: { model.filter == item.filter }, set: { _ in model.set(item.filter) })) { Text("\(item.name)  \(item.count)") }
                }
            } label: { label }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help(group.name == "Whose" ? "Only one tree" : "Only one thread")
        }
    }
}

private struct TreeChipShape: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        content.font(.system(size: 12.5, weight: .medium)).lineLimit(1)
            .foregroundStyle(isOn ? Color.black : NotchTheme.primary())
            .padding(.horizontal, 10).frame(height: 28)
            .background(Capsule().fill(isOn ? TreeInk.text.color : .clear))
            .overlay(Capsule(style: .circular).strokeBorder(isOn ? .clear : TreeInk.strongLine.color, lineWidth: 1))
            .contentShape(Capsule())
    }
}

extension QuestionTree.Filter {
    var ink: TreeInk {
        switch self {
        case .important: return .important
        case .forYou, .checks, .questions: return .ask
        case .inWork: return .work
        case .queued: return .faint
        case .later: return .fainter
        case .answered, .done: return .done
        case .thread: return .thread
        case .source: return .faint
        case .artifacts: return .artifact
        }
    }
}

// MARK: - On the canvas

private struct TreeButtons: View {
    @ObservedObject var model: TreeCanvasModel
    let percent: Int

    var body: some View {
        HStack(spacing: 6) {
            button("Fold", "Only the main branches") { model.foldAll() }
            button("Unfold", "Every branch") { model.unfoldAll() }
            button("−", "Smaller (⌘−)", width: 34) { model.canvas?.perform(.zoom(by: 0.8)) }.accessibilityLabel("Smaller")
            button("\(percent)%", "Its own size", width: 58) { model.canvas?.perform(.zoom(by: 100 / CGFloat(max(1, percent)))) }
                .accessibilityLabel("Zoom").accessibilityValue("\(percent) percent")
            button("+", "Bigger (⌘+)", width: 34) { model.canvas?.perform(.zoom(by: 1.25)) }.accessibilityLabel("Bigger")
            button("Whole tree", "Show all of it (0)") { model.canvas?.perform(.whole) }
        }
    }

    private func button(_ name: String, _ help: String, width: CGFloat? = nil, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(name).font(.system(size: 12.5, weight: .medium)).monospacedDigit().foregroundStyle(NotchTheme.primary())
                .padding(.horizontal, width == nil ? 11 : 0).frame(width: width, height: 28)
                .background(Capsule().fill(Color.black))
                .overlay(Capsule(style: .circular).strokeBorder(TreeInk.strongLine.color, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private struct TreeButtonShade: View {
    var body: some View {
        LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.45)], startPoint: .top, endPoint: .bottom)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12)], startPoint: .leading, endPoint: .trailing))
            .frame(width: 430, height: 56)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The files of the connected trees Brow could not read, or not all of, and what that means for the tree.
private struct TreeProblems: View {
    let problems: [String]
    let isPartlyOld: Bool
    private static let most = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(problems.prefix(Self.most).indices, id: \.self) { index in
                Text(problems[index]).font(.system(size: 12.5)).foregroundStyle(NotchTheme.primary()).lineLimit(3).help(problems[index]).textSelection(.enabled)
            }
            if problems.count > Self.most { Text("and \(problems.count - Self.most) more").font(.system(size: 12.5)).foregroundStyle(NotchTheme.secondary()) }
            Text(isPartlyOld ? "The tree shows what these files said before. Answers to them wait until they can be read again." : "What they say is missing on the tree until they can be read.")
                .font(.system(size: 12)).foregroundStyle(NotchTheme.secondary())
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 340, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(white: 0.11)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}

/// What the node under the pointer has no room for.
private struct TreeHintView: View {
    let hint: TreeHint
    let room: CGSize
    @State private var size = CGSize.zero

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let name = hint.name { Text(name).font(.system(size: 12.5, weight: .medium)).foregroundStyle(NotchTheme.primary()) }
            if let session = hint.session {
                HStack(spacing: 6) {
                    Circle().fill(session.color.map(NotchTheme.account) ?? NotchTheme.tertiary()).frame(width: 7, height: 7)
                    Text([session.name, session.word()].compactMap { $0 }.joined(separator: ", ")).foregroundStyle(NotchTheme.primary())
                }
                .font(.system(size: 12))
                if let doing = session.doing { Text(doing).font(.system(size: 12)).foregroundStyle(NotchTheme.secondary()).lineLimit(4) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 340, alignment: .leading)
        .fixedSize()
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(white: 0.11)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        // Under the node, or over it where there is no room under it.
        .offset(x: min(max(6, hint.frame.minX), max(6, room.width - size.width - 6)),
                y: hint.frame.maxY + 7 + size.height > room.height ? hint.frame.minY - 7 - size.height : hint.frame.maxY + 7)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct TreeEmpty: View {
    let isReady: Bool
    let problem: String?

    var body: some View {
        VStack(spacing: 6) {
            if let problem {
                Text("The tree cannot be read").font(.system(size: 14, weight: .semibold)).foregroundStyle(NotchTheme.primary())
                Text(problem).font(.system(size: 12.5)).foregroundStyle(NotchTheme.secondary())
            } else if isReady {
                Text("Nothing here yet").font(.system(size: 14, weight: .semibold)).foregroundStyle(NotchTheme.primary())
                Text("What your sessions ask and work on grows here, and so do the trees you connect in Settings.")
                    .font(.system(size: 12.5)).foregroundStyle(NotchTheme.secondary())
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 380)
    }
}

/// The side panel's left edge: dragged, and back to its usual width with a double click. Of
/// AppKit, because the pointer over it has to change in a panel that is not the active window.
private struct TreeDivider: NSViewRepresentable {
    let width: CGFloat
    let onWidth: (CGFloat) -> Void

    final class Handle: NSView {
        var width: CGFloat = 0
        var onWidth: (CGFloat) -> Void = { _ in }
        private var from: (x: CGFloat, width: CGFloat)?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseMoved(with event: NSEvent) { NSCursor.resizeLeftRight.set() }
        override func mouseEntered(with event: NSEvent) { NSCursor.resizeLeftRight.set() }
        override func mouseExited(with event: NSEvent) { if from == nil { NSCursor.arrow.set() } }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { onWidth(TreeCanvasModel.usualPanelWidth); return }
            from = (event.locationInWindow.x, width)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let from else { return }
            NSCursor.resizeLeftRight.set()
            onWidth(from.width + from.x - event.locationInWindow.x)
        }

        override func mouseUp(with event: NSEvent) { from = nil }
    }

    func makeNSView(context: Context) -> Handle { Handle() }

    func updateNSView(_ view: Handle, context: Context) {
        view.width = width
        view.onWidth = onWidth
    }
}
