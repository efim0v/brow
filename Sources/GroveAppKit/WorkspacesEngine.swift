// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import SwiftUI
import GroveCore

/// Workspaces' engine for whichever app hosts it: the launch work and the background
/// cadence. It draws nothing: the host shows the screens (Brow, in its notch panel).
///
/// `startEngine()` does the launch work — adopting signed-in folders, the status-line
/// reconcile, the first read of the captures, the sessions and the projects, the 90 s
/// background cadence and the offscreen pre-render; `stopEngine()` stops the cadence.
@MainActor
public final class WorkspacesEngine {
    /// Single shared state for the lifetime of the engine.
    public let state: AppState
    public private(set) var isEngineRunning = false
    /// Background cadence for the captures, the sessions and the transcript safety net while the
    /// screens are not showing.
    private var backgroundTimer: Timer?
    /// The first read; tests wait for it.
    private(set) var launchWork: Task<Void, Never>?

    /// Asked before each background tick; false skips it. A host re-checks there whatever
    /// decides that the engine may run, and may stop the engine from inside it.
    public var tickGate: (() -> Bool)?

    public init(state: AppState) {
        self.state = state
    }

    /// The launch work. Signed-in folders under the accounts root join the list, then every
    /// account takes its email as its name once identities are read.
    public func startEngine() {
        guard !isEngineRunning else { return }
        isEngineRunning = true
        state.discoverAccountDirs()
        state.adoptHostAccounts()
        state.reconcileMonitoring()
        // Everything the panel shows, before it is opened: the first look at it finds it there.
        launchWork = Task { @MainActor [weak self, state] in
            // The names first: sessions are listed under them.
            await state.refreshUsage(now: Date())
            guard self?.isEngineRunning == true else { return }
            state.reconcileAccountNames()
            await state.refresh()
            guard self?.isEngineRunning == true else { return }
            // Warm the heavier screens offscreen, once nothing waits for the main thread, so
            // the first navigation is snappy.
            SnapshotMode.prewarm()
        }
        backgroundTimer = Timer.scheduledTimer(withTimeInterval: 90, repeats: true) { [weak self] _ in
            // The timer's closure is Sendable; the state is the main actor's, so the
            // check runs inside the main-actor task, not out here.
            Task { @MainActor in await self?.runBackgroundTick() }
        }
    }

    /// The captures, the sessions and the transcript safety net, every 90 s while the engine
    /// runs: the panel then opens on a list that is a minute old, not as old as the launch.
    /// Skipped while the screens show — RootView's 15 s loop already refreshes, so the
    /// two cadences never overlap (which could land out of order and overwrite newer
    /// data) — and when the host's `tickGate` says no.
    public func runBackgroundTick() async {
        guard isEngineRunning, !state.isPanelOpen else { return }
        if let tickGate, !tickGate() { return }
        // The gate may have stopped the engine.
        guard isEngineRunning else { return }
        await state.refreshUsage(now: Date())
        guard isEngineRunning else { return }
        state.queues.refresh()
        await state.refreshSessionIndex()
        await state.reconcileTranscripts()
    }

    /// Stops the background cadence, the screens' refresh loop and the scans with it, and
    /// leaves the next launch what this one knew.
    public func stopEngine() {
        guard isEngineRunning else { return }
        isEngineRunning = false
        backgroundTimer?.invalidate()
        backgroundTimer = nil
        state.isPanelOpen = false
        state.scans.cancelAll()
        state.flushCache()
    }
}
