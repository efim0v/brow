// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// A question as an agent hands it in.
public struct NewQuestion: Sendable, Equatable {
    /// What the agent does when nobody answers by a time.
    public struct Default: Sendable, Equatable {
        public var after: TimeInterval
        public var action: String
        /// The agent's word that the user can take it back afterwards. Without it there is no
        /// default: only the agent knows what its action does.
        public var canBeUndone: Bool
        public init(after: TimeInterval, action: String, canBeUndone: Bool) {
            self.after = after
            self.action = action
            self.canBeUndone = canBeUndone
        }
    }

    public var title: String
    public var why: String
    public var kind: Question.Kind
    public var parts: [Question.Part]
    public var topic: String?
    public var steps: [String]
    public var expect: String?
    public var build: String?
    public var link: String?
    public var holds: Bool
    public var minutes: Int?
    public var withoutAnswer: Default?

    public init(title: String, why: String, kind: Question.Kind = .choice, parts: [Question.Part] = [],
                topic: String? = nil, steps: [String] = [], expect: String? = nil, build: String? = nil,
                link: String? = nil, holds: Bool = false, minutes: Int? = nil, withoutAnswer: Default? = nil) {
        self.title = title
        self.why = why
        self.kind = kind
        self.parts = parts
        self.topic = topic
        self.steps = steps
        self.expect = expect
        self.build = build
        self.link = link
        self.holds = holds
        self.minutes = minutes
        self.withoutAnswer = withoutAnswer
    }

    public enum Limit {
        public static let atOnce = 5
        public static let open = 12
        public static let holding = 3
        /// Over all sessions: something has gone wrong long before that.
        public static let openInAll = 1_000
        public static let title = 120
        public static let why = 1_500
        public static let options = 8
        public static let parts = 12
        public static let option = 300
        public static let topic = 40
        /// Of a topic: project, direction and what is under them.
        public static let levels = 4
        public static let steps = 30
        public static let step = 600
        public static let progressItems = 100
        /// A quarter of an hour to a week.
        public static let defaultAfter: ClosedRange<TimeInterval> = 900...(7 * 86_400)
    }

    static func problem(ofTopic topic: String?) -> String? {
        let levels = Question.path(topic)
        guard levels.count > Limit.levels || levels.contains(where: { $0.count > Limit.topic }) else { return nil }
        return "`topic` is one text of at most \(Limit.topic) characters, or a list of up to \(Limit.levels) of them, from the project down."
    }

    /// What is wrong with it, in one sentence that says what to do; nil when nothing is.
    func problem() -> String? {
        let name = isBlank(title) ? "A question" : "“\(title.prefix(60))”"
        if isBlank(title) { return "A question needs a title: the question itself, in one line." }
        if title.count > Limit.title { return "\(name): the title has at most \(Limit.title) characters. Put the rest into `why`." }
        if isBlank(why) { return "\(name) has no `why`. Say what it depends on, so that the user can decide without looking it up." }
        if why.count > Limit.why { return "\(name): `why` has at most \(Limit.why) characters. Keep what the decision needs." }
        if let problem = Self.problem(ofTopic: topic) { return "\(name): \(problem)" }
        if let minutes, !(1...600).contains(minutes) { return "\(name): `minutes` is what it takes the user, 1 to 600." }
        if let build, build.count > Limit.topic { return "\(name): `build` has at most \(Limit.topic) characters." }
        if let expect, expect.count > Limit.why { return "\(name): `expect` has at most \(Limit.why) characters." }
        if let link {
            guard link.count <= 400, let url = URL(string: link), ["http", "https"].contains(url.scheme), url.host != nil else {
                return "\(name): `link` is one address that starts with http:// or https://."
            }
        }
        if steps.count > Limit.steps || steps.contains(where: { $0.count > Limit.step }) {
            return "\(name): at most \(Limit.steps) steps of \(Limit.step) characters."
        }
        switch kind {
        case .reading: return "\(name): `kind` is \"check\" or \"approval\", or left out for a choice."
        case .check:
            if steps.isEmpty { return "\(name): a check needs `steps`, what the user does with their hands." }
            if !parts.isEmpty { return "\(name): a check is answered with “works” or “doesn't work” and takes no options." }
        case .approval:
            if !parts.isEmpty { return "\(name): an approval is answered with yes or no and takes no options." }
        case .choice:
            if parts.isEmpty { return "\(name) needs `options`, `advice`, or both." }
            if parts.count > Limit.parts { return "\(name): at most \(Limit.parts) parts." }
            for (index, part) in parts.enumerated() {
                if parts.count > 1 {
                    if isBlank(part.title) { return "\(name): part \(index + 1) needs a title." }
                    if part.title!.count > Limit.option { return "\(name): the title of a part has at most \(Limit.option) characters." }
                }
                if part.options.isEmpty, part.adviceText == nil { return "\(name) needs `options`, `advice`, or both." }
                if part.options.count == 1 { return "\(name): one option is no choice. Name a second one, or give it as `advice`." }
                if part.options.count > Limit.options { return "\(name): at most \(Limit.options) options." }
                if part.options.contains(where: { isBlank($0.text) || $0.text.count > Limit.option }) {
                    return "\(name): an option has 1 to \(Limit.option) characters."
                }
                if part.advice != nil, part.adviceText == nil { return "\(name): `advice` names an option by its number, or is a text." }
                if (part.adviceText?.count ?? 0) > Limit.why { return "\(name): `advice` has at most \(Limit.why) characters." }
            }
        }
        guard let withoutAnswer else { return nil }
        if kind == .approval {
            return "\(name): an approval waits for the user's own yes. Leave out `without_answer`, and go on with something else."
        }
        if kind != .choice { return "\(name): only a choice can go on without an answer. Leave out `without_answer`." }
        if isBlank(withoutAnswer.action) || withoutAnswer.action.count > Limit.why {
            return "\(name): `without_answer.do` says what you will do: the number of an option, or a text."
        }
        if !Limit.defaultAfter.contains(withoutAnswer.after) { return "\(name): `without_answer.after_hours` is 0.25 to 168." }
        if !withoutAnswer.canBeUndone {
            return "\(name): only what the user can take back afterwards happens without an answer. If that is so, say `can_be_undone`: true. "
                + "If not, leave out `without_answer`, or ask it as an approval."
        }
        if NeedsAYes.isNamed(asked: [title] + parts.compactMap(\.title), rest: [why] + NeedsAYes.texts(of: parts), action: withoutAnswer.action) {
            return "\(name) is about publishing, paying or deleting, and that never happens without the user's yes. "
                + "Ask it as an approval, or leave out `without_answer`. If you would do none of that, say in `do` what you would do."
        }
        return nil
    }
}
