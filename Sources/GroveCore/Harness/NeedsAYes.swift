// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// Publishing, paying and deleting, in the words people use for them. Nothing of the kind is done
/// without an answer, whatever kind of question its agent made of it.
///
/// What counts is what would be done: the words of the action and the question it answers. The
/// explanation is no order ("nothing is deployed before you have seen it"). It counts, with the
/// options, only where the action says nothing by itself: "go on".
///
/// It is a net under two rules, not a rule: those are `kind: approval`, and `can_be_undone` for
/// a default. In doubt it catches too much, because the price of a wrong catch is one question
/// that waits.
enum NeedsAYes {
    // Beginnings of words; with a bar at the end, the whole word. In English, German and Russian:
    // questions are asked in the user's language.

    /// Publishing, which is to other people or to a place others use, and paying.
    private static let outward = [
        "publish", "unpublish", "deploy", "redeploy", "releas", "rollout", "roll out", "push to", "force-push", "force push", "go live", "ship it",
        "submit", "send|", "sending", "merg", "announce", "tweet", "testflight", "app store", "to production", "to prod|",
        "veröffentlich", "publizier", "ausroll", "ausgeroll", "auszuroll", "ausliefer", "ausgeliefer", "auszuliefer", "einspiel", "eingespiel", "einzuspiel",
        "hochlad", "hochgelad", "hochzulad", "verschick", "versend", "versand|", "abschick", "abgeschick", "abzuschick", "absend", "schicke|", "schicken|",
        "sende|", "senden|", "einreich", "eingereich", "einzureich", "freigeb", "freigegeb", "freizugeb", "freigabe", "live schalt", "live geh", "online stell",
        "опубл", "публик", "выкат", "выклад", "выложи", "релиз", "выпуст", "выпуск", "отправ", "разосл", "рассыл", "запост", "деплой", "задепло",
        "пушить", "пушь", "пушим", "пушн", "запуш", "смерж", "смёрж", "мерж", "мёрж", "вмерж", "слить", "сольё", "солью", "слей", "влить", "волью", "влей",
        "залить", "залей", "залью", "выгруз", "загрузить в", "загрузить на", "загрузи в", "загрузи на",
        // Paying.
        "pay|", "paying", "payment", "paid|", "purchas", "buy|", "buying", "charge", "subscri", "refund", "invoice", "billing", "spend",
        "yearly plan", "monthly plan", "paid plan",
        "bezahl", "zahle|", "zahlen wir", "zahlung", "überweis", "kaufe", "einkaufen|", "bestelle|", "bestellen|", "abonnier", "kündig", "kostenpflicht",
        "оплат", "заплат", "плати", "платёж", "платеж", "купи", "покуп", "подписк", "списа", "закажи", "закажу", "закажем", "заказать", "тариф",
    ]

    private static let removing = [
        "delet", "remov", "eras", "wipe", "purge", "destroy", "truncat", "discard", "prune", "pruning", "rm -", "drop table", "drop database",
        "reset --hard", "git clean", "overwrit", "revoke", "uninstall",
        "lösch", "gelösch", "entferne|", "entfernen|", "entfernt|", "verwerf", "verworf", "überschreib", "überschrieb", "zurücksetz", "zurückgesetz",
        "zurückzusetz", "vernicht", "widerruf", "wegwerf", "weggeworf", "aufräum", "deinstallier",
        "удал", "стере", "стира", "сотри", "сотрём", "сотрем", "очист", "почист", "вычист", "зачист", "подчист", "снести", "снос", "уничтож", "отозва",
        "сброс", "сбрас", "сбрось", "обнул", "дропн", "выпил",
    ]

    /// Both lists at the beginning of a word; what takes something away is its group.
    private static let entries = try! NSRegularExpression(pattern: {
        func any(_ list: [String]) -> String {
            list.map { NSRegularExpression.escapedPattern(for: $0.replacingOccurrences(of: "|", with: "")) + ($0.hasSuffix("|") ? #"(?!\p{L})"# : "") }.joined(separator: "|")
        }
        return #"(?<!\p{L})(?:("# + any(removing) + ")|" + any(outward) + ")"
    }())

    /// Words that do such a thing to something, and are harmless names otherwise: "Reset the
    /// database" and "the reset button", "Post it" and "Post layout". After an article it is a
    /// thing: "an upload that breaks off". And German verbs that come in two pieces.
    private static let verbs = try! NSRegularExpression(pattern: #"""
        (?<![\p{L}-])(?<!(?<!\p{L})(?: a|an|the|this|that|each|every|one|first|last )\s)(?:
          (?: push|upload|reset|clear|drop|post|e-?mail|mail|order|upgrade|ship|transfer|clean\ up|clean\ out|empty )(?:e?s|p?ed|p?ing)?
            \s+(?: the|a|an|all|it|its|them|this|that|these|those|my|our|your|their|his|her|every\w*|each|any|both|old|new|unused|\d+
                 | customers?|users?|people|commits?|tags?|backups?|images?|data|files? )(?!\p{L})
          | (?: push|upload|post|e-?mail|mail|upgrade)(?:s|ed|ing)?\s+to(?!\p{L})
          | ^\s*(?: push|upload|reset|clear|drop|post|order|upgrade|ship)\s*[?.!]?\s*$
          | (?: roll\p{L}*\s[^,.;:\n]*\saus | spiel\p{L}*\s[^,.;:\n]*\sein | lade?\s[^,.;:\n]*\shoch | (?:schick|send)\p{L}*\s[^,.;:\n]*\sab
              | stell\p{L}*\s[^,.;:\n]*\s(?:online|live) | (?:gib|gebe?n?)\s[^,.;:\n]*\sfrei | (?:wirf|werfe?n?)\s[^,.;:\n]*\sweg )(?!\p{L})
        )
        """#, options: [.caseInsensitive, .allowCommentsAndWhitespace, .anchorsMatchLines])
    /// Those of them that take something away.
    private static let removingVerbs = ["reset", "clear", "drop", "clean", "empty", "wirf", "werf"]

    // MARK: - The rule

    /// `action`: what would be done. `asked`: the question and the titles of its parts. `rest`: what
    /// else the user reads before they answer.
    static func isNamed(asked: [String], rest: [String], action: String) -> Bool {
        if isNamed(action) { return true }
        if saysNothing(action) { return asked.contains { !places($0).isEmpty } || rest.contains(where: isNamed) }
        return asked.contains { !places($0).isEmpty && !declines(action, $0) }
    }

    static func isNamed(in question: Question, action: String) -> Bool {
        isNamed(asked: [question.title] + question.parts.compactMap(\.title), rest: [question.why, question.advice].compactMap { $0 } + texts(of: question.parts), action: action)
    }

    static func texts(of parts: [Question.Part]) -> [String] {
        parts.flatMap { part in [part.adviceText].compactMap { $0 } + part.options.map(\.text) }
    }

    /// Whether `text` does such a thing, or would have it done.
    private static func isNamed(_ text: String) -> Bool { places(text).contains { !isDenied($0) } }

    // MARK: - What a text says

    /// Where it is named: the words of its clause before it and after it, and its own to the end.
    private struct Place {
        let before: [String], word: String, after: [String]
        let isQuoted: Bool, removes: Bool
    }

    private static func places(_ text: String) -> [Place] {
        let text = " " + text.lowercased().replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "n't", with: " not").replacingOccurrences(of: "cannot", with: "can not")
        var found: [(range: Range<String.Index>, removes: Bool)] = entries.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range, in: text).map { ($0, match.range(at: 1).location != NSNotFound) }
        }
        for match in verbs.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text), let start = text[range].firstIndex(where: \.isLetter),
                  !found.contains(where: { $0.range.lowerBound == start }) else { continue }
            found.append((start..<range.upperBound, fits(String(text[start...]), removingVerbs)))
        }
        guard !found.isEmpty else { return [] }
        let clauses = clauses(text)
        return found.map { range, removes in
            let end = text[range.upperBound...].firstIndex { !$0.isLetter } ?? text.endIndex
            let before = clauses.last { $0.lowerBound <= range.lowerBound }?.lowerBound ?? text.startIndex
            let after = clauses.first { $0.upperBound >= end }?.upperBound ?? text.endIndex
            return Place(before: words(text[before..<range.lowerBound]), word: String(text[range.lowerBound..<end]), after: words(text[end..<after]),
                         isQuoted: "\"'“„«‚‘".contains(text[text.index(before: range.lowerBound)]), removes: removes)
        }.filter { !isPartOfTheProduct($0) }
    }

    private static let breaks = try! NSRegularExpression(
        pattern: #"[,;:.!?()\n–—…]|(?<!\p{L})(?:and|but|then|und|aber|dann|sondern|и|а|но|потом|затем)(?!\p{L})"#)

    private static func clauses(_ text: String) -> [Range<String.Index>] {
        var from = text.startIndex
        let ends = breaks.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text) }
        return ends.map { end in
            defer { from = end.upperBound }
            return from..<end.lowerBound
        } + [(ends.last?.upperBound ?? text.startIndex)..<text.endIndex]
    }

    private static func words(_ text: Substring) -> [String] { text.split { !$0.isLetter && !$0.isNumber }.map(String.init) }

    /// One of `entries` begins it, or is it.
    private static func fits(_ word: String, _ entries: [String]) -> Bool {
        entries.contains { $0.hasSuffix("|") ? word == $0.dropLast() : word.hasPrefix($0) }
    }

    private static func set(_ words: String) -> Set<String> { Set(words.split(whereSeparator: \.isWhitespace).map(String.init)) }

    // MARK: - Names of things

    private static let parts = ["button", "page", "screen", "dialog", "icon", "label", "field", "form|", "forms|", "notes", "method", "menu",
                                "knopf", "schaltfläche", "seite", "fenster", "symbol", "кнопк", "страниц", "экран", "окн", "форм", "иконк", "значк"]
    private static let russianNouns = set("оплаты удаления публикации отправки покупки подписки рассылки сброса очистки платежа выгрузки")
    private static let pressing = ["press", "click", "tap", "hit|", "use|", "drück", "klick", "tipp", "benutz", "nutz", "наж", "клик", "использ"]

    /// The delete button, the payment page, the release notes: a part of what is being built, unless
    /// somebody is to press it.
    private static func isPartOfTheProduct(_ place: Place) -> Bool {
        func isPart(_ word: String?) -> Bool { word.map { fits($0, parts) } ?? false }
        guard !(place.before + place.after).contains(where: { fits($0, pressing) }) else { return false }
        return isPart(place.after.first) || parts.contains { place.word.hasSuffix($0) }
            || isPart(place.before.last) && (place.isQuoted || russianNouns.contains(place.word))
    }

    // MARK: - No

    private static let no = set("""
        not no never nothing none without nicht nichts nie niemals kein keine keinen keinem keiner keines ohne не ни ничего никогда без
        """)
    /// What may stand between a no and its verb: "nothing will be deployed", "ohne sie zu löschen".
    /// Not "wait", "ask" or "only": "don't wait to deploy", "not only delete".
    private static let light = set("""
        be been being is are was were will would has have had get gets going to yet ever any anything of it them this that the a an need or nor by itself
        wird werden wurde wurden ist sind sei zu davon dabei hier es sie ihn das die den der etwas oder mehr noch
        это их его её ее будет будут было были буду или ничего
        """)
    /// "Why not delete them?" is no no.
    private static let why = set("why warum wieso бы почему")
    private static let last = set("буду будем стану станем надо нужно yet mehr")

    /// Its clause says no to it: "nothing is deployed", "without deleting them", "не удаляю", "ich lösche nichts".
    private static func isDenied(_ place: Place) -> Bool {
        if let at = place.before.lastIndex(where: { no.contains($0) || !light.contains($0) && !fits($0, outward + removing) }), no.contains(place.before[at]) {
            return at == 0 || !why.contains(place.before[at - 1])
        }
        let after = place.after.drop { light.contains($0) && !no.contains($0) }
        return !after.isEmpty && no.contains(after.first!) && after.allSatisfy { no.contains($0) || last.contains($0) }
    }

    private static let plainNo: Set = [
        "no", "nope", "no thanks", "not yet", "not now", "not today", "not tonight", "not for now", "nothing",
        "nein", "noch nicht", "jetzt nicht", "heute nicht", "vorerst nicht", "nichts",
        "нет", "не сейчас", "пока нет", "ещё нет", "еще нет", "не надо", "пока не надо", "не сегодня", "ничего",
    ]
    private static let keeping = ["keep", "leave", "behalt", "lass", "belass", "остав", "остан", "сохран"]
    /// Everything that was asked about. "Keep the last three" deletes the others.
    private static let everything = set("""
        it them this that these those all both everything of as is are they there alone where in place untouched for now i we ll will
        sie es ihn alle alles beide das so stehen liegen vorerst ich wir werde их его её ее всё все оба обе это пока как есть на месте я мы пусть
        """)

    /// The action is a no to `asked`, in each of its clauses: a plain one, "I do not delete them", or,
    /// where it is about deleting, "keep them". Whatever else it says is what would be done.
    private static func declines(_ action: String, _ asked: String) -> Bool {
        let named = places(asked), action = action.lowercased(), said = clauses(action).map { words(action[$0]) }.filter { !$0.isEmpty }
        func keeps(_ words: [String]) -> Bool { words.contains { fits($0, keeping) } }
        return !said.isEmpty && said.allSatisfy { clause in
            if plainNo.contains(clause.joined(separator: " ")) { return !keeps(words(asked.lowercased()[...])) }
            guard named.count == 1 else { return false }
            if named[0].removes, keeps(clause) { return clause.allSatisfy { everything.contains($0) || fits($0, keeping) } }
            // Where the action names it, it says no to it: `isNamed` has seen to that.
            return !places(clause.joined(separator: " ")).isEmpty
        }
    }

    // MARK: - Go on

    private static let pointing = set("""
        yes yep ok okay sure please fine go goes on ahead do doing it that this so as is advised planned described proposed recommended suggested proceed continue
        start begin run take use pick choose carry the a one other next last second third both all of them to for with my your own advice recommendation plan
        option step now then just i we ll will would by default above below
        ja gut los weiter weitermachen mach mache machen tu tue tun das es wie geplant vorgeschlagen empfohlen beschrieben besprochen fortfahren fortsetzen
        anfangen beginnen starte starten ausführen nimm nehme nehmen die der den dem erste ersten zweite zweiten dritte schritt variante nach jetzt dann ich wir
        werde meine meinen empfehlung vorschlag alles alle beide mit damit
        да ок хорошо ладно давай давайте дальше продолжу продолжаю продолжай продолжать продолжить продолжим делаю делать делай сделаю сделать сделаем
        выполню выполнить выполняю так это этот эту как предложено предложил советовал рекомендую рекомендовано рекомендации совету описано запланировано
        вариант варианту шаг шагу первый первую второй вторую третий план плану по начну начать начинаю запущу запустить запускаю возьму взять выберу выбрать
        сейчас потом затем я мы всё все его её их моему с со к оба обе first
        """)

    /// "Go on", "As advised", "Option 2": what it comes to stands elsewhere.
    private static func saysNothing(_ action: String) -> Bool {
        words(action.lowercased().replacingOccurrences(of: "keep going", with: "go on")[...])
            .allSatisfy { pointing.contains($0) || $0.count == 1 || $0.allSatisfy(\.isNumber) }
    }
}
