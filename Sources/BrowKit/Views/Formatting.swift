// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// Pure string helpers for the panel. `now` is always injected.
public enum Formatting {
    public static func age(_ from: Date, now: Date) -> String {
        let s = max(0, now.timeIntervalSince(from))
        if s < 60 { return "just now" }
        if s < 3600 { return "\(Int(s / 60)) min ago" }
        if s < 86400 { return "\(Int(s / 3600)) h ago" }
        return "\(Int(s / 86400)) d ago"
    }

    public static func countdown(_ resetsAt: String?, now: Date) -> String {
        guard let reset = RateLimitModel.resetInstant(resetsAt) else { return "not started" }
        let remaining = reset.timeIntervalSince(now)
        if remaining <= 0 { return "resets now" }
        if remaining < 86400 {
            let h = Int(remaining / 3600)
            let m = Int(remaining.truncatingRemainder(dividingBy: 3600) / 60)
            return h == 0 ? "resets in \(m) min" : "resets in \(h) h \(m) min"
        }
        // The date, not the weekday: "resets 22 Sep 02:00". A weekday reads as a
        // guess about which week; a date is the fact.
        let f = DateFormatter()
        f.dateFormat = "d MMM HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return "resets \(f.string(from: reset))"
    }

    /// `in 3 d 4 h` / `in 4 h 12 min` / `in 12 min` / `now` — for the calendar's detail line.
    public static func remaining(_ date: Date, now: Date) -> String {
        let s = date.timeIntervalSince(now)
        if s <= 0 { return "now" }
        let d = Int(s / 86400), h = Int(s.truncatingRemainder(dividingBy: 86400) / 3600)
        let m = Int(s.truncatingRemainder(dividingBy: 3600) / 60)
        if d > 0 { return "in \(d) d \(h) h" }
        if h > 0 { return "in \(h) h \(m) min" }
        return "in \(m) min"
    }

    public static func percent(_ value: Double) -> String {
        "\(Int(value.rounded()))%"
    }
}
