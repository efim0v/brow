// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

// What the pet feels about the person and about Brow, beside its appetite: being rubbed with the
// pointer, a limit renewing, Brow having been closed for a day, a session that waits for an answer.
// The brain decides when (`PetBrain+Feelings`), the rig how it looks (`PetRigFeelings`).

/// A strong feeling, played as `PetBehaviour.feeling`.
public enum PetFeeling: Sendable, Hashable {
    /// The pointer strokes it back and forth. Open-ended: it lasts while the hand goes on.
    case rubbed(PetRubStage)
    /// The hand stopped after annoying it: it turns its back, peeks, huffs and forgives.
    case sulk
    /// A limit renewed.
    case renewal(PetRenewalShow)
    /// The last hour before a weekly reset: on its toes, counting down. `color` is the account's.
    case lookingForward(color: Int)
    /// Brow was closed for too long: tears. Open-ended: until it is noticed, or a few seconds pass.
    case missedYou
    /// The tears dry: it wipes its eyes and is glad.
    case relieved
    /// A session stopped on a question or a permission: it hops and waves.
    case needsYou
    /// A long task finished: it holds up a tick.
    case taskDone
    /// An account's limit is used up while others still work: cheeks full, a drop of sweat.
    case accountFull(color: Int)
}

/// How far being rubbed has gone.
public enum PetRubStage: Int, Sendable, Hashable, Comparable, CaseIterable {
    case ticklish, annoyed, furious

    public static func < (a: PetRubStage, b: PetRubStage) -> Bool { a.rawValue < b.rawValue }
}

/// One show for everything that renewed together.
public struct PetRenewalShow: Sendable, Hashable {
    /// The biggest limit among them: a weekly one gets the long show.
    public var kind: PetLimitKind
    /// The accounts' colours in the panel (their places in it), the biggest limits' first.
    public var colors: [Int]
}

/// Which limit a window belongs to, the smallest first.
public enum PetLimitKind: String, Codable, Sendable, Hashable, CaseIterable, Comparable {
    case fiveHour, weeklyModel, weekly

    private var size: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    public static func < (a: PetLimitKind, b: PetLimitKind) -> Bool { a.size < b.size }
}

extension PetTuning {
    /// Everything `PetFeeling` runs on. Seconds unless it says otherwise.
    public enum Feelings {
        // How long each plays.
        public static let sulk: TimeInterval = 3.6
        public static let renewalWeekly: TimeInterval = 4.1
        public static let renewal: TimeInterval = 2.5
        /// From the first leap's crouch to the second's landing.
        public static let leaps: Range<TimeInterval> = 0.4..<2.1
        public static let lookingForward: TimeInterval = 2.8
        public static let relieved: TimeInterval = 3.4
        public static let needsYou: TimeInterval = 2.6
        public static let taskDone: TimeInterval = 2.4
        public static let accountFull: TimeInterval = 2.8

        /// Between the end of one feeling and the start of a small one (all but rubbing, tears and
        /// renewals).
        public static let quiet: TimeInterval = 45
        /// At most one small feeling in this long, whichever it is: the pet beside the camera is not a
        /// ticker, and with a dozen sessions something asks or finishes every minute or two.
        public static let every: TimeInterval = 10 * 60
        /// What sessions keep asking for says less each time: after the first and the second show the
        /// same one waits this long, and so on at the last. Not asked for in `calm`, it is news again.
        public static let rarer: [TimeInterval] = [10 * 60, 30 * 60]
        public static let calm: TimeInterval = 30 * 60
        /// A small one that could not play for this long is about nothing any more.
        public static let wait: TimeInterval = 90
        /// A session has to wait this long before it says so: most prompts are answered at once.
        public static let needsYouAfter: TimeInterval = 3
        /// A task is long from here on.
        public static let longTask: TimeInterval = 5 * 60
        /// An account is full at the readout's `100%`.
        public static let full: Double = 99.5
    }

    /// Rubbing the pet with the pointer.
    public enum Rub {
        /// A stroke is this much of the body's width (or height) in one direction, over the pet.
        public static let strokeLength: Double = 0.42
        /// The hand has turned when it comes back this far, in points at scale 1: less is a tremor.
        public static let turn: Double = 1.5
        /// How far outside the body the pointer still strokes it, in points at scale 1.
        public static let reach: Double = 3
        /// Two strokes this close, one there and one back, are rubbing. One alone is passing by.
        public static let backWithin: TimeInterval = 0.9
        /// Two strokes closer than this are one, counted on both axes.
        public static let refractory: TimeInterval = 0.06
        /// Rubbed from this many counted strokes on, each an answer to the one before: a pointer that
        /// goes over the pet and comes back, or overshoots and returns, makes one.
        public static let fromStrokes = 2
        /// The hand has stopped this long after the last stroke.
        public static let stops: TimeInterval = 0.7
        /// Each stroke adds one; without strokes it cools at `cooling` a second. Ticklish at first,
        /// annoyed and furious from these: at five or six strokes a second about 1.2 s each.
        public static let annoyed: Double = 6
        public static let furious: Double = 12
        public static let maximum: Double = 18
        public static let cooling: Double = 0.45
    }

    /// The pointer on the pet in the closed strip, where a hover opens the panel.
    public enum Hand {
        /// The panel opens once the pointer has been still for this long, or has been there this long
        /// without a stroke.
        public static let rests: TimeInterval = 0.3
        public static let lingers: TimeInterval = 0.6
        /// This far beyond where it strokes the pet, in points at scale 1, the pointer has left: it opens
        /// the panel at once, as anywhere on the strip.
        public static let leaves: Double = 12
    }

    /// Limits that renew.
    public enum Renewal {
        /// The percent used from which a period's end is worth a show: an hour's window that was
        /// hardly touched renews nothing.
        public static let fiveHourFrom: Double = 20
        public static let weeklyFrom: Double = 5
        /// A window that lost its reset instant and shows less than this has not started: the one
        /// before it is over.
        public static let unstarted: Double = 1
        /// Limits renewing within this of the first are one show.
        public static let gather: TimeInterval = 2.5
        /// A 5-hour show at most this often: accounts used in turn renew in turn.
        public static let fiveHourEvery: TimeInterval = 30 * 60
        /// Slept through, a weekly renewal still gets its show within this of the reset, a 5-hour
        /// one until its new window is over.
        public static let weeklyWaits: TimeInterval = 24 * 3600
        public static let fiveHourWaits: TimeInterval = 5 * 3600
        /// How long the panel names the account.
        public static let line: TimeInterval = 2 * 3600
        /// Before a weekly reset of an account at least this used, the pet looks forward to it at
        /// these times.
        public static let lookForwardFrom: Double = 50
        public static let lookForwardAt: [TimeInterval] = [50 * 60, 25 * 60, 6 * 60]
        public static let lookForwardWait: TimeInterval = 5 * 60
    }

    /// Brow having been closed.
    public enum Missed {
        /// Closed from here on is too long: a whole day. A Mac shut down for the night, and even from
        /// an early evening to a late morning, is an ordinary day and stays under it; a day without
        /// Brow, or a weekend with the Mac off, does not. A shorter limit would make the pet cry every
        /// morning, and tears that come every morning mean nothing.
        public static let tooLong: TimeInterval = 24 * 3600
        /// Noticed (the pointer near, a click, the panel), the tears have still been seen this long.
        public static let atLeast: TimeInterval = 1.6
        /// Unnoticed, it calms down by itself.
        public static let atMost: TimeInterval = 7
    }
}

extension PetFeeling {
    /// nil for the open ones, as `PetBehaviour.duration`.
    var duration: TimeInterval? {
        typealias F = PetTuning.Feelings
        switch self {
        case .rubbed, .missedYou: return nil
        case .sulk: return F.sulk
        case .renewal(let show): return show.kind == .weekly ? F.renewalWeekly : F.renewal
        case .lookingForward: return F.lookingForward
        case .relieved: return F.relieved
        case .needsYou: return F.needsYou
        case .taskDone: return F.taskDone
        case .accountFull: return F.accountFull
        }
    }

    /// Actions, all of them; only a renewal's two leaps, rare as they are, are drawn as smoothly as a meal.
    func frameClass(elapsed: TimeInterval) -> PetFrameClass {
        if case .renewal = self, PetTuning.Feelings.leaps.contains(elapsed) { return .fast }
        return .action
    }

    /// What sessions ask for, over and over with many of them: it comes ever more rarely
    /// (`PetTuning.Feelings.rarer`). The others are rare by themselves.
    var isAboutSessions: Bool { self == .needsYou || self == .taskDone }

    /// Whether two feelings are the same one, whatever they carry.
    func isSameKind(as other: PetFeeling) -> Bool {
        switch (self, other) {
        case (.rubbed, .rubbed), (.sulk, .sulk), (.renewal, .renewal), (.lookingForward, .lookingForward),
             (.missedYou, .missedYou), (.relieved, .relieved), (.needsYou, .needsYou), (.taskDone, .taskDone),
             (.accountFull, .accountFull):
            return true
        default:
            return false
        }
    }
}
