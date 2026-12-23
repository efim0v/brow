// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import Combine
import UserNotifications

public enum NotificationAuthorization: Sendable, Equatable { case unknown, notDetermined, allowed, denied, unavailable }

/// What `LimitNotifier` needs from Notification Center. A protocol because the real
/// center cannot exist outside an app bundle: tests and `swift run` get a stand-in.
public protocol NotificationPosting: AnyObject {
    func authorization() async -> NotificationAuthorization
    /// Asks macOS for `[.alert, .sound]` and answers with the status that follows.
    func requestAuthorization() async -> NotificationAuthorization
    func post(_ notice: LimitNotice) async
    /// The reset notices of accounts; a session's own stay.
    func removePending()
    func removePending(ids: [String])
    /// Takes back notices that still stand in Notification Center.
    func removeDelivered(ids: [String])
}

/// A poster that says when the user has clicked a session's notice, or its button.
@MainActor
protocol NotificationAnswering: AnyObject {
    var onAnswer: ((_ notice: QueueNotice, _ isAction: Bool) -> Void)? { get set }
}

/// `UNUserNotificationCenter`. Local notifications only: nothing here talks to a server.
final class SystemNotifications: NSObject, NotificationPosting, NotificationAnswering, UNUserNotificationCenterDelegate {
    /// `UNUserNotificationCenter.current()` traps without an app bundle (`swift run`,
    /// `swift test`).
    static var isSupported: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app") }

    private let center = UNUserNotificationCenter.current()
    @MainActor var onAnswer: ((_ notice: QueueNotice, _ isAction: Bool) -> Void)? {
        didSet { deliverEarly() }
    }
    /// A click that started Brow comes before anyone listens.
    @MainActor private var early: (notice: QueueNotice, isAction: Bool)?
    /// A button's words belong to a category, and macOS takes them all at once.
    @MainActor private var categories: [String: UNNotificationCategory] = [:]
    private static let button = "move"

    override init() {
        super.init()
        center.delegate = self
    }

    func authorization() async -> NotificationAuthorization {
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .authorized, .provisional, .ephemeral: return .allowed
        @unknown default: return .denied
        }
    }

    func requestAuthorization() async -> NotificationAuthorization {
        do { _ = try await center.requestAuthorization(options: [.alert, .sound]) }
        catch { BrowLog.notify.error("authorization request failed: \(error.localizedDescription, privacy: .public)") }
        return await authorization()
    }

    func post(_ notice: LimitNotice) async {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.sound = notice.kind == .reset ? nil : .default
        if case .queue(let queue) = notice.kind {
            content.userInfo = ["session": queue.session, "account": queue.account, "credits": queue.onCredits]
            if let action = notice.action { content.categoryIdentifier = await category(for: action) }
        }
        // Scheduled with the system, so a reset notice is on time even if the Mac
        // sleeps through it or Brow has quit.
        let trigger = notice.deliverAt.map {
            UNTimeIntervalNotificationTrigger(timeInterval: max(1, $0.timeIntervalSinceNow), repeats: false)
        }
        do { try await center.add(UNNotificationRequest(identifier: notice.id, content: content, trigger: trigger)) }
        catch { BrowLog.notify.error("notification \(notice.id, privacy: .public) not added: \(error.localizedDescription, privacy: .public)") }
    }

    @MainActor private func category(for action: String) async -> String {
        await category("queue." + action, [UNNotificationAction(identifier: Self.button, title: action)])
    }

    @MainActor private func category(_ id: String, _ actions: [UNNotificationAction]) async -> String {
        if categories[id] == nil {
            // Those of an earlier launch as well: its notices are still in the list.
            for old in await center.notificationCategories() where categories[old.identifier] == nil { categories[old.identifier] = old }
            categories[id] = UNNotificationCategory(identifier: id, actions: actions, intentIdentifiers: [])
            center.setNotificationCategories(Set(categories.values))
        }
        return id
    }

    func removePending() {
        center.getPendingNotificationRequests { [center] requests in
            center.removePendingNotificationRequests(withIdentifiers: requests.map(\.identifier).filter { !$0.hasPrefix(QueueWatch.idPrefix) })
        }
    }

    func removePending(ids: [String]) { center.removePendingNotificationRequests(withIdentifiers: ids) }
    func removeDelivered(ids: [String]) { center.removeDeliveredNotifications(withIdentifiers: ids) }

    /// Brow is frontmost while Settings is open; without this a test notification
    /// sent from there would go straight to the list, unseen.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    /// Opens a question's card.
    var onOpen: ((String) -> Void)?

    /// What the user did with the notice of a held message.
    @MainActor var onHeldAnswer: ((_ message: String, _ answer: HeldAnswer) -> Void)? {
        didSet { deliverEarlyHeld() }
    }
    @MainActor private var earlyHeld: (message: String, answer: HeldAnswer)?
    /// The messages, and the sessions, that still wait: macOS may ask the user for permission in between.
    @MainActor private var heldNow: Set<String> = []
    @MainActor private var standingNow: Set<String> = []
    private static let held = "held"

    /// A click on a question's notice opens its card. One on a session's notice opens its page,
    /// and the notice's button moves the session. A click on a limit's does nothing special.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let request = response.notification.request, info = request.content.userInfo
        if let message = info["message"] as? String {
            let isClick = response.actionIdentifier == UNNotificationDefaultActionIdentifier
            if let answer = isClick ? .open : HeldAnswer(rawValue: response.actionIdentifier) {
                Task { @MainActor in
                    earlyHeld = (message, answer)
                    deliverEarlyHeld()
                }
            }
        } else if request.identifier.hasPrefix(StandstillNotice.prefix) {
            if response.actionIdentifier == UNNotificationDefaultActionIdentifier, let question = info["question"] as? String {
                DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.onOpen?(question) } }
            }
        } else if let session = info["session"] as? String, let account = info["account"] as? String,
                  response.actionIdentifier != UNNotificationDismissActionIdentifier {
            let isAction = response.actionIdentifier == Self.button
            let notice = QueueNotice(session: session, account: account, onCredits: info["credits"] as? Bool ?? false)
            Task { @MainActor in
                early = (notice, isAction)
                deliverEarly()
            }
        }
        completionHandler()
    }

    @MainActor private func deliverEarly() {
        guard let onAnswer, let early else { return }
        self.early = nil
        onAnswer(early.notice, early.isAction)
    }

    @MainActor private func deliverEarlyHeld() {
        guard let onHeldAnswer, let earlyHeld else { return }
        self.earlyHeld = nil
        onHeldAnswer(earlyHeld.message, earlyHeld.answer)
    }
}

/// The questions' notices, through the same center: it has one delegate.
extension SystemNotifications: QuestionNoticePosting {
    func post(_ notice: StandstillNotice) {
        standingNow.insert(notice.session)
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.userInfo = ["question": notice.first]
        content.threadIdentifier = "questions"
        Task {
            guard await mayPost(), standingNow.contains(notice.session) else { return }
            do { try await center.add(UNNotificationRequest(identifier: notice.id, content: content, trigger: nil)) }
            catch { BrowLog.notify.error("a question's notice was not added: \(error.localizedDescription, privacy: .public)") }
        }
    }

    /// Asked the first time there is something to say, not before.
    private func mayPost() async -> Bool {
        let status = await authorization()
        return status == .notDetermined ? await requestAuthorization() == .allowed : status == .allowed
    }

    func keepStanding(_ sessions: Set<String>) {
        standingNow.formIntersection(sessions)
        center.getDeliveredNotifications { @Sendable [center] notices in
            let gone = notices.map(\.request.identifier).filter { $0.hasPrefix(StandstillNotice.prefix) && !sessions.contains(String($0.dropFirst(StandstillNotice.prefix.count))) }
            center.removeDeliveredNotifications(withIdentifiers: gone)
        }
    }
}

extension SystemNotifications: HeldNoticePosting {
    func post(_ notice: HeldNotice) {
        heldNow.insert(notice.message)
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.userInfo = ["message": notice.message]
        content.threadIdentifier = "messages"
        Task {
            guard await mayPost() else { return }
            if !notice.answers.isEmpty {
                content.categoryIdentifier = await category(Self.held, notice.answers.map { .init(identifier: $0.rawValue, title: $0.title) })
            }
            guard heldNow.contains(notice.message) else { return }
            do { try await center.add(UNNotificationRequest(identifier: notice.id, content: content, trigger: nil)) }
            catch { BrowLog.notify.error("a held message's notice was not added: \(error.localizedDescription, privacy: .public)") }
        }
    }

    func keepHeld(_ messages: Set<String>) {
        heldNow.formIntersection(messages)
        center.getDeliveredNotifications { @Sendable [center] notices in
            let gone = notices.map(\.request).filter { ($0.content.userInfo["message"] as? String).map { !messages.contains($0) } ?? false }
            center.removeDeliveredNotifications(withIdentifiers: gone.map(\.identifier))
        }
    }
}

/// A bare executable has no Notification Center. Says so once and posts nothing.
final class UnavailableNotifications: NotificationPosting {
    private static let report = OneShot()

    fileprivate func log() {
        if Self.report.fire() { BrowLog.notify.error("no app bundle; notifications cannot be posted") }
    }

    func authorization() async -> NotificationAuthorization { log(); return .unavailable }
    func requestAuthorization() async -> NotificationAuthorization { log(); return .unavailable }
    func post(_ notice: LimitNotice) async { log() }
    func removePending() {}
    func removePending(ids: [String]) {}
    func removeDelivered(ids: [String]) {}

    var onOpen: ((String) -> Void)?
    var onHeldAnswer: ((_ message: String, _ answer: HeldAnswer) -> Void)?
}

extension UnavailableNotifications: QuestionNoticePosting {
    func post(_ notice: StandstillNotice) { log() }
    func keepStanding(_ sessions: Set<String>) {}
}

extension UnavailableNotifications: HeldNoticePosting {
    func post(_ notice: HeldNotice) { log() }
    func keepHeld(_ messages: Set<String>) {}
}

/// Watches the store, runs `LimitWarnings` over every change and hands what it finds
/// to Notification Center — only once macOS allows it, and asking only once the user
/// has turned warnings on.
@MainActor
public final class LimitNotifier: ObservableObject {
    @Published public private(set) var authorization: NotificationAuthorization = .unknown

    private let poster: NotificationPosting
    private let now: () -> Date
    private var warnings = LimitWarnings()
    /// Reset notices handed to macOS and not due yet, by id. Hidden accounts never
    /// notify, so the ones for an account that leaves the panel are taken back.
    private var pendingResets: [String: LimitNotice] = [:]
    /// The last settings seen, for the on/off edges in `settingsChanged`.
    private var settings: BrowSettings?
    private var cancellables: Set<AnyCancellable> = []
    private var activeObserver: (any NSObjectProtocol)?
    /// Posts and removals, one after another in the order they were decided: a reset
    /// notice still being added must not land after the removal that was meant for it.
    private(set) var delivery: Task<Void, Never>?
    /// The permission request in flight, if any.
    private(set) var permissionRequest: Task<Void, Never>?

    init(poster: NotificationPosting, now: @escaping () -> Date = { Date() }) {
        self.poster = poster
        self.now = now
    }

    func start(store: LimitsStore) {
        settings = store.settings
        // `objectWillChange` fires BEFORE the values change: read them a turn later,
        // as the panel does.
        store.objectWillChange.sink { [weak self, weak store] _ in
            Task { @MainActor in
                guard let self, let store else { return }
                self.evaluate(rows: store.rows, settings: store.settings)
            }
        }.store(in: &cancellables)
        // `@Published` fires in `willSet`: the new value is the argument.
        store.$settings.sink { [weak self] in self?.settingsChanged(to: $0) }.store(in: &cancellables)
        // Picks up a change made in System Settings, which Brow is not told about.
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in await self?.refreshAuthorization() }
            }
        permissionRequest = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.refreshAuthorization()
            // Warnings already on: the user opted in before, so the question is theirs.
            if self.settings?.notifyLimits == true, self.authorization == .notDetermined {
                await self.requestPermission()
            }
        }
        evaluate(rows: store.rows, settings: store.settings)
    }

    func stop() {
        cancellables.removeAll()
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver); self.activeObserver = nil }
    }

    func refreshAuthorization() async {
        authorization = await poster.authorization()
    }

    func requestPermission() async {
        authorization = await poster.requestAuthorization()
    }

    func sendTest() {
        let levels = LimitWarnings.sanitized(settings?.notifyThresholds ?? LimitWarnings.defaultLevels)
        let notice = LimitNotice(id: "test", kind: .test, title: "Brow",
                                 body: NoticeText.testBody(levels: levels), deliverAt: nil)
        enqueue { [poster] in await poster.post(notice) }
    }

    /// Runs even while notifications are denied, so the baselines stay what they would
    /// have been; only the posting waits for `.allowed`.
    ///
    /// The status is asked again, not read from `authorization`: a change made in System
    /// Settings is announced to nobody, Brow (an accessory app behind a non-activating
    /// panel) may not become active again for days, and at launch the first read may
    /// not have come back yet.
    func evaluate(rows: [AccountRow], settings: BrowSettings) {
        let now = self.now()
        let found = warnings.evaluate(rows: rows, settings: settings, now: now)
        // What each account on the panel is called now, by its reset ids' prefix (`LimitNotice.id`).
        let titles = rows.enumerated().map { index, row in
            (prefix: "reset.\(row.id).", title: LimitWarnings.title(for: row, index: index, settings: settings))
        }
        func title(of id: String) -> String? { titles.first { id.hasPrefix($0.prefix) }?.title }
        pendingResets = pendingResets.filter { ($0.value.deliverAt ?? .distantPast) > now }
        let gone = pendingResets.keys.filter { title(of: $0) == nil }.sorted()
        if !gone.isEmpty {
            for id in gone { pendingResets[id] = nil }
            enqueue { [poster] in poster.removePending(ids: gone) }
        }
        // A rename, or an account hidden or added above it, moves what the panel calls
        // an account ("Account 2" becomes "Account 1"): a reset notice still waiting is
        // handed over again under the new title. Same id, so macOS replaces the request.
        let fresh = Set(found.map(\.id))
        let retitled = pendingResets.values.compactMap { notice -> LimitNotice? in
            guard !fresh.contains(notice.id), let current = title(of: notice.id), current != notice.title
            else { return nil }
            return LimitNotice(id: notice.id, kind: notice.kind, title: current, body: notice.body,
                               deliverAt: notice.deliverAt)
        }.sorted { $0.id < $1.id }
        let notices = retitled + found
        for notice in notices where notice.kind == .reset { pendingResets[notice.id] = notice }
        guard !notices.isEmpty else { return }
        enqueue { [weak self, poster] in
            let status = await poster.authorization()
            if let self, self.authorization != status { self.authorization = status }
            guard status == .allowed else {
                BrowLog.notify.info("\(notices.count) notice(s) not posted: notifications are not allowed")
                return
            }
            for notice in notices { await poster.post(notice) }
        }
    }

    func settingsChanged(to new: BrowSettings) {
        let old = settings ?? new
        settings = new
        if new.notifyLimits && !old.notifyLimits {
            permissionRequest = Task { @MainActor [weak self] in
                guard let self else { return }
                if self.authorization == .unknown { await self.refreshAuthorization() }
                if self.authorization == .notDetermined { await self.requestPermission() }
            }
        }
        if (old.notifyLimits && !new.notifyLimits) || (old.notifyResets && !new.notifyResets) {
            pendingResets.removeAll()
            enqueue { [poster] in poster.removePending() }
        }
    }

    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = delivery
        delivery = Task { @MainActor in
            await previous?.value
            await work()
        }
    }
}
