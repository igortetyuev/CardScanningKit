import Testing
@testable import CardScanningKit

struct CardTranslatorTests {
    @Test func deterministicTransliterationCoversNamesAndAlternates() {
        let card = ScannedCard(
            firstName: "Иван",
            lastName: "Петров",
            jobTitle: "Директор",
            company: "Акме",
            address: "Москва",
            alternateNames: [CardName(first: "Ваня", last: "Петров")]
        )

        let translated = CardTranslator.transliteratedParts(of: card, toCode: "en")
        #expect(translated.firstName == "Ivan")
        #expect(translated.lastName == "Petrov")
        #expect(translated.jobTitle == "Директор")
        #expect(translated.company == "Akme")
        #expect(translated.address == "Moskva")
        #expect(translated.alternateNames == [CardName(first: "Vanâ", last: "Petrov")])
    }

    @Test func latinAndAlreadyCyrillicTextStayUnchanged() {
        #expect(CardTranslator.transliterate("Ivan Petrov", toCode: "ru") == "Ivan Petrov")
        #expect(CardTranslator.transliterate("Иван Петров", toCode: "ru") == "Иван Петров")
    }
}
