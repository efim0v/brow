// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveCore
import SwiftUI

/// One session's page (route `.session(id)`): who it is and what it does, with Go or Resume;
/// its last messages, what it has used, its agents.
struct SessionScreen: View {
    @ObservedObject var state: AppState
    let sessionID: String
    @Environment(\.groveAccent) private var accent

    var body: some View {
        let ref = state.session(id: state.queues.current(of: sessionID)) ?? state.session(id: sessionID)
        VStack(alignment: .leading, spacing: 0) {
            ScopeHeader(title: ref?.title ?? "Session", subtitle: ref.map { ($0.cwd as NSString).lastPathComponent },
                        onBack: { state.goBack() }) {
                if let ref {
                    Button { SessionMenu.primary(ref, state: state) } label: {
                        SessionPrimaryLabel(queues: state.queues, ref: ref, size: 12)
                            .foregroundStyle(SessionColors.ink)
                            .padding(.horizontal, 14).frame(height: 24)
                            .background(Capsule().fill(accent))
                    }
                    .buttonStyle(.plain)
                    .onAppear {
                        if !ref.isLive { state.queues.readObstacles(in: ref.cwd, skipsPermissions: state.effectiveSkipPermissions(cwd: ref.cwd)) }
                    }
                }
            }
            if let ref {
                SessionAccounts(state: state, ref: ref, models: state.models(of: ref.sessionId), offersQueue: true)
                    .padding(.horizontal, 2).padding(.bottom, 8)
            }
            FadingScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if ref == nil {
                        Text("This session is not here any more.")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 2)
                .padding(.bottom, 10)
            }
        }
    }
}
