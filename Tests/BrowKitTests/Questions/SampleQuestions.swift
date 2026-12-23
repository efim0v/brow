// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import SwiftUI
import XCTest
@testable import GroveAppKit
@testable import GroveCore
@testable import BrowKit

/// Invented questions of every kind, for the tests and renders of the question pages.
enum SampleQuestions {
    static let now = Date(timeIntervalSince1970: 1_766_388_720) // 22 Dec 2025, 07:32 UTC

    static func make(_ id: String, _ kind: Question.Kind, _ title: String, session: String? = "media",
                     options: [String] = [], advice: Question.Advice? = nil, _ change: (inout Question) -> Void = { _ in }) -> Question {
        let parts = kind == .choice ? [Question.Part(options: options.enumerated().map { .init(key: "\($0.offset + 1)", text: $0.element) },
                                                     advice: advice)] : []
        var question = Question(id: id, session: session, kind: kind, title: title, parts: parts, revision: "1")
        question.askedAt = now.addingTimeInterval(-5 * 3600)
        change(&question)
        return question
    }

    static let choice = make("q-lim2", "Keep the 25 MB limit, or raise it for video?",
                             options: ["Raise it to 200 MB, for video only", "Keep 25 MB and compress on the phone", "Raise it to 200 MB for everything"],
                             advice: .option("1")) {
        $0.why = "Phones record 4K now. A 20 second clip is about 90 MB, so most videos fail to upload."
        $0.holds = true
        $0.minutes = 1
    }

    static func make(_ id: String, _ title: String, session: String? = "media", options: [String] = [], advice: Question.Advice? = nil,
                     _ change: (inout Question) -> Void = { _ in }) -> Question {
        make(id, .choice, title, session: session, options: options, advice: advice, change)
    }

    /// As a connected tree has it: the recommendation in words, beside options with numbers.
    static let inWords = make("tree/map-licence", "Which map licence do we ship with?", session: "route",
                              options: ["The free one, with the credit", "The paid one", "Ask a lawyer first"],
                              advice: .text("The free one until the first thousand users, then option 2. The credit fits under the map, in the corner that is empty today.")) {
        $0.why = "The free one needs a visible credit on every map. The paid one costs $40 a month. " + String(repeating: "Both draw the same roads, and moving from one to the other later takes a day. ", count: 6)
        $0.silent = "the free one goes into the next build."
        $0.known = "Nobody has asked for satellite pictures so far."
        $0.links = [.init(name: "Licence text", url: "https://example.com/licence")]
    }

    static let parts = make("tree/release", "Four things before the release", session: "route") {
        $0.parts = [.init(title: "Name of the export file?", advice: .text("Route name and date")),
                    .init(title: "Smallest system version?", options: [.init(key: "1", text: "iOS 18"), .init(key: "2", text: "iOS 17")], advice: .option("1")),
                    .init(title: "Keep the old route list for a release?", advice: .text("No")),
                    .init(title: "First screen after an update?", advice: .text("The map, no tour"))]
        $0.why = "Each is small, and all four go into the same build."
    }

    static let check = make("q-swp4", .check, "Does the filter sheet close with one swipe?", session: "search") {
        $0.steps = ["Install build 101 on a phone", "Open Search and tap Filters", "Swipe down once from the title"]
        $0.expect = "The sheet follows the finger and is gone after one swipe."
        $0.build = "101"
    }

    static let approval = make("q-pub7", .approval, "Publish the search beta to 40 testers?", session: "search") {
        $0.why = "All tests pass. The testers get an email at once, it cannot be called back."
    }

    static let reading = make("tree/notes", .reading, "Read the text of the first page", session: "route") {
        $0.why = "Two paragraphs and a picture. It goes out with the next build."
        $0.links = [.init(name: "The page", url: "https://example.com/first-page")]
    }

    static let free = make("q-nam3", "What do we call the new list?", session: "search") {
        $0.why = "It shows what was looked at last. “Recent” is taken by the search."
    }

    static let withDefault = make("q-flt5", "Should filters stay when you leave the page?", session: "search",
                                  options: ["Yes, until the tab is closed", "No, start clean every time"], advice: .option("1")) {
        $0.why = "Shoppers often open a product and come back."
        $0.defaultAt = now.addingTimeInterval(6 * 3600)
        $0.defaultDo = "Yes, until the tab is closed"
    }
}

/// Pictures of the question pages, when `QUESTIONS_DIR` names a folder for them.
@MainActor
enum QuestionPictures {
    static func folder() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["QUESTIONS_DIR"], !path.isEmpty else {
            throw XCTSkip("set QUESTIONS_DIR to render the question pages")
        }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// `view` on the panel's black at the panel's width for a form, its real controls included.
    static func shoot(_ view: some View, width: CGFloat = PageWidth.form, height: CGFloat, to url: URL) throws {
        let page = view
            .frame(width: width, height: height, alignment: .top)
            .padding(14)
            .background(Color.black)
            .foregroundStyle(.white)
            .environment(\.groveAccent, NotchTheme.cream)
            .tint(NotchTheme.cream)
        try PanelPages.shoot(page, size: CGSize(width: width + 28, height: height + 28), to: url)
    }
}
