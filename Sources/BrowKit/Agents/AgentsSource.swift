// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// The bus between sessions, as the Agents section uses it. Every call may wait for another
/// process for seconds, so none is made on the main thread (`AgentsWorker`).
///
/// An action that throws was not done. Its error says why in one sentence
/// (`LocalizedError.errorDescription`).
public protocol AgentsSource: Sendable {
    func read() throws -> AgentsReading
    /// Calls back, on any thread, whenever the bus may have changed, as long as what it returns lives.
    func watch(_ onChange: @escaping @Sendable () -> Void) -> AnyObject?

    /// Lets a held message go on to its receiver, or deletes it.
    func deliver(_ message: String) throws
    func drop(_ message: String) throws

    // `hold` is what the user saw at the click, nil a free thing. When another turn has begun by
    // the time the bus is asked, these throw: what was meant for one session never hits the next.

    /// Takes a thing from whoever has it, the user too; the next in line gets it.
    func takeBack(_ thing: String, from hold: SharedThing.Hold) throws
    /// Offers a thing to a session before everyone else. Throws when that session is not open.
    func give(_ thing: String, from hold: SharedThing.Hold?, to session: String) throws
    /// Nobody gets the thing until `takeBack`.
    func keepForUser(_ thing: String, from hold: SharedThing.Hold?) throws
    /// Forgets a thing nobody has or waits for, and what was said about it.
    func forget(_ thing: String) throws
}

extension AgentsSource {
    func perform(_ change: AgentsChange) throws {
        switch change {
        case .deliver(let message): try deliver(message.id)
        case .drop(let message): try drop(message.id)
        case .free(let name, let hold): try takeBack(name, from: hold)
        case .give(let name, let hold, let session): try give(name, from: hold, to: session.id)
        case .keep(let name, let hold): try keepForUser(name, from: hold)
        case .forget(let name): try forget(name)
        }
    }
}

/// The one thread that asks the bus. What it read arrives on the main thread as one value.
final class AgentsWorker: @unchecked Sendable {
    /// What one look brought: the reading, or why there is none; and why the action before it was refused.
    struct Look: Sendable {
        var reading: AgentsReading?
        var problem: String?
        var refusal: String?
    }

    private let queue = DispatchQueue(label: "dev.artemefimov.brow.agents", qos: .userInitiated)
    private let source: AgentsSource
    // The rest is touched on `queue` only.
    private var watching: AnyObject?
    private var pace = Pace.atOnce
    private var isDue = false

    /// A burst of changes is one look, so long after the first of them.
    enum Pace: TimeInterval {
        case atOnce = 0.1
        /// While nobody looks at it, and only what waits for the user is told.
        case soon = 1
    }

    init(source: AgentsSource) { self.source = source }

    /// Looks, after `change` if there is one.
    func look(after change: AgentsChange? = nil, _ done: @escaping @MainActor @Sendable (Look) -> Void) {
        queue.async { [self] in
            var refusal: String?
            if let change { do { try source.perform(change) } catch { refusal = error.localizedDescription } }
            var look = Look(refusal: refusal)
            do { look.reading = try source.read() } catch { look.problem = error.localizedDescription }
            let result = look
            DispatchQueue.main.async { MainActor.assumeIsolated { done(result) } }
        }
    }

    /// nil: stop watching. While it watches already, only the pace is another one.
    func watch(_ pace: Pace?, _ onChange: @escaping @MainActor @Sendable () -> Void) {
        queue.async { [self] in
            guard let pace else {
                watching = nil
                return
            }
            self.pace = pace
            guard watching == nil else { return }
            watching = source.watch { [weak self] in
                self?.queue.async {
                    guard let self, !self.isDue else { return }
                    self.isDue = true
                    self.queue.asyncAfter(deadline: .now() + self.pace.rawValue) {
                        self.isDue = false
                        guard self.watching != nil else { return }
                        DispatchQueue.main.async { MainActor.assumeIsolated { onChange() } }
                    }
                }
            }
        }
    }
}
