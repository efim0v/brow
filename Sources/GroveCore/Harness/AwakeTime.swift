// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation

/// A moment by the clock that stands while the Mac sleeps: seconds it has been awake since
/// this start of it.
///
/// What sessions agree on between them is counted by this one. They all live on this Mac, so
/// when it sleeps they all sleep, and nobody's time may run out meanwhile. Setting the wall
/// clock changes nothing here either. The wall clock is for what people read ("until 19:34").
public struct AwakeTime: Sendable, Equatable {
    /// Which start of the Mac: the seconds of another one mean nothing in this one.
    public let boot: String
    public let seconds: TimeInterval

    public init(boot: String, seconds: TimeInterval) {
        self.boot = boot
        self.seconds = seconds
    }

    /// Throws when the kernel does not say which start this is (a sandbox can forbid the
    /// question): without it no written time can be trusted.
    public static func now() throws -> AwakeTime {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 else {
            throw HarnessError.failed("this Mac does not say when it was started")
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else {
            throw HarnessError.failed("this Mac does not say when it was started")
        }
        return AwakeTime(boot: String(cString: buffer), seconds: TimeInterval(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000)
    }

    /// Seconds since `earlier`; 0 when that was in another start of the Mac.
    public func since(_ earlier: AwakeTime) -> TimeInterval { earlier.boot == boot ? seconds - earlier.seconds : 0 }
    public func adding(_ more: TimeInterval) -> AwakeTime { AwakeTime(boot: boot, seconds: seconds + more) }
}
