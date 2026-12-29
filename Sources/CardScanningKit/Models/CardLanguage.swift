import Foundation
import NaturalLanguage

/// Language of the text printed on scanned business cards. Drives both Vision's
/// OCR recognition languages and `CardTerms` — the parser's keyword tables.
///
/// Unlike `AppLanguage` there is no `.system` case: recognition defaults to
/// "Auto" (per-scan detection), and an explicit pick is remembered.
public nonisolated enum CardLanguage: String, CaseIterable, Identifiable, Sendable {
    case en
    case de
    case es
    case fr
    case ru
    case uk
    case tr
    case pt
    case ar
    case zh

    public static let storageKey = "businesscard.cardLanguage"

    /// Sentinel stored under `storageKey` when the user picks "Auto" — not a
    /// `CardLanguage` case, because every consumer of the enum (OCR setup,
    /// `CardTerms`) needs a concrete language; auto resolves to one per scan.
    public static let autoRawValue = "auto"

    public var id: String { rawValue }

    /// Native-language display name shown in the picker.
    public var displayName: String {
        switch self {
        case .en: return "English"
        case .de: return "Deutsch"
        case .es: return "Español"
        case .fr: return "Français"
        case .ru: return "Русский"
        case .uk: return "Українська"
        case .tr: return "Türkçe"
        case .pt: return "Português"
        case .ar: return "العربية"
        case .zh: return "中文"
        }
    }

    /// Identifies the card's language from OCR'd text, constrained to the
    /// supported eight. Returns nil when there is too little signal (short
    /// text, names-and-numbers-only cards) — callers fall back to English.
    public static func detect(in text: String) -> CardLanguage? {
        // Emails and URLs are ASCII regardless of the card's language and
        // drag the recognizer toward English — drop those lines first.
        let lines = text
            .components(separatedBy: .newlines)
            .filter {
                let lower = $0.lowercased()
                return !lower.contains("@") && !lower.contains("www.") && !lower.contains("http")
            }
        let cleaned = lines.joined(separator: "\n")
        guard cleaned.filter({ $0.isLetter }).count >= 6 else { return nil }

        // Bilingual cards must resolve to their non-Latin language: the OCR
        // setup keeps English as a secondary recognition language in every
        // case, so picking the non-Latin side reads both scripts — while a
        // Latin-dominant result would strip the non-Latin lines from the OCR
        // pass entirely. Detect on just the non-Latin lines so the recognizer
        // can still tell ru from uk (or Hans from Hant).
        // Only lines that are PREDOMINANTLY non-Latin count as the card's
        // non-Latin side: a stray logo glyph OCR'd as one or two Han
        // characters inside a Latin line must not flip the whole card.
        let nonLatinLines = lines.filter { line in
            var nonLatin = 0, other = 0
            for scalar in line.unicodeScalars {
                if isNonLatinLetter(scalar) { nonLatin += 1 }
                else if scalar.properties.isAlphabetic { other += 1 }
            }
            return nonLatin > other
        }
        let nonLatinText = nonLatinLines.joined(separator: "\n")
        let nonLatinCount = nonLatinText.unicodeScalars.filter(isNonLatinLetter).count
        let hasHan = nonLatinText.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) }
        if nonLatinCount >= (hasHan ? 2 : 4) {
            if let biased = recognize(nonLatinText) { return biased }
        }
        return recognize(cleaned)
    }

    private static func recognize(_ text: String) -> CardLanguage? {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = CardLanguage.allCases.flatMap { lang -> [NLLanguage] in
            // NL has no bare "zh" — constrain to both scripts; one picker entry
            // covers Simplified and Traditional.
            lang == .zh
                ? [NLLanguage(rawValue: "zh-Hans"), NLLanguage(rawValue: "zh-Hant")]
                : [NLLanguage(rawValue: lang.rawValue)]
        }
        recognizer.processString(text)
        guard let dominant = recognizer.dominantLanguage else { return nil }
        // Prefix match folds "zh-Hans"/"zh-Hant" back onto .zh.
        return CardLanguage.allCases.first { dominant.rawValue.hasPrefix($0.rawValue) }
    }

    /// Letters of the non-Latin scripts the supported languages use: Cyrillic,
    /// Arabic, Han, and kana.
    private static func isNonLatinLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x400...0x52F,                  // Cyrillic
             0x600...0x6FF, 0x750...0x77F,   // Arabic
             0x3040...0x30FF,                // kana
             0x3400...0x9FFF, 0xF900...0xFAFF: // Han
            return true
        default:
            return false
        }
    }

    /// Language prefixes to hand Vision, best first, matched against the tags it
    /// reports as supported — a prefix so any regional variant counts (`pt` picks
    /// up whichever of pt-PT/pt-BR exists).
    ///
    /// `.tr` is the only entry with proxies: Turkish needs ç ğ ı ö ş ü, and if a
    /// device ever lacks the Turkish model (rev-3 has it), German covers ö/ü and
    /// French covers ç. The proxies are a dormant safety net, never preferred.
    public var visionCandidates: [String] {
        switch self {
        case .tr: return ["tr", "de", "fr"]
        default: return [rawValue]
        }
    }
}
