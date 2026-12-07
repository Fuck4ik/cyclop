import XCTest
@testable import CyclopDictation

final class DictationCleanupTests: XCTestCase {
    private func clean(_ text: String) -> String { DictationCleanup.clean(text) }

    // MARK: - Hesitations

    func testHesitationsGoWithTheirCommas() {
        XCTAssertEqual(
            clean("У нас через 5 минут будет, э-э, встреча с, э-э, гильдией."),
            "У нас через 5 минут будет встреча с гильдией."
        )
    }

    func testEveryShapeOfHesitation() {
        XCTAssertEqual(clean("э это ээ так эм м-м ммм и э-э-э всё"), "Это так и всё")
    }

    func testHesitationAtTheStartLeavesACapital() {
        XCTAssertEqual(clean("Э-э, я вот думаю."), "Я вот думаю.")
    }

    func testMillimetresAreNotAHum() {
        XCTAssertEqual(clean("Толщина 5 мм, ммм, хватит."), "Толщина 5 мм хватит.")
    }

    func testLettersInsideWordsAreNotHesitations() {
        XCTAssertEqual(clean("Этот эмулятор помнит."), "Этот эмулятор помнит.")
    }

    // MARK: - Fillers

    func testNuAlwaysGoes() {
        XCTAssertEqual(clean("Ну давай попробуем, ну, почистить."), "Давай попробуем почистить.")
    }

    func testNuInsideWordsStays() {
        XCTAssertEqual(clean("Нужно нулевое значение."), "Нужно нулевое значение.")
    }

    func testVotGoesOnlyWhenSetOff() {
        XCTAssertEqual(clean("И там вопросы, вот, по аудиту."), "И там вопросы по аудиту.")
        XCTAssertEqual(clean("Вот так и сделаем."), "Вот так и сделаем.")
        XCTAssertEqual(clean("Вот, потому что так."), "Потому что так.")
    }

    func testFillerAsASentenceOfItsOwn() {
        XCTAssertEqual(clean("Всё проверили. Вот. Ну да, работает."), "Всё проверили. Да, работает.")
    }

    func testKakByGoesOnlyWhenSetOff() {
        XCTAssertEqual(clean("Это, как бы, неважно."), "Это неважно.")
        XCTAssertEqual(clean("Как бы то ни было, делаем."), "Как бы то ни было, делаем.")
    }

    func testTheRestOfTheParentheticals() {
        XCTAssertEqual(clean("Короче, делаем релиз."), "Делаем релиз.")
        XCTAssertEqual(clean("Там, типа, всё готово."), "Там всё готово.")
        XCTAssertEqual(clean("Мы, этот самый, закончили."), "Мы закончили.")
    }

    /// A comma that belongs to the sentence survives its filler.
    func testCommaBeforeAConjunctionStays() {
        XCTAssertEqual(clean("Я думаю, э-э, что стоит."), "Я думаю, что стоит.")
        XCTAssertEqual(clean("Сделай, ну, как хочешь."), "Сделай, как хочешь.")
    }

    /// «ну вот так» loses the «ну» but keeps «вот так».
    func testWeakWordInRunningTextKeepsItsPlace() {
        XCTAssertEqual(clean("Ну вот так и сделаем."), "Вот так и сделаем.")
    }

    func testFillerPairAndHesitationTogether() {
        XCTAssertEqual(clean("И Клод Кот, он, ну вот, э-э, к тебе."), "И Claude Code, он к тебе.")
    }

    // MARK: - Vocabulary

    func testClaudeCodeInEveryMishearing() {
        XCTAssertEqual(clean("Спроси Клод Кот."), "Спроси Claude Code.")
        XCTAssertEqual(clean("Спроси клод код."), "Спроси Claude Code.")
        XCTAssertEqual(clean("Нет доступа к Клод Коду."), "Нет доступа к Claude Code.")
        XCTAssertEqual(clean("Это сказал Клод."), "Это сказал Claude.")
    }

    func testProductNames() {
        XCTAssertEqual(clean("подключить ноутбук LM"), "Подключить NotebookLM")
        XCTAssertEqual(clean("на антигравити"), "На Antigravity")
        XCTAssertEqual(clean("залей в мейн"), "Залей в main")
        XCTAssertEqual(clean("открой гитхаб"), "Открой GitHub")
        XCTAssertEqual(clean("три пулл-реквеста и пул реквест"), "Три pull request и pull request")
        XCTAssertEqual(clean("все пулл реквесты"), "Все pull requests")
    }

    func testTermsInsideLongerWordsStay() {
        XCTAssertEqual(clean("Реакция капитана на мейнтейнера."), "Реакция капитана на мейнтейнера.")
    }

    // MARK: - Punctuation and case

    func testCleanTextIsLeftAlone() {
        let text = "У нас сейчас для текущих версий Google Play и TestFlight отключен AI-агент."
        XCTAssertEqual(clean(text), text)
    }

    func testAbbreviationsAndNumbersKeepTheirCase() {
        XCTAssertEqual(clean("То есть т.е. около 3.5 секунд."), "То есть т.е. около 3.5 секунд.")
    }

    func testEllipsisSurvives() {
        XCTAssertEqual(clean("Подожди... ну ладно."), "Подожди... Ладно.")
    }

    func testNothingButFillerIsEmpty() {
        XCTAssertEqual(clean("Э-э, ну."), "")
    }

    func testParagraphsKeepTheirBreaks() {
        XCTAssertEqual(clean("Первое.\n\nНу, второе."), "Первое.\n\nВторое.")
    }
}
