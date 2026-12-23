// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
@testable import GroveCore

/// Invented work of invented sessions: about sixty nodes of every kind there is, for the
/// canvas's renders and tests, and trees of any size to measure with.
enum MadeUpTree {
    static let now = Date(timeIntervalSince1970: 1_790_000_000)

    static func tree() -> QuestionTree { QuestionTree(parts(), now: now) }

    static func parts() -> QuestionTree.Parts {
        QuestionTree.Parts(trees: [shop, notes], questions: guideQuestions, progress: guideProgress, sessions: sessions, projects: [
            .init(name: "acme-shop", folder: "/made-up/acme-shop"), .init(name: "field-notes", folder: "/made-up/field-notes"),
            .init(name: "trail-guide", folder: "/made-up/trail-guide"),
        ])
    }

    static let sessions: [QuestionTree.Session] = [
        .init(id: "s-checkout", name: "checkout-redesign", folder: "/made-up/acme-shop", state: .working, color: 0, doing: "Runs the tests of the address form"),
        .init(id: "s-media", name: "media-upload", folder: "/made-up/acme-shop", state: .yourTurn, color: 1, doing: "Waits for your answer"),
        .init(id: "s-sync", name: "offline-sync", folder: "/made-up/field-notes", state: .yourTurn, color: 2, fullUntil: now.addingTimeInterval(7_200)),
        .init(id: "s-search", name: "search-filters", folder: "/made-up/field-notes", state: .working, color: 3, doing: "Reads the index code"),
        .init(id: "s-maps", name: "offline-maps", folder: "/made-up/trail-guide", state: .asksYou, color: 0, doing: "Asks for a permission"),
        .init(id: "s-import", name: "route-import", folder: "/made-up/trail-guide", state: .closed, color: 0),
    ]

    // MARK: - Connected trees

    static let shop: WorkTree = {
        var tree = Growing(folder: "/made-up/acme-shop/artifacts/tree")
        tree.source("checkout", "Checkout", session: "s-checkout")
        tree.branch("checkout", "Checkout")
        tree.ask("Keep the old address format?", "checkout", options: ["Yes, for one more release", "No, change it now"], advice: "Yes, for one more release",
                 about: "Two partners still send the old one. Both said they need a month.", minutes: 2, holds: true, threads: ["r24"],
                 silent: "I keep it, and ask again before the release.", links: [("The two formats", "http://127.0.0.1:9/formats.html")])
        tree.ask("Free shipping from which sum?", "checkout", options: ["50", "80"], answered: true)
        tree.check("The basket keeps its items after a restart", "checkout", steps: ["Put two things into the basket", "Quit the app and open it again"],
                   expect: "Both are still there, with their numbers.", build: "214", minutes: 1, threads: ["r24"])
        tree.work("Validate the address while typing", "checkout", percent: 88, who: "form worker", threads: ["r24"])
        tree.todo("Remember the last address", "checkout")
        tree.leaf("Old error texts kept", "checkout", "task", "done", note: "All eleven, in three languages.")
        tree.branch("checkout/payment", "Payment")
        tree.ask("Which wallet comes first?", "checkout/payment", options: ["Apple Pay", "Both at once"], about: "Both share most of the code.", minutes: 1)
        tree.go("Switch the test shop to the new payment page?", "checkout/payment", about: "It can be switched back in a minute.")
        tree.work("Refund screen", "checkout/payment", percent: 35, due: "tonight")
        tree.todo("Receipts by mail", "checkout/payment")
        tree.leaf("Pay in three parts", "checkout/payment", "parked", "later", note: "After the summer.")
        tree.branch("checkout/payment/cards", "Cards")
        tree.work("Read a card with the camera", "checkout/payment/cards", percent: 10)
        tree.leaf("Store cards on our side", "checkout/payment/cards", "task", "drop", note: "Not needed with wallets.")
        tree.source("media", "Media upload", session: "s-media")
        tree.branch("media", "Media upload")
        tree.ask("Keep the 25 MB limit, or raise it for video?", "media",
                 options: ["Raise to 200 MB for video only", "Keep 25 MB, compress on the phone", "Raise it for everything"],
                 advice: "Raise to 200 MB for video only", about: "Phones now record 4K. A 20 s clip is about 90 MB.", minutes: 2, holds: true, threads: ["r24"])
        tree.several("Three small things about previews", "media", [("How long is a preview kept?", "A week"), ("May a preview be cropped?", nil),
                                                                    ("What stands in for a file that is gone?", "Its name on grey")], minutes: 3)
        tree.read("The upload protocol, two pages", "media", links: [
            ("Protocol", "http://127.0.0.1:9/protocol.html"), ("What other apps do, compared", "http://127.0.0.1:9/others.html"), ("Measured on three phones", "http://127.0.0.1:9/phones.html"),
            ("Errors and what the user sees", "http://127.0.0.1:9/errors.html"), ("Costs", "http://127.0.0.1:9/costs.html"),
        ], minutes: 6)
        tree.work("Upload in parts", "media", percent: 60, who: "upload worker")
        tree.work("Thumbnails made on the phone, for photos, videos and documents of every kind there is", "media", percent: 72)
        tree.leaf("Retry after a lost connection", "media", "task", "done")
        tree.threads = [.init(id: "r24", name: "Release 2.4")]
        tree.artifact("Checkout, the new look", ["checkout"])
        tree.artifact("Upload, measured", ["media", "checkout/payment"])
        var shop = tree.finished()
        shop.sources[0].build = .init(number: "214", mode: nil, when: nil)
        return shop
    }()

    static let notes: WorkTree = {
        var tree = Growing(folder: "/made-up/field-notes/tree")
        tree.source("sync", "Sync", session: "s-sync")
        tree.branch("sync", "Sync")
        tree.ask("Who wins when two devices changed one note?", "sync", options: ["The newer one, keep a copy", "Ask every time"],
                 advice: "The newer one, keep a copy", about: "It happens about once a week.", minutes: 2)
        tree.work("Queue without network", "sync", percent: 72)
        tree.check("A note written on a train arrives later", "sync", steps: ["Switch the network off", "Write a note", "Switch it on"],
                   expect: "It is on the other device within a minute.", build: "88", minutes: 4)
        tree.todo("Show what waits to be sent", "sync")
        tree.source("search", "Search", session: "s-search")
        tree.branch("search", "Search")
        tree.work("Filters", "search", percent: 45)
        tree.leaf("Index in the background", "search", "task", "done")
        tree.ask("Search in attachments too?", "search", options: ["Yes", "Later"], answered: true)
        tree.branch("search/words", "Words and their forms")
        tree.todo("Several languages in one note", "search/words")
        tree.todo("Misspelt words", "search/words")
        return tree.finished()
    }()

    // MARK: - Asked through Brow

    static let guideQuestions: [Question] = {
        func question(_ id: String, _ title: String, _ topic: String?, _ session: String, options: [String], advice: String? = nil, why: String? = nil,
                      holds: Bool = false, state: Question.State = .open, later: Bool = false) -> Question {
            var question = Question(id: id, session: session, kind: .choice, title: title, parts: [
                .init(options: options.enumerated().map { .init(key: "\($0.offset + 1)", text: $0.element) }, advice: advice.map { .option($0) }),
            ], revision: "1")
            question.topic = topic
            question.why = why
            question.holds = holds
            question.state = state
            question.laterUntil = later ? now.addingTimeInterval(86_400) : nil
            question.askedAt = now.addingTimeInterval(-3_600)
            return question
        }
        return [
            question("q-countries", "Which countries first?", "Maps", "s-maps", options: ["The Alps", "All of Europe"], advice: "1", why: "Europe is 14 GB.", holds: true),
            question("q-shading", "Hill shading at night too?", "Maps", "s-maps", options: ["Yes", "No"]),
            question("q-units", "Feet and miles as a setting?", "Maps", "s-maps", options: ["Yes", "Only by the phone's region"], later: true),
            question("q-photos", "Where do photos on a route go?", nil, "s-import", options: ["On the map", "In a list"], state: .answered),
        ]
    }()

    static let guideProgress: [HarnessStore.Progress] = {
        func piece(_ key: String, _ title: String, _ topic: String?, _ session: String, _ percent: Int?, done: Bool = false) -> HarnessStore.Progress {
            var piece = HarnessStore.Progress(key: key, title: title, topic: topic, percent: percent, done: done)
            piece.session = session
            piece.saidAt = now.addingTimeInterval(-600)
            return piece
        }
        return [
            piece("packs", "Offline packs", "Maps", "s-maps", 0), piece("shading", "Hill shading", "Maps", "s-maps", 20),
            piece("tiles", "Tiles from the new server", "Maps", "s-maps", 64), piece("gpx", "GPX files", nil, "s-import", 100, done: true),
            piece("route-photos", "Photos on the route", nil, "s-import", 20),
        ]
    }()

    // MARK: - Any size

    /// A tree of `leaves` leaves on about one branch for six of them, four levels deep.
    static func large(_ leaves: Int) -> QuestionTree {
        let words = ["Address", "Basket", "Preview", "Route", "Filter", "Queue", "Archive", "Label", "Camera", "Import", "Receipt", "Profile"]
        let verbs = ["keeps", "shows", "sends", "finds", "drops", "opens", "sorts", "saves"]
        var tree = Growing(folder: "/made-up/large/tree")
        for source in 0..<3 {
            let name = "part\(source)"
            tree.source(name, "Part \(source + 1)", session: sessions[source].id)
            tree.branch(name, "Part \(source + 1)")
            let own = leaves / 3 + (source < leaves % 3 ? 1 : 0)
            var paths = [name]
            for index in 0..<own {
                if index % 6 == 0 {
                    // Three deep, one after the other.
                    let above = paths.count > 1 && index % 24 != 0 ? paths.last! : name
                    let path = above.split(separator: "/").count < 4 ? above + "/b\(index)" : name + "/b\(index)"
                    tree.branch(path, "\(words[(index / 6) % words.count]) and \(words[(index / 6 + 5) % words.count].lowercased()) \(index / 6 + 1)")
                    paths.append(path)
                }
                let title = "\(words[(index * 7 + source) % words.count]) \(verbs[(index * 5) % verbs.count]) what was there before, case \(index + 1)"
                let path = paths.last!
                switch index % 5 {
                case 0: tree.ask(title, path, options: ["Yes", "No"], minutes: 1 + index % 4, holds: index % 40 == 0)
                case 1: tree.work(title, path, percent: (index * 13) % 100)
                case 2: tree.todo(title, path)
                case 3: tree.check(title, path, steps: ["Open it", "Look"], expect: "It is there.", build: "7", minutes: nil)
                default: tree.work(title, path, percent: (index * 29) % 100, threads: ["r24"])
                }
            }
        }
        return QuestionTree(.init(trees: [tree.finished()], sessions: sessions, projects: [.init(name: "large", folder: "/made-up/large")]), now: now)
    }

    /// Every branch of a tree, by its id: all unfolded.
    static func all(_ tree: QuestionTree) -> Set<String> { Set(tree.nodes.filter(\.isBranch).map(\.id)) }

    /// Writes a tree down the way a session's tool would publish it.
    private struct Growing {
        private var tree: WorkTree
        private var current = ""
        private var number = 0
        var threads: [WorkTree.Thread] = []

        init(folder: String) { tree = WorkTree(folder: folder) }

        func finished() -> WorkTree {
            var tree = tree
            tree.threads = threads
            return tree
        }

        mutating func source(_ name: String, _ title: String, session: String) {
            current = name
            tree.sources.append(.init(name: name, title: title, updated: "22 Dec 18:40", hash: name, session: session))
        }

        mutating func branch(_ path: String, _ name: String) { tree.branches.append(.init(path: path, name: name, source: current)) }

        mutating func artifact(_ name: String, _ branches: [String]) {
            tree.artifacts.append(.init(id: "a\(tree.artifacts.count)", name: name, url: "http://127.0.0.1:9/a\(tree.artifacts.count).html", branches: branches, source: current))
        }

        @discardableResult
        mutating func leaf(_ title: String, _ path: String, _ kind: String, _ state: String, percent: Int? = nil, who: String? = nil, due: String? = nil,
                           note: String? = nil, _ change: (inout WorkTree.Item) -> Void = { _ in }) -> WorkTree.Item {
            number += 1
            var item = WorkTree.Item(id: "\(current)-\(number)", source: current, branch: path, title: title, state: state, kind: kind, percent: percent,
                                     who: who, due: due, note: note)
            change(&item)
            tree.leaves.append(item)
            return item
        }

        mutating func work(_ title: String, _ path: String, percent: Int, who: String? = nil, due: String? = nil, threads: [String] = []) {
            leaf(title, path, "task", "work", percent: percent, who: who, due: due) { $0.threads = threads }
        }

        mutating func todo(_ title: String, _ path: String) { leaf(title, path, "task", "todo") }

        private mutating func asks(_ kind: Question.Kind, _ item: WorkTree.Item, parts: [Question.Part], answered: Bool = false) {
            var question = Question(id: WorkTree.idPrefix + item.id, origin: .tree(folder: tree.folder, source: current, leaf: item.id), kind: kind,
                                    title: item.title, parts: parts, revision: "1")
            question.session = tree.sources.last?.session
            question.why = item.about
            question.steps = item.steps
            question.expect = item.expect
            question.build = item.build
            question.links = item.links
            question.holds = item.holds
            question.minutes = item.minutes
            question.silent = item.silent
            question.state = answered ? .answered : .open
            tree.questions.append(question)
            if answered, let first = parts.first?.options.first { tree.answers[question.id] = LeafAnswer(reply: nil, words: [.init(question: nil, answer: first.text, advised: false)]) }
        }

        mutating func ask(_ title: String, _ path: String, options: [String], advice: String? = nil, about: String? = nil, minutes: Int? = nil, holds: Bool = false,
                          threads: [String] = [], silent: String? = nil, links: [(String, String)] = [], answered: Bool = false) {
            let item = leaf(title, path, "decide", "ask") {
                $0.asks = true; $0.about = about; $0.minutes = minutes; $0.holds = holds; $0.threads = threads; $0.silent = silent; $0.advice = advice
                $0.links = links.map { .init(name: $0.0, url: $0.1) }
            }
            asks(.choice, item, parts: [.init(options: options.enumerated().map { .init(key: "\($0.offset + 1)", text: $0.element) },
                                              advice: advice.flatMap { options.firstIndex(of: $0) }.map { .option("\($0 + 1)") })], answered: answered)
        }

        mutating func several(_ title: String, _ path: String, _ parts: [(String, String?)], minutes: Int) {
            let item = leaf(title, path, "decide", "ask") { $0.asks = true; $0.minutes = minutes; $0.asked = parts.map(\.0) }
            asks(.choice, item, parts: parts.map { .init(title: $0.0, advice: $0.1.map { .text($0) }) })
        }

        mutating func check(_ title: String, _ path: String, steps: [String], expect: String, build: String, minutes: Int?, threads: [String] = []) {
            let item = leaf(title, path, "phone", "ask") {
                $0.asks = true; $0.steps = steps; $0.expect = expect; $0.build = build; $0.minutes = minutes; $0.threads = threads
            }
            asks(.check, item, parts: [])
        }

        mutating func go(_ title: String, _ path: String, about: String) {
            let item = leaf(title, path, "go", "ask") { $0.asks = true; $0.about = about }
            asks(.approval, item, parts: [])
        }

        mutating func read(_ title: String, _ path: String, links: [(String, String)], minutes: Int) {
            let item = leaf(title, path, "read", "ask") { $0.asks = true; $0.minutes = minutes; $0.links = links.map { .init(name: $0.0, url: $0.1) } }
            asks(.reading, item, parts: [])
        }
    }
}
