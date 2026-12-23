// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation

/// The clock that cannot be set: seconds since the Mac started, counting the time it slept, and which
/// start that was. Two marks of one start are apart by exactly the time that passed, whatever was done
/// to the date meanwhile.
public struct PetUptime: Codable, Sendable, Equatable {
    public var boot: String
    public var seconds: TimeInterval

    public static func now() -> PetUptime {
        var size = 0
        var boot = ""
        if sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 {
            var bytes = [UInt8](repeating: 0, count: size)
            if sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0 {
                boot = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
        }
        return PetUptime(boot: boot, seconds: Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) * 1e-9)
    }
}

/// Brow quit: when, by both clocks. In `pet.json` from a quit until the next launch's first save.
public struct PetClosing: Codable, Sendable, Equatable {
    public var at: Date
    public var uptime: PetUptime
}

/// How long Brow was closed before this launch. Time the Mac slept with Brow running is not in it, for
/// Brow never quit; an update or a restart is seconds.
public enum PetAbsence {
    /// - Parameters:
    ///   - lastSign: when Brow last wrote its limits. It fetches every few minutes while it runs, so it
    ///     was running then: what is known of a run that ended without a word (a crash, the power), and
    ///     `pet.json` alone does not know, since an idle pet does not rewrite it.
    /// - Returns: seconds, 0 when nothing says it was closed at all.
    public static func closedFor(_ save: PetSave, lastSign: Date?, now: Date, uptime: PetUptime) -> TimeInterval {
        if let closing = save.closing {
            if !uptime.boot.isEmpty, closing.uptime.boot == uptime.boot {
                return max(0, uptime.seconds - closing.uptime.seconds)
            }
            // The Mac was restarted in between: only the date is left, and a date set back is no time.
            return max(0, now.timeIntervalSince(closing.at))
        }
        let alive = max(save.savedAt, lastSign ?? .distantPast)
        return max(0, now.timeIntervalSince(alive))
    }
}
