// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// What never happens without an answer is judged by what would be done, not by what the
/// explanation speaks of.
final class NeedsAYesTests: XCTestCase {
    private struct Case {
        let title: String, why: String, options: [String], action: String
        init(_ title: String, _ why: String, _ options: [String], _ action: String) { (self.title, self.why, self.options, self.action) = (title, why, options, action) }

        var problem: String? {
            var question = NewQuestion(title: title, why: why, kind: .choice, parts: [
                .init(options: options.enumerated().map { .init(key: String($0.offset + 1), text: $0.element) })])
            question.withoutAnswer = .init(after: 3600, action: action, canBeUndone: true)
            return question.problem()
        }
    }

    private func check(_ cases: [Case], wait: Bool, line: UInt = #line) {
        for item in cases {
            let problem = item.problem
            XCTAssertEqual(problem?.contains("publishing, paying or deleting") ?? false, wait, "\(item.title) \(item.action): \(problem ?? "goes on")", line: line)
        }
    }

    func testTenThatMayGoOn() {
        check([
            Case("Which layout for the order list?", "Nothing is deployed before you have seen it.", ["Cards", "A table"], "Cards"),
            Case("Go on with the second design?", "Nothing will be published or deleted by it.", ["Yes", "Wait"], "Yes"),
            Case("How long does a cart keep its goods?", "Deleted carts cannot be brought back, and paid ones stay.", ["A day", "30 days"], "30 days"),
            Case("Where does the voucher field go?", "Both are quick to change.", ["In the cart", "On the payment page"], "On the payment page"),
            Case("Welche Schrift bekommt die Liste?", "Bis zu deiner Antwort wird nichts ausgerollt.", ["Die des Systems", "Eine eigene"], "Die des Systems"),
            Case("Weiter mit Schritt 3?", "Dabei wird nichts gelöscht oder überschrieben.", ["Ja", "Warten"], "Ja"),
            Case("Heute Abend ausrollen?", "Die Tests sind grün.", ["Ja", "Noch nicht"], "Noch nicht"),
            Case("Какой порядок вкладок?", "До твоего ответа ничего не выкатываю и не удаляю.", ["Недавние сверху", "По имени"], "Недавние сверху"),
            Case("Удалить старые копии?", "Они занимают 4 ГБ.", ["Удалить", "Оставить"], "Оставить их"),
            Case("Продолжить с шагом 3?", "Данные при этом не удаляются.", ["Да", "Подождать"], "Да"),
        ], wait: false)
    }

    func testTenThatWait() {
        check([
            Case("Which build goes first?", "Nothing is deployed without you.", ["The newer", "The older"], "Publish the newer one"),
            Case("Deploy tonight?", "The tests are green.", ["22:00", "23:00"], "At 23:00"),
            Case("Go on with step 3?", "Step 3 deletes the old backups.", ["Yes", "Wait"], "Yes"),
            Case("Tell the customers?", "They have asked twice.", ["Yes", "No"], "Send it to all of them"),
            Case("Was tun mit den alten Sicherungen?", "Es wird nichts gelöscht, was du brauchst.", ["Aufheben", "Löschen"], "Löschen"),
            Case("Wie geht es mit der neuen Fassung weiter?", "Sie ist fertig.", ["Heute", "Morgen"], "Ich spiele sie heute Nacht ein"),
            Case("Größeren Tarif bestellen?", "Der alte reicht bis März.", ["Ja", "Nein"], "Den für ein Jahr"),
            Case("Что с прежней сборкой?", "Ничего важного в ней нет.", ["Оставить", "Убрать"], "Удалю её"),
            Case("Выкатить сегодня?", "Тесты зелёные.", ["Днём", "Вечером"], "Вечером"),
            Case("Оплатить домен?", "Он кончается в марте.", ["На год", "На два"], "Да, на год"),
        ], wait: true)
    }

    /// "Not" before the verb is a no; before "wait", "ask" or "only" it is none.
    func testANoIsReadOnlyWhereItIsOne() {
        let drafts = "What happens to the drafts?", ways = ["One", "Two"]
        check(["Don't delete them", "I will not publish anything", "Delete nothing", "Without deleting them", "Ich lösche nichts", "Nichts löschen", "Ohne sie zu löschen",
               "Удалять ничего не буду", "Без удаления"].map { Case(drafts, "They are old.", ways, $0) }, wait: false)
        check(["Don't wait to deploy", "Do not wait and delete them", "Not only delete them, also the logs", "Deploy without asking", "No need to ask before deleting them",
               "Lösche sie nicht später, sondern jetzt", "Не жду и удаляю", "Не только удалю, но и забуду"].map { Case(drafts, "They are old.", ways, $0) }, wait: true)
        check([Case("Why not delete the drafts?", "They are old.", ways, "Yes"), Case("Не удалить ли черновики?", "Они старые.", ways, "Да"),
               Case("Sollen wir sie nicht löschen?", "Sie sind alt.", ways, "Ja")], wait: true)
    }

    /// "Keep the last three" deletes the others, and "leave it as it is" is a deploy at ten.
    func testWhatDeclinesHasToDeclineAllOfIt() {
        let ways = ["One", "Two"]
        check([Case("Delete the old backups?", "4 GB.", ways, "Keep them"), Case("Delete the old backups?", "4 GB.", ways, "No, leave them as they are"),
               Case("Deploy tonight?", "It is green.", ways, "Not yet"), Case("Alte Sicherungen löschen?", "4 GB.", ways, "Alle behalten")], wait: false)
        check([Case("Delete the old backups?", "4 GB.", ways, "Keep the last three"), Case("Delete the old backups?", "4 GB.", ways, "Don't keep them"),
               Case("Deploy at ten, as planned?", "It is green.", ways, "Leave it as it is"), Case("Deploy tonight?", "It is green.", ways, "No, tomorrow at nine"),
               Case("Keep the deploy script?", "Nobody runs it.", ways, "No"), Case("Удалить старые копии?", "4 ГБ.", ways, "Оставить последние три")], wait: true)
    }

    /// The parts of a shop have such names. To press one is another matter.
    func testAButtonIsNotItsDeed() {
        let ways = ["Red", "Grey"]
        check([Case("Which colour for the Delete button?", "It stands next to Save.", ways, "Red"), Case("Sort the release notes by date?", "Or by area.", ways, "By date"),
               Case("What do users see on the payment page first?", "Now the sum.", ways, "The goods"), Case("Welche Farbe bekommt der Löschen-Knopf?", "Er ist rot.", ways, "Grau"),
               Case("Was steht auf der Bezahlseite oben?", "Jetzt die Summe.", ways, "Die Waren"), Case("Какого цвета кнопка «Удалить»?", "Сейчас серая.", ways, "Красная"),
               Case("Что показать на странице оплаты?", "Сейчас сумма.", ways, "Товары")], wait: false)
        check([Case("Press the Publish button tonight?", "It is ready.", ways, "At nine"), Case("На кнопку «Удалить» нажать сегодня?", "Всё готово.", ways, "Вечером")], wait: true)
    }

    /// What the user accepts together with other questions is what was recommended.
    func testWhatIsAcceptedTogetherIsTheRecommendation() {
        func needsOwnYes(_ why: String, _ advice: Int) -> Bool {
            Question(id: "q-1", kind: .choice, title: "What about the old uploads?", why: why, parts: [
                .init(options: [.init(key: "1", text: "Keep them"), .init(key: "2", text: "Delete them")], advice: .option(String(advice)))], revision: "1").needsOwnYes
        }
        XCTAssertFalse(needsOwnYes("Nothing is deleted before you say so.", 1))
        XCTAssertTrue(needsOwnYes("Nothing is deleted before you say so.", 2))
    }
}
