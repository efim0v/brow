// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI
import GroveAppKit
import GroveCore

/// One account: header line + up to three bars (5h, weekly, model weekly). No 5h bar for an
/// account without that limit.
///
/// The header carries the two things the owner asked to have IN the panel, not in
/// Settings: copy the command that runs Claude Code as this account, and open a
/// Terminal already running it.
public struct AccountBlockView: View {
    let row: AccountRow
    let now: Date
    let claudePath: String
    /// Grant Brow access to this account's Keychain item — shown only while it is withheld.
    let onGrant: (() -> Void)?
    /// Sessions running as this account now (Workspaces), and what its chip opens: Projects,
    /// narrowed to the account. No chip at 0.
    let live: Int
    let onLive: (() -> Void)?

    public init(row: AccountRow, now: Date, claudePath: String = "claude", onGrant: (() -> Void)? = nil,
                live: Int = 0, onLive: (() -> Void)? = nil) {
        self.row = row
        self.now = now
        self.claudePath = claudePath
        self.onGrant = onGrant
        self.live = live
        self.onLive = onLive
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(row.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                if live > 0, let onLive { liveChip(onLive) }
                Spacer()
                Text(tag).font(.system(size: 10)).foregroundStyle(tagColor).lineLimit(1)
                actions
            }
            if let signIn = row.signIn, let words = signIn.words(now: now) { signInNotice(signIn, words) }
            if row.snapshot?.noFiveHourLimit != true { bar("5h", row.snapshot?.fiveHour) }
            bar("Weekly", row.snapshot?.sevenDay)
            if let scoped = row.snapshot?.weeklyScoped {
                // Its own age: a statusline capture refreshes the two bars above but
                // never this one, which keeps the last API reading.
                bar(row.snapshot?.weeklyScopedModel ?? "Model", scoped,
                    stale: row.snapshot?.isScopedStale(now: now) ?? true)
            }
        }
    }

    /// Copy the launch command (a checkmark for a second confirms it), or open it in
    /// Terminal. Small, borderless, and right where the account is.
    private var actions: some View {
        let command = AddAccountFlow.launchCommand(dir: row.account.configDir)
        return HStack(spacing: 2) {
            // The one prompt the user chooses to see: macOS asks once, "Always Allow"
            // puts Brow on the item's access list for good.
            if row.account.keychainLocked, let onGrant {
                Button(action: onGrant) {
                    Image(systemName: "key.fill")
                        .font(.system(size: 11)).foregroundStyle(Color.orange)
                        .frame(width: 18, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Grant Brow access to this account's Keychain item — once; choose “Always Allow” in the dialog")
            }
            CopyButton(command: command)
            // Sign in again, in this account's own browser profile. Orange when the
            // login is dead (`LimitsStore.needsSignIn`) — the moment this button exists
            // for. Not for a rejected token alone: a refresh usually fixes that one.
            Button {
                AddAccountFlow.login(dir: row.account.configDir, claudePath: claudePath)
            } label: {
                Image(systemName: "person.badge.key")
                    .font(.system(size: 11)).foregroundStyle(row.needsSignIn ? Color.orange : Color.secondary)
                    .frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Sign in again (opens this account's own browser profile)")
            // Just the browser, as this account: claude.ai in the profile that holds
            // its Google/claude.ai session — no Terminal, no sign-in flow.
            Button {
                _ = AddAccountFlow.openBrowserProfile(dir: row.account.configDir)
            } label: {
                Image(systemName: "globe")
                    .font(.system(size: 11)).foregroundStyle(Color.secondary)
                    .frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open claude.ai in this account's own browser profile")
        }
    }

    /// The last days of the account's sign-in. The button for a new one is above, in Terminal; the
    /// command is for a terminal of the user's own.
    private func signInNotice(_ signIn: AccountLimits.SignIn, _ words: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10))
            Text(words.prefix(1).uppercased() + words.dropFirst()).font(.system(size: 11, weight: .medium)).lineLimit(1)
            Spacer(minLength: 8)
            CopyButton(command: signIn.command, title: "Copy the command")
        }
        .foregroundStyle(Color.orange)
        .frame(height: 18)
    }

    /// "2 live": the sessions running as this account; it opens them in Projects.
    private func liveChip(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text("\(live) live")
                .font(.system(size: 10, weight: .semibold)).monospacedDigit()
                .foregroundStyle(NotchTheme.cream)
                .padding(.horizontal, 6).frame(height: 16)
                .background(Capsule().fill(NotchTheme.cream.opacity(0.14)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Show this account's sessions in Projects")
        .accessibilityLabel("\(live) live session\(live == 1 ? "" : "s"). Show them in Projects")
    }

    private var tag: String {
        PanelText.accountTag(plan: row.account.plan, tier: row.account.tier, snapshot: row.snapshot, status: row.status,
                             renewsAt: row.renewsAt, now: now)
    }
    private var tagColor: Color {
        switch row.status { case .ok: return .secondary; case .stale: return .secondary; case .error: return .orange }
    }

    /// A row whose snapshot is past `staleAfter` shows grey bars, the same signal the
    /// ears carry; the age itself is already in the tag. Asking the SNAPSHOT, not the
    /// status: `.error` outranks `.stale` in `LimitsStore.row(for:)`, so a failed fetch
    /// over a three-day-old capture used to paint it confident green.
    private var isStale: Bool { row.snapshot?.isStale(now: now) ?? true }

    private func bar(_ title: String, _ window: CapturedWindow?, stale: Bool? = nil) -> some View {
        let used = window?.usedPercentage ?? 0
        let stale = stale ?? isStale
        return HStack(spacing: 8) {
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule().fill(EarsView.color(for: EarReadout(usedPercentage: used, modelInitial: nil,
                                                                 severity: LimitsAggregate.severity(used), stale: stale)))
                        .frame(width: max(0, geo.size.width * used / 100))
                }
            }
            .frame(height: 6)
            Text(window.map { Formatting.percent($0.usedPercentage) } ?? "—")
                .font(.system(size: 11, weight: .medium)).monospacedDigit().frame(width: 36, alignment: .trailing)
            Text(window.map { Formatting.countdown($0.resetsAt, now: now) } ?? "not started")
                .font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 120, alignment: .leading).lineLimit(1)
        }
    }
}

/// Copies a command; a checkmark for a second says so.
private struct CopyButton: View {
    let command: String
    var title: String?
    @State private var copied = false

    var body: some View {
        Button {
            AddAccountFlow.copyToPasteboard(command)
            copied = true
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                copied = false
            }
        } label: {
            HStack(spacing: 2) {
                if let title { Text(copied ? "Copied" : title).font(.system(size: 10)).lineLimit(1) }
                Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 11)).frame(width: 18, height: 18)
            }
            .foregroundStyle(copied ? Color.green : Color.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Copy: \(command)")
    }
}
