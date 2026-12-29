import Foundation

#if canImport(FoundationModels)
import FoundationModels
#endif

/// On-device localization of a scanned card's texts for the display-only
/// Translate toggle in the card viewer. The job title is translated; person
/// name, company, and address are transliterated into the target script, never
/// translated. Email, phone, and website are never touched. Nothing here is
/// persisted.
///
/// Two engines: Apple Intelligence (FoundationModels, iOS 26+) when the device
/// has it, otherwise deterministic ICU transliteration here plus the
/// Translation framework for the job title (whose session must be created by
/// the view via `.translationTask` — it cannot be built in a service).
public nonisolated enum CardTranslator {

    /// Texts shown in place of the card's own while translation is active.
    public struct TranslatedCard: Sendable, Equatable {
        public var firstName: String = ""
        public var lastName: String = ""
        public var jobTitle: String = ""
        public var company: String = ""
        public var address: String = ""
        /// Alternate name renderings, transliterated like the primary name.
        /// On a bilingual card the primary is often the Latin line (it matches
        /// the email), leaving the non-Latin name here — it must not stay
        /// untouched when the rest of the card translates.
        public var alternateNames: [CardName] = []

        public init(
            firstName: String = "",
            lastName: String = "",
            jobTitle: String = "",
            company: String = "",
            address: String = "",
            alternateNames: [CardName] = []
        ) {
            self.firstName = firstName
            self.lastName = lastName
            self.jobTitle = jobTitle
            self.company = company
            self.address = address
            self.alternateNames = alternateNames
        }
    }

    /// The language cards are translated into: the in-app language override
    /// when one is set, otherwise the true device language. Deliberately not
    /// `AppLanguage.resolvedCode`, which clamps to the six UI languages — a
    /// device set to Ukrainian should get Ukrainian even though the UI shows
    /// English.
    public static func targetLanguageCode() -> String {
        let raw = UserDefaults.standard.string(forKey: AppLanguage.storageKey) ?? AppLanguage.system.rawValue
        let app = AppLanguage(rawValue: raw) ?? .system
        guard app == .system else { return app.rawValue }
        let preferred = Locale.preferredLanguages.first ?? "en"
        // Parse, don't slice: prefix(2) would collapse 3-letter primary
        // subtags onto unrelated languages ("fil" → "fi").
        return Locale.Language(identifier: preferred).languageCode?.identifier.lowercased() ?? "en"
    }

    // MARK: - Transliteration (deterministic, ICU)

    /// Languages written in Cyrillic — the one non-Latin script transliterated
    /// into: a Chinese or Arabic card should read in Cyrillic for these users.
    private static let cyrillicTargets: Set<String> = ["ru", "uk"]

    /// Transliterates a proper noun (name, company, address). Latin text is
    /// returned unchanged regardless of the target — Latin is universally
    /// readable, and converting "Ivan" into "Иван" helps nobody. Non-Latin
    /// text goes to Cyrillic for Cyrillic-language targets, otherwise to
    /// Latin.
    public static func transliterate(_ text: String, toCode code: String) -> String {
        guard !text.isEmpty else { return text }
        let latin = text.applyingTransform(StringTransform("Any-Latin"), reverse: false) ?? text
        // Any-Latin is the identity on Latin text — unchanged means the
        // input was already Latin and must not be converted.
        guard latin != text else { return text }
        guard cyrillicTargets.contains(code) else { return latin }
        // Already Cyrillic (a Ukrainian card for a Russian reader) — a
        // round-trip through Latin would only mangle it.
        if text.range(of: "\\p{Cyrillic}", options: .regularExpression) != nil { return text }
        return latin.applyingTransform(StringTransform("Latin-Cyrillic"), reverse: false) ?? latin
    }

    /// The transliteration half of the fallback path. The job title is passed
    /// through untouched — the caller translates it with its Translation
    /// framework session.
    public static func transliteratedParts(of card: ScannedCard, toCode code: String) -> TranslatedCard {
        TranslatedCard(
            firstName: transliterate(card.firstName, toCode: code),
            lastName: transliterate(card.lastName, toCode: code),
            jobTitle: card.jobTitle,
            company: transliterate(card.company, toCode: code),
            address: transliterate(card.address, toCode: code),
            alternateNames: transliteratedAlternates(of: card, toCode: code)
        )
    }

    /// Alternates are proper nouns, so deterministic ICU transliteration is
    /// used on both engine paths — they are kept out of the AI schema.
    public static func transliteratedAlternates(of card: ScannedCard, toCode code: String) -> [CardName] {
        card.alternateNames.map {
            CardName(first: transliterate($0.first, toCode: code), last: transliterate($0.last, toCode: code))
        }
    }

    /// Convenience overload for the scan pipeline's draft type.
    public static func transliteratedParts(of draft: ParsedCardDraft, toCode code: String) -> TranslatedCard {
        transliteratedParts(of: draft.makeScannedCard(), toCode: code)
    }

    /// Convenience overload for the scan pipeline's draft type.
    public static func transliteratedAlternates(of draft: ParsedCardDraft, toCode code: String) -> [CardName] {
        transliteratedAlternates(of: draft.makeScannedCard(), toCode: code)
    }

    // MARK: - Apple Intelligence

#if canImport(FoundationModels)
    public static var aiAvailable: Bool {
        guard #available(iOS 26.0, *) else { return false }
        return SystemLanguageModel.default.availability == .available
    }

    // Not private: the @Generable macro expansion lives outside this scope
    // and cannot reference a private nested type.
    @available(iOS 26.0, *)
    @Generable
    struct AIOutput {
        @Guide(description: "The given name transliterated into the target script. Not translated.")
        public var firstName: String
        @Guide(description: "The family name transliterated into the target script. Not translated.")
        public var lastName: String
        @Guide(description: "The job title translated into the target language.")
        public var jobTitle: String
        @Guide(description: "The company name transliterated into the target script. Not translated. Legal forms like GmbH or S.A. kept as-is.")
        public var company: String
        @Guide(description: "The address transliterated into the target script, numbers unchanged. Not translated.")
        public var address: String
    }

    @available(iOS 26.0, *)
    public static func translateWithAI(_ card: ScannedCard, from source: CardLanguage, toCode code: String) async throws -> TranslatedCard {
        let english = Locale(identifier: "en")
        let sourceName = english.localizedString(forLanguageCode: source.rawValue) ?? source.rawValue
        let targetName = english.localizedString(forLanguageCode: code) ?? code
        let translitScript = cyrillicTargets.contains(code) ? "Cyrillic" : "Latin"
        let session = LanguageModelSession(instructions: """
            You localize business card fields from \(sourceName) into \(targetName). \
            Translate only the job title. For the person name, company name, and \
            address: if written in a non-Latin script, transliterate them into \
            \(translitScript) letters without translating their meaning; if already \
            in Latin letters, return them exactly unchanged — never convert Latin \
            text into another script. Keep digits and punctuation unchanged. \
            Return an empty string for any field given as empty.
            """)
        let prompt = """
            firstName: \(card.firstName)
            lastName: \(card.lastName)
            jobTitle: \(card.jobTitle)
            company: \(card.company)
            address: \(card.address)
            """
        let output = try await session.respond(to: prompt, generating: AIOutput.self).content
        // The model must never invent content for fields the card doesn't have.
        return TranslatedCard(
            firstName: card.firstName.isEmpty ? "" : output.firstName,
            lastName: card.lastName.isEmpty ? "" : output.lastName,
            jobTitle: card.jobTitle.isEmpty ? "" : output.jobTitle,
            company: card.company.isEmpty ? "" : output.company,
            address: card.address.isEmpty ? "" : output.address,
            alternateNames: transliteratedAlternates(of: card, toCode: code)
        )
    }
#else
    public static var aiAvailable: Bool { false }
#endif
}
