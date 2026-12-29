import Foundation

/// One rendering of a person's name. `id` is UI identity only and is
/// regenerated on decode, never persisted.
public nonisolated struct CardName: Codable, Sendable, Equatable, Identifiable {
    public var first: String = ""
    public var last: String = ""

    public var id = UUID()

    private enum CodingKeys: String, CodingKey { case first, last }

    public var full: String { "\(first) \(last)".trimmingCharacters(in: .whitespaces) }
    public var isEmpty: Bool { full.isEmpty }

    public init(first: String = "", last: String = "") {
        self.first = first
        self.last = last
    }

    public static func == (lhs: CardName, rhs: CardName) -> Bool {
        lhs.first == rhs.first && lhs.last == rhs.last
    }
}

/// Platform-neutral scanned-card value owned by the library. Unlike the
/// original app's SwiftData model, this type carries no persistence or cloud
/// sync requirements and is suitable as the result object of the scan pipeline.
public nonisolated struct ScannedCard: Codable, Sendable, Equatable {
    public var firstName: String = ""
    public var lastName: String = ""
    public var jobTitle: String = ""
    public var company: String = ""
    public var email: String = ""
    public var phones: [CardPhone] = []
    public var website: String = ""
    public var address: String = ""
    public var notes: String = ""
    public var rawText: String = ""
    public var imageData: Data?
    public var overlayData: Data?
    public var languageRaw: String?
    public var alternateNames: [CardName] = []

    public var phone: String { phones.first(.phone) }
    public var mobile: String { phones.first(.mobile) }
    public var fax: String { phones.first(.fax) }

    public init(
        firstName: String = "",
        lastName: String = "",
        jobTitle: String = "",
        company: String = "",
        email: String = "",
        phones: [CardPhone] = [],
        website: String = "",
        address: String = "",
        notes: String = "",
        rawText: String = "",
        imageData: Data? = nil,
        overlayData: Data? = nil,
        languageRaw: String? = nil,
        alternateNames: [CardName] = []
    ) {
        self.firstName = firstName
        self.lastName = lastName
        self.jobTitle = jobTitle
        self.company = company
        self.email = email
        self.phones = phones
        self.website = website
        self.address = address
        self.notes = notes
        self.rawText = rawText
        self.imageData = imageData
        self.overlayData = overlayData
        self.languageRaw = languageRaw
        self.alternateNames = alternateNames
    }
}
