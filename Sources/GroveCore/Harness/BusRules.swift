// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// How sessions take turns with what they share. All the rules are here, and nothing here
/// looks at a clock, a process or a file: the board and the facts come in, the board goes out.
///
/// It is an agreement between sessions that want to keep it, not a lock on the server.
public enum BusRules {
    static let mostMinutes = 360
    /// How long a free thing is kept for the next in line. Half way it is told once more: the turn
    /// that was to take it may have failed.
    public static let offer = 10 * 60
    /// How long a session may be closed before its things go on to the next one.
    public static let grace = 5 * 60
    /// How long a move by Brow stops the clock, at most.
    static let longestMove = 10 * 60
    /// More time while others wait: once, and this much.
    public static let extraMinutes = 30
    /// This long before the end the session is told, when somebody waits; of a short turn, half way.
    static func warning(of minutes: Int) -> Int { min(10, minutes) * 30 }
    /// This much later than announced, one who waits is told to do something else.
    static let longWait = 30 * 60

    static let mostPurpose = 120
    static let mostAbout = 200
    static let mostNote = 500
}

extension BusBoard {
    // MARK: - What time and ended processes have decided

    /// Brings the board up to `facts`. Comes first in every change.
    mutating func settle(_ facts: BusFacts) {
        startAgain(facts)
        for id in Set((holds.values.map(\.session) + line.map(\.session)).compactMap { $0.map(current) }) { look(at: id, facts) }
        for thing in holds.keys.sorted() { settle(thing, facts) }
        line = line.compactMap { place in
            if let run = place.run { return facts.isRunning(run) ? place : nil }
            guard let id = place.session.map(current), members[id]?.movingSince == nil else { return place }
            var place = place
            if isOpen(id, facts) { place.closedSince = nil } else {
                let since = place.closedSince ?? facts.second
                guard facts.second - since < BusRules.grace else { return nil }
                place.closedSince = since
            }
            return place
        }
        for thing in Set(line.map(\.thing)) where holds[thing] == nil {
            // One that is closed or on a full account keeps its place for now, and those behind it go first.
            if let next = line.first(where: { $0.thing == thing && canBegin($0, facts) }) { offer(next, facts) }
        }
        settleMail(facts)
    }

    /// The Mac was started again: seconds of the last start mean nothing now, so every
    /// length counts from its beginning. Whose sessions do not come back is closed as usual.
    private mutating func startAgain(_ facts: BusFacts) {
        for (thing, var hold) in holds where hold.boot != facts.now.boot {
            hold.boot = facts.now.boot
            hold.since = facts.second
            hold.closedSince = nil
            if hold.ends != nil { hold.ends = facts.second(after: TimeInterval(hold.state == .offered ? BusRules.offer : hold.minutes * 60)) }
            holds[thing] = hold
        }
        for index in line.indices where line[index].boot != facts.now.boot {
            line[index].boot = facts.now.boot
            line[index].since = facts.second
            line[index].expected = nil
            line[index].closedSince = nil
        }
    }

    /// Finds the session's process again after `claude --resume`, and lets the clock go on
    /// when a move by Brow is over.
    private mutating func look(at id: String, _ facts: BusFacts) {
        var member = members[id] ?? Member(id: id)
        if !isOpen(id, facts), let process = facts.process(id) { member.process = process }
        if let since = member.movingSince {
            let stood = Int(facts.now.since(since))
            if since.boot != facts.now.boot || stood >= BusRules.longestMove || member.process.map(facts.isRunning) == true {
                for (thing, hold) in holds where isOwn(hold.session, id) && hold.run == nil && TimeInterval(hold.since) <= since.seconds {
                    holds[thing]?.ends = hold.ends.map { $0 + min(stood, BusRules.longestMove) }
                }
                member.movingSince = nil
            }
        }
        members[id] = member
    }

    private mutating func settle(_ thing: String, _ facts: BusFacts) {
        guard var hold = holds[thing] else { return }
        if let run = hold.run, !facts.isRunning(run) {
            hold.run = nil
            guard hold.isReserved else { return end(hold, hold.state == .offered ? .missed : .returned, facts) }
            holds[thing] = hold
        }
        // A command is never cut off: whoever comes next would find it still at work.
        if hold.state == .user || (hold.state == .held && hold.run != nil) { return }
        if hold.run == nil, let id = hold.session.map(current) {
            if members[id]?.movingSince != nil { return }
            hold.closedSince = isOpen(id, facts) ? nil : hold.closedSince ?? facts.second
            holds[thing] = hold
            if let since = hold.closedSince, !hold.keep, facts.second - since >= BusRules.grace { return end(hold, .closed, facts) }
            // Its account has run dry meanwhile: it could not begin, and would lose its place.
            if hold.state == .offered, !hold.purpose.isEmpty, isFull(id, facts) { return withdraw(hold, facts) }
        }
        if let ends = hold.ends, TimeInterval(ends) <= facts.now.seconds { end(hold, hold.state == .offered ? .missed : .ranOut, facts) }
    }

    private func isOpen(_ id: String, _ facts: BusFacts) -> Bool { members[id]?.process.map(facts.isRunning) ?? false }

    private func isThere(_ place: Place, _ facts: BusFacts) -> Bool {
        if let run = place.run { return facts.isRunning(run) }
        guard let id = place.session.map(current) else { return false }
        return isOpen(id, facts) || members[id]?.movingSince != nil
    }

    /// A turn would not fail at once. A command runs whatever its account has left.
    private func canBegin(_ place: Place, _ facts: BusFacts) -> Bool {
        isThere(place, facts) && (place.run != nil || !isFull(current(place.session!), facts))
    }

    private func isFull(_ id: String, _ facts: BusFacts) -> Bool { members[id].map(facts.isFull) ?? false }

    private mutating func offer(_ place: Place, _ facts: BusFacts) {
        line.removeAll { $0.n == place.n }
        holds[place.thing] = Hold(thing: place.thing, session: place.session, run: place.run.map { Run(brow: $0) }, isReserved: place.run == nil,
                                  state: .offered, purpose: place.purpose, minutes: place.minutes, keep: place.keep, boot: facts.now.boot,
                                  since: facts.second, ends: facts.second(after: TimeInterval(BusRules.offer)), sinceDate: facts.date)
    }

    private mutating func end(_ hold: Hold, _ how: Past.How, _ facts: BusFacts, note: String? = nil) {
        holds[hold.thing] = nil
        // Not taken up: that was no turn. Only a session can be told that it missed one.
        if hold.state == .user || (hold.state == .offered && (how != .missed || !hold.isReserved)) { return }
        let end = how == .ranOut ? hold.ends.map(facts.date(at:)) ?? facts.date : facts.date
        past.append(Past(thing: hold.thing, session: hold.session, purpose: hold.purpose, from: hold.sinceDate, to: min(end, facts.date), how: how,
                         note: note, command: hold.run?.command.flatMap { facts.isRunning($0) ? $0 : nil },
                         isTold: how == .returned || hold.session == nil))
    }

    // MARK: - What a session does

    /// The session wants the thing for itself, for as long as it says.
    mutating func reserve(_ asked: Wish, by id: String, _ facts: BusFacts) -> Reservation {
        let wish: Wish
        do { wish = try accept(asked) } catch { return .refused(error.why) }
        let thing = wish.thing
        if let hold = holds[thing], hold.state != .user, isOwn(hold.session, id) {
            if hold.state == .offered, hold.run == nil { return .held(take(hold, wish, facts, by: id)) }
            // What one of its commands has for itself is not the session's: it waits like any other.
            if hold.isReserved { return wish.extend ? extend(hold, by: wish.minutes, facts, by: id) : .yours(grant(hold, facts, for: id)) }
        }
        if wish.extend { return .refused("You do not have \(thing), so there is nothing to extend.") }
        if let index = line.firstIndex(where: { $0.thing == thing && $0.run == nil && isOwn($0.session, id) }) {
            (line[index].minutes, line[index].purpose, line[index].keep) = (wish.minutes, wish.purpose, wish.keep)
            guard holds[thing] == nil else { return .waiting(waiting(line[index], facts)) }
            // Passed over because its account is full. But it calls, so it can still work.
            offer(line[index], facts)
            return .held(take(holds[thing]!, wish, facts, by: id))
        }
        return lineUp(wish, session: id, run: nil, facts)
    }

    /// A command wants its turn. Asked again and again while it waits, and each time by the
    /// same process: the first call takes a place in line, the later ones find it.
    ///
    /// Two commands of one session take turns like strangers. Only what the session itself has
    /// reserved is shared with its commands, one at a time.
    mutating func takeTurn(_ asked: Wish, as brow: ProcessIdentity, session id: String?, _ facts: BusFacts) -> Reservation {
        let wish: Wish
        do { wish = try accept(asked) } catch { return .refused(error.why) }
        let thing = wish.thing
        if var hold = holds[thing] {
            if hold.run?.brow == brow { return .held(hold.state == .offered ? take(hold, wish, facts, by: id) : grant(hold, facts, for: id)) }
            if let run = hold.run, hold.state == .held, facts.isInside(brow, run) { return .held(grant(hold, facts, for: id, isInside: true)) }
            if hold.run == nil, hold.state != .user, isOwn(hold.session, id) {
                line.removeAll { $0.run == brow }
                hold.run = Run(brow: brow)
                if hold.state == .offered {
                    // It waited as a session and comes as a command: then it is the command's.
                    hold.isReserved = false
                    return .held(take(hold, wish, facts, by: id))
                }
                holds[thing] = hold
                return .held(grant(hold, facts, for: id))
            }
        }
        if let place = line.first(where: { $0.run == brow && $0.thing == thing }) { return .waiting(waiting(place, facts)) }
        return lineUp(wish, session: id, run: brow, facts)
    }

    /// The command of `brow` runs as `command` now. False when its turn is gone meanwhile.
    mutating func began(_ command: ProcessIdentity, under brow: ProcessIdentity) -> Bool {
        guard let hold = holds.values.first(where: { $0.run?.brow == brow && $0.state == .held }) else { return false }
        holds[hold.thing]?.run?.command = command
        return true
    }

    /// The command of `brow` is over, or it does not want to wait any more.
    mutating func finish(_ brow: ProcessIdentity, _ facts: BusFacts) {
        line.removeAll { $0.run == brow }
        for var hold in holds.values where hold.run?.brow == brow {
            hold.run = nil
            if hold.isReserved { holds[hold.thing] = hold } else { end(hold, .returned, facts) }
        }
        settle(facts)
    }

    /// The session gives `thing` back, or does not want to wait for it any more.
    mutating func release(_ thing: String, note: String? = nil, by id: String, _ facts: BusFacts) -> Release {
        let thing = BusName.of(thing) ?? thing
        // Behind a command of its own the session waits as well: then it is that place it means.
        let others = line.filter { !($0.thing == thing && $0.run == nil && isOwn($0.session, id)) }
        if let hold = holds[thing], hold.state != .user, isOwn(hold.session, id), hold.isReserved || others.count == line.count {
            guard hold.run == nil else {
                holds[thing]?.isReserved = false
                return .whenItsCommandEnds
            }
            end(hold, .returned, facts, note: clean(note, most: BusRules.mostNote))
            settle(facts)
            return .released(next: holder(of: thing))
        }
        defer { line = others }
        return others.count < line.count ? .leftTheLine : .notYours
    }

    // MARK: - What the user does

    /// The thing is as the user saw it when they decided. Without this a click a moment after a
    /// handover would throw out the session whose turn has just begun.
    func isStill(_ thing: String, _ seen: Seen) -> Bool {
        switch (seen, holds[thing]) {
        case (.free, nil): return true
        case (.turn(let session, let state, let since), let hold?):
            return hold.state == state && hold.session.map(current) == session.map(current) && (since == nil || since == hold.sinceDate)
        default: return false
        }
    }

    /// The thing is free, whoever had it, and goes to the next in line. A command that uses it
    /// is not ended. Nobody loses a turn that has not begun: see `skip`.
    mutating func takeBack(_ thing: String, _ facts: BusFacts) {
        guard let hold = holds[thing] else { return }
        if hold.state == .offered { return skip(hold, facts) }
        end(hold, .taken, facts)
        settle(facts)
    }

    /// The next one in line goes before the one who has not come. That one keeps its place
    /// behind it, and is offered the thing again. With nobody else there, nothing changes.
    private mutating func skip(_ hold: Hold, _ facts: BusFacts) {
        guard let next = line.first(where: { $0.thing == hold.thing && canBegin($0, facts) }) else { return }
        withdraw(hold, facts)
        offer(next, facts)
    }

    /// The user has other plans for a thing that was offered and not taken yet: whoever asked
    /// for it is first in line again. One that got it unasked has no place to go back to, and is told.
    private mutating func withdraw(_ hold: Hold, _ facts: BusFacts) {
        guard !hold.purpose.isEmpty else { return end(hold, .missed, facts) }
        holds[hold.thing] = nil
        line.insert(Place(n: front, thing: hold.thing, session: hold.session, run: hold.run?.brow, minutes: hold.minutes, purpose: hold.purpose,
                          keep: hold.keep, boot: facts.now.boot, since: facts.second), at: 0)
    }

    /// The number of a place before all others.
    private var front: Int { (line.map(\.n).min() ?? 1) - 1 }

    /// The user takes the thing from whoever has it or was offered it.
    private mutating func clear(_ thing: String, _ facts: BusFacts) {
        guard let hold = holds[thing] else { return }
        if hold.state == .offered { withdraw(hold, facts) } else { end(hold, .taken, facts) }
    }

    /// Offers the thing to `session` before everyone else. False when it is not open.
    mutating func give(_ thing: String, to session: String, _ facts: BusFacts) -> Bool {
        let id = current(session)
        guard things[thing] != nil else { return false }
        look(at: id, facts)
        guard isOpen(id, facts) else { return false }
        if let hold = holds[thing], hold.state != .user, isOwn(hold.session, id) { return true }
        clear(thing, facts)
        let place = line.first { $0.thing == thing && isOwn($0.session, id) && isThere($0, facts) }
        offer(place ?? Place(n: front, thing: thing, session: id, run: nil, minutes: BusRules.extraMinutes, purpose: "", keep: false,
                             boot: facts.now.boot, since: facts.second), facts)
        return true
    }

    /// The user keeps the thing, without an end. The line stays as it is.
    mutating func keepForUser(_ thing: String, _ facts: BusFacts) {
        guard things[thing] != nil, holds[thing]?.state != .user else { return }
        clear(thing, facts)
        holds[thing] = Hold(thing: thing, session: nil, run: nil, isReserved: true, state: .user, purpose: "", minutes: 0, keep: true,
                            boot: facts.now.boot, since: facts.second, ends: nil, sinceDate: facts.date)
    }

    // MARK: - What a session has to hear

    /// What `id` has not been told yet; from now on it has.
    mutating func takeNews(for id: String, _ facts: BusFacts) -> [BusNews] {
        var news: [BusNews] = []
        for index in past.indices where !past[index].isTold && isOwn(past[index].session, id) {
            past[index].isTold = true
            let (thing, how) = (past[index].thing, past[index].how)
            switch how {
            case .taken: news.append(.takenBack(thing: thing))
            case .missed: news.append(.missed(thing: thing))
            case .ranOut, .closed:
                let next = holds[thing].flatMap { isOwn($0.session, id) ? nil : holder(of: thing) }
                news.append(.ended(thing: thing, next: next))
            case .returned: break
            }
        }
        for (thing, hold) in holds.sorted(by: { $0.key < $1.key }) where hold.run == nil && isOwn(hold.session, id) {
            let isHalfWay = hold.state == .offered && facts.second >= hold.since + BusRules.offer / 2
            guard let ends = hold.ends, hold.told < (isHalfWay ? 2 : 1) else { continue }
            // The end is a whole second, up to one later than the length says.
            let minutes = max(1, Int(((TimeInterval(ends) - facts.now.seconds - 1) / 60).rounded(.up)))
            if hold.state == .offered { news.append(.yourTurn(thing: thing, minutes: minutes)) }
            else if ends - facts.second <= BusRules.warning(of: hold.minutes), line.contains(where: { $0.thing == thing }) { news.append(.endsSoon(thing: thing, minutes: minutes)) }
            else { continue }
            holds[thing]?.told = isHalfWay ? 2 : 1
        }
        for index in line.indices where line[index].run == nil && !line[index].isTold && isOwn(line[index].session, id)
            && facts.second >= (line[index].expected ?? line[index].since) + BusRules.longWait {
            line[index].isTold = true
            news.append(.waitsLong(thing: line[index].thing))
        }
        return news + takeMailNews(for: id, facts)
    }

    /// The next second awake at which the clock alone changes something; nil: never.
    func nextMoment(after now: AwakeTime) -> Int? {
        var moments: [Int] = []
        for hold in holds.values where hold.state != .user {
            if hold.state == .offered || hold.run == nil, let ends = hold.ends {
                moments += [ends, hold.state == .offered ? hold.since + BusRules.offer / 2 : ends - BusRules.warning(of: hold.minutes)]
            }
            if let closed = hold.closedSince { moments.append(closed + BusRules.grace) }
        }
        for place in line where place.run == nil {
            moments.append((place.expected ?? place.since) + BusRules.longWait)
            if let closed = place.closedSince { moments.append(closed + BusRules.grace) }
        }
        moments += mailMoments()
        moments += members.values.compactMap { $0.movingSince.map { Int($0.seconds) + BusRules.longestMove } }
        return moments.filter { TimeInterval($0) > now.seconds }.min()
    }

    // MARK: - Parts

    private struct Refusal: Error { let why: String }

    /// The wish in the words the bus keeps, and its thing made known; or why not.
    private mutating func accept(_ wish: Wish) throws(Refusal) -> Wish {
        guard let name = BusName.of(wish.thing) else { throw Refusal(why: "A thing needs a name of a-z, 0-9 and -, like test-phone.") }
        guard (1...BusRules.mostMinutes).contains(wish.minutes) else {
            throw Refusal(why: "Say how many minutes, 1 to \(BusRules.mostMinutes).")
        }
        guard let purpose = clean(wish.purpose, most: BusRules.mostPurpose) else {
            throw Refusal(why: wish.extend ? "Say what you need more time for." : "Say in a few words what you need \(name) for.")
        }
        if things[name] == nil {
            guard let about = clean(wish.about) else {
                let known = things.keys.sorted()
                throw Refusal(why: "Nobody has used “\(name)” so far. If it is new, say in `about` what it is and how it is shared, "
                    + "for example \"the test server, one deploy at a time\". "
                    + (known.isEmpty ? "No other things are known." : "Known: \(known.prefix(40).joined(separator: ", "))."))
            }
            // It is kept as long as the thing is known, and says to every session how it is shared:
            // half a rule is none.
            guard about.count <= BusRules.mostAbout else {
                throw Refusal(why: "`about` has \(about.count) characters, and at most \(BusRules.mostAbout) are kept. "
                    + "Say what it is and how it is shared, and name the file for the rest.")
            }
            things[name] = about
        }
        var wish = wish
        (wish.thing, wish.purpose) = (name, purpose)
        return wish
    }

    /// One line, without what nobody can see; nil when nothing is left.
    private func clean(_ text: String?, most: Int = .max) -> String? {
        guard let text else { return nil }
        let line = text.withoutHidden.split { $0.isNewline || $0 == "\t" }.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? nil : line.cut(to: most)
    }

    private mutating func lineUp(_ wish: Wish, session: String?, run: ProcessIdentity?, _ facts: BusFacts) -> Reservation {
        if holds[wish.thing] == nil {
            // Those in line, if any, cannot begin now: `settle` has offered it to everyone else.
            let hold = Hold(thing: wish.thing, session: session, run: run.map { Run(brow: $0) }, isReserved: run == nil, state: .held,
                            purpose: wish.purpose, minutes: wish.minutes, keep: wish.keep, boot: facts.now.boot, since: facts.second, ends: nil,
                            sinceDate: facts.date)
            return .held(take(hold, wish, facts, by: session))
        }
        if let circle = circle(wish.thing, session: session, run: run, facts) {
            return .refused("This would never end: who is ahead of you for \(wish.thing) waits for \(circle), which you have. "
                + "Give \(circle) back first, or do this later.")
        }
        let ahead = line(for: wish.thing)
        let place = Place(n: (line.map(\.n).max() ?? 0) + 1, thing: wish.thing, session: session, run: run, minutes: wish.minutes,
                          purpose: wish.purpose, keep: wish.keep, boot: facts.now.boot, since: facts.second,
                          expected: holds[wish.thing]?.ends.map { max($0, facts.second) + ahead.reduce(0) { $0 + $1.minutes * 60 } })
        line.append(place)
        return .waiting(waiting(place, facts))
    }

    /// The turn begins now, for as long as is asked now.
    private mutating func take(_ hold: Hold, _ wish: Wish, _ facts: BusFacts, by id: String?) -> Grant {
        var hold = hold
        (hold.state, hold.purpose, hold.minutes, hold.keep) = (.held, wish.purpose, wish.minutes, wish.keep)
        (hold.since, hold.sinceDate, hold.told) = (facts.second, facts.date, 0)
        hold.ends = facts.second(after: TimeInterval(wish.minutes * 60))
        holds[hold.thing] = hold
        return grant(hold, facts, for: id)
    }

    private mutating func extend(_ hold: Hold, by minutes: Int, _ facts: BusFacts, by id: String) -> Reservation {
        guard hold.state == .held, let ends = hold.ends else { return .yours(grant(hold, facts, for: id)) }
        var hold = hold
        if line.contains(where: { $0.thing == hold.thing }) {
            guard !hold.isExtended else {
                return .refused("Others wait for \(hold.thing), and you have had more time once. Finish, and release it.")
            }
            hold.isExtended = true
            hold.ends = ends + min(minutes, BusRules.extraMinutes) * 60
        } else {
            hold.ends = min(max(ends, facts.second) + minutes * 60, facts.second(after: TimeInterval(BusRules.mostMinutes * 60)))
        }
        hold.told = 0
        holds[hold.thing] = hold
        return .held(grant(hold, facts, for: id))
    }

    /// `id`: the session that hears it, nil at a terminal.
    private func grant(_ hold: Hold, _ facts: BusFacts, for id: String?, isInside: Bool = false) -> Grant {
        Grant(thing: hold.thing, about: things[hold.thing] ?? "", purpose: hold.purpose, since: hold.sinceDate,
                     until: hold.ends.map(facts.date(at:)), hasCommand: hold.run != nil, isInside: isInside, before: before(hold.thing, for: id, facts))
    }

    private func waiting(_ place: Place, _ facts: BusFacts) -> Waiting {
        let hold = holds[place.thing]
        return Waiting(thing: place.thing, about: things[place.thing] ?? "", place: line(for: place.thing).filter { $0.n <= place.n }.count,
                       holder: holder(of: place.thing), purpose: hold.flatMap { purpose($0, facts) },
                       until: hold?.ends.map(facts.date(at:)), expected: place.expected.map(facts.date(at:)))
    }

    // MARK: - Waiting in a circle

    /// Who keeps a thing from the ones behind: a session with what it has reserved, or a
    /// command, which gives back by itself when it ends.
    private enum Blocker: Hashable {
        case session(String)
        case run(ProcessIdentity)
    }

    /// The thing by which waiting for `thing` would go round in a circle: the caller has it, and
    /// someone ahead waits for it, directly or through others.
    private func circle(_ thing: String, session: String?, run: ProcessIdentity?, _ facts: BusFacts) -> String? {
        func isCaller(_ blocker: Blocker) -> Bool {
            switch blocker {
            case .session(let id): return id == session
            case .run(let other): return run.map { process in holds.values.contains { $0.run?.brow == other && facts.isInside(process, $0.run!) } } ?? false
            }
        }
        var seen: Set<Blocker> = []
        /// Those ahead of place `n` in the line for `other`, and who has it.
        func ahead(_ other: String, of n: Int) -> [Blocker] {
            var blockers: [Blocker] = []
            if let hold = holds[other] {
                if let run = hold.run { blockers.append(.run(run.brow)) }
                // What the caller's own session has reserved comes to its command as soon as it is not in use.
                if hold.isReserved, let id = hold.session.map(current), other != thing || id != session { blockers.append(.session(id)) }
            }
            return blockers + line.filter { $0.thing == other && $0.n < n }.compactMap { place in
                place.run.map(Blocker.run) ?? place.session.map { .session(current($0)) }
            }
        }
        func search(_ other: String, before n: Int) -> String? {
            for blocker in ahead(other, of: n) {
                if isCaller(blocker) { return other }
                guard seen.insert(blocker).inserted else { continue }
                for place in line {
                    let isItsPlace = switch blocker {
                    case .session(let id): isOwn(place.session, id)
                    case .run(let brow): place.run.map { process in
                        holds.values.contains { $0.run?.brow == brow && facts.isInside(process, $0.run!) } } ?? false
                    }
                    if isItsPlace, let found = search(place.thing, before: place.n) { return found }
                }
            }
            return nil
        }
        return search(thing, before: .max)
    }
}

/// What sessions and things are called: `a-z`, `0-9` and `-`, 24 characters. A name goes into
/// the text that wakes a session, so it can hold nothing that reads like a sentence.
public enum BusName {
    static let most = 24
    /// These mean somebody else, or sound like one whose word is an order.
    static let refused: Set<String> = ["me", "user", "the-user", "human", "owner", "system", "assistant", "brow", "claude", "claude-code", "anthropic"]

    /// `text` as a name; nil when nothing of it is left, or it is one of `refused`.
    public static func of(_ text: String?) -> String? {
        guard let text else { return nil }
        let latin = text.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false) ?? text
        let words = latin.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        var name = String(words.joined(separator: "-").prefix(most))
        while name.hasSuffix("-") { name.removeLast() }
        return name.isEmpty || refused.contains(name) ? nil : name
    }

    /// `name`, or `name-2`, `name-3` when others have it.
    static func free(_ name: String, among taken: Set<String>) -> String {
        guard taken.contains(name) else { return name }
        for number in 2... {
            let end = "-\(number)"
            let next = String(name.prefix(most - end.count)) + end
            if !taken.contains(next) { return next }
        }
        return name
    }
}

extension String {
    /// Itself, or its first words with … for the rest. A word that is longer than most is cut where it is.
    public func cut(to most: Int) -> String {
        guard count > most else { return self }
        let head = prefix(most - 1)
        let end = self[head.endIndex].isWhitespace ? head.endIndex : head.suffix(40).lastIndex(where: \.isWhitespace) ?? head.endIndex
        return head[..<end].trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
}
