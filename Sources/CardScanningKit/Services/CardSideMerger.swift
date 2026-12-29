import CoreGraphics
import Foundation

/// Folds a card's company side into the side that carries the contact data.
///
/// Many cards print the logo and company name on one face and the person,
/// phone, email and address on the other. Scanned back-to-back they arrive as
/// two pages: when exactly one of two consecutive pages carries no contact
/// information at all, that page is the company side, not a card of its own.
///
/// Two rules decide the merged result:
/// 1. The contact-less page is assumed to hold the company name.
/// 2. When both pages name a person, the one printed next to the contact data
///    is the card holder — the other name belongs to a colleague or founder.
public nonisolated enum CardSideMerger {

    // MARK: - Scan-time auto-merge

    /// Collapses consecutive company-side/contact-side pairs from one scan.
    /// Pages that don't pair up are returned untouched, in order.
    public static func mergingCompanySides(_ drafts: [ParsedCardDraft]) -> [ParsedCardDraft] {
        var result: [ParsedCardDraft] = []
        var index = 0
        while index < drafts.count {
            if index + 1 < drafts.count,
               let merged = mergeCompanySide(drafts[index], drafts[index + 1]) {
                result.append(merged)
                index += 2
            } else {
                result.append(drafts[index])
                index += 1
            }
        }
        return result
    }

    /// Merges two consecutive pages when exactly one of them carries contact
    /// data; nil when the pair looks like two separate cards.
    public static func mergeCompanySide(_ first: ParsedCardDraft, _ second: ParsedCardDraft) -> ParsedCardDraft? {
        let firstHasContact = hasContactInfo(first)
        guard firstHasContact != hasContactInfo(second) else { return nil }
        let companySide = firstHasContact ? second : first
        // A page that read as nothing is a failed capture, not a company side —
        // leaving it in the batch keeps the photo so the user can type it in.
        guard !companySide.rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return merge(
            contactSide: firstHasContact ? first : second,
            companySide: companySide,
            contactSideFirst: firstHasContact
        )
    }

    // MARK: - Review-screen merge

    /// Merge for the "scan other side" flow, where the user has asserted the
    /// two images are one card — so it always combines, even when both faces
    /// carry contact data.
    public static func mergeOtherSide(into current: ParsedCardDraft, from other: ParsedCardDraft) -> ParsedCardDraft {
        if hasContactInfo(current) != hasContactInfo(other) {
            let currentHasContact = hasContactInfo(current)
            return merge(
                contactSide: currentHasContact ? current : other,
                companySide: currentHasContact ? other : current,
                contactSideFirst: currentHasContact
            )
        }
        return fillingBlanks(current, from: other)
    }

    // MARK: - Merge rules

    private static func merge(
        contactSide: ParsedCardDraft,
        companySide: ParsedCardDraft,
        contactSideFirst: Bool
    ) -> ParsedCardDraft {
        var merged = contactSide

        // Rule 1: the contact-less face is the branded one, so its company
        // name wins. When the parser found no company there, a name-shaped
        // line on that face ("BetterBody MD") is the company, not a person —
        // and when that face prints two names, the display-size one is the
        // brand, the small one a founder or colleague.
        var companyTookTheName = false
        if !companySide.company.isEmpty {
            merged.company = companySide.company
        } else if merged.company.isEmpty, hasPersonName(companySide) {
            let brand = displaySizeName(companySide) ?? fullName(companySide)
            merged.company = brand
            companyTookTheName = brand == fullName(companySide)
        }

        // Rule 2: the name next to the contact data is the card holder. The
        // other face's name is only used when this one has none.
        if !hasPersonName(contactSide), !companyTookTheName, hasPersonName(companySide) {
            merged.firstName = companySide.firstName
            merged.lastName = companySide.lastName
            merged.alternateNames = companySide.alternateNames
            if merged.jobTitle.isEmpty { merged.jobTitle = companySide.jobTitle }
        } else if merged.jobTitle.isEmpty, !hasPersonName(companySide) {
            // No competing person on the other face, so a title there belongs
            // to the holder.
            merged.jobTitle = companySide.jobTitle
        }

        // The company side has no phone/email/address by definition, but it
        // often prints the website.
        if merged.website.isEmpty { merged.website = companySide.website }
        // Either face may print a notes block (a services list usually rides
        // the branded back); keep both, in scan order like the raw text.
        merged.notes = contactSideFirst
            ? joinedNotes(contactSide.notes, companySide.notes)
            : joinedNotes(companySide.notes, contactSide.notes)
        if merged.language == nil { merged.language = companySide.language }
        // The overlay maps onto the contact side's image, so the two stay
        // paired; the company side survives as recognized text.
        merged.rawText = joinRawText(contactSide, companySide, contactSideFirst: contactSideFirst)
        if merged.imageData == nil {
            merged.imageData = companySide.imageData
            merged.overlayData = companySide.overlayData
        }
        merged.mergedFromTwoSides = true
        return merged
    }

    /// Both faces carry contact data: keep everything already on the draft and
    /// only fill the gaps from the other face.
    private static func fillingBlanks(_ current: ParsedCardDraft, from other: ParsedCardDraft) -> ParsedCardDraft {
        var merged = current
        if !hasPersonName(current), hasPersonName(other) {
            merged.firstName = other.firstName
            merged.lastName = other.lastName
            merged.alternateNames = other.alternateNames
        }
        for keyPath in fillableFields where merged[keyPath: keyPath].isEmpty {
            merged[keyPath: keyPath] = other[keyPath: keyPath]
        }
        // Numbers are a list, not a slot: keep every number this face carries
        // and append the other face's numbers it doesn't already print.
        let known = merged.phones.digitKeys
        merged.phones += other.phones.filter { !known.contains($0.number.filter { $0.isNumber }) }
        // Notes accumulate like numbers — both faces' blocks are card content.
        merged.notes = joinedNotes(merged.notes, other.notes)
        if merged.language == nil { merged.language = other.language }
        merged.rawText = joinRawText(current, other, contactSideFirst: true)
        if merged.imageData == nil {
            merged.imageData = other.imageData
            merged.overlayData = other.overlayData
        }
        merged.mergedFromTwoSides = true
        return merged
    }

    /// Phones are merged as a list (see `fillingBlanks`), not through this
    /// slot-filling list.
    private static let fillableFields: [WritableKeyPath<ParsedCardDraft, String>] = [
        \.jobTitle, \.company, \.email, \.website, \.address,
    ]

    // MARK: - Helpers

    /// The test for a company side: no way to reach anyone from this face.
    public static func hasContactInfo(_ draft: ParsedCardDraft) -> Bool {
        !draft.phones.isEmpty || !draft.email.isEmpty || !draft.address.isEmpty
    }

    private static func hasPersonName(_ draft: ParsedCardDraft) -> Bool {
        !fullName(draft).isEmpty
    }

    /// When the branded face prints two or more name-shaped lines, the
    /// display-size one is the brand. Returns nil unless every line's height
    /// is known; a line only wins by being strictly taller, so equal-size
    /// lines keep the primary (first) name, matching the no-geometry fallback.
    private static func displaySizeName(_ draft: ParsedCardDraft) -> String? {
        let lines = draft.nameShapedLines
        guard lines.count >= 2 else { return nil }
        var best: (text: String, height: CGFloat)?
        for line in lines {
            guard let height = line.height else { return nil }
            if best == nil || height > best!.height { best = (line.text, height) }
        }
        return best?.text
    }

    private static func fullName(_ draft: ParsedCardDraft) -> String {
        "\(draft.firstName) \(draft.lastName)".trimmingCharacters(in: .whitespaces)
    }

    private static func joinRawText(
        _ contactSide: ParsedCardDraft,
        _ companySide: ParsedCardDraft,
        contactSideFirst: Bool
    ) -> String {
        contactSideFirst
            ? joinedSides(contactSide.rawText, companySide.rawText)
            : joinedSides(companySide.rawText, contactSide.rawText)
    }

    /// Two faces' text for one field, in scan order, one block per line.
    private static func joinedSides(_ first: String, _ second: String) -> String {
        [first, second].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Notes from two reads of a card, as a line-wise union in first-seen
    /// order. Notes are a list of printed lines, so combining them is the same
    /// job as combining numbers: keep everything, keep it once. A block printed
    /// on both faces stays one block, and two shots that overlap by a line or
    /// two contribute only what the other didn't already have.
    ///
    /// Every path that combines notes — both merges and the rescan — goes
    /// through here, so none of them can disagree about the result.
    public static func joinedNotes(_ first: String, _ second: String) -> String {
        let carried = first.split(separator: "\n").map(String.init)
        let fresh = second.split(separator: "\n").map(String.init)
            .filter { !carried.contains($0) }
        return (carried + fresh).joined(separator: "\n")
    }
}
