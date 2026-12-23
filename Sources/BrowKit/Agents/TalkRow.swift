// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI

/// Two sessions, the thread between them and the last thing said; unfolded, all of it.
struct TalkRow: View {
    let talk: AgentTalk
    let now: Date
    let flight: AgentsModel.Flight?
    let isOpen: Bool
    let isFocused: Bool
    @ObservedObject var section: AgentsSection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { section.press(.talk(talk.id)) } label: { head }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(AgentsWords.spoken(talk, at: now))
                .accessibilityValue(isOpen ? "Unfolded" : "Folded")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(.default) { section.press(.talk(talk.id)) }
            if isOpen { TalkMessages(talk: talk, section: section).transition(.opacity) }
        }
        .clipped()
    }

    private var head: some View {
        let last = talk.last
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                who(talk.a, gets: last?.fromA == false)
                TalkThread(isToRight: last?.fromA ?? true, flight: flight).frame(minWidth: 40)
                who(talk.b, gets: last?.fromA == true)
            }
            .frame(height: 16)
            HStack(spacing: 10) {
                Text(isOpen ? "" : last?.text.replacingOccurrences(of: "\n", with: " ") ?? "").font(.system(size: 12.5)).foregroundStyle(NotchTheme.secondary())
                    .contentTransition(.opacity)
                    .help(isOpen ? "" : last?.text ?? "")
                Spacer(minLength: 0)
                if !isOpen, last?.state == .unanswered {
                    Text("no answer").font(.system(size: 11, weight: .medium)).foregroundStyle(AgentMotion.warn).transition(.opacity)
                }
                if let last {
                    Text(AgentsWords.age(last.at, at: now)).font(.system(size: 11)).monospacedDigit().foregroundStyle(NotchTheme.secondary())
                        .contentTransition(reduceMotion ? .opacity : .numericText())
                }
            }
            .lineLimit(1)
            .frame(height: 16)
            .padding(.leading, 14)
            .animation(.easeOut(duration: 0.25), value: last)
        }
        .padding(.horizontal, 4).padding(.top, 7).padding(.bottom, 8)
        .agentRow("agents talk \(talk.id)", isFocused: isFocused, radius: 8)
    }

    @ViewBuilder
    private func who(_ session: AgentSession, gets: Bool) -> some View {
        AccountDot(session)
        ReceiverName(name: session.name, flight: gets ? flight : nil).layoutPriority(2)
        if let account = session.account {
            Text(account.name).font(.system(size: 11)).foregroundStyle(NotchTheme.secondary()).lineLimit(1)
                .layoutPriority(1).help(account.title)
        }
    }
}

/// The name of the one a message has just reached glows once.
private struct ReceiverName: View {
    let name: String
    let flight: AgentsModel.Flight?
    @State private var glows = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let text = Text(name).font(.system(size: 12.5, weight: .bold))
        text.foregroundStyle(NotchTheme.primary())
            .overlay {
                text.foregroundStyle(NotchTheme.needsYou)
                    .keyframeAnimator(initialValue: 0.0, trigger: glows) { view, glow in view.opacity(glow) } keyframes: { _ in
                        LinearKeyframe(0, duration: (reduceMotion ? 0.05 : TalkThread.delay + TalkThread.time - 0.23) * AgentMotion.pace)
                        CubicKeyframe(1, duration: 0.27 * AgentMotion.pace)
                        CubicKeyframe(0, duration: 0.63 * AgentMotion.pace)
                    }
                    .accessibilityHidden(true)
            }
            .lineLimit(1)
            .onChange(of: flight, initial: true) { _, flight in if flight != nil { glows += 1 } }
    }
}

/// The line between two sessions. When a message goes over, a small bright letter runs along it.
struct TalkThread: View {
    let isToRight: Bool
    let flight: AgentsModel.Flight?
    @State private var flights = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let delay = 0.38
    static let time = 1.5
    private static let letter: CGFloat = 17

    private struct Way {
        /// 0 at its sender, 1 at its receiver.
        var way = 0.0
        var scale = 0.4
        var opacity = 0.0
    }

    var body: some View {
        let pace = AgentMotion.pace
        return GeometryReader { geo in
            let room = max(0, geo.size.width - Self.letter)
            ZStack(alignment: .leading) {
                Rectangle().fill(NotchTheme.cream.opacity(0.28)).frame(height: 1)
                ArrowHead().stroke(NotchTheme.cream.opacity(0.7), lineWidth: 1.2).frame(width: 4, height: 7)
                    .scaleEffect(x: isToRight ? 1 : -1)
                    .offset(x: isToRight ? geo.size.width - 4 : 0)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: isToRight)
                Letter().frame(width: Self.letter, height: 12)
                    .keyframeAnimator(initialValue: Way(), trigger: flights) { view, at in
                        view.scaleEffect(at.scale).opacity(at.opacity)
                            .offset(x: room * (isToRight ? at.way : 1 - at.way))
                    } keyframes: { _ in
                        KeyframeTrack(\.way) {
                            LinearKeyframe(0, duration: (Self.delay + 0.1) * pace)
                            LinearKeyframe(1, duration: (Self.time - 0.2) * pace, timingCurve: .easeInOut)
                        }
                        KeyframeTrack(\.scale) {
                            LinearKeyframe(0.4, duration: Self.delay * pace)
                            CubicKeyframe(1, duration: 0.2 * pace)
                            LinearKeyframe(1, duration: (Self.time - 0.4) * pace)
                            CubicKeyframe(0.4, duration: 0.2 * pace)
                        }
                        KeyframeTrack(\.opacity) {
                            LinearKeyframe(0, duration: Self.delay * pace)
                            LinearKeyframe(1, duration: 0.2 * pace)
                            LinearKeyframe(1, duration: (Self.time - 0.4) * pace)
                            LinearKeyframe(0, duration: 0.2 * pace)
                        }
                    }
            }
            .frame(height: geo.size.height)
        }
        .frame(height: 12)
        .padding(.horizontal, 5)
        .accessibilityHidden(true)
        .onChange(of: flight, initial: true) { _, flight in if flight != nil, !reduceMotion { flights += 1 } }
    }
}

private struct ArrowHead: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        return path
    }
}

private struct Letter: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 3, style: .continuous).fill(NotchTheme.cream)
            .overlay {
                Flap().stroke(NotchTheme.ink, style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
                    .frame(width: 10, height: 5).offset(y: -1)
            }
            .shadow(color: NotchTheme.cream.opacity(0.75), radius: 6)
    }

    private struct Flap: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            return path
        }
    }
}

/// The messages of a pair, the oldest first. The user reads here and does not write.
private struct TalkMessages: View {
    let talk: AgentTalk
    @ObservedObject var section: AgentsSection
    @State private var showsAll = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let most = 8

    var body: some View {
        let hidden = showsAll || talk.messages.count <= Self.most + 1 ? 0 : talk.messages.count - Self.most
        VStack(spacing: 6) {
            if hidden > 0 {
                Button("\(hidden) earlier") { withAnimation(AgentMotion.rows(reduceMotion)) { showsAll = true } }
                    .buttonStyle(.plain).font(.system(size: 11.5, weight: .medium)).foregroundStyle(NotchTheme.cream)
                    .padding(.vertical, 2)
            }
            ForEach(talk.messages.dropFirst(hidden)) { message in
                bubble(message).transition(.opacity)
            }
            Text("You can only read here. Sessions never take a message as your permission.")
                .font(.system(size: 11)).foregroundStyle(NotchTheme.secondary()).padding(.top, 2)
        }
        .padding(.horizontal, 4).padding(.top, 2).padding(.bottom, 10)
    }

    private func bubble(_ message: AgentTalk.Message) -> some View {
        let writer = message.fromA ? talk.a : talk.b
        let shape = UnevenRoundedRectangle(topLeadingRadius: message.fromA ? 4 : 11, bottomLeadingRadius: 11, bottomTrailingRadius: 11,
                                           topTrailingRadius: message.fromA ? 11 : 4, style: .continuous)
        return HStack(spacing: 0) {
            if !message.fromA { Spacer(minLength: 120) }
            VStack(alignment: .leading, spacing: 2) {
                Text(message.text).font(.system(size: 12.5)).foregroundStyle(NotchTheme.primary())
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                HStack(spacing: 4) {
                    SessionName(session: writer, row: message.id, size: 10.5, weight: .regular, color: NotchTheme.secondary()) { section.open(.session(writer.id)) }
                    Text("· \(AgentsWords.time(message.at))")
                    switch message.state {
                    case .read: EmptyView()
                    case .unread: Text("· not read yet")
                    case .unanswered: Text("· no answer").foregroundStyle(AgentMotion.warn)
                    }
                }
                .font(.system(size: 10.5)).monospacedDigit().foregroundStyle(NotchTheme.secondary()).lineLimit(1)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(shape.fill(message.fromA ? Color.white.opacity(0.09) : NotchTheme.cream.opacity(0.15)))
            if message.fromA { Spacer(minLength: 120) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A session's name that opens its page.
struct SessionName: View {
    let session: AgentSession
    /// Where it stands, when the page has it more than once.
    var row = ""
    var size: CGFloat = 13.5
    var weight: Font.Weight = .bold
    var color = NotchTheme.primary()
    var isFocused = false
    let perform: () -> Void
    @State private var isOver = false

    var body: some View {
        Button(action: perform) {
            Text(session.name).font(.system(size: size, weight: weight)).foregroundStyle(color).lineLimit(1)
                .underline(isFocused || isOver, color: NotchTheme.cream)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .agentPointer("agents name \(row) \(session.id)", $isOver)
        .help("Opens \(session.name)")
        .accessibilityHint("Opens the session")
    }
}
