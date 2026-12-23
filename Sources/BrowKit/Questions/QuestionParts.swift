// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import GroveAppKit
import SwiftUI

/// The buttons of Questions and Agents: cream for the one that is meant, white at 11 % for the rest.
struct QuestionButtonStyle: ButtonStyle {
    var main = false
    /// 22 pt high, for a row.
    var small = false
    /// Looks as if it would do nothing, and can be pressed: it says what is missing.
    var dimmed = false
    /// The keys are on it.
    var isFocused = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        QuestionButtonBody(configuration: configuration, style: self, reduceMotion: reduceMotion)
    }

    private struct QuestionButtonBody: View {
        let configuration: Configuration
        let style: QuestionButtonStyle
        let reduceMotion: Bool

        var body: some View {
            configuration.label
                .font(.system(size: style.small ? 11 : 12.5, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(style.dimmed ? NotchTheme.secondary() : style.main ? NotchTheme.ink : NotchTheme.primary())
                .padding(.horizontal, style.small ? 10 : 13)
                .frame(height: style.small ? 22 : 28)
                .background(Capsule().fill(style.main && !style.dimmed ? NotchTheme.cream : Color.white.opacity(configuration.isPressed ? 0.17 : 0.11)))
                .overlay(Capsule().strokeBorder(style.main ? Color.white : NotchTheme.cream, lineWidth: 1.5).opacity(style.isFocused ? 1 : 0))
                .contentShape(Capsule())
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
                .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.15), value: style.dimmed)
        }
    }
}

/// "Answer ↩": a button's word and the key that presses it.
struct KeyedLabel: View {
    let text: String
    var symbol = "return"

    var body: some View {
        HStack(spacing: 6) {
            Text(text)
            Image(systemName: symbol).font(.system(size: 9.5, weight: .bold)).opacity(0.6).accessibilityHidden(true)
        }
    }
}

/// Rows in one card with hairlines between them.
struct QuestionList<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.renderContrast) private var renderContrast

    var body: some View {
        let increased = (renderContrast ?? systemContrast) == .increased
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 0, content: content)
            // As wide as the page, however little it says.
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(NotchTheme.card(increased)))
            .clipShape(shape)
            .overlay(shape.strokeBorder(NotchTheme.cardEdge(increased), lineWidth: 1))
    }
}

/// The line between two rows of a `QuestionList`.
struct RowDivider: View {
    var body: some View { Rectangle().fill(NotchTheme.hairline()).frame(height: 1) }
}

/// Whether the pointer is over a row. The panel follows the pointer itself and says which of the
/// frames its rows report is under it (`NotchCardHover`): SwiftUI's `onHover` does not fire there.
private struct PointerOver: ViewModifier {
    let id: String
    @Binding var isOver: Bool
    @State private var isHovered = false
    @Environment(\.hostHoveredSession) private var hostHovered
    @Environment(\.renderHoveredSession) private var renderHovered

    func body(content: Content) -> some View {
        let now = isHovered || hostHovered == id || renderHovered == id
        content
            .background(GeometryReader { geo in
                Color.clear.preference(key: SessionCardFrames.self, value: [id: geo.frame(in: .named(SessionCardFrames.hostSpace))])
            })
            .onHover { isHovered = $0 }
            .onChange(of: now, initial: true) { isOver = now }
    }
}

extension View {
    /// `id`: one of its own among everything on the page.
    func pointerOver(_ id: String, _ isOver: Binding<Bool>) -> some View { modifier(PointerOver(id: id, isOver: isOver)) }
}

/// Text of its agent's, up to `lines` lines, and a word that shows the rest.
struct FoldingText: View {
    let text: String
    var font: Font = .system(size: 13)
    var color = Color.white.opacity(0.72)
    var lines = 4
    @State private var isOpen = false
    @State private var whole: CGFloat = 0
    @State private var shown: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            styled.lineLimit(isOpen ? nil : lines)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shown = $0 }
                .background(alignment: .top) {
                    // The same text at its own height, drawn by nobody: only what is cut has a "More".
                    styled.fixedSize(horizontal: false, vertical: true).hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { whole = $0 }
                        .accessibilityHidden(true)
                }
            if isOpen || whole > shown + 1 {
                Button(isOpen ? "Less" : "More") { withAnimation(.easeOut(duration: 0.2)) { isOpen.toggle() } }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(NotchTheme.cream)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var styled: some View {
        Text(text).font(font).lineSpacing(2).foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }
}

/// A field for a note or an answer: one line that grows with its words, up to `maxLines`.
/// ⇧↩ is a new line in it; ↩ is the page's (`NotchSection.handleKeyWhileWriting`).
struct NoteField: View {
    let placeholder: String
    let label: String
    let text: String
    let onChange: (String) -> Void
    /// Counts the times the field is asked to take the keyboard.
    let focusRequest: Int
    /// Asked at the moment it would take it: its page may be gone by then.
    var mayTakeKeys: () -> Bool = { true }
    /// It has the keyboard, or gave it back.
    var onFocus: (Bool) -> Void = { _ in }
    @State private var isFocused = false
    @Environment(\.isSnapshotRender) private var isSnapshotRender

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder).font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.42)).lineLimit(1)
                    .accessibilityHidden(true)
            }
            if isSnapshotRender {
                Text(text).font(.system(size: 13)).foregroundStyle(NotchTheme.primary()).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                NoteTextView(text: text, label: label, onChange: onChange, focusRequest: focusRequest, mayTakeKeys: mayTakeKeys, isFocused: $isFocused)
            }
        }
        .padding(.horizontal, 11).padding(.vertical, 9.5)
        .frame(maxWidth: .infinity, minHeight: 36, alignment: .topLeading)
        .background(shape.fill(NotchTheme.card()))
        .overlay(shape.strokeBorder(isFocused ? NotchTheme.cream.opacity(0.55) : NotchTheme.cardEdge(), lineWidth: 1))
        .animation(.easeOut(duration: 0.15), value: isFocused)
        .onChange(of: isFocused) { _, now in onFocus(now) }
    }
}

private struct NoteTextView: NSViewRepresentable {
    let text: String
    let label: String
    let onChange: (String) -> Void
    let focusRequest: Int
    let mayTakeKeys: () -> Bool
    @Binding var isFocused: Bool
    static let maxHeight: CGFloat = 112

    final class TextView: NSTextView {
        var onFocus: ((Bool) -> Void)?
        override func becomeFirstResponder() -> Bool {
            defer { onFocus?(true) }
            return super.becomeFirstResponder()
        }
        override func resignFirstResponder() -> Bool {
            defer { onFocus?(false) }
            return super.resignFirstResponder()
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var onChange: (String) -> Void = { _ in }
        var request: Int?
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            view.invalidateIntrinsicContentSize()
            onChange(view.string)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let view = TextView(frame: .zero)
        view.delegate = context.coordinator
        view.isRichText = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.font = .systemFont(ofSize: 13)
        view.textColor = NSColor.white.withAlphaComponent(0.94)
        view.insertionPointColor = NSColor(NotchTheme.cream)
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.focusRingType = .none
        let binding = $isFocused
        view.onFocus = { value in DispatchQueue.main.async { binding.wrappedValue = value } }
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? TextView else { return }
        context.coordinator.onChange = onChange
        view.setAccessibilityLabel(label)
        if view.string != text {
            view.string = text
            view.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        }
        // A field that has just come has nothing asked of it: an older request is not for it.
        defer { context.coordinator.request = focusRequest }
        guard let last = context.coordinator.request, last != focusRequest else { return }
        DispatchQueue.main.async {
            guard mayTakeKeys(), let window = view.window, window.firstResponder !== view else { return }
            window.makeFirstResponder(view)
            view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        let width = proposal.width ?? 200
        guard width.isFinite, width > 0 else { return nil }
        let shown = text.hasSuffix("\n") || text.isEmpty ? text + " " : text
        let height = (shown as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                                      options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                      attributes: [.font: NSFont.systemFont(ofSize: 13)]).height
        return CGSize(width: width, height: min(ceil(height), Self.maxHeight))
    }
}
