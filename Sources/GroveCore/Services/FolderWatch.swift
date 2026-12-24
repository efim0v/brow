// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import CoreServices
import Foundation

/// Tells what changes inside some folders, as the system's file events (FSEvents) report it:
/// a stream that costs nothing while nothing happens. Watches until it is released.
public final class FolderWatch {
    /// The changed files, gathered over `latency`.
    public struct Changes: Sendable {
        public let paths: [String]
        /// Some events were dropped or merged past telling: anything in there may have changed.
        public let missedSome: Bool
    }

    /// The system's place in its journal of events now: what `since` takes to hear, later,
    /// everything that changed from here on.
    public static var now: UInt64 { FSEventsGetCurrentEventId() }

    /// The place in the journal up to which this watch has told everything.
    public var heard: UInt64 { FSEventStreamGetLatestEventId(stream) }

    private let stream: FSEventStreamRef

    /// `since`: a place in the journal (`now`, asked earlier) to be told from; nil: from here
    /// on. `onChange` is called on a queue of the watch's own. nil when no stream could be made.
    public init?(folders: [String], since: UInt64? = nil, latency: TimeInterval,
                 onChange: @escaping @Sendable (Changes) -> Void) {
        guard !folders.isEmpty else { return nil }
        // The stream holds the box, not the watch: an event that arrives as the watch goes
        // away finds a closure, not freed memory.
        let box = Listener(onChange)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(box).toOpaque(),
                                           retain: { info in
                                               guard let info else { return nil }
                                               _ = Unmanaged<Listener>.fromOpaque(info).retain()
                                               return info
                                           },
                                           release: { info in
                                               guard let info else { return }
                                               Unmanaged<Listener>.fromOpaque(info).release()
                                           },
                                           copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let listener = Unmanaged<Listener>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            var changed: [String] = []
            var missed = false
            for (path, flag) in zip(list, UnsafeBufferPointer(start: flags, count: count)) {
                // The end of what `since` asked for is a message, not a file.
                if flag & UInt32(kFSEventStreamEventFlagHistoryDone) != 0 { continue }
                if flag & FolderWatch.lossy != 0 { missed = true }
                changed.append(path)
            }
            if missed || !changed.isEmpty { listener.onChange(Changes(paths: changed, missedSome: missed)) }
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
                           | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, folders as CFArray,
                                               since ?? FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                               latency, flags)
        else { return nil }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "dev.artemefimov.brow.folder-watch", qos: .utility))
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        self.stream = stream
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    /// Flags that say a file's own event may be missing.
    private static let lossy = UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                                      | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped)

    private final class Listener: Sendable {
        let onChange: @Sendable (Changes) -> Void
        init(_ onChange: @escaping @Sendable (Changes) -> Void) { self.onChange = onChange }
    }
}
