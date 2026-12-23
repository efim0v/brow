// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveAppKit
import GroveCore
import SwiftUI

/// The panel at the canvas's right: everything there is to say about the chosen node. Under a
/// branch each line is a way to its node on the canvas.
struct TreeSidePanel<Answer: View>: View {
    @ObservedObject var model: TreeCanvasModel
    let index: Int
    /// The form for a question that waits. It scrolls by itself and keeps its buttons in sight.
    @ViewBuilder let answer: (Question) -> Answer

    var body: some View {
        let node = model.tree.nodes[index]
        VStack(alignment: .leading, spacing: 0) {
            head(node)
                .padding(EdgeInsets(top: 16, leading: 20, bottom: 12, trailing: 50))
            if let leaf = node.leaf, leaf.state == .ask, let question = leaf.question {
                TreeTags(tags: tags(leaf)).padding(.horizontal, 20).padding(.bottom, 4)
                if let note = leaf.item.note { TreeSection(name: "Note", text: note).padding(.horizontal, 20).padding(.vertical, 8) }
                answer(question).padding(.horizontal, 16).padding(.bottom, 14)
            } else {
                FadingScrollView {
                    Group {
                        if let leaf = node.leaf { TreeLeafDetails(model: model, node: node, leaf: leaf, tags: tags(leaf)) } else { TreeBranchDetails(model: model, index: index) }
                    }
                    .padding(EdgeInsets(top: 2, leading: 20, bottom: 24, trailing: 20))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .topTrailing) {
            Button { model.choose(nil) } label: { NotchIconLabel(symbol: "xmark") }
                .buttonStyle(.plain)
                .help("Close (esc)")
                .accessibilityLabel("Close")
                .padding(12)
        }
    }

    private func head(_ node: QuestionTree.Node) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            let way = model.tree.path(to: index).dropLast()
            if !way.isEmpty || node.session != nil {
                HStack(spacing: 5) {
                    ForEach(Array(way), id: \.self) { step in
                        Button { model.go(to: model.tree.nodes[step].id) } label: {
                            Text(model.tree.nodes[step].name).lineLimit(1).truncationMode(.middle).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if step != way.last { Text("›").foregroundStyle(NotchTheme.tertiary()) }
                    }
                }
                .font(.system(size: 12)).foregroundStyle(NotchTheme.secondary())
            }
            // The form says an open question's own title.
            if node.leaf?.state != .ask || node.leaf?.question == nil {
                Text(node.name).font(.system(size: 17, weight: .bold)).tracking(-0.2)
                    .strikethrough(node.leaf?.state == .dropped)
                    .foregroundStyle(NotchTheme.primary())
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
            }
            if let session = sessionHere { TreeSessionRow(session: session) { model.onSession(session.id) }.padding(.top, 2) }
        }
    }

    /// The branch's own session, or the one a leaf hangs under.
    private var sessionHere: QuestionTree.Session? {
        if let own = model.tree.nodes[index].leaf?.question?.session, let session = model.tree.nodes.lazy.compactMap(\.session).first(where: { $0.id == own }) { return session }
        return ([index] + model.tree.path(to: index).reversed()).lazy.compactMap { model.tree.nodes[$0].session }.first
    }

    private func tags(_ leaf: QuestionTree.Leaf) -> [TreeTags.Tag] {
        var tags: [TreeTags.Tag] = []
        switch leaf.state {
        case .ask: tags.append(.init("waits for you", ink: .ask))
        case .answered: tags.append(.init("answered", ink: .done))
        case .work: tags.append(.init("in work", ink: .work))
        case .todo: tags.append(.init("queued"))
        case .later: tags.append(.init("later"))
        case .done: tags.append(.init("done", ink: .done))
        case .dropped: tags.append(.init("not done"))
        }
        if leaf.state == .ask, leaf.item.holds { tags.append(.init("most important", ink: .important)) }
        if leaf.isCheck { tags.append(.init("check by hand")) }
        if let minutes = leaf.item.minutes { tags.append(.init("\(minutes) min")) }
        if let build = leaf.item.build { tags.append(.init("build \(build)")) }
        if let due = leaf.item.due { tags.append(.init(due)) }
        if let who = leaf.item.who { tags.append(.init("by \(who)")) }
        for thread in leaf.item.threads { if let name = model.tree.threads.first(where: { $0.id == thread })?.name { tags.append(.init(name, ink: .thread)) } }
        if model.tree.sources.count > 1, let source = model.tree.sources.first(where: { $0.id == leaf.source }) {
            tags.append(.init(source.updated.map { "\(source.name), \($0)" } ?? source.name))
        }
        return tags
    }
}

/// A leaf that is not to be answered now: what it is about and how it stands.
private struct TreeLeafDetails: View {
    @ObservedObject var model: TreeCanvasModel
    let node: QuestionTree.Node
    let leaf: QuestionTree.Leaf
    let tags: [TreeTags.Tag]

    var body: some View {
        let item = leaf.item
        VStack(alignment: .leading, spacing: 16) {
            TreeTags(tags: tags)
            if leaf.state == .work, let percent = item.percent { TreeBar(name: "Done", percent: percent, ink: .work) }
            if let answer = leaf.answer {
                TreeSection(name: "Answer", lines: answer.words.map { [$0.question, $0.answer].compactMap { $0 }.joined(separator: ": ") }, numbered: answer.words.count > 1)
                TreeSection(name: "Your note", text: answer.note)
            }
            TreeSection(name: "What it is about", text: item.about)
            TreeSection(name: "Steps", lines: item.steps, numbered: true)
            TreeSection(name: "Expected", text: item.expect)
            TreeSection(name: "Asked", lines: item.asked, numbered: item.asked.count > 1)
            if let question = leaf.question, question.parts.count == 1, !question.parts[0].options.isEmpty {
                TreeSection(name: "Answers there were", lines: question.parts[0].options.map(\.text))
            }
            if let advice = item.advice {
                VStack(alignment: .leading, spacing: 6) {
                    TreeSection.title("Recommendation")
                    Text(advice).font(.system(size: 13)).lineSpacing(2).foregroundStyle(NotchTheme.primary())
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(NotchTheme.cream.opacity(0.08)))
                }
            }
            TreeSection(name: "Without an answer", text: item.silent)
            TreeSection(name: "Known", text: item.known)
            TreeSection(name: "Note", text: item.note)
            if !item.links.isEmpty { TreeLinks(name: "Artifacts", links: item.links.map { ($0.name, $0.url) }, open: model.onLink) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A branch: how far it is, and everything on it by what it needs.
private struct TreeBranchDetails: View {
    @ObservedObject var model: TreeCanvasModel
    let index: Int

    var body: some View {
        let node = model.tree.nodes[index]
        let tally = node.tally
        let leaves = model.tree.leaves(under: index)
        VStack(alignment: .leading, spacing: 16) {
            TreeTags(tags: [
                .init("questions \(tally.questions)", ink: tally.questions > 0 ? .ask : nil), .init("checks \(tally.checks)", ink: tally.checks > 0 ? .ask : nil),
                .init("in work \(tally.work)", ink: tally.work > 0 ? .work : nil), .init("later \(tally.later)"), .init("closed \(tally.over + tally.answered)", ink: .done),
            ])
            if tally.answersPercent != nil || tally.workPercent != nil {
                VStack(spacing: 12) {
                    if let percent = tally.answersPercent { TreeBar(name: "Your answers", percent: percent, ink: .ask, words: "\(tally.settled) of \(tally.asked)") }
                    if let percent = tally.workPercent { TreeBar(name: "Agents’ work", percent: percent, ink: .work, words: "\(tally.finished) of \(tally.pieces) done") }
                }
            }
            parts(node)
            if !node.artifacts.isEmpty {
                TreeLinks(name: "Artifacts", links: node.artifacts.map { ($0.branches.count > 1 ? "\($0.name) · \($0.branches.count) branches" : $0.name, $0.url) }, open: model.onLink)
            }
            list("Questions", leaves) { $0.state == .ask && !$0.isCheck }
            list("Checks by hand", leaves) { $0.state == .ask && $0.isCheck }
            list("In work", leaves) { $0.state == .work }
            list("Queued", leaves) { $0.state == .todo }
            list("Answered", leaves) { $0.state == .answered }
            list("Later", leaves) { $0.state == .later }
            if tally.over > 0, model.filter != .done {
                TreeRow(id: "done", name: "Done", symbol: "checkmark", ink: .done, trailing: "\(tally.over)") { model.set(.done) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func parts(_ node: QuestionTree.Node) -> some View {
        let parts = node.children.filter { model.tree.nodes[$0].isBranch && model.tree.nodes[$0].tally.asked + model.tree.nodes[$0].tally.pieces > 0 }
        if !parts.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                TreeSection.title("Parts")
                ForEach(parts, id: \.self) { part in
                    let node = model.tree.nodes[part]
                    TreeRow(id: node.id, name: node.name, trailing: (node.tally.workPercent ?? node.tally.answersPercent).map { "\($0)%" }, tally: node.tally) { model.go(to: node.id) }
                }
            }
        }
    }

    @ViewBuilder
    private func list(_ name: String, _ leaves: [Int], _ isMeant: (QuestionTree.Leaf) -> Bool) -> some View {
        let meant = leaves.filter { model.tree.nodes[$0].leaf.map(isMeant) == true }
        if !meant.isEmpty {
            // Two hundred of them are made as they scroll into sight.
            LazyVStack(alignment: .leading, spacing: 5) {
                TreeSection.title(name)
                ForEach(meant, id: \.self) { index in
                    let node = model.tree.nodes[index], leaf = node.leaf!
                    TreeRow(id: node.id, name: node.name, symbol: leaf.symbol, ink: TreeInk.of(leaf),
                            trailing: leaf.state == .work ? leaf.item.percent.map { "\($0)%" } : leaf.state == .ask ? leaf.item.minutes.map { "\($0) min" } : nil) { model.go(to: node.id) }
                }
            }
        }
    }
}

// MARK: - Parts

extension TreeInk {
    var color: Color { Color(.sRGB, red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255, opacity: Double(alpha) / 255) }
}

/// Words under a small heading; nothing at all without words.
struct TreeSection: View {
    let name: String
    let lines: [String]
    let numbered: Bool

    var body: some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Self.title(name)
                ForEach(lines.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        if numbered { Text("\(index + 1).").monospacedDigit().foregroundStyle(NotchTheme.secondary()) }
                        Text(lines[index]).lineSpacing(2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    .font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.78))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    static func title(_ name: String) -> some View {
        Text(name).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(NotchTheme.secondary()).accessibilityAddTraits(.isHeader)
    }

    init(name: String, lines: [String], numbered: Bool = false) { (self.name, self.lines, self.numbered) = (name, lines, numbered) }
    init(name: String, text: String?) { self.init(name: name, lines: text.map { [$0] } ?? []) }
}

/// The two scales of a branch, and a piece of work's own.
struct TreeBar: View {
    let name: String
    let percent: Int
    let ink: TreeInk
    var words: String?

    var body: some View {
        VStack(spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(name).font(.system(size: 13)).foregroundStyle(NotchTheme.primary())
                Text("\(percent)%").font(.system(size: 15, weight: .semibold)).monospacedDigit().foregroundStyle(NotchTheme.primary())
                    .contentTransition(.numericText(value: Double(percent)))
                Spacer(minLength: 0)
                if let words { Text(words).font(.system(size: 12)).monospacedDigit().foregroundStyle(NotchTheme.secondary()).contentTransition(.numericText()) }
            }
            GeometryReader { room in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.11))
                    Capsule().fill(ink.color).frame(width: room.size.width * CGFloat(min(100, max(0, percent))) / 100)
                }
            }
            .frame(height: 6)
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.9), value: percent)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue([ "\(percent) percent", words].compactMap { $0 }.joined(separator: ", "))
    }
}

struct TreeTags: View {
    struct Tag: Hashable {
        let text: String
        let ink: TreeInk?
        init(_ text: String, ink: TreeInk? = nil) { (self.text, self.ink) = (text, ink) }
        static func == (a: Tag, b: Tag) -> Bool { a.text == b.text && a.ink == b.ink }
        func hash(into hasher: inout Hasher) { hasher.combine(text) }
    }

    let tags: [Tag]

    var body: some View {
        WrappingRow(spacing: 6) {
            ForEach(tags, id: \.self) { tag in
                Text(tag.text).font(.system(size: 11.5, weight: .medium)).monospacedDigit().lineLimit(1)
                    .foregroundStyle(tag.ink?.color ?? NotchTheme.secondary())
                    .padding(.horizontal, 9).frame(height: 22)
                    .background(Capsule().fill((tag.ink?.color ?? .white).opacity(0.10)))
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Left to right, and on to the next line where there is no room.
struct WrappingRow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let places = places(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? places.map(\.maxX).max() ?? 0, height: places.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, place) in zip(subviews, places(subviews, width: bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + place.minX, y: bounds.minY + place.minY), proposal: ProposedViewSize(place.size))
        }
    }

    private func places(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        return subviews.map { view in
            var size = view.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width { (x, y, row) = (0, y + row + spacing, 0) }
            defer { x += size.width + spacing; row = max(row, size.height) }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}

/// A way to a node.
struct TreeRow: View {
    /// One of its own among the rows.
    let id: String
    let name: String
    var symbol: String?
    var ink = TreeInk.faint
    var trailing: String?
    var tally: QuestionTree.Tally?
    let go: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: go) {
            HStack(spacing: 9) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(ink.color)
                        .frame(width: 18, height: 18)
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(ink.color, lineWidth: 1.4))
                }
                Text(name).font(.system(size: 13)).lineLimit(1).foregroundStyle(NotchTheme.primary())
                Spacer(minLength: 4)
                if let tally {
                    if let percent = tally.answersPercent { small(percent, .ask) }
                    if let percent = tally.workPercent { small(percent, .work) }
                }
                if let trailing { Text(trailing).font(.system(size: 12)).monospacedDigit().foregroundStyle(NotchTheme.secondary()) }
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(isHovered ? 0.09 : 0.055)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerOver("tree row " + id, $isHovered)
        .help(name)
    }

    private func small(_ percent: Int, _ ink: TreeInk) -> some View {
        Capsule().fill(Color.white.opacity(0.14)).frame(width: 30, height: 4)
            .overlay(alignment: .leading) { Capsule().fill(ink.color).frame(width: 30 * CGFloat(percent) / 100) }
            .accessibilityHidden(true)
    }
}

private struct TreeLinks: View {
    let name: String
    let links: [(name: String, url: String)]
    let open: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TreeSection.title(name)
            WrappingRow(spacing: 6) {
                ForEach(links.indices, id: \.self) { index in
                    Button { open(links[index].url) } label: {
                        Label(links[index].name, systemImage: "arrow.up.right").font(.system(size: 12, weight: .medium)).lineLimit(1)
                            .foregroundStyle(TreeInk.artifact.color)
                            .padding(.horizontal, 11).frame(height: 28)
                            .background(Capsule().fill(TreeInk.artifact.color.opacity(0.14)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(links[index].url)
                }
            }
        }
    }
}

/// The session of a branch: who, how it stands, what it does. A click opens its page.
struct TreeSessionRow: View {
    let session: QuestionTree.Session
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 7) {
                Circle().fill(session.color.map(NotchTheme.account) ?? NotchTheme.tertiary()).frame(width: 7, height: 7)
                Text(session.name).font(.system(size: 12, weight: .medium)).foregroundStyle(NotchTheme.primary()).lineLimit(1)
                if let word = session.word() { Text(word).font(.system(size: 12)).foregroundStyle(NotchTheme.secondary()).lineLimit(1) }
                Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .bold)).foregroundStyle(NotchTheme.tertiary())
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(session.doing ?? "Open the session")
    }
}
