// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveCore
import SwiftUI

/// The springs and colours the queue's views share.
enum QueueStyle {
    /// Rows and names finding their places, bars and numbers following a reading.
    static let slide = Animation.spring(response: 0.34, dampingFraction: 0.84)
    /// The light on its way to the next account, a step at a time.
    static let light = Animation.spring(response: 0.9, dampingFraction: 0.95)

    static func motion(_ animation: Animation = slide, reduced: Bool) -> Animation {
        reduced ? .easeOut(duration: 0.15) : animation
    }

    /// A limit's own colour: the panel's severity steps.
    static func color(_ used: Double) -> Color { used >= 90 ? .red : used >= 70 ? .orange : .green }
}

/// Where a session runs and where it can go on, in one line: "● Work 88% › ● Personal › ● Team".
/// The same view on its card and on its page; a click opens the queue. While the session
/// moves, a light passes along the line to the next account.
struct AccountQueueStrip: View {
    @ObservedObject var state: AppState
    @ObservedObject var queues: SessionQueues
    let ref: SessionRef
    /// The model families the session uses.
    let models: Set<ModelFamily>
    /// "add a queue", beside the account of a session that has none.
    var offersQueue = false
    @Environment(\.groveAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.renderContrast) private var renderContrast
    private var increased: Bool { (renderContrast ?? systemContrast) == .increased }

    /// Names after the first; the rest are counted.
    static let shown = 3

    init(state: AppState, ref: SessionRef, models: Set<ModelFamily>, offersQueue: Bool = false) {
        _state = ObservedObject(wrappedValue: state)
        _queues = ObservedObject(wrappedValue: state.queues)
        self.ref = ref
        self.models = models
        self.offersQueue = offersQueue
    }

    private var move: SessionMove? { queues.moves[queues.card(of: ref.sessionId)] }
    /// Where it runs. While it moves, the list may have its copy already: it has not arrived.
    private var current: String { move.flatMap { $0.isUnderWay ? $0.from : nil } ?? ref.accountName }

    /// Out before others come in: names never lie on top of each other.
    private var stepTransition: AnyTransition {
        if reduceMotion { return .opacity }
        let small = AnyTransition.opacity.combined(with: .scale(scale: 0.6))
        return .asymmetric(insertion: small.animation(QueueStyle.slide.delay(0.16)), removal: small.animation(.easeOut(duration: 0.12)))
    }

    var body: some View {
        let names = names
        let order = order
        // Once for a drawing: the line, its tooltip and VoiceOver say the same of an account.
        let standings = standings(of: names)
        let help = help(names, order, standings)
        Button { state.openQueue(of: ref) } label: {
            HStack(spacing: 4) {
                ForEach(names.prefix(Self.shown + 1).map { Step(name: $0, isAgain: order.isBefore($0)) }) { item in
                    step(item.name, isFirst: item.name == names.first, standing: standings[item.name]).transition(stepTransition)
                }
                if names.count > Self.shown + 1 {
                    Text("+\(names.count - Self.shown - 1)").foregroundStyle(PanelWhite.tertiary(increased)).fixedSize()
                }
                if order.endsOnCredits {
                    arrow
                    Image(systemName: "creditcard").font(.system(size: 9)).foregroundStyle(PanelWhite.secondary(increased))
                }
                if names.count == 1, !order.endsOnCredits, offersQueue {
                    Text("· add a queue").foregroundStyle(PanelWhite.tertiary(increased)).fixedSize()
                        .transition(.opacity)
                }
            }
            .font(.system(size: 11)).monospacedDigit()
            .lineLimit(1)
            .frame(height: 18)
            .overlayPreferenceValue(QueueDots.self) { dots in
                GeometryReader { geo in
                    if let move, move.isUnderWay, let from = dots[move.from], let to = dots[move.to] {
                        QueueLight(from: geo[from].midX, to: geo[to].midX, y: geo[to].midY, progress: move.progress, accent: accent)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .transition(.opacity)
                    }
                }
                .animation(QueueStyle.motion(reduced: reduceMotion), value: move?.isUnderWay)
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(QueueStyle.motion(reduced: reduceMotion), value: names)
        .animation(QueueStyle.motion(reduced: reduceMotion), value: offersQueue)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityHint("Opens the accounts for this session")
    }

    /// An account behind the one it runs on, but before it in the queue, comes again: it is not
    /// carried there through the others.
    private struct Step: Identifiable {
        let name: String
        let isAgain: Bool
        var id: String { isAgain ? name + "\u{0}again" : name }
    }

    private var order: QueueOrder {
        // The copy has no queue of its own before it is there.
        queues.order(of: move.flatMap { $0.isUnderWay ? $0.session : nil } ?? ref.sessionId, runningAs: current)
    }

    /// The account it runs on, then the ones after it; while it moves, where it moves to as well.
    private var names: [String] {
        var names = [current] + order.upcoming
        if let move, move.isUnderWay, !names.contains(move.to) { names.insert(move.to, at: 1) }
        return names
    }

    /// Of every account that is drawn or told.
    private func standings(of names: [String]) -> [String: AccountStanding] {
        names.prefix(Self.told).reduce(into: [:]) { standings, name in
            standings[name] = state.workspacesAccount(named: name).map {
                queues.standing(of: $0, for: ref.sessionId, runningAs: current, folder: ref.cwd, models: models)
            }
        }
    }

    private var arrow: some View {
        Text("›").foregroundStyle(PanelWhite.tertiary(increased)).fixedSize()
    }

    private func step(_ name: String, isFirst: Bool, standing: AccountStanding?) -> some View {
        let account = state.workspacesAccount(named: name)
        return HStack(spacing: 4) {
            if !isFirst { arrow }
            Circle().fill(account?.dot ?? .white.opacity(0.5)).frame(width: 7, height: 7)
                .anchorPreference(key: QueueDots.self, value: .bounds) { [name: $0] }
            if isFirst {
                Text(account?.name ?? state.displayName(forAccountNamed: name))
                    .fontWeight(.semibold).foregroundStyle(Color.white.opacity(0.94)).truncationMode(.tail)
                if let meter = standing?.meter {
                    let used = Int(meter.used.rounded())
                    Text("\(used)%")
                        .fontWeight(.semibold)
                        .foregroundStyle(meter.used >= 90 && !meter.stale ? QueueStyle.color(meter.used) : Color.white.opacity(0.94))
                        .fixedSize()
                        .contentTransition(reduceMotion ? .opacity : .numericText(value: Double(used)))
                        .animation(QueueStyle.motion(reduced: reduceMotion), value: used)
                }
            } else {
                Text(account?.name ?? state.displayName(forAccountNamed: name))
                    .strikethrough(standing?.isFull == true)
                    .foregroundStyle(standing?.canTake == false ? PanelWhite.tertiary(increased) : PanelWhite.secondary(increased))
                    .truncationMode(.tail)
            }
        }
    }

    /// How many accounts the tooltip goes through.
    private static let told = 12

    /// The whole line in words, nothing cut.
    var help: String { help(names, order, standings(of: names)) }

    private func help(_ names: [String], _ order: QueueOrder, _ standings: [String: AccountStanding]) -> String {
        let now = queues.now()
        let more = names.count > Self.told ? ["then \(names.count - Self.told) more"] : []
        let steps = names.prefix(Self.told).enumerated().map { index, name -> String in
            let shown = state.displayName(forAccountNamed: name)
            let standing = standings[name]
            let meter = standing?.meter.map { ", \($0.label) \(Int($0.used.rounded()))%" } ?? ""
            let reason = standing?.reason(name: shown, now: now).map { ", \($0)" } ?? ""
            let signIn = standing?.signInText(now: now).map { ", \($0)" } ?? ""
            return (index == 0 ? "Runs on " : "then ") + shown + meter + reason + signIn
        }
        return (steps + more + (order.endsOnCredits ? ["then usage credits"] : [])).joined(separator: "; ")
    }
}

/// Where each account's dot is on the line.
private struct QueueDots: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

/// The light under the line, from the account a session leaves to the one it goes to. It is
/// drawn only when it has got further: nothing here moves on its own.
private struct QueueLight: View {
    let from: CGFloat
    let to: CGFloat
    /// The middle of the dots.
    let y: CGFloat
    let progress: Double
    let accent: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let head = from + (to - from) * progress
        let left = min(from, to), right = max(from, to)
        ZStack(alignment: .bottomLeading) {
            Capsule().fill(Color.white.opacity(0.14))
                .frame(width: max(0, right - left), height: 1.5)
                .offset(x: left)
            Capsule()
                .fill(LinearGradient(colors: [accent.opacity(0.1), accent], startPoint: to > from ? .leading : .trailing,
                                     endPoint: to > from ? .trailing : .leading))
                .frame(width: abs(head - from), height: 1.5)
                .offset(x: min(from, head))
            ZStack {
                Circle().fill(RadialGradient(colors: [accent.opacity(0.55), accent.opacity(0)], center: .center, startRadius: 0, endRadius: 11))
                    .frame(width: 22, height: 22)
                Circle().fill(accent).frame(width: 4.5, height: 4.5)
            }
            .offset(x: head - 11, y: 10.25)
        }
        .overlay(alignment: .topLeading) {
            if progress >= 1, !reduceMotion { QueuePulse(accent: accent).offset(x: to - 11, y: y - 11) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .animation(QueueStyle.motion(QueueStyle.light, reduced: reduceMotion), value: progress)
        .accessibilityHidden(true)
    }
}

/// The dot of the account the light has come to answers once.
private struct QueuePulse: View {
    let accent: Color
    @State private var isOut = false

    var body: some View {
        Circle().stroke(accent, lineWidth: 1.5)
            .frame(width: 22, height: 22)
            .scaleEffect(isOut ? 0.95 : 0.3)
            .opacity(isOut ? 0 : 1)
            .onAppear { withAnimation(.easeOut(duration: 0.38).delay(0.16)) { isOut = true } }
    }
}
