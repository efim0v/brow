// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveAppKit
import SwiftUI

/// How things move in the Agents section.
@MainActor
enum AgentMotion {
    /// #FF9230: a turn is near its end.
    static let warn = Color(.sRGB, red: 0xFF / 255, green: 0x92 / 255, blue: 0x30 / 255)

    /// How much slower than life everything here goes: a render takes its frames from it.
    static var pace = 1.0

    /// Rows that come, go and change places.
    static func rows(_ reduceMotion: Bool) -> Animation {
        (reduceMotion ? Animation.easeOut(duration: 0.15) : .spring(response: 0.38, dampingFraction: 0.86)).speed(1 / pace)
    }

    /// A row is gone before the ones under it move up over its place, and a new one shows when
    /// the others have made room.
    static func comesAndGoes(_ reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .opacity.animation(Animation.easeOut(duration: 0.25).delay(0.15).speed(1 / pace)),
                                              removal: .opacity.animation(.easeOut(duration: 0.1).speed(1 / pace)))
    }

    /// Words that others take the place of: never two names on top of each other.
    static func trades(_ reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .opacity.animation(Animation.easeOut(duration: 0.18).delay(0.1).speed(1 / pace)),
                                              removal: .opacity.animation(.easeOut(duration: 0.1).speed(1 / pace)))
    }

    /// Blocks on a strip. Without motion they are where they are at once.
    static func strip(_ reduceMotion: Bool) -> Animation? { reduceMotion ? nil : Animation.smooth(duration: 0.7).speed(1 / pace) }
}

/// The section's buttons: cream for the one that is meant, white at 12 % for the rest.
struct AgentButtonStyle: ButtonStyle {
    var main = false
    var isFocused = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(main ? NotchTheme.ink : NotchTheme.primary())
            .padding(.horizontal, 13)
            .frame(height: 26)
            .background(Capsule().fill(main ? NotchTheme.cream : Color.white.opacity(configuration.isPressed ? 0.19 : 0.12)))
            .overlay(Capsule().strokeBorder(main ? Color.white : NotchTheme.cream, lineWidth: 1.5).opacity(isFocused ? 1 : 0))
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

/// Rows in one card.
struct AgentCard<Content: View>: View {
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

struct AgentDivider: View {
    var body: some View { Rectangle().fill(NotchTheme.hairline()).frame(height: 1) }
}

/// SHARED and what it means, over a group of rows.
struct AgentCaption: View {
    let title: String
    var detail: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            SectionCaption(title: title)
            Spacer(minLength: 0)
            if let detail {
                Text(detail).font(.system(size: 11, weight: .medium)).foregroundStyle(NotchTheme.secondary()).lineLimit(1)
            }
        }
        .padding(.horizontal, 2).padding(.top, 10).padding(.bottom, 5)
    }
}

/// The account's colour before a session's name; nothing for the user and a terminal.
struct AccountDot: View {
    let account: AgentSession.Account?

    init(_ session: AgentSession?) { account = session?.account }

    var body: some View {
        Circle().fill(account.map { NotchTheme.account($0.colorIndex) } ?? Color.white.opacity(0.4))
            .frame(width: 7, height: 7)
            .accessibilityHidden(true)
    }
}

/// Whether the pointer is over something.
///
/// The panel follows the pointer itself and says which of the frames its rows report is under it
/// (`NotchCardHover`): SwiftUI's `onHover` does not fire there.
private struct AgentPointer: ViewModifier {
    let id: String
    @Binding var isOver: Bool
    @State private var isHovered = false
    @Environment(\.hostHoveredSession) private var hostHovered
    @Environment(\.renderHoveredSession) private var renderHovered

    func body(content: Content) -> some View {
        content
            .background(GeometryReader { geo in
                Color.clear.preference(key: SessionCardFrames.self, value: [id: geo.frame(in: .named(SessionCardFrames.hostSpace))])
            })
            .onHover { isHovered = $0 }
            .onChange(of: isHovered || hostHovered == id || renderHovered == id, initial: true) { isOver = $1 }
    }
}

/// A row that does something: lit under the pointer, ringed while the keys are on it.
private struct AgentRowStyle: ViewModifier {
    let id: String
    let isFocused: Bool
    let radius: CGFloat
    @State private var isOver = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(shape.fill(Color.white.opacity(isOver ? 0.045 : 0)))
            .overlay(shape.strokeBorder(NotchTheme.cream, lineWidth: 1.5).opacity(isFocused ? 1 : 0))
            .contentShape(Rectangle())
            .agentPointer(id, $isOver)
    }
}

extension View {
    /// `id`: one of its own among everything on the page, for these two.
    func agentPointer(_ id: String, _ isOver: Binding<Bool>) -> some View { modifier(AgentPointer(id: id, isOver: isOver)) }
    func agentRow(_ id: String, isFocused: Bool = false, radius: CGFloat = 11) -> some View {
        modifier(AgentRowStyle(id: id, isFocused: isFocused, radius: radius))
    }
}

/// Quiet words with the names in them bright: what stands between `**`.
struct MarkedText: View {
    let words: String
    /// Comes first, in orange.
    let warning: String?

    init(_ words: String, warning: String? = nil) {
        self.words = words
        self.warning = warning
    }

    /// The same without its marks.
    var plain: String { [warning, words.replacingOccurrences(of: "**", with: "")].compactMap { $0 }.joined(separator: " · ") }

    var body: some View {
        let start = warning.map { Text($0).fontWeight(.medium).foregroundStyle(AgentMotion.warn) + Text(" · ").foregroundStyle(NotchTheme.secondary()) }
        return words.components(separatedBy: "**").enumerated().reduce(start ?? Text("")) { text, part in
            text + (part.offset % 2 == 1 ? Text(part.element).fontWeight(.semibold).foregroundStyle(NotchTheme.primary())
                    : Text(part.element).foregroundStyle(NotchTheme.secondary()))
        }
    }
}

/// A word that does something small, like showing the rest of a text.
struct TextButton: View {
    let title: String
    var isFocused = false
    let perform: () -> Void

    var body: some View {
        Button(title, action: perform).buttonStyle(.plain)
            .font(.system(size: 11.5, weight: .medium)).foregroundStyle(NotchTheme.cream)
            .underline(isFocused, color: NotchTheme.cream)
    }
}

/// "12 more": shows the rest of a list.
struct MoreRow: View {
    let title: String
    let isOpen: Bool
    var isFocused = false
    let perform: () -> Void

    var body: some View {
        Button(action: perform) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 11.5, weight: .medium)).lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(isOpen ? 180 : 0)).accessibilityHidden(true)
                Spacer(minLength: 0)
            }
            .foregroundStyle(NotchTheme.secondary())
            .padding(.horizontal, 11).frame(height: 30)
            .agentRow("agents more \(title)", isFocused: isFocused)
        }
        .buttonStyle(.plain)
        .accessibilityValue(isOpen ? "Shown" : "Hidden")
    }
}

/// What a page says when it has nothing to list: a title, sentences, and one thing to do.
struct AgentPagePlain<Extra: View>: View {
    let title: String
    let sentences: [String]
    let button: String
    var isFocused = false
    let perform: () -> Void
    @ViewBuilder let extra: () -> Extra

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 19, weight: .bold)).foregroundStyle(NotchTheme.primary())
                .padding(.bottom, -4).accessibilityAddTraits(.isHeader)
            ForEach(sentences, id: \.self) { sentence in
                Text(sentence).font(.system(size: 13.5)).lineSpacing(3).foregroundStyle(NotchTheme.secondary())
                    .frame(maxWidth: 450, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }
            extra()
            Button(button, action: perform).buttonStyle(AgentButtonStyle(main: true, isFocused: isFocused))
        }
        .padding(.top, 44).padding(.horizontal, 40)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// A sentence that went wrong, in orange. It is read out when it comes.
struct RefusalText: View {
    let text: String

    var body: some View {
        Text(text).font(.system(size: 11.5, weight: .medium)).foregroundStyle(AgentMotion.warn)
            .fixedSize(horizontal: false, vertical: true)
            .onAppear { AccessibilityNotification.Announcement(text).post() }
    }
}
