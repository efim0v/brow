// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// What the brain keeps for `PetFeeling`: the hand, the limits that renew, how long Brow was closed, and
/// the small feelings waiting for their turn.
struct PetFeelingState: Sendable {
    /// A small feeling that has not played yet.
    struct Pending: Sendable, Equatable {
        var feeling: PetFeeling
        var due: TimeInterval
        var until: TimeInterval
    }

    /// A renewal the panel still names, and when the pet heard of it.
    struct Line: Sendable, Equatable {
        var renewed: PetRenewals.Renewed
        var told: Date
    }

    var rub = PetRub()
    var renewals = PetRenewals()
    /// `PetTime.mono` from which the renewals not shown yet may be; nil with none.
    var renewalDue: TimeInterval?
    var lastFiveHourShow: TimeInterval?
    var lines: [Line] = []
    /// How long Brow was closed before this launch, while the pet has not shown it.
    var closedFor: TimeInterval?
    /// Seen while in tears.
    var noticedAt: TimeInterval?
    var pending: [Pending] = []
    /// When the last feeling or celebration ended, for the quiet after it.
    var lastEnd: TimeInterval?
    var played: [(feeling: PetFeeling, at: TimeInterval)] = []
    /// Up to when the moments of looking forward have been judged.
    var lookedForward: Date?
    var waitingSessions = 0
}

extension PetBrain {
    // MARK: What it hears

    /// The visible accounts' limits. What renewed since the last look is due a show; an account that has
    /// just been used up, a small feeling.
    mutating func take(_ windows: [PetLimitWindow], at t: PetTime) {
        let news = feelings.renewals.take(windows, now: t.wall)
        renewed(news.renewed, at: t)
        for color in news.filled { queue(.accountFull(color: color), at: t) }
    }

    mutating func renewed(_ all: [PetRenewals.Renewed], at t: PetTime) {
        guard !all.isEmpty else { return }
        feelings.renewals.untold += all
        feelings.lines += all.map { PetFeelingState.Line(renewed: $0, told: t.wall) }
        if feelings.renewalDue == nil { feelings.renewalDue = t.mono + PetTuning.Renewal.gather }
    }

    mutating func queue(_ feeling: PetFeeling, at t: PetTime, after delay: TimeInterval = 0) {
        guard showPet, !feelings.pending.contains(where: { $0.feeling.isSameKind(as: feeling) }) else { return }
        feelings.pending.append(PetFeelingState.Pending(feeling: feeling, due: t.mono + delay,
                                                        until: t.mono + delay + PetTuning.Feelings.wait))
    }

    /// How many sessions wait for the user. One more is news; none is the end of it.
    mutating func sessions(waiting: Int, at t: PetTime) {
        defer { feelings.waitingSessions = waiting }
        if waiting == 0 { feelings.pending.removeAll { $0.feeling == .needsYou } }
        if waiting > feelings.waitingSessions { queue(.needsYou, at: t, after: PetTuning.Feelings.needsYouAfter) }
    }

    /// The hand stroked the pet.
    mutating func stroke(at t: PetTime) {
        guard showPet, let current else { return }
        switch place(after: current.behaviour) {
        case .open where introDone:
            if current.behaviour == .feeling(.missedYou) { noticeTears(at: t) } else { feelings.rub.stroke(at: t.mono) }
        case .nap where current.behaviour != .fallAsleep:
            // Asleep it only opens one eye at whoever it is.
            guard lastBoop.map({ t.mono - $0 >= PetTuning.Boop.sleepyEye }) ?? true else { return }
            lastBoop = t.mono
            cue(.sleepyEye, at: t)
        default:
            return
        }
    }

    /// Whether this pointer is what the pet in tears has waited for.
    func comforts(distance: Double, at mono: TimeInterval) -> Bool {
        distance <= PetTuning.Pointer.notice && feelings.noticedAt == nil
            && timeline.segments.last(where: { $0.start <= mono })?.behaviour == .feeling(.missedYou)
    }

    mutating func noticeTears(at t: PetTime) {
        if feelings.noticedAt == nil { feelings.noticedAt = t.mono }
    }

    /// Off: nothing waits, and nothing of what happens meanwhile is shown later.
    mutating func forgetFeelings() {
        let renewals = feelings.renewals
        feelings = PetFeelingState()
        feelings.renewals = renewals
        feelings.renewals.untold = []
    }

    // MARK: The rules

    mutating func updateFeelings(at t: PetTime) {
        renewed(feelings.renewals.elapse(now: t.wall), at: t)
        feelings.renewals.forgetStale(now: t.wall)
        if let last = feelings.lastFiveHourShow, t.mono - last < PetTuning.Renewal.fiveHourEvery {
            feelings.renewals.untold.removeAll { $0.kind == .fiveHour }
        }
        if feelings.renewals.untold.isEmpty {
            feelings.renewalDue = nil
        } else if feelings.renewalDue == nil {
            // From `pet.json`: Brow quit before it could be shown.
            feelings.renewalDue = t.mono + PetTuning.Renewal.gather
        }
        feelings.lines.removeAll { t.wall.timeIntervalSince($0.told) >= PetTuning.Renewal.line }

        let looked = feelings.lookedForward ?? t.wall
        for moment in feelings.renewals.anticipations where moment.at > looked && moment.at <= t.wall {
            if t.wall.timeIntervalSince(moment.at) < PetTuning.Renewal.lookForwardWait {
                queue(.lookingForward(color: moment.color), at: t)
            }
        }
        feelings.lookedForward = t.wall

        // Resting, it has no feelings about any of it, and a pet found asleep after a long absence
        // sleeps on.
        if isResting {
            feelings.pending = []
            if audience { feelings.closedFor = nil }
        }
        feelings.pending.removeAll { $0.until <= t.mono }
        if let closed = feelings.closedFor, closed < PetTuning.Missed.tooLong || (accounts != nil && !introDone) {
            feelings.closedFor = nil
        }
    }

    var feels: Bool {
        guard audience, introDone else { return false }
        switch condition {
        case .awake, .unsure: return true
        default: return false
        }
    }

    // MARK: Deciding

    /// The hand comes before everything but a meal and the ways to and from rest: it is answered at once,
    /// also in the middle of a show. `hold`: the open feeling playing goes on.
    enum HandDecision { case start(PetBehaviour), hold, none }

    func hand(over behaviour: PetBehaviour, since start: TimeInterval, done: Bool, at t: PetTime) -> HandDecision {
        let rubbing = feelings.rub.isOn(at: t.mono)
        switch behaviour {
        case .feeling(.missedYou):
            guard feels else { return .none }
            return t.mono >= tearsEnd(since: start) - 1e-9 ? .start(.feeling(.relieved)) : .hold
        case .feeling(.rubbed(let stage)):
            guard feels else { return .none }
            guard rubbing else { return stage > .ticklish ? .start(.feeling(.sulk)) : .none }
            return feelings.rub.stage > stage ? .start(.feeling(.rubbed(feelings.rub.stage))) : .hold
        default:
            guard rubbing, feels, place(after: behaviour) == .open, done || yieldsToTheHand(behaviour) else { return .none }
            return .start(.feeling(.rubbed(feelings.rub.stage)))
        }
    }

    func yieldsToTheHand(_ behaviour: PetBehaviour) -> Bool {
        switch behaviour {
        case .idle, .settled, .unsureIdle, .eager, .perk, .satisfied, .celebrate, .freshWindow, .welcomeBack: return true
        case .feeling(let feeling): return feeling != .relieved
        default: return false
        }
    }

    func tearsEnd(since start: TimeInterval) -> TimeInterval {
        let atMost = start + PetTuning.Missed.atMost
        return feelings.noticedAt.map { min(atMost, max($0, start + PetTuning.Missed.atLeast)) } ?? atMost
    }

    var mournsNow: Bool { feelings.closedFor != nil && feels }

    /// The show for everything that has renewed and not been shown.
    func renewalShow(at t: PetTime) -> PetBehaviour? {
        guard feels, isAwake, let due = feelings.renewalDue, t.mono >= due - 1e-9 else { return nil }
        let shown = feelings.renewals.untold.sorted { $0.kind > $1.kind }
        guard let kind = shown.first?.kind else { return nil }
        var colors: [Int] = []
        for one in shown where !colors.contains(one.color) { colors.append(one.color) }
        return .feeling(.renewal(PetRenewalShow(kind: kind, colors: colors)))
    }

    /// When a waiting small feeling may play: not before the quiet after the last one is over.
    func opens(_ pending: PetFeelingState.Pending) -> TimeInterval {
        var at = pending.due
        if let end = feelings.lastEnd { at = max(at, end + PetTuning.Feelings.quiet) }
        if let last = feelings.played.last(where: { $0.feeling.isSameKind(as: pending.feeling) }) {
            at = max(at, last.at + PetTuning.Feelings.sameEvery)
        }
        return at
    }

    func smallFeeling(at t: PetTime) -> PetBehaviour? {
        guard feels, feelings.renewalDue == nil else { return nil }
        return feelings.pending.first { t.mono >= opens($0) - 1e-9 }.map { .feeling($0.feeling) }
    }

    /// The brain's deadlines from its feelings. At rest there is one: the next reset.
    func feelingWakeups(playing: PetSegment?, clock: TimeInterval) -> [TimeInterval] {
        var times: [TimeInterval] = []
        switch playing?.behaviour {
        case .feeling(.rubbed)?: if let end = feelings.rub.endsAt { times.append(end) }
        case .feeling(.missedYou)?: if let playing { times.append(tearsEnd(since: playing.start)) }
        default: break
        }
        if let due = feelings.renewalDue { times.append(due) }
        times += feelings.pending.map(opens)
        if let next = feelings.renewals.next(after: Date(timeIntervalSince1970: clock + offset)) { times.append(mono(next)) }
        return times
    }

    // MARK: Committing

    mutating func ended(_ behaviour: PetBehaviour, at t: PetTime) {
        switch behaviour {
        case .feeling, .celebrate: feelings.lastEnd = t.mono
        default: break
        }
    }

    mutating func started(_ feeling: PetFeeling, at t: PetTime) {
        feelings.played.removeAll { $0.feeling.isSameKind(as: feeling) }
        feelings.played.append((feeling, t.mono))
        feelings.pending.removeAll { $0.feeling.isSameKind(as: feeling) }
        switch feeling {
        case .renewal(let show):
            feelings.renewals.untold = []
            feelings.renewalDue = nil
            if show.kind == .fiveHour { feelings.lastFiveHourShow = t.mono }
            if show.kind == .weekly {
                // The good week that closed with it is in the same show.
                if pendingCelebrations.contains(where: { $0.celebration == .goodWeek }) { moments.lastGoodWeekCelebratedAt = t.wall }
                pendingCelebrations.removeAll { $0.celebration == .goodWeek }
            }
            returnPending = nil
        case .missedYou:
            feelings.closedFor = nil
            feelings.noticedAt = nil
            returnPending = nil
        default:
            break
        }
    }

    /// The panel's lines for the limits that renewed lately, the biggest and newest first: one line for
    /// all of a kind.
    var renewedLines: [PetMomentLine] {
        let byKind = Dictionary(grouping: feelings.lines, by: \.renewed.kind)
        return byKind.keys.sorted(by: >).compactMap { kind in
            guard let lines = byKind[kind], let newest = lines.max(by: { $0.told < $1.told })?.renewed else { return nil }
            let others = Set(lines.map(\.renewed.account)).count - 1
            return .renewed(account: newest.account, kind: kind, model: newest.model, others: others)
        }
    }
}
