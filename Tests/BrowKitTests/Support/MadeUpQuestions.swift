// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
@testable import GroveCore
@testable import BrowKit

/// Invented questions of invented sessions, for the tests and the renders of the Questions
/// section and of the tree.
@MainActor
enum MadeUpQuestions {
    static let first = "q-video"

    /// What a morning finds: two sessions stand still, the rest can wait.
    static func model(now: Date = Date()) -> QuestionsModel {
        let model = QuestionsModel(clock: { now })
        model.show(reading(now: now))
        return model
    }

    static func reading(now: Date) -> QuestionsReading {
        func session(_ id: String, _ name: String, _ project: String, _ state: SessionState?, hours: Double, fullUntil: Date? = nil,
                     prompt: String? = nil, reply: String? = nil) -> SessionFacts {
            let since = now.addingTimeInterval(-hours * 3600)
            return SessionFacts(AskingSession(id: id, state: state, closedSince: state == .closed ? since : nil, fullUntil: fullUntil), name: name,
                                project: project, cwd: "/tmp/" + project, since: since, prompt: prompt, reply: reply)
        }
        let sessions = [
            session("s-promo", "media-upload", "acme-shop", .yourTurn, hours: 5, prompt: "accept multipart on /media and stream it to disk",
                    reply: "Done for photos. For video I need two decisions, I left them in Brow."),
            session("s-sync", "offline-sync", "field-notes", .yourTurn, hours: 3, fullUntil: now.addingTimeInterval(20 * 3600),
                    prompt: "resolve offline sync conflicts without losing edits", reply: "The merge is written. One rule is yours to choose, see Brow."),
            session("s-search", "search-filters", "acme-shop", .working, hours: 0.1),
            session("s-route", "route-import", "trail-guide", .closed, hours: 50),
            session("s-trail", "trail-guide", "trail-guide", .yourTurn, hours: 30),
        ]
        let terminal = session("s-ship", "checkout-redesign", "acme-shop", .needsPermission, hours: 0.05)
        var state = QuestionsState()
        state.asked = [
            question(first, "Keep the 25 MB limit, or raise it for video?", session: "s-promo", topic: "media-upload",
                     options: ["Raise it to 200 MB, for video only", "Keep 25 MB and compress on the phone", "Raise it to 200 MB for everything"]) {
                $0.why = "Phones record 4K now. A 20 second clip is about 90 MB, so most videos fail to upload."
                $0.holds = true
            },
            question("q-breaks", "What happens to an upload that breaks off?", session: "s-promo", topic: "media-upload",
                     options: ["It goes on where it stopped", "It starts again"]) { $0.holds = true },
            question("q-edits", "Two phones edit the same note offline. Which edit wins?", session: "s-sync", topic: "offline-sync",
                     options: ["Keep both as versions of the note", "The later edit wins, as today", "Ask the person each time"]) {
                $0.why = "Today the later one wins and the other text is lost without a word."
                $0.holds = true
            },
            question("q-filters", "Should filters stay when you leave the page?", session: "s-search", topic: "search", options: ["Yes, until the tab is closed", "No"]) { $0.holds = true },
            question("q-files", "Which files does the import take?", session: "s-route", topic: "route-import", options: ["GPX", "GPX and KML"]) { $0.minutes = 2 },
        ]
        for (index, check) in ["Does the filter sheet close with one swipe?", "Does the map open offline?"].enumerated() {
            var question = Question(id: "c-\(index)", session: "s-search", kind: .check, title: check, revision: "1")
            question.build = "101"
            question.steps = ["Install build 101 on a phone", "Open Search and tap Filters", "Swipe down once from the title"]
            state.asked.append(question)
        }
        let suggestions = [("Map", "Show heights in metres or feet?", "Metres, feet in Settings"), ("Map", "Colour of a saved route?", "Blue, 4 pt wide"),
                           ("Map", "Show paths that are closed in winter?", "Yes, dashed"), ("Map", "How far can you zoom out?", "One country"),
                           ("Map", "Turn the map with the phone?", "Off, a button turns it on"), ("Offline", "How many maps can be kept offline?", "Ten, then ask"),
                           ("Offline", "Download over mobile data?", "Only on Wi-Fi"), ("Offline", "How long is an old map kept?", "After 90 days without use"),
                           ("Offline", "Show the size before a download?", "Yes, in MB")]
        for (index, suggestion) in suggestions.enumerated() {
            state.asked.append(question("t-\(index)", suggestion.1, session: "s-trail", topic: suggestion.0, options: [suggestion.2, "Something other"]) {
                $0.why = index == 0 ? "The sample routes are all in metric countries." : ""
            })
        }
        state.asked.append(question("t-own", "Which map licence do we ship with?", session: "s-trail", topic: "Map", options: ["The free one", "The paid one"], advised: false))
        state.decided = [("d-1", "Order of the filters?", "Price first", "s-search", 4.4), ("d-2", "Where does the “saved” mark go?", "Next to the title", "s-sync", 5.8)].map {
            var closed = question($0.0, $0.1, session: $0.3, topic: "search", options: [$0.2, "Last"])
            closed.state = .answered
            let at = now.addingTimeInterval(-$0.4 * 3600)
            return DeliveredAnswer(question: closed, answer: Answer(question: $0.0, number: 1, reply: nil, words: [AnswerWords(question: nil, answer: $0.2, advised: true)],
                                                                    note: nil, by: .nobody, givenAt: at, releaseAt: at, sentAt: nil, knocks: 0, readAt: nil), corrects: false)
        }
        var reading = reading(state, sessions: sessions, inTerminal: [terminal], working: 2, now: now)
        // The tree has more in it than questions.
        reading.parts = MadeUpTree.parts()
        return reading
    }

    static func reading(_ state: QuestionsState, sessions: [SessionFacts], inTerminal: [SessionFacts] = [], working: Int = 0, now: Date) -> QuestionsReading {
        var reading = QuestionsReading()
        reading.state = state
        reading.facts = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
        reading.home = QuestionsHome.make(state, facts: reading.facts, inTerminal: inTerminal, working: working, now: now)
        reading.home.inWork = sessions.filter { $0.state == .working }
        reading.byID = Dictionary(uniqueKeysWithValues: state.open.map { ($0.id, $0) })
        reading.parts = QuestionTree.Parts(state, facts: reading.facts, around: QuestionSurroundings())
        return reading
    }

    static func question(_ id: String, _ title: String, session: String?, topic: String, options: [String], advised: Bool = true,
                         _ change: (inout Question) -> Void = { _ in }) -> Question {
        var question = Question(id: id, session: session, kind: .choice, title: title, revision: "1")
        question.topic = topic
        question.parts = [Question.Part(title: nil, options: options.enumerated().map { Question.Option(key: "\($0.offset + 1)", text: $0.element) },
                                        advice: advised ? .option("1") : nil)]
        change(&question)
        return question
    }
}
