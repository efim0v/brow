// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveCore
import SwiftUI

/// The accounts a session moves through (route `.queue(id)`), in their order.
struct AccountQueueScreen: View {
    @ObservedObject var state: AppState
    let sessionID: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScopeHeader(title: "Accounts", subtitle: state.session(id: sessionID)?.title, onBack: { state.goBack() })
            Spacer(minLength: 0)
        }
    }
}
