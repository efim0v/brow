// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI

/// A row of a queue that is being put together, as data.
struct QueueListRow: Identifiable, Equatable {
    enum Kind: Equatable { case account, credits }
    static let credits = "\u{0}credits"
    let id: String
    let kind: Kind
    let position: Int?
    let dot: Color?
    let name: String
    var tag: String?
    let line: String
    var meter: AccountStanding.Meter?
    var isDimmed = false
    var isUsed: Bool { position != nil }
}

extension QueueListRow {
    init(_ account: WorkspacesAccount, position: Int?, tag: String?, standing: AccountStanding, now: Date) {
        self.init(id: account.config.name, kind: .account, position: position, dot: account.dot, name: account.name, tag: tag,
                  line: standing.line(name: account.name, plan: account.plan, now: now), meter: standing.meter,
                  isDimmed: position == nil && !standing.canTake)
    }
}

/// The accounts of a queue and the others, every row on one layer at its own height, so that
/// rows slide to new places: while one is dragged, and when another is added or taken out. The
/// editor and the launch form show the same one.
struct QueueList: View {
    let order: QueueOrder
    /// The used accounts and the others in a card of their own: a row that goes from one to the
    /// other shrinks away here and grows there. Otherwise one card, and it slides.
    let isSplit: Bool
    var focus: String?
    /// The rows for an order, the used ones first.
    let rows: (QueueOrder) -> [QueueListRow]
    let toggle: (String) -> Void
    /// A row has been let go in a new place, or moved there with the keys.
    let move: (String, Int) -> Void
    /// The order while a row is dragged.
    @State private var draft: QueueOrder?
    @State private var held: Drag?
    /// Let go, and still on its way: it stays above the others, on its own ground, until it is there.
    @State private var settling: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.renderQueueDrag) private var renderDrag

    struct Drag: Equatable {
        var account: String
        /// Where in the queue it was taken.
        var index: Int
        var distance: CGFloat
    }

    private var drag: Drag? { held ?? renderDrag }

    private static let caption: CGFloat = 20
    private static let gap: CGFloat = 12
    private var rowHeight: CGFloat { QueueAccountRow<EmptyView>.height }

    var body: some View {
        let rows = rows(draft ?? order)
        let used = rows.filter(\.isUsed), unused = rows.filter { !$0.isUsed }
        let usedHeight = CGFloat(used.count) * rowHeight, unusedHeight = CGFloat(unused.count) * rowHeight
        let top = isSplit ? Self.caption : 0
        let second = isSplit ? top + usedHeight + Self.gap + Self.caption : top + usedHeight
        ZStack(alignment: .topLeading) {
            if isSplit {
                SectionCaption(title: "USED IN THIS ORDER").padding(.leading, 2)
                card(used.count).frame(height: usedHeight).offset(y: top)
                if !unused.isEmpty {
                    SectionCaption(title: "NOT USED").padding(.leading, 2).offset(y: second - Self.caption).transition(.opacity)
                    card(unused.count).frame(height: unusedHeight).offset(y: second).transition(.opacity)
                }
                ForEach(Array(used.enumerated()), id: \.element.id) { index, row in line(row, y: top + CGFloat(index) * rowHeight) }
                ForEach(Array(unused.enumerated()), id: \.element.id) { index, row in line(row, y: second + CGFloat(index) * rowHeight) }
            } else {
                card(rows.count).frame(height: usedHeight + unusedHeight)
                ForEach(Array((used + unused).enumerated()), id: \.element.id) { index, row in line(row, y: CGFloat(index) * rowHeight) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: unused.isEmpty ? top + usedHeight : second + unusedHeight, alignment: .topLeading)
        .animation(QueueStyle.motion(reduced: reduceMotion), value: rows)
    }

    private func line(_ row: QueueListRow, y: CGFloat) -> some View {
        let isDragged = drag?.account == row.id, isLifted = isDragged || settling == row.id
        let first = isSplit ? Self.caption : 0, last = first + CGFloat(max(0, order.accounts.count - 1)) * rowHeight
        // Under the pointer, inside its own list.
        let place = drag.flatMap { drag in
            isDragged ? min(max(first + CGFloat(drag.index) * rowHeight + drag.distance, first - 8), last + 8) : nil
        } ?? y
        return QueueAccountRow(position: row.position, dot: row.dot, name: row.name, isCredits: row.kind == .credits, tag: row.tag, line: row.line,
                               meter: row.meter,
                               isDimmed: row.isDimmed, isFocused: focus == row.id, toggle: { toggle(row.id) }) {
            if row.kind == .account, row.isUsed, order.accounts.count > 1 { grip(row) } else { Color.clear.frame(width: 24, height: 30) }
        }
        .background {
            if isLifted {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(red: 0x26 / 255, green: 0x24 / 255, blue: 0x20 / 255))
                    .shadow(color: .black.opacity(isDragged ? 0.9 : 0), radius: 9, y: 6)
                    .transition(.opacity)
            }
        }
        // A row travels whole: its number, on a spring of its own, does not lag behind it.
        .geometryGroup()
        .offset(y: place)
        .transaction { if isDragged { $0.animation = nil } }
        .zIndex(isLifted ? 2 : 1)
        .transition(reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.94)),
                                                          removal: .opacity.combined(with: .scale(scale: 0.8))))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label(row))
        .accessibilityAddTraits(row.isUsed ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { toggle(row.id) }
        .modifier(MoveActions(isOn: row.kind == .account && row.isUsed) { shift(row.id, by: $0) })
    }

    private func label(_ row: QueueListRow) -> String {
        [row.position.map { "\($0)" }, row.name, row.tag, row.line, row.meter.map { "\($0.label) \(Int($0.used.rounded()))%" }]
            .compactMap { $0 }.joined(separator: ", ") + (row.isUsed ? "" : ", not used")
    }

    private func grip(_ row: QueueListRow) -> some View {
        Image(systemName: "line.3.horizontal").font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white.opacity(drag?.account == row.id ? 0.94 : 0.36))
            .frame(width: 24, height: 30).contentShape(Rectangle())
            // Against the screen: the row itself moves under the pointer.
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag(row.id, by: $0.translation.height) }
                .onEnded { _ in drop() })
            .help("Drag to change the order (⌥↑ ⌥↓)")
            .accessibilityHidden(true)
    }

    private func drag(_ account: String, by distance: CGFloat) {
        var next = draft ?? order
        guard let index = held?.index ?? next.accounts.firstIndex(of: account), held.map({ $0.account == account }) ?? true else { return }
        held = Drag(account: account, index: index, distance: distance)
        next.move(account, to: index + Int((distance / rowHeight).rounded()))
        if next != draft { draft = next }
    }

    private func drop() {
        guard let account = held?.account else { return }
        if let draft, draft != order, let index = draft.accounts.firstIndex(of: account) { move(account, index) }
        settling = account
        withAnimation(QueueStyle.motion(reduced: reduceMotion), completionCriteria: .logicallyComplete) {
            held = nil
            draft = nil
        } completion: {
            // Another one may have been let go since.
            guard settling == account else { return }
            withAnimation(.easeOut(duration: 0.12)) { settling = nil }
        }
    }

    private func shift(_ account: String, by step: Int) {
        guard let index = order.accounts.firstIndex(of: account) else { return }
        move(account, index + step)
    }

    /// The card under a list's rows, with a hair between each two.
    private func card(_ count: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return ZStack(alignment: .topLeading) {
            shape.fill(.white.opacity(0.055))
            ForEach(1..<max(count, 1), id: \.self) { index in
                Rectangle().fill(.white.opacity(0.09)).frame(height: 1).offset(y: CGFloat(index) * rowHeight)
            }
            shape.strokeBorder(.white.opacity(0.07), lineWidth: 1)
        }
    }
}

private struct MoveActions: ViewModifier {
    let isOn: Bool
    let shift: (Int) -> Void

    func body(content: Content) -> some View {
        if isOn {
            content.accessibilityAction(named: Text("Move up")) { shift(-1) }
                .accessibilityAction(named: Text("Move down")) { shift(1) }
        } else {
            content
        }
    }
}

extension EnvironmentValues {
    /// Offscreen renders: the row drawn as held by the pointer.
    @Entry var renderQueueDrag: QueueList.Drag?
}
