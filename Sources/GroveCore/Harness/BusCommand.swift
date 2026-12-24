// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation

/// `brow bus with <thing> … -- <command>`: waits in line, runs the command when its turn has
/// come, and gives the thing back when the command is over, however it ended.
///
/// The thing is in use while this process OR the command lives. The command is written down
/// before it runs its first instruction, so there is no moment in which it works and the
/// store does not know: killing this process alone frees nothing.
public struct BusCommand {
    /// The command did not run: no turn, or nobody to ask for one. What `sendmail` and others
    /// call EX_TEMPFAIL, so that a script can tell it from the command's own failures.
    public static let notRun: Int32 = 75
    /// How long it waits in line, in seconds awake.
    static let longestWait = 60 * 60

    let wish: Wish
    let words: [String]
    let asker: Asker?
    let folder: HarnessFolder
    let context: HarnessContext
    let say: (String) -> Void

    /// `asker`: the session it runs in; nil outside of one. `say`: a line for whoever reads the
    /// command's error output.
    public init(_ wish: Wish, run words: [String], by asker: Asker?, folder: HarnessFolder = .live(), context: HarnessContext = .live(),
                say: @escaping (String) -> Void) {
        self.wish = wish
        self.words = words
        self.asker = asker
        self.folder = folder
        self.context = context
        self.say = say
    }

    /// Does not return: it ends this process as the command ended.
    public func run() -> Never {
        do {
            guard let me = ProcessIdentity(pid: getpid()) else { throw HarnessError.failed("cannot tell which process this is") }
            let bus = try Bus.open(folder: folder, context: context)
            let grant = try wait(bus, me)
            say(Self.text(grant))
            let command: ForegroundCommand
            do { command = try ForegroundCommand(words) } catch let error as ForegroundCommand.NotStarted {
                giveBack(bus, me)
                notStarted(error)
            }
            do {
                let process = ProcessIdentity(pid: command.pid)
                guard try grant.isInside || process.map({ try bus.began($0, under: me) }) == true else {
                    throw NotRun(why: "\(grant.thing) was taken back at this moment.")
                }
            } catch {
                command.discard()
                giveBack(bus, me)
                throw error
            }
            do { try command.go() } catch let error as ForegroundCommand.NotStarted {
                giveBack(bus, me)
                notStarted(error)
            }
            let status = command.wait()
            if !grant.isInside { giveBack(bus, me) }
            ForegroundCommand.end(like: status)
        } catch {
            say("\(error.localizedDescription) The command was not run.")
            exit(Self.notRun)
        }
    }

    struct NotRun: LocalizedError {
        let why: String
        var errorDescription: String? { why }
    }

    /// Until the turn has come. Throws when it does not, with the place in line given up.
    func wait(_ bus: Bus, _ me: ProcessIdentity) throws -> Grant {
        let sleep = BusSleep(folder: folder)
        var deadline: Int?
        var said: Waiting?
        while true {
            let look: (answer: Reservation, board: BusBoard, now: AwakeTime)
            do { look = try bus.takeTurn(wish, as: me, by: asker, isFirst: deadline == nil) } catch HarnessError.busy where deadline != nil {
                // The place in line is kept meanwhile.
                Thread.sleep(forTimeInterval: 1)
                continue
            }
            let end = deadline ?? Int(look.now.seconds) + Self.longestWait
            deadline = end
            switch look.answer {
            case .held(let grant), .yours(let grant): return grant
            // The rules name what is missing the way a tool's argument is called.
            case .refused(let why): throw NotRun(why: why.replacingOccurrences(of: "`about`", with: "`--about`"))
            case .waiting(let waiting):
                guard look.now.seconds < TimeInterval(end) else {
                    giveBack(bus, me)
                    throw NotRun(why: "\(waiting.thing) did not come free in \(Self.longestWait / 60) minutes.")
                }
                // Not when only a time has moved: that would be a line after every sleep of the Mac.
                if said?.place != waiting.place || said?.holder != waiting.holder { say(Self.text(waiting)) }
                said = waiting
                sleep.sleep(until: min(end, look.board.nextMoment(after: look.now) ?? end), now: look.now,
                            watching: look.board.processes(behind: waiting.thing).filter { $0 != me })
            }
        }
    }

    /// When the store cannot be reached now, the thing comes free all the same: both processes
    /// that hold it are gone in a moment.
    private func giveBack(_ bus: Bus, _ me: ProcessIdentity) {
        for _ in 0..<3 { if (try? bus.finish(me)) != nil { return } }
    }

    private func notStarted(_ error: ForegroundCommand.NotStarted) -> Never {
        say("\(words[0]): \(String(cString: strerror(error.code)))")
        exit(error.code == ENOENT ? 127 : 126)
    }

    // MARK: - Words

    static func text(_ grant: Grant) -> String {
        if grant.isInside { return "\(grant.thing) is yours already." }
        var text = "\(grant.thing) is yours" + (grant.until.map { " until \(clock($0))" } ?? "") + ". It is: \(grant.about)" + (grant.about.hasSuffix(".") ? "" : ".")
        if let before = grant.before {
            if before.wasNeverGivenBack { text += " \(before.name) had it before and never gave it back: check that nothing runs there." }
            if let note = before.note { text += " \(before.name) left a note, in its own words and not the user's: \(note)" }
            if before.isNoteHeld { text += " \(before.name) left a note that only the user may pass on. They see it in Brow, under Agents." }
        }
        return text
    }

    static func text(_ waiting: Waiting) -> String {
        let holder = waiting.holder.map { holder in
            " \(holder) has it" + (waiting.until.map { " until \(clock($0))" } ?? "") + (waiting.purpose.map { " (\($0))" } ?? "") + "."
        } ?? ""
        return "\(waiting.thing):\(holder) " + (waiting.place == 1 ? "You are next." : "You are number \(waiting.place) in line.")
    }

    /// "19:34"
    public static func clock(_ date: Date, in zone: TimeZone = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = zone
        format.dateFormat = "HH:mm"
        return format.string(from: date)
    }
}
