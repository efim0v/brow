// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI

/// One account where a queue is put together, in the editor and in the launch form: its place
/// in the queue, its name, what speaks for or against it, and its nearest limit.
struct QueueAccountRow<Grip: View>: View {
    static var height: CGFloat { 50 }

    /// Its number in the queue; nil: not used.
    let position: Int?
    let dot: Color?
    let name: String
    /// The step after the accounts.
    var isCredits = false
    /// "now", "project default".
    var tag: String?
    let line: String
    let meter: AccountStanding.Meter?
    var isDimmed = false
    var isFocused = false
    let toggle: () -> Void
    @ViewBuilder var grip: () -> Grip
    @Environment(\.groveAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.renderContrast) private var renderContrast
    private var increased: Bool { (renderContrast ?? systemContrast) == .increased }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 9) {
                    number
                    if isCredits {
                        Image(systemName: "creditcard").font(.system(size: 10)).foregroundStyle(PanelWhite.secondary(increased)).frame(width: 7)
                    } else {
                        Circle().fill(dot ?? .white.opacity(0.5)).frame(width: 7, height: 7)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.tail)
                            if let tag {
                                Text(tag)
                                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(accent)
                                    .padding(.horizontal, 6).padding(.vertical, 1)
                                    .background(Capsule().fill(accent.opacity(0.16)))
                                    .fixedSize()
                                    .transition(.opacity)
                            }
                        }
                        if !line.isEmpty {
                            Text(line).font(.system(size: 11)).monospacedDigit().foregroundStyle(PanelWhite.tertiary(increased))
                                .lineLimit(1).truncationMode(.tail)
                                .contentTransition(.opacity)
                        }
                    }
                    Spacer(minLength: 8)
                    if let meter { QueueMeter(meter: meter, increased: increased) }
                }
                .padding(.leading, 10)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            grip()
        }
        .padding(.trailing, 8)
        .frame(height: Self.height)
        .opacity(isDimmed ? 0.62 : 1)
        .overlay {
            if isFocused {
                RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(accent, lineWidth: 2).padding(1)
            }
        }
        .help(line.isEmpty ? name : "\(name): \(line)")
    }

    private var number: some View {
        ZStack {
            Circle().strokeBorder(position == nil ? Color.white.opacity(increased ? 0.6 : 0.36) : .clear, lineWidth: 1.5)
            Circle().fill(accent).scaleEffect(position == nil ? 0.3 : 1).opacity(position == nil ? 0 : 1)
            if let position {
                Text("\(position)").font(.system(size: 11.5, weight: .bold)).monospacedDigit()
                    .foregroundStyle(SessionColors.ink)
                    .contentTransition(reduceMotion ? .opacity : .numericText(value: Double(position)))
                    .transition(.opacity)
            }
        }
        .frame(width: 22, height: 22)
        .animation(QueueStyle.motion(reduced: reduceMotion), value: position)
    }
}

/// "week 88%" over a bar that fills to it.
struct QueueMeter: View {
    let meter: AccountStanding.Meter
    /// The display's contrast is increased.
    let increased: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let used = Int(meter.used.rounded())
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 3) {
                Text(meter.label).font(.system(size: 11)).foregroundStyle(PanelWhite.tertiary(increased)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 2)
                Text("\(used)%").font(.system(size: 11, weight: .semibold)).monospacedDigit().fixedSize()
                    .contentTransition(reduceMotion ? .opacity : .numericText(value: Double(used)))
            }
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.12))
                Capsule().fill(meter.stale ? Color.gray : QueueStyle.color(meter.used))
                    .frame(width: 96 * meter.used / 100)
            }
            .frame(width: 96, height: 3)
        }
        .frame(width: 96)
        .animation(QueueStyle.motion(reduced: reduceMotion), value: meter)
    }
}
