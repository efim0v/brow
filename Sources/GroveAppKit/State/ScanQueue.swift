// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// One scan of a project at a time. Asking for a scan while one runs joins it — or, when
/// something changed since it started (`fresh`), the one scan that follows it, which every
/// later request then joins.
@MainActor
final class ScanQueue {
    /// A project's scans: the one that runs, then at most one that waits for it.
    private final class Lane {
        var scans: [Task<Void, Never>] = []
    }

    private var lanes: [UUID: Lane] = [:]
    /// Called when the first scan starts and when the last one ends.
    var onBusyChange: ((Bool) -> Void)?

    var isBusy: Bool { !lanes.isEmpty }

    func isScanning(_ id: UUID) -> Bool { lanes[id] != nil }

    /// The scan that answers this request, started if none does. The scan is a task of its
    /// own: a view that goes away while it waits for one cancels nothing.
    @discardableResult
    func scan(_ id: UUID, fresh: Bool = false, priority: TaskPriority,
              _ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let wasBusy = isBusy
        let lane = lanes[id] ?? Lane()
        if let last = lane.scans.last, !fresh || lane.scans.count > 1 { return last }
        let running = lane.scans.last
        let scan = Task(priority: priority) { @MainActor [weak self] in
            await running?.value
            if !Task.isCancelled { await work() }
            self?.ended(lane, of: id)
        }
        lane.scans.append(scan)
        lanes[id] = lane
        if !wasBusy { onBusyChange?(true) }
        return scan
    }

    private func ended(_ lane: Lane, of id: UUID) {
        lane.scans.removeFirst()
        // A cancelled project's lane is not in the table any more, or another one is.
        guard lane.scans.isEmpty, lanes[id] === lane else { return }
        lanes[id] = nil
        if !isBusy { onBusyChange?(false) }
    }

    /// Ends the project's scans; what they had not shown yet is dropped.
    func cancel(_ id: UUID) {
        guard let lane = lanes.removeValue(forKey: id) else { return }
        lane.scans.forEach { $0.cancel() }
        if !isBusy { onBusyChange?(false) }
    }

    func cancelAll() {
        for id in lanes.keys { cancel(id) }
    }
}
