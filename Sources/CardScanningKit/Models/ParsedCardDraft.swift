import Foundation

/// One number printed on a card, with the kind its label gave it. Cards print
/// as many numbers as they like — a main line, a direct line, a mobile, a fax
/// — so they are kept as a list in card order rather than two fixed slots.
public nonisolated struct CardPhone: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case phone, mobile, fax
    }

    public var kind: Kind = .phone
    /// The number as printed, optionally with a ",ext" dialable pause.
    public var number: String = ""

    // UI identity only — regenerated on decode, never persisted.
    public var id = UUID()

    public init(kind: Kind = .phone, number: String = "") {
        self.kind = kind
        self.number = number
    }

    private enum CodingKeys: String, CodingKey { case kind, number }

    public var isEmpty: Bool { number.trimmingCharacters(in: .whitespaces).isEmpty }

    public static func == (lhs: CardPhone, rhs: CardPhone) -> Bool {
        lhs.kind == rhs.kind && lhs.number == rhs.number
    }
}

public extension Array where Element == CardPhone {
    /// The first number of a kind, or "" — the flat accessor the app's
    /// single-number surfaces (call button, vCard, CRM) read.
    nonisolated func first(_ kind: CardPhone.Kind) -> String {
        first { $0.kind == kind }?.number ?? ""
    }

    /// Replaces the first number of `kind` in place, appends when there is
    /// none, and removes the entry when set to empty — so the flat `phone` /
    /// `mobile` / `fax` properties stay writable over a list.
    nonisolated mutating func setFirst(_ kind: CardPhone.Kind, to number: String) {
        let trimmed = number.trimmingCharacters(in: .whitespaces)
        if let index = firstIndex(where: { $0.kind == kind }) {
            if trimmed.isEmpty {
                remove(at: index)
            } else {
                self[index].number = number
            }
        } else if !trimmed.isEmpty {
            append(CardPhone(kind: kind, number: number))
        }
    }

    /// Digit-only keys of every number, for dedupe against numbers that are
    /// already known (Contacts merge, other-side merge).
    nonisolated var digitKeys: Set<String> {
        Set(map { $0.number.filter { $0.isNumber } }.filter { !$0.isEmpty })
    }
}

/// How the draft's image reached the app, so "scan other side" can reopen the
/// same source instead of guessing.
public enum CardCaptureSource: String, Sendable {
    case camera
    case library
}

public nonisolated struct ParsedCardDraft: Identifiable, Sendable {
    public let id = UUID()
    public var firstName: String = ""
    public var lastName: String = ""
    public var alternateNames: [CardName] = []
    /// Name-shaped lines with box heights, primary name first — see
    /// `ParsedCard.nameShapedLines`. Not persisted; only the side merger reads it.
    public var nameShapedLines: [NameShapedLine] = []
    public var jobTitle: String = ""
    public var company: String = ""
    public var email: String = ""
    /// Every number on the card, in card order. `phone`/`mobile`/`fax` below
    /// are views onto this list.
    public var phones: [CardPhone] = []
    public var website: String = ""
    public var address: String = ""
    /// Factual business text with no contact field of its own — services
    /// lists, hours, locations. See `ParsedCard.notes`.
    public var notes: String = ""
    public var rawText: String = ""
    public var imageData: Data?
    public var overlayData: Data?
    public var language: CardLanguage?
    public var captureSource: CardCaptureSource?
    /// Set when CardSideMerger has folded another face into this draft, so
    /// review doesn't offer to scan (and re-append) a side that's already in.
    public var mergedFromTwoSides: Bool = false

    public var phone: String {
        get { phones.first(.phone) }
        set { phones.setFirst(.phone, to: newValue) }
    }

    public var mobile: String {
        get { phones.first(.mobile) }
        set { phones.setFirst(.mobile, to: newValue) }
    }

    public var fax: String {
        get { phones.first(.fax) }
        set { phones.setFirst(.fax, to: newValue) }
    }

    public init() {}

    public init(from parsed: ParsedCard) {
        self.firstName = parsed.firstName
        self.lastName = parsed.lastName
        self.alternateNames = parsed.alternateNames
        self.nameShapedLines = parsed.nameShapedLines
        self.jobTitle = parsed.jobTitle
        self.company = parsed.company
        self.email = parsed.email
        self.phones = parsed.phones
        self.website = parsed.website
        self.address = parsed.address
        self.notes = parsed.notes
        self.rawText = parsed.rawText
        self.language = parsed.language
    }

    public func makeScannedCard() -> ScannedCard {
        ScannedCard(
            firstName: firstName,
            lastName: lastName,
            jobTitle: jobTitle,
            company: company,
            email: email,
            phones: phones.filter { !$0.isEmpty },
            website: website,
            address: address,
            notes: notes,
            rawText: rawText,
            imageData: imageData,
            overlayData: overlayData,
            languageRaw: language?.rawValue,
            // Review can leave blank "Add name" rows behind — don't persist them.
            alternateNames: alternateNames.filter { !$0.isEmpty }
        )
    }
}
