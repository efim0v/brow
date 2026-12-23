// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI

/// The three hours the strips show: now stands still a quarter in, and time runs under it.
struct TimeScale: Equatable {
    static let behind: TimeInterval = 45 * 60
    static let ahead: TimeInterval = 135 * 60
    static let nowAt = behind / (behind + ahead)
    /// This near to its end a turn is orange.
    static let soon: TimeInterval = 5 * 60

    let now: Date

    var start: Date { now.addingTimeInterval(-Self.behind) }
    var end: Date { now.addingTimeInterval(Self.ahead) }

    /// 0 at the left edge, 1 at the right one.
    func place(_ date: Date) -> Double {
        min(1, max(0, date.timeIntervalSince(start) / (Self.behind + Self.ahead)))
    }

    /// The half hours that have room beside "now" and inside the edges.
    var marks: [Date] {
        let half: TimeInterval = 1800
        // By the wall clock: a zone a quarter of an hour off keeps its own round times.
        let zone = TimeInterval(TimeZone.current.secondsFromGMT(for: now))
        let first = ((start.timeIntervalSince1970 + zone) / half).rounded(.up) * half - zone
        return stride(from: first, to: end.timeIntervalSince1970 - 5 * 60, by: half).map(Date.init(timeIntervalSince1970:))
            .filter { abs($0.timeIntervalSince(now)) > 13 * 60 && $0.timeIntervalSince(start) > 7 * 60 }
    }
}

/// One turn on a strip.
struct TimeBlock: Equatable, Identifiable {
    enum Kind: Equatable, CaseIterable {
        case past, held
        /// Near its end, or over it and still running.
        case soon
        /// Its session is closed.
        case closing
        case user
        case line
    }

    let id: String
    let kind: Kind
    let from: Double
    let to: Double
    /// It began before the strip does, or goes on after its end.
    var beganBefore = false
    var goesOn = false

    private init(_ id: String, _ kind: Kind, _ from: Date, _ to: Date?, on scale: TimeScale) {
        self.id = id
        self.kind = kind
        self.from = scale.place(from)
        self.to = scale.place(to ?? scale.end)
        beganBefore = from < scale.start
        goesOn = to.map { $0 > scale.end } ?? true
    }

    static func blocks(of thing: SharedThing, at now: Date) -> [TimeBlock] {
        let scale = TimeScale(now: now)
        var blocks = thing.past.filter { $0.to > scale.start }.reversed().map {
            TimeBlock($0.block, .past, $0.from, $0.to, on: scale)
        }
        if let hold = thing.hold {
            if hold.state == .offered {
                blocks.append(TimeBlock(hold.block, .line, now, now.addingTimeInterval(TimeInterval(hold.minutes * 60)), on: scale))
            } else {
                let kind: Kind = hold.who == .you ? .user : hold.endsBecauseClosed != nil ? .closing
                    : hold.until.map { $0.timeIntervalSince(now) <= TimeScale.soon } == true ? .soon : .held
                let end = hold.endsBecauseClosed ?? hold.until
                blocks.append(TimeBlock(hold.block, kind, hold.from, end.map { max($0, now) }, on: scale))
            }
        }
        for (turn, start) in zip(thing.line, thing.turns(at: now) ?? []) where start < scale.end {
            blocks.append(TimeBlock(turn.block, .line, start, start.addingTimeInterval(TimeInterval(turn.minutes * 60)), on: scale))
        }
        return blocks
    }
}

/// Who had a thing, who has it and who is next, on the scale all strips share.
struct TimeStrip: View {
    let thing: SharedThing
    let now: Date
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let blocks = TimeBlock.blocks(of: thing, at: now)
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 4, style: .continuous).fill(NotchTheme.card())
                ForEach(blocks) { block in
                    TimeBlockView(kind: block.kind)
                        .mask { Fades(leading: block.beganBefore, trailing: block.goesOn) }
                        .frame(width: max(2, (block.to - block.from) * width - 1))
                        .offset(x: block.from * width)
                        .transition(.opacity)
                }
                NowLine().offset(x: TimeScale.nowAt * width - 2.5)
            }
            .animation(AgentMotion.strip(reduceMotion), value: blocks)
        }
        .frame(height: 14)
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// Lets a side of a block that goes on beyond the strip fade away there.
private struct Fades: View {
    let leading: Bool
    let trailing: Bool

    private static let width: CGFloat = 26

    var body: some View {
        HStack(spacing: 0) {
            side(leading, from: .leading)
            Rectangle()
            side(trailing, from: .trailing)
        }
    }

    private func side(_ fades: Bool, from edge: UnitPoint) -> some View {
        LinearGradient(colors: [.black.opacity(fades ? 0 : 1), .black], startPoint: edge, endPoint: edge == .leading ? .trailing : .leading)
            .frame(maxWidth: Self.width)
    }
}

/// The white line that stands still, with a black edge that sets it off a bright block.
private struct NowLine: View {
    var body: some View {
        Rectangle().fill(.black).frame(width: 5).overlay { Rectangle().fill(.white).frame(width: 2) }
    }
}

/// All the looks of a block lie on each other, so that a turn that changes its state fades from
/// one into the next.
private struct TimeBlockView: View {
    let kind: TimeBlock.Kind

    private static let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
    private static let heldStart = Color(.sRGB, red: 0x8D / 255, green: 0x82 / 255, blue: 0x69 / 255)
    private static let soonStart = Color(.sRGB, red: 0x8A / 255, green: 0x53 / 255, blue: 0x22 / 255)

    var body: some View {
        ZStack {
            ForEach(TimeBlock.Kind.allCases, id: \.self) { look in
                Self.look(look).opacity(look == kind ? 1 : 0)
            }
        }
        .clipShape(Self.shape)
    }

    @ViewBuilder
    private static func look(_ kind: TimeBlock.Kind) -> some View {
        switch kind {
        case .past: shape.fill(NotchTheme.cream.opacity(0.17))
        case .held: shape.fill(LinearGradient(colors: [heldStart, NotchTheme.cream], startPoint: .leading, endPoint: .trailing))
        case .soon: shape.fill(LinearGradient(colors: [soonStart, AgentMotion.warn], startPoint: .leading, endPoint: .trailing))
        case .closing: Stripes(period: 8).fill(AgentMotion.warn.opacity(0.75)).background(AgentMotion.warn.opacity(0.25))
        case .user: Stripes(period: 10).fill(Color.white.opacity(0.26)).background(Color.white.opacity(0.13))
        case .line:
            shape.fill(NotchTheme.cream.opacity(0.05))
                .overlay(shape.strokeBorder(NotchTheme.cream.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
        }
    }
}

/// Slanted bands, half of each `period` wide.
private struct Stripes: Shape {
    let period: CGFloat

    func path(in rect: CGRect) -> Path {
        // `period` is measured across the bands; along the edge they are this much longer.
        let step = period * 2.0.squareRoot()
        var path = Path()
        for x in stride(from: rect.minX - rect.height, to: rect.maxX, by: step) {
            path.move(to: CGPoint(x: x, y: rect.maxY))
            path.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            path.addLine(to: CGPoint(x: x + rect.height + step / 2, y: rect.minY))
            path.addLine(to: CGPoint(x: x + step / 2, y: rect.maxY))
            path.closeSubpath()
        }
        return path
    }
}

/// The scale under the strips: "now" and the half hours.
struct TimeAxis: View {
    let now: Date
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let scale = TimeScale(now: now)
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                ForEach(scale.marks, id: \.self) { mark in
                    label(AgentsWords.time(mark), at: scale.place(mark) * geo.size.width, NotchTheme.secondary()).transition(.opacity)
                }
                label("now", at: TimeScale.nowAt * geo.size.width, .white)
            }
            .animation(AgentMotion.strip(reduceMotion), value: now)
        }
        .frame(height: 15)
        .accessibilityHidden(true)
    }

    private func label(_ text: String, at x: CGFloat, _ color: Color) -> some View {
        Text(text).font(.system(size: 10.5, weight: .semibold)).monospacedDigit().foregroundStyle(color).fixedSize()
            .frame(width: 0).offset(x: x)
    }
}
