import CoreGraphics
import Foundation

/// A line that reads as a person's name, with its OCR box height. The side
/// merger uses the heights to tell a founder's name from a display-size brand
/// name on a card's branded face.
public nonisolated struct NameShapedLine: Sendable, Equatable {
    public let text: String
    public let height: CGFloat?

    public init(text: String, height: CGFloat?) {
        self.text = text
        self.height = height
    }
}

public nonisolated struct ParsedCard: Sendable {
    public var firstName: String = ""
    public var lastName: String = ""
    /// The same person's name printed in additional scripts ("王伟" over
    /// "Wang Wei"), in card order.
    public var alternateNames: [CardName] = []
    /// Every name-shaped line on the card: the claimed primary name first,
    /// then unclaimed leftovers, each with its box height.
    public var nameShapedLines: [NameShapedLine] = []
    public var jobTitle: String = ""
    public var company: String = ""
    public var email: String = ""
    /// Every number found on the card, in card order — a main line, a direct
    /// line, a mobile and a fax all survive. `phone`/`mobile`/`fax` are views
    /// onto the first entry of each kind.
    public var phones: [CardPhone] = []
    public var website: String = ""
    public var address: String = ""
    /// Factual business text printed outside any contact field — services
    /// lists, specialties, opening hours, availability, office locations —
    /// one card line per note line, in card order. Slogans stay dropped.
    public var notes: String = ""
    public var rawText: String = ""
    /// The language the parser ran with, echoed so callers can persist it.
    public var language: CardLanguage?
    /// Maps an `OverlayField` raw value to the indices (in the input `lines`
    /// array) of the OCR lines each field was extracted from. Used by the
    /// recognition-source debug overlay.
    public var sourceLineIndexes: [String: [Int]] = [:]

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
}

/// Heuristic parser that turns OCR'd business-card lines into structured fields.
///
/// Uses a claim-and-score pipeline: deterministic extractions first (email, website,
/// phones with extensions), then address-block marking, then scored candidate
/// selection for job title, person name, and company. Fields are left EMPTY when no
/// candidate scores above threshold — a blank field beats a wrong one.
public nonisolated enum CardParser {
    // Keyword tables live in `CardTerms`, selected per card language.

    /// How much two OCR lines' glyph heights may differ and still count as the
    /// same font — expressed as a fraction of the shorter line: 0.40 means the
    /// taller line may be up to 40% taller.
    ///
    /// Vision's line boxes are not exact font sizes: ascenders, descenders and
    /// all-caps lines swing the reported height by roughly 10–25% *within one
    /// font*, so the floor has to sit above that. A real display-vs-body jump on
    /// a business card is 1.6× or more (a slogan set over an address line runs
    /// about 2×), so the ceiling has to sit below that.
    ///
    /// 0.40 sits in that gap. It was 0.35, which split lockups whose second
    /// line is set deliberately smaller than the first — a sub-brand under the
    /// brand ("COLDWELL BANKER" over "AMERICAN HOMES" measures 1.374) is one
    /// company name, not two design elements.
    static let fontSizeTolerance: CGFloat = 0.40

    // MARK: - Entry point

    /// `heights` are the OCR lines' normalized glyph heights, parallel to
    /// `rawLines`. Callers without geometry (pasted text) pass nil and the
    /// font-size gates below stand down.
    ///
    /// `hints` are per-line Apple Intelligence classifications, also parallel
    /// to `rawLines` — nil when the model is unavailable (see
    /// `CardIntelligence`), in which case the heuristics run exactly as
    /// before. Hints nudge the scoring; the deterministic guards
    /// (digits, "@", "www") always win.
    public static func parse(lines rawLines: [String], heights: [CGFloat]? = nil, language: CardLanguage = .en, hints rawHints: [CardLineHint?]? = nil) -> ParsedCard {
        let terms = CardTerms.terms(for: language)
        var card = ParsedCard()
        card.rawText = rawLines.joined(separator: "\n")
        card.language = language

        // Keep original indices through filtering so field attribution can be
        // mapped back onto the OCR observations that produced each line.
        // A heights array that doesn't line up with the lines is a caller bug;
        // fall back to no geometry rather than mis-attributing sizes.
        let boxHeights = heights?.count == rawLines.count ? heights : nil
        let boxHints = rawHints?.count == rawLines.count ? rawHints : nil
        let indexed: [(text: String, original: Int, height: CGFloat?, hint: CardLineHint?)] = rawLines.enumerated()
            .map { ($0.element.trimmingCharacters(in: .whitespacesAndNewlines), $0.offset, boxHeights?[$0.offset], boxHints?[$0.offset] ?? nil) }
            .filter { !$0.0.isEmpty }
        // Mutable: claiming an email or phone that shares its OCR line with
        // address text replaces the line with the leftover text (see
        // `residueAfterExcising`) instead of swallowing the whole line.
        var lines: [String] = indexed.map { $0.text }
        let originals: [Int] = indexed.map { $0.original }
        let lineHeights: [CGFloat?] = indexed.map { $0.height }
        let lineHints: [CardLineHint?] = indexed.map { $0.hint }
        let count = lines.count
        guard count > 0 else { return card }

        var claimed = [Bool](repeating: false, count: count)
        var isAddress = [Bool](repeating: false, count: count)
        // Notes: factual business text with no contact field of its own —
        // claimed out of the scoring passes, kept on the card (see
        // `ParsedCard.notes`). Marking claims the line too.
        var isNote = [Bool](repeating: false, count: count)
        // The subset of notes that are enumerations, so a line closing a list
        // with a period joins that list and nothing else.
        var isListNote = [Bool](repeating: false, count: count)

        // Junk: 1-char lines, symbol-only lines, SMS marketing instructions
        // ("Text HOME to 35620") which are neither phone numbers nor addresses,
        // and label-only lines ("Contact Me:") — a trailing colon means the
        // line introduces content elsewhere; it is never itself a name,
        // company, or address. Opening hours ("Open: Fri-Sat. & Sun. 10-4")
        // also carry digits that would ride into the address — they are worth
        // keeping, just never as a field, so they become the first notes.
        for i in 0..<count {
            let line = lines[i]
            let alnum = line.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
            if line.count < 2 || alnum.isEmpty || isSMSInstruction(line)
                || line.hasSuffix(":") || line.hasSuffix("：") {
                claimed[i] = true
            } else if isBusinessHours(line) || isCertification(line) {
                isNote[i] = true
                claimed[i] = true
            }
        }

        // Email
        if let (idx, match) = firstMatch(in: lines, skipping: claimed, pattern: #"[A-Z0-9a-z._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#) {
            card.email = match
            card.sourceLineIndexes["email"] = [originals[idx]]
            // Vision merges columns: "email@… | Oakton, Virginia 22124" must
            // not lose the city to the email claim.
            if let residue = residueAfterExcising([match], from: lines[idx], terms: terms) {
                lines[idx] = residue
            } else {
                claimed[idx] = true
            }
        }

        // Website
        // The \b after the TLD keeps "Smith.Commercial" from matching as "Smith.Com".
        let tldGroup = (["com", "net", "org", "io", "co", "app", "dev", "ai", "us", "uk", "ca", "de", "fr"] + terms.extraTLDs).joined(separator: "|")
        // The bare-domain form allows stacked labels so a subdomain stays with
        // the address it belongs to ("lo.citizensbank.com/rsalem").
        if let (idx, match) = firstMatch(in: lines, skipping: claimed, pattern: #"(https?://[^\s]+|www\.[^\s]+|(?:[A-Za-z0-9-]+\.)+("# + tldGroup + #")\b(/[^\s]*)?)"#) {
            card.website = match
            claimed[idx] = true
            card.sourceLineIndexes["website"] = [originals[idx]]
        }

        // Phones — handles "703.734.3204 ext. 8", skips fax lines, dedupes by digits.
        let sharedNumberLines = extractPhones(
            lines: &lines, originals: originals, claimed: &claimed, terms: terms, into: &card
        )

        // Availability ("SERVICE 24/7", "7/24", "rund um die Uhr") is a note.
        // Claimed after the phone pass so a number sharing the line is excised
        // first, and before address marking, where its digits plus a model hint
        // would otherwise make it the address. Vision merges columns, so a line
        // is only claimed whole when nothing else is printed on it: in "OPEN
        // 24/7 | 123 Main St" the phrase is the note and the street survives,
        // the way the email pass above keeps the city.
        var splitNoteTexts: [Int: String] = [:]
        for i in 0..<count where !claimed[i] {
            guard matchesAvailability(lines[i], terms: terms) else { continue }
            let segments = lines[i].components(separatedBy: noteColumnSeparators)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            let noteSegments = segments.filter { matchesAvailability($0, terms: terms) }
            if noteSegments.count < segments.count,
               let residue = residueAfterExcising(noteSegments, from: lines[i], terms: terms) {
                splitNoteTexts[i] = noteSegments.joined(separator: " ")
                lines[i] = residue
            } else {
                isNote[i] = true
                claimed[i] = true
            }
        }

        // Used for brand matching in address marking and name/company scoring.
        let emailLocal = card.email.split(separator: "@").first.map { letters(String($0)) } ?? ""
        let domain = brandDomain(website: card.website, email: card.email)
        let alnumDomain = brandDomainWithDigits(website: card.website, email: card.email)

        // Address block marking (before name/company so city lines can't be mistaken for names)
        var addressAnchors = [Bool](repeating: false, count: count)
        for i in 0..<count where !claimed[i] {
            if looksLikeAddress(lines[i], terms: terms) {
                isAddress[i] = true
                addressAnchors[i] = true
            } else if lineHints[i] == .address {
                // A model hint alone may mark a line, but only one carrying a
                // house number, unit or postal code: a postal address always
                // has digits, while the model happily labels a display-size
                // slogan ("LIFE IS LITE") or a colleague's name as a place.
                // Deterministic evidence outweighs the hint. A run of two
                // digits is the floor: a lone digit on a hint-marked line is a
                // map-pin or bullet glyph read as a numeral, never a house
                // number the pattern above would have missed.
                isAddress[i] = lines[i].range(of: #"\d{2}"#, options: .regularExpression) != nil
                    && (terms.usesCJKConventions || lines[i].split(separator: " ").count >= 2)
            }
        }

        // A card sets one address block in one font: a hint-marked line whose
        // glyph height doesn't match any line the address patterns recognized
        // belongs to a different design element, not the address.
        if addressAnchors.contains(true) {
            for i in 0..<count where isAddress[i] && !addressAnchors[i] {
                let anchors = (0..<count).filter { addressAnchors[$0] }
                if !anchors.contains(where: { sameFontSize(i, $0, heights: lineHeights) }) {
                    isAddress[i] = false
                }
            }
        }

        // Enumerations are notes: a services or locations list ("Cruises,
        // Vacation packages,", "Residential - Commercial - Industrial") and
        // specialty lines ("Specializing in horological oddities") say what
        // the business does — a trailing comma, two commas, or a run of
        // spaced dashes is how a card prints a list, never how it prints a
        // name, company, or address. Claimed before the scoring passes so a
        // list line can't win the company slot ("Guided bus tours, SPA
        // vacations," carries the corp keyword "spa"). A line that closes a
        // list with a period joins it ("Express Visa and Passport."). One
        // comma shape is exempt: a name trailed by credentials ("Dr. Kambiz
        // X. Tajkarimi, MD, FACS") counts commas like a list but is a person.
        for i in 0..<count where !claimed[i] && !isAddress[i] {
            let line = lines[i]
            guard !line.contains("@"), !line.lowercased().contains("www") else { continue }
            let parts = line.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard !(parts.count >= 2 && parts.dropFirst().allSatisfy { isCredentialOnly($0) }) else { continue }
            // The credential table can only ever list the credentials someone
            // thought of ("EA", "GRI" and every state licence are missing), so
            // the shape decides too: a name-shaped head with credential-shaped
            // tails and no trailing comma is a person, whatever the letters
            // spell. A list keeps its trailing comma ("Vacation packages,") and
            // a locations line fails on the tail ("New York, Washington, DC").
            let credentialedName = parts.count >= 2 && !line.hasSuffix(",")
                && isLikelyName(parts[0], terms: terms)
                && !containsKeyword(parts[0], keywords: terms.corpKeywords, cjkSubstrings: terms.usesCJKConventions)
                && parts.dropFirst().allSatisfy { isCredentialShaped($0) }
            guard !credentialedName else { continue }
            // A legal suffix at the end names a company, however many commas
            // the line carries ("Skadden, Arps, Slate, Meagher & Flom LLP").
            // The trailing comma still decides first: a list item may well end
            // on a trade word ("Groups and organizations, VIP services,") and
            // the comma says the enumeration continues on the next line.
            let tokens = foldedForMatch(line)
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .map(String.init)
            let endsOnLegalSuffix = !line.hasSuffix(",")
                && terms.corpKeywords.contains(tokens.last ?? "")
            guard !endsOnLegalSuffix else { continue }
            let commas = line.filter { $0 == "," }.count
            let dashes = line.components(separatedBy: " - ").count - 1
            // Pipes divide a list the way commas do ("Immigration | start-ups |",
            // "MARKETING | SALES | BUSINESS DEVELOPMENT") — and unlike a comma
            // a pipe never appears inside an address or a person's name.
            let pipes = line.filter { $0 == "|" }.count
            // A digit-less line of comma-separated places set beside a line the
            // address patterns recognized is the rest of the address, not a
            // list ("Kadıköy, İstanbul, Türkiye" under the street). Adjacency
            // to deterministic evidence outweighs the comma count; the orphan
            // pass below absorbs it once this pass leaves it unclaimed.
            let besideAddressAnchor = (i > 0 && addressAnchors[i - 1] && sameFontSize(i - 1, i, heights: lineHeights))
                || (i + 1 < count && addressAnchors[i + 1] && sameFontSize(i, i + 1, heights: lineHeights))
            guard !(besideAddressAnchor && !line.hasSuffix(",") && !hasDigits(line) && dashes < 2) else { continue }
            let isList = line.hasSuffix(",") || commas >= 2 || dashes >= 2
                || pipes >= 2 || line.hasSuffix("|")
            let isSpecialty = isSpecialtyLine(line, terms: terms)
            // Only a list closes a list: an hours line above a sentence is a
            // different note, not something a period continues.
            let closesList = i > 0 && isListNote[i - 1] && line.hasSuffix(".") && !hasDigits(line)
                && sameFontSize(i - 1, i, heights: lineHeights)
            // A list broken across lines by its own separator carries on over
            // the break ("Immigration | start-ups |" / "investments"), whether
            // or not the last item closes on punctuation. Unlike `closesList`
            // there is no closing mark to argue from, so the case rests on the
            // geometry — and stands down without it, where a bare word under a
            // list is as likely to be a person as an item.
            let continuesList = i > 0 && isListNote[i - 1] && !hasDigits(line)
                && (lines[i - 1].hasSuffix("|") || lines[i - 1].hasSuffix(","))
                && line.split(separator: " ").count <= 3
                && sameFontSizeStrict(i - 1, i, heights: lineHeights)
            if isList || isSpecialty || closesList || continuesList {
                isNote[i] = true
                isListNote[i] = true
                claimed[i] = true
            }
        }

        // Notes print as a block, the way addresses do: from each anchor the
        // content evidence found, grow over the neighbouring lines set in the
        // same measured font ("CONCRETE PUMP" over "SERVICE 24/7"). Repeated to
        // a fixpoint so a three-line block is whole before anything scores it —
        // the top line of a block is no more a person than the middle one.
        //
        // Growth is a geometric argument, so it stands down without heights:
        // in pasted text "CONCRETE PUMP" and "JOHN SMITH" above an hours line
        // are the same three words in the same order, and keeping a real
        // person beats collecting a note.
        var grewNoteBlock = true
        while grewNoteBlock {
            grewNoteBlock = false
            for i in 0..<count where !claimed[i] && !isAddress[i] {
                let besideNote = (i > 0 && isNote[i - 1] && sameFontSizeStrict(i - 1, i, heights: lineHeights))
                    || (i + 1 < count && isNote[i + 1] && sameFontSizeStrict(i, i + 1, heights: lineHeights))
                guard besideNote else { continue }
                let line = lines[i]
                guard isAllCaps(line), !hasDigits(line), !line.contains("@"),
                      !line.lowercased().contains("www"),
                      (2...4).contains(line.split(separator: " ").count),
                      !isSloganLike(line, honorifics: terms.honorifics),
                      // A trade or company word makes the line the title or
                      // company pass's business, and a line spelling the brand
                      // or the email local part is the person or the company —
                      // adjacency alone never outranks that evidence.
                      !containsKeyword(line, keywords: terms.titleKeywords, cjkSubstrings: terms.usesCJKConventions),
                      !containsKeyword(line, keywords: terms.corpKeywords, cjkSubstrings: terms.usesCJKConventions),
                      !inBrandLockup(i, lines: lines, claimed: claimed, heights: lineHeights),
                      domain.isEmpty || !matchesDomain(line, domain: domain),
                      emailLocal.isEmpty || !matchesEmailLocal(line, local: emailLocal)
                else { continue }
                isNote[i] = true
                claimed[i] = true
                grewNoteBlock = true
            }
        }

        // Job title. Lines the model read as a slogan or an address are out:
        // a rejected address line is still not a title ("Navigating Notary
        // Needs" carries the keyword "notary" and would otherwise claim it).
        var titleIndex: Int?
        for i in 0..<count where !claimed[i] && !isAddress[i]
            && !opensLikeTagline(lines[i]) && !isHandle(lines[i]) {
            guard containsKeyword(lines[i], keywords: terms.titleKeywords, cjkSubstrings: terms.usesCJKConventions),
                  !containsKeyword(lines[i], keywords: terms.corpKeywords, cjkSubstrings: terms.usesCJKConventions)
            else { continue }
            // Plenty of cards print the person and the position on one
            // line ("Dr. Joseph Janco, President"). Claiming the whole
            // line as the title loses the person — so when the keyword
            // sits after the comma and the half before it reads as a
            // name, only the tail becomes the title and the head stays
            // in play for the name pass below. That shape is the card's own
            // evidence, so it holds whatever the model called the line —
            // which on exactly these lines is as often "address" as "name".
            if let split = nameTitleSplit(lines[i], terms: terms) {
                card.jobTitle = split.title
                lines[i] = split.name
            } else {
                // A bare title line has only the keyword going for it, so a
                // model hint still overrules it: a rejected address line is
                // not a title ("Navigating Notary Needs" carries the keyword
                // "notary" and would otherwise claim it).
                guard lineHints[i] != .slogan, lineHints[i] != .address else { continue }
                card.jobTitle = lines[i]
                claimed[i] = true
            }
            titleIndex = i
            card.sourceLineIndexes["jobTitle"] = [originals[i]]
            break
        }

        // Person name — scored; requires positive evidence, otherwise left empty.
        var bestNameIndex: Int?
        var bestNameScore = 0
        for i in 0..<count where !claimed[i] && !isAddress[i] {
            let line = lines[i]
            guard line.rangeOfCharacter(from: .decimalDigits) == nil else { continue }
            guard !line.contains("@"), !line.lowercased().contains("www") else { continue }
            // No person's name carries "&" — that's a brand line
            // ("Oakton Cigars, Vapes & More"); leave it to the company scorer.
            guard !line.contains("&") else { continue }
            // A line that printed two numbers listed who to reach on each
            // ("Csaba 732-648-6555 Carlos 443-570-1202"); what the phone pass
            // left is two people's names run together, and claiming it as one
            // person invents somebody the card never names.
            guard !sharedNumberLines.contains(i) else { continue }
            // A person's card prints a full name, not one word. A lone word
            // ("NURU", "MOTARY") is a logo, and the email-local bonus below
            // would otherwise hand it the name slot on a person-less card.
            // CJK names are written without spaces, so they're exempt.
            guard terms.usesCJKConventions || line.split(separator: " ").count >= 2 else { continue }
            // A brand lockup is set as a stack ("ALMOST HEAVEN" / "ANTIQUE
            // CLOCK" / "MUSEUM"); a person's name is one line, never part of
            // a run of three same-size all-caps lines.
            guard !inBrandLockup(i, lines: lines, claimed: claimed, heights: lineHeights) else { continue }
            // A line naming a trade or a company type is what the business
            // does, not who the person is ("MOBILE NOTARY SERVICE"). This is
            // a hard guard, not a score: the personName hint alone clears the
            // threshold below, and the model hands it out inconsistently
            // across runs on exactly these person-less cards.
            guard !containsKeyword(line, keywords: terms.titleKeywords, cjkSubstrings: terms.usesCJKConventions),
                  !containsKeyword(line, keywords: terms.corpKeywords, cjkSubstrings: terms.usesCJKConventions)
            else { continue }
            // Slogans are excluded outright, not just scored down: the email
            // bonus below can rescue a line that fails `isLikelyName`, and a
            // slogan word that happens to sit inside the email local part
            // ("and" in "PanhandleCBD") must not hand a sentence the name.
            guard !isSloganLike(line, honorifics: terms.honorifics), lineHints[i] != .slogan else { continue }
            var score = 0
            if isLikelyName(line, terms: terms) { score += 10 }
            // The model's call clears the threshold on its own (stylized
            // lowercase names fail `isLikelyName`) and outweighs the
            // address-adjacency penalty — names sit next to address blocks all
            // the time — but not the domain-match one: a line spelling the
            // brand is the company even if it reads like a person.
            if lineHints[i] == .personName { score += 20 }
            // On a CJK card the CJK-script name is the primary one — it must
            // beat an all-caps Latin brand line that also looks name-shaped.
            if terms.usesCJKConventions && line.unicodeScalars.contains(where: isCJK) { score += 5 }
            // The bonus assumes the email local part spells the person — but a
            // brand email ("oaktoncigarsandvapes@…") matches its comma-list
            // company line too, and "mingfeng@…" matches "DA FENG
            // ENGINEERING LTD.". A person's name never reads as a list or
            // carries a legal suffix; leave those to the company scorer.
            // The bonus rescues a stylized name that fails `isLikelyName`, so
            // it can't ask for a name shape — but it can ask that every word
            // start on a letter. A logo drawn around a glyph ("(e) mazzanti."
            // over a card whose email is cmazzanti@) matches the local part
            // as squarely as the person does, and being the largest line on
            // the card is exactly what makes it the logo.
            //
            // Read off the cleaned line: the aside a card prints beside the
            // legal name opens on its own bracket or quote ('Timothy "T.J."
            // Fiorillo', "Nidal Alawi (Nick)"), and is not what the test is
            // looking for.
            let wordsOpenOnLetters = cleanNameLine(line, honorifics: terms.honorifics)
                .split(separator: " ")
                .allSatisfy { $0.first?.isLetter == true }
            if !emailLocal.isEmpty && matchesEmailLocal(line, local: emailLocal)
                && wordsOpenOnLetters
                && !line.contains(",")
                && !containsKeyword(line, keywords: terms.corpKeywords, cjkSubstrings: terms.usesCJKConventions) {
                score += 100
            }
            if let titleIndex, abs(i - titleIndex) == 1 { score += 6 }
            if isAdjacentToAddress(i, isAddress: isAddress) { score -= 20 }
            if !domain.isEmpty && matchesDomain(line, domain: domain) { score -= 100 }
            if score > bestNameScore {
                bestNameScore = score
                bestNameIndex = i
            }
        }
        // A stacked name is set one word to a line ("STEVEN" / "LOWELL" /
        // "PITKOFF", "Nodir" / "Ahmedov"), so every line of it fails the
        // two-word guard above and the scorer never sees the person at all —
        // on a card whose trade line happens to read name-shaped ("Fire
        // Alarm") it hands the slot to that instead. Score the run as the one
        // line it is printed to be, on the same formula, so a genuine
        // single-line name still wins.
        //
        // The run needs evidence a plain stack of words doesn't carry: the
        // model calling two of its lines a name, or the email spelling one of
        // them. Four letters minimum on that spelling — a three-letter brand
        // handle ("nur@" under a "NURU" logo) is not a surname.
        func spellsEmailLocal(_ text: String) -> Bool {
            guard emailLocal.count >= 4 else { return false }
            return text.split(separator: " ")
                .map { letters(String($0)) }
                .contains { $0.count >= 4 && (emailLocal.contains($0) || $0.contains(emailLocal)) }
        }

        /// The name score for a run of consecutive lines printed as one
        /// stacked name, or nil when the run isn't one.
        func stackedNameScore(_ run: [Int]) -> Int? {
            guard run.allSatisfy({ !claimed[$0] && !isAddress[$0] }) else { return nil }
            for i in run {
                let line = lines[i]
                guard line.split(separator: " ").count == 1,
                      let first = line.first, first.isUppercase,
                      !hasDigits(line), !line.contains("@"), !line.lowercased().contains("www"),
                      lineHints[i] != .slogan,
                      !containsKeyword(line, keywords: terms.titleKeywords, cjkSubstrings: terms.usesCJKConventions),
                      !containsKeyword(line, keywords: terms.corpKeywords, cjkSubstrings: terms.usesCJKConventions)
                else { return nil }
                let folded = foldedForMatch(line)
                guard !terms.nameBadKeywords.contains(where: { folded.contains($0) }) else { return nil }
            }
            // One name, one font — a stack of unrelated words is not.
            for (a, b) in zip(run, run.dropFirst()) where !sameFontSizeStrict(a, b, heights: lineHeights) {
                return nil
            }
            let joined = run.map { lines[$0] }.joined(separator: " ")
            guard !isSloganLike(joined, honorifics: terms.honorifics) else { return nil }
            let hinted = run.filter { lineHints[$0] == .personName }.count
            let emailMatch = spellsEmailLocal(joined)
            guard hinted >= 2 || emailMatch else { return nil }
            var score = 0
            if isLikelyName(joined, terms: terms) { score += 10 }
            if hinted >= 2 { score += 20 }
            if emailMatch { score += 100 }
            if let titleIndex, run.contains(where: { abs($0 - titleIndex) == 1 }) { score += 6 }
            if run.contains(where: { isAdjacentToAddress($0, isAddress: isAddress) }) { score -= 20 }
            // A stack spelling the website/email brand is the logo, not the
            // holder — unless the brand IS the holder, which the email bonus
            // above pays for ("stevenpitkoff.com").
            if !domain.isEmpty && matchesDomain(joined, domain: domain) { score -= 100 }
            return score
        }

        // The lines a claimed name was printed on: one, or the whole stack.
        var bestNameRun: [Int] = bestNameIndex.map { [$0] } ?? []
        for start in 0..<count {
            // Longest first, so a three-word name isn't claimed as two.
            for length in [3, 2] where start + length <= count {
                guard let score = stackedNameScore(Array(start..<(start + length))),
                      score > bestNameScore else { continue }
                bestNameScore = score
                bestNameIndex = start
                bestNameRun = Array(start..<(start + length))
            }
        }

        var primaryNameScript: NameScript?
        var primaryNameText = ""
        if bestNameScore >= 10, !bestNameRun.isEmpty {
            let nameLine = bestNameRun.map { lines[$0] }.joined(separator: " ")
            let cleaned = cleanNameLine(nameLine, honorifics: terms.honorifics)
            primaryNameScript = dominantScript(cleaned)
            primaryNameText = cleaned
            if terms.usesCJKConventions, let split = splitCJKName(cleaned) {
                card.firstName = split.given
                card.lastName = split.family
            } else {
                let parts = middleInitialDropped(cleaned.split(separator: " ").map(String.init))
                if parts.count >= 2 {
                    card.firstName = parts[0]
                    card.lastName = parts[1...].joined(separator: " ")
                } else {
                    card.firstName = cleaned
                }
            }
            // "Dr." belongs to the person the way a trailing ", MD" does, so
            // the card keeps it as printed. Matching still runs on the bare
            // name (`primaryNameText`), so the honorific can't stop the two
            // sides of a card recognizing the same person.
            let honorific = honorificPrefix(nameLine, honorifics: terms.honorifics)
            if !honorific.isEmpty {
                card.firstName = "\(honorific) \(card.firstName)".trimmingCharacters(in: .whitespaces)
            }
            for i in bestNameRun { claimed[i] = true }
            card.sourceLineIndexes["name"] = bestNameRun.map { originals[$0] }
        }

        // A job title names a person's role, so a card with nobody on it has
        // no title to give: what the title pass found is the trade the
        // business does ("MOBILE NOTARY SERVICE") or a tagline built on the
        // same keyword ("Navigating Notary Needs"). Both carry "notary" and
        // no corp keyword, so only the person decides. The line goes back on
        // the table — the company scorer below is its right owner.
        // `CardIntelligence.fillGaps` applies the same rule (`hasPerson`), so
        // the model cannot put the title back either.
        if card.firstName.isEmpty, card.lastName.isEmpty, let idx = titleIndex, !card.jobTitle.isEmpty {
            card.jobTitle = ""
            card.sourceLineIndexes["jobTitle"] = nil
            claimed[idx] = false
        }

        // A role phrase printed directly above or below the person is that
        // person's title, whatever the model called the line and whatever
        // company words it happens to carry: "Financial Services
        // Representative" and "Commercial Insurance Advisor" are hinted
        // address and read as companies to the keyword tables, and the pass
        // above skips "Head of VC and Family Office" purely on its hint. What
        // separates a role from a trade line is where the role word sits —
        // heading the phrase ("Head of…") or ending it ("…Advisor",
        // "…SALESPERSON") — which is deterministic, unlike the hint.
        //
        // Nothing runs here without a claimed person, so a card that only
        // names its trade ("Navigating Notary Needs") is still left to the
        // company scorer.
        if card.jobTitle.isEmpty, !primaryNameText.isEmpty,
           let firstNameLine = bestNameRun.first, let lastNameLine = bestNameRun.last {
            for i in [firstNameLine - 1, lastNameLine + 1] where (0..<count).contains(i) {
                guard !claimed[i], !isAddress[i] else { continue }
                let line = lines[i]
                let words = line.split(separator: " ").count
                guard !hasDigits(line), !line.contains("@"), !line.lowercased().contains("www"),
                      words <= 7,
                      containsKeyword(line, keywords: terms.titleKeywords, cjkSubstrings: terms.usesCJKConventions)
                else { continue }
                let folded = foldedForMatch(line)
                let tokens = folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
                let rolePositioned = terms.titleKeywords.contains(tokens.last ?? "")
                    || terms.titleKeywords.contains(where: { folded.hasPrefix($0) })
                // A short phrase with no company word in it is a role by
                // elimination; anything longer has to put the role word where
                // a role phrase puts it, or it is prose that merely mentions one.
                guard rolePositioned
                    || (words <= 3
                        && !containsKeyword(line, keywords: terms.corpKeywords, cjkSubstrings: terms.usesCJKConventions))
                else { continue }
                card.jobTitle = line
                claimed[i] = true
                card.sourceLineIndexes["jobTitle"] = [originals[i]]
                break
            }
        }

        // A company name OCR'd onto several lines ("NURU" over "ZIYA",
        // "ALMOST HEAVEN" over "ANTIQUE CLOCK" over "MUSEUM") is scored and
        // claimed as one block, so the whole brand competes — not just its
        // first line.
        func companyContinuation(after idx: Int, headedByLockup lockup: Bool) -> Int? {
            let next = idx + 1
            guard next < count, !claimed[next], !isAddress[next] else { return nil }
            let sub = lines[next]
            let words = sub.split(separator: " ").count
            // A line that is exactly the domain brand is the handle or URL
            // printed again ("nuruziyasuites"), never the next word of the
            // company's name.
            guard domain.isEmpty || letters(sub) != domain else { return nil }
            guard !hasDigits(sub), !sub.contains("@"), !sub.lowercased().contains("www"),
                  (1...6).contains(words),
                  sameFontSize(idx, next, heights: lineHeights),
                  !isSloganLike(sub, honorifics: terms.honorifics)
            else { return nil }
            // Another line of the same all-caps lockup is more of the brand,
            // full stop. The model labels such lines slogan, personName and
            // address more or less at random, so inside a lockup the geometry
            // decides and the hints are ignored.
            if lockup && isAllCaps(sub) { return next }
            // A slogan hint on the line under a logo is the model mislabelling
            // the rest of the brand ("CAPITAL" under a stylized "Ƶeeba"); the
            // trade word it prints is deterministic evidence to the contrary.
            if lineHints[next] == .slogan {
                guard containsKeyword(sub, keywords: terms.corpKeywords, cjkSubstrings: terms.usesCJKConventions)
                else { return nil }
            }
            // A name-shaped continuation is a colleague's name, not the brand.
            guard !isLikelyName(sub, terms: terms) else { return nil }
            // A personName hint normally protects that colleague's name from
            // being folded into the company — but a single word spelling the
            // website/email brand is the brand, whatever the model called it.
            if lineHints[next] == .personName {
                guard words == 1, !domain.isEmpty, matchesDomain(sub, domain: domain) else { return nil }
            }
            return next
        }

        /// The full brand block starting at `idx`: its own line plus every
        /// continuation line, so a three-line lockup folds into one company.
        func companyBlock(from idx: Int) -> [Int] {
            let lockup = inBrandLockup(idx, lines: lines, claimed: claimed, heights: lineHeights)
            var block = [idx]
            while let next = companyContinuation(after: block[block.count - 1], headedByLockup: lockup) {
                block.append(next)
                // Two continuations are enough for any card's brand; more
                // would start swallowing the body text below it.
                if block.count >= 3 { break }
            }
            return block
        }

        /// The brand line above a bare trade word. A lockup that sets the
        /// brand large over its trade in smaller caps ("LUMEN" over "DENTAL")
        /// gives the scorer a keyword bonus on the trade line, and the block
        /// scan only runs downward through lines of the same size — so the
        /// brand is left off the card entirely. It is folded back on here.
        func brandPrefix(before idx: Int) -> Int? {
            guard idx > 0, isBareTradeWord(lines[idx], terms: terms) else { return nil }
            let prev = idx - 1
            guard !claimed[prev], !isAddress[prev] else { return nil }
            let line = lines[prev]
            guard !line.contains("@"), !line.lowercased().contains("www"),
                  (1...3).contains(line.split(separator: " ").count),
                  !isSloganLike(line, honorifics: terms.honorifics),
                  !isLikelyName(line, terms: terms)
            else { return nil }
            // A brand set as a word reads as all caps ("LUMEN" over "DENTAL").
            // One set as a numeral or a letter-and-number mark ("M 20" over
            // "ASSOCIATES", "1031" over "FINANCIAL") has too few letters to —
            // there it is the website that says the line opens the name.
            let condensed = line.lowercased().filter { $0.isLetter || $0.isNumber }
            let opensBrand = condensed.count >= 3 && alnumDomain.hasPrefix(condensed)
            guard (isAllCaps(line) && !hasDigits(line)) || opensBrand else { return nil }
            // The brand heads the lockup: it is never set smaller than the
            // trade word underneath it. Numerals are the exception — their
            // boxes carry no ascender, so a "1031" set flush with "FINANCIAL"
            // measures shorter — and there the website has already spoken.
            if !opensBrand, let above = lineHeights[prev], let below = lineHeights[idx],
               above < below { return nil }
            return prev
        }

        // Company — scored; strongest signal is a match against the website/email domain.
        var bestCompanyIndex: Int?
        var bestCompanyScore = 0
        for i in 0..<count where !claimed[i] && !isAddress[i] {
            let line = lines[i]
            guard !line.contains("@") else { continue }
            let digitCount = line.filter { $0.isNumber }.count
            guard digitCount < 7 else { continue }  // phone-ish garbage can't be a company
            // A company name never opens on a pronoun, for the same reason a
            // job title doesn't: only copy addresses the reader. "An
            // Independent Agent Representing Aflac" is a disclosure line that
            // names the brand — it is not the brand.
            //
            // "The" is the exception the job title doesn't need: plenty of
            // brands open on the definite article ("The Concierge Club", "The
            // Salamanca Sons Transport LLC"), and none of them is copy.
            guard !opensLikeTagline(line, excluding: ["the"]) else { continue }
            // Scored on the full block: "NURU" alone spells four letters of
            // nuruziyasuites.com, "NURU ZIYA" spells eight.
            let lockup = inBrandLockup(i, lines: lines, claimed: claimed, heights: lineHeights)
            let block = companyBlock(from: i).map { lines[$0] }.joined(separator: " ")
            // A slogan hint suppresses a line — except one that spells the
            // website/email brand ("LOCAL LINK" beside golocallink.com, which
            // the model reads as a tagline): deterministic domain evidence
            // outweighs the hint.
            let domainMatched = !domain.isEmpty && matchesDomain(block, domain: domain)
            // A slogan hint suppresses the line — unless deterministic
            // evidence outranks it: the domain, or a logo lockup, whose lines
            // the model labels slogan/name/address more or less at random.
            if lineHints[i] == .slogan && !domainMatched && !lockup { continue }
            var score = 0
            if domainMatched {
                score += 100
                // Among lines that all match the domain, the one spelling
                // most of it is the printed brand: "NURU" is the big logo
                // repeat, "NURU ZIYA" the brand block below it. Restricted to
                // multi-word blocks so a run-together handle line
                // ("nuruziyasuites") — which matches the domain perfectly and
                // is just the URL again — can't outscore the typeset name.
                // Weighted to outrank the first-line bonus below.
                //
                // What earns it is spelling more of the domain than the line
                // heading the block already does. A logo repeated small in a
                // footer above unrelated text ("RE-VIVE" over "Dallas & New
                // York") spells exactly as much of it as the display brand
                // does, and must not beat that brand on what sits underneath.
                let blockOverlap = domainOverlap(block, domain: domain)
                if block.split(separator: " ").count >= 2,
                   blockOverlap > domainOverlap(line, domain: domain) {
                    score += 2 * blockOverlap
                }
                // Spelling the whole brand beats sharing one word with it:
                // "loanDepot" is the logo, "Mortgage Loan Originator" is the
                // role that happens to carry "loan" — and it carries the corp
                // keyword bonus too, which is otherwise enough to win.
                //
                // The run-together handle the card prints as a URL spells the
                // brand as well ("nuruziyasuites"), and is excluded the way
                // the block bonus above excludes it: a logo is typeset — set
                // in more than one word, or carrying a capital of its own —
                // while the handle is one unbroken lowercase token.
                let typeset = line.contains(" ") || line.dropFirst().contains(where: { $0.isUppercase })
                if typeset, letters(line).contains(domain) { score += 20 }
            }
            // A brand email spells its company ("oaktoncigarsandvapes@…"
            // beside "Oakton Cigars, Vapes & More"). Restricted to list-like
            // lines ("&" or comma) so a person's email can never drag the
            // person's own name into the company slot.
            if !emailLocal.isEmpty && matchesEmailLocal(line, local: emailLocal)
                && (line.contains("&") || line.contains(",")) { score += 20 }
            if containsKeyword(line, keywords: terms.corpKeywords, cjkSubstrings: terms.usesCJKConventions) { score += 12 }
            if isAllCaps(line) { score += 6 }
            if i == 0 { score += 4 } else if i == 1 { score += 2 }
            if digitCount > 0 { score -= 4 }
            let tokens = line.split(separator: " ")
            if tokens.count == 1 && line.count <= 3 { score -= 8 }  // small logo fragments ("exp")
            // English brand line on a CJK card ("DA FENG ENGINEERING"): a
            // multi-word all-caps pure-Latin line is almost always the company
            // — it must outscore the local-script company line even when the
            // legal suffix ("LTD.") didn't survive OCR.
            if terms.usesCJKConventions && isAllCaps(line) && tokens.count >= 2
                && !line.unicodeScalars.contains(where: isCJK) { score += 8 }
            if score > bestCompanyScore {
                bestCompanyScore = score
                bestCompanyIndex = i
            }
        }
        // A branded face can print nothing but the trade line ("WITCH FOR
        // HIRE"), which the model reads as a slogan and the scorer therefore
        // skips — leaving the card with no company at all. An all-caps
        // display line is the brand on such a card, so take it as a last
        // resort, never over a scored candidate.
        if bestCompanyIndex == nil {
            bestCompanyIndex = (0..<count).first { i in
                guard !claimed[i], !isAddress[i], lineHints[i] == .slogan else { return false }
                let words = lines[i].split(separator: " ")
                // A trade line reads as a phrase ("WITCH FOR HIRE") — that's
                // why the model called it a slogan. Only an exclamation rules
                // it out: "Call Us Today!" is a call to action, not a brand.
                let exclaims = lines[i].last.map { "!?！？".contains($0) } ?? false
                return isAllCaps(lines[i]) && (2...4).contains(words.count)
                    && !hasDigits(lines[i]) && !exclaims
            }
            if bestCompanyIndex != nil { bestCompanyScore = 4 }
        }

        /// The trade word under a brand. `brandPrefix` folds this same lockup
        /// together when the trade word is what scored ("LUMEN" over
        /// "DENTAL"); a brand that spells the domain scores from the other
        /// end instead ("(e) mazzanti." over "technologies"), and the block
        /// scan can't reach down to it — a trade word is set deliberately
        /// smaller than the logo it sits under, which is what the same-font
        /// gate is there to notice.
        ///
        /// Left off the card it is not merely lost: it is the most prominent
        /// unclaimed line remaining, so `fillGaps` offers it as the job title.
        func tradeSuffix(after idx: Int) -> Int? {
            let next = idx + 1
            guard next < count, !claimed[next], !isAddress[next],
                  isBareTradeWord(lines[next], terms: terms)
            else { return nil }
            // The brand heads the lockup: the trade word under it is never
            // set larger than the brand itself.
            if let above = lineHeights[idx], let below = lineHeights[next], below > above { return nil }
            return next
        }

        /// The neighbouring line that spells the rest of the brand. A logo
        /// lockup sets the name and the trade it heads in two deliberately
        /// different sizes ("SENIOR" over a display-size "Helpers", "NiMBLE"
        /// over "moving solutions"), so the same-font block scan keeps them
        /// apart — which is exactly what stops a company from swallowing the
        /// body text underneath it, and cannot simply be relaxed.
        ///
        /// The domain settles what the sizes cannot: when the claimed line
        /// spells only part of the brand and the line touching it spells the
        /// rest, the two are one name however they are set.
        func brandCompletion(around block: [Int]) -> Int? {
            guard !domain.isEmpty, let head = block.first, let tail = block.last else { return nil }
            let claimedText = block.map { lines[$0] }.joined(separator: " ")
            let claimedOverlap = domainOverlap(claimedText, domain: domain)
            guard claimedOverlap < domain.count else { return nil }
            for i in [head - 1, tail + 1] where (0..<count).contains(i) {
                guard !claimed[i], !isAddress[i] else { continue }
                let line = lines[i]
                // A line that is exactly the domain brand is the handle or URL
                // printed again ("nuruziyasuites"), never the rest of the name —
                // the same rule `companyContinuation` applies to a subtitle. It
                // spells the whole domain, so it clears the overlap test below
                // more easily than the brand line it would be appended to.
                guard letters(line) != domain else { continue }
                guard !hasDigits(line), !line.contains("@"), !line.lowercased().contains("www"),
                      (1...3).contains(line.split(separator: " ").count),
                      !isSloganLike(line, honorifics: terms.honorifics),
                      // A colleague printed beside the logo is not the brand,
                      // whatever letters their name shares with the domain.
                      !isLikelyName(line, terms: terms),
                      domainOverlap(line, domain: domain) >= 3
                else { continue }
                let joined = i < head ? line + " " + claimedText : claimedText + " " + line
                guard domainOverlap(joined, domain: domain) > claimedOverlap else { continue }
                return i
            }
            return nil
        }

        if let idx = bestCompanyIndex, bestCompanyScore >= 4 {
            var company = lines[idx]
            claimed[idx] = true
            var companySources: [Int] = [originals[idx]]
            var companyBlockIndexes = [idx]
            if let brand = brandPrefix(before: idx) {
                company = lines[brand] + " " + company
                claimed[brand] = true
                companySources.insert(originals[brand], at: 0)
                companyBlockIndexes.insert(brand, at: 0)
            }
            // Absorb an adjacent unclaimed subtitle/continuation line
            // ("Criminal & Immigration Law", "Salon · Spa · Italian Restaurant",
            // or the second half of a company name OCR split across two lines)
            // — the same block the scoring above judged.
            for next in companyBlock(from: idx).dropFirst() {
                company += " " + lines[next]
                claimed[next] = true
                companySources.append(originals[next])
                companyBlockIndexes.append(next)
            }
            if let trade = tradeSuffix(after: companyBlockIndexes[companyBlockIndexes.count - 1]) {
                company += " " + lines[trade]
                claimed[trade] = true
                companySources.append(originals[trade])
                companyBlockIndexes.append(trade)
            }
            if let rest = brandCompletion(around: companyBlockIndexes) {
                if rest < companyBlockIndexes[0] {
                    company = lines[rest] + " " + company
                    companySources.insert(originals[rest], at: 0)
                } else {
                    company += " " + lines[rest]
                    companySources.append(originals[rest])
                }
                claimed[rest] = true
            }
            company = company.trimmingCharacters(in: logoJunk)
            company = restoringLogoInitial(company, domain: domain)
            card.company = snappedToDomainSpelling(company, domain: domain)
            card.sourceLineIndexes["company"] = companySources
        }

        // Alternate-language names — bilingual cards print the same person in
        // two scripts ("王伟" over "Wang Wei"). Runs after the company pass so
        // brand lines are already claimed; only name-shaped lines in a script
        // DIFFERENT from the chosen name qualify, so a stray second Latin line
        // can never duplicate a Latin name.
        if let primaryScript = primaryNameScript {
            for i in 0..<count where !claimed[i] && !isAddress[i] {
                let line = lines[i]
                guard line.rangeOfCharacter(from: .decimalDigits) == nil else { continue }
                guard !line.contains("@"), !line.lowercased().contains("www") else { continue }
                guard !isAdjacentToAddress(i, isAddress: isAddress) else { continue }
                if !domain.isEmpty, matchesDomain(line, domain: domain) { continue }
                let script = dominantScript(line)
                guard script != primaryScript, script != .other else { continue }
                let cleaned = cleanNameLine(line, honorifics: terms.honorifics)
                // Same-person check: an alternate is the SAME name in another
                // script. Romanize both and require the token sets to match, so
                // a colleague's name ("Amy Chen" under 王伟) or a department
                // line ("營業部") is never attached to the card holder.
                guard isSameNameTransliterated(cleaned, as: primaryNameText) else { continue }
                if script == .cjk {
                    guard let split = splitCJKName(cleaned) else { continue }
                    card.alternateNames.append(CardName(first: split.given, last: split.family))
                } else {
                    guard isLikelyName(cleaned, terms: terms) else { continue }
                    let parts = cleaned.split(separator: " ").map(String.init)
                    guard parts.count >= 2 else { continue }
                    card.alternateNames.append(CardName(first: parts[0], last: parts[1...].joined(separator: " ")))
                }
                claimed[i] = true
                card.sourceLineIndexes["name", default: []].append(originals[i])
            }
        }

        // A trade line left on the table after the company pass is a note: an
        // all-caps line naming what the business does ("MOBILE NOTARY SERVICE"
        // carries the keyword, but with MOTARY as the company it owns no
        // field). Keyword evidence only — block adjacency was settled before
        // the scoring passes, where it could still protect a real name.
        // Deterministic, so the model's slogan label on exactly these lines
        // doesn't suppress them.
        for i in 0..<count where !claimed[i] && !isAddress[i] {
            let line = lines[i]
            guard isAllCaps(line), !hasDigits(line), !line.contains("@"),
                  (2...4).contains(line.split(separator: " ").count),
                  !isSloganLike(line, honorifics: terms.honorifics) else { continue }
            let isTrade = containsKeyword(line, keywords: terms.titleKeywords, cjkSubstrings: terms.usesCJKConventions)
                || containsKeyword(line, keywords: terms.corpKeywords, cjkSubstrings: terms.usesCJKConventions)
            if isTrade {
                isNote[i] = true
                claimed[i] = true
            }
        }

        // Address — marked lines plus adjacent title-case orphans
        // ("Vienna Tysons Corner" sitting next to a street line is a place, not a person).
        // The orphan must be set in the same font as the address line that
        // qualified it: a display-size slogan sitting above the street line
        // ("LiFE IS LiTE") is a different design element, not a place name.
        for i in 0..<count where !claimed[i] && !isAddress[i] {
            let line = lines[i]
            let words = line.split(separator: " ")
            // A line naming the business or its trade is not a place, however
            // neatly it sits above the street ("Home Mortgage" over the
            // bank's address) — the company scorer is its right owner.
            if containsKeyword(line, keywords: terms.corpKeywords, cjkSubstrings: terms.usesCJKConventions) { continue }
            // Nor is a bare role. A card that stacks its titles ("Associate
            // Vice President" / "Wealth Manager" / "Partner") sets the last
            // of them flush against the address block in the same body font,
            // and the geometry alone would read it as a place name — leaving
            // the address opening on "Partner, 2 Grand Central Tower".
            if containsKeyword(line, keywords: terms.titleKeywords, cjkSubstrings: terms.usesCJKConventions) { continue }
            if adjacentAddressIndexes(i, isAddress: isAddress)
                .contains(where: { sameFontSize(i, $0, heights: lineHeights) })
                && (1...4).contains(words.count)
                && line.rangeOfCharacter(from: .decimalDigits) == nil
                && words.allSatisfy({ $0.first?.isUppercase == true }) {
                isAddress[i] = true
            }
        }
        let addressIndexes = (0..<count).filter { isAddress[$0] && !claimed[$0] }
        if !addressIndexes.isEmpty {
            card.address = addressIndexes
                .map { strippingAddressLabel(lines[$0]).trimmingCharacters(in: componentJunk) }
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
            card.sourceLineIndexes["address"] = addressIndexes.map { originals[$0] }
        }

        // Notes, one card line each, in card order — as printed, like every
        // other field. A line split with a neighbouring field contributes the
        // note half only; its source index is shared, as the email pass does.
        let noteIndexes = (0..<count).filter { isNote[$0] || splitNoteTexts[$0] != nil }
        if !noteIndexes.isEmpty {
            card.notes = noteIndexes.map { splitNoteTexts[$0] ?? lines[$0] }.joined(separator: "\n")
            card.sourceLineIndexes["notes"] = noteIndexes.map { originals[$0] }
        }

        // Name-shaped lines with their box heights — the claimed primary name
        // first, then unclaimed leftovers. The side merger uses the heights to
        // pick the display-size name as the company when a branded face
        // prints two names (a founder under a big "BetterBody MD").
        if let idx = bestNameIndex, bestNameScore >= 10 {
            card.nameShapedLines.append(NameShapedLine(text: primaryNameText, height: lineHeights[idx]))
        }
        for i in 0..<count where !claimed[i] && !isAddress[i] && lineHints[i] != .slogan {
            let line = lines[i]
            guard line.rangeOfCharacter(from: .decimalDigits) == nil,
                  !line.contains("@"), !line.lowercased().contains("www"),
                  isLikelyName(line, terms: terms) else { continue }
            card.nameShapedLines.append(
                NameShapedLine(text: cleanNameLine(line, honorifics: terms.honorifics), height: lineHeights[i])
            )
        }

        applyCrossFieldSpelling(to: &card, emailLocal: emailLocal)
        return card
    }

    /// Two fields spell the same name, and one of them is typeset plainly.
    /// A surname set in a script or display face is read loosely ("Niyazor"
    /// for Niyazov) while the email carrying it is body text; an "l" opening
    /// an email local part is read as "I" in many faces, and there a single
    /// wrong letter makes the address undeliverable. Both corrections require
    /// the two fields to agree everywhere but the one letter, so the card
    /// itself proves the reading.
    private static func applyCrossFieldSpelling(to card: inout ParsedCard, emailLocal: String) {
        let printedSurname = letters(card.lastName)
        if printedSurname.count >= 5, emailLocal.count == printedSurname.count + 1,
           let initial = letters(card.firstName).first, emailLocal.first == initial {
            let tail = String(emailLocal.dropFirst())
            if editDistance(tail, printedSurname) == 1 {
                // One letter changes; the case the card set does not.
                card.lastName = isAllCaps(card.lastName)
                    ? tail.uppercased()
                    : tail.prefix(1).uppercased() + tail.dropFirst()
            }
        }
        // Re-read the surname: the pass above may just have respelled it, and
        // the email has to agree with the name the card ends up carrying.
        let surname = letters(card.lastName)
        if card.email.hasPrefix("I"), !card.firstName.isEmpty, !surname.isEmpty {
            let corrected = "l" + card.email.dropFirst()
            let local = corrected.split(separator: "@").first.map { letters(String($0)) } ?? ""
            if local == letters(card.firstName).prefix(1) + surname { card.email = corrected }
        }
    }

    // MARK: - Phones

    private struct PhoneCandidate {
        let index: Int
        var number: String
        let ext: String
        let digits: String
        let kind: CardPhone.Kind
    }

    /// Extracts every number on the card and returns the indices of lines that
    /// printed more than one of them — what such a line leaves behind is the
    /// names or labels the numbers belonged to ("Csaba 732-648-6555 Carlos
    /// 443-570-1202"), never one person, so the name pass has to know.
    @discardableResult
    private static func extractPhones(lines: inout [String], originals: [Int], claimed: inout [Bool], terms: CardTerms, into card: inout ParsedCard) -> Set<Int> {
        var candidates: [PhoneCandidate] = []
        var sharedNumberLines: Set<Int> = []
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.phoneNumber.rawValue)

        for i in 0..<lines.count where !claimed[i] {
            let line = lines[i]
            let folded = foldedForMatch(line)
            let labeledFax = containsKeyword(line, keywords: terms.faxLabels, cjkSubstrings: terms.usesCJKConventions)
                || folded.hasPrefix("f:") || folded.hasPrefix("f ")
            // Skip tax/registration ids ("統編 / 54100000", "VAT 123…") — the
            // iOS detector happily reads them as phone numbers.
            if containsKeyword(line, keywords: taxIdLabels, cjkSubstrings: true) { continue }
            // Same for professional licence numbers ("NY LIC#: 1600116990",
            // "NMLS#1085033"): a ten-digit licence is indistinguishable from a
            // phone number to the detector, and the label is what says which.
            if containsKeyword(line, keywords: licenseIdLabels) { continue }

            // NSDataDetector won't recognize the compact "703-555-1234x8"
            // form at all — give the x some room before detecting.
            var detectable = line.replacingOccurrences(
                of: #"(?i)(?<=[0-9])x(?=[0-9])"#, with: " x", options: .regularExpression
            )
            // OCR loses the opening parenthesis of an area code often enough
            // to matter ("(908) 752-8574" reads as "908) 752-8574"). The
            // detector then starts at the ")" and the number is stored without
            // its area code — a wrong number, not a missing one. Restored only
            // on a line whose parentheses genuinely don't balance, so a
            // correctly read "(908) 752-8574" is never touched.
            if detectable.filter({ $0 == ")" }).count > detectable.filter({ $0 == "(" }).count {
                detectable = detectable.replacingOccurrences(
                    of: #"(?<![0-9)])([0-9]{3})\)"#, with: "($1)", options: .regularExpression
                )
            }
            let range = NSRange(location: 0, length: detectable.utf16.count)
            // Every number on the line, not just the first: one line often
            // carries two ("(571) 237-5763 & (571) 519-9070", "tel / fax").
            var detected = detector?.matches(in: detectable, options: [], range: range)
                .compactMap(\.phoneNumber) ?? []
            // Some label prefixes blind the detector entirely ("Cep: +90 532 123
            // 45 67" finds nothing, the bare number detects fine) — retry on the
            // part after the label's colon.
            if detected.isEmpty, let colon = detectable.firstIndex(of: ":") {
                let after = String(detectable[detectable.index(after: colon)...])
                let afterRange = NSRange(location: 0, length: after.utf16.count)
                detected = detector?.matches(in: after, options: [], range: afterRange)
                    .compactMap(\.phoneNumber) ?? []
            }
            // "Mobile / 0921 000 000", "Tel. 07 000 0000" — a known phone label
            // followed by nothing but a number IS a phone, even when the
            // detector is blinded by the label or doesn't know the local
            // format. Restricted to phone labels so "統編 / 54100000"-style
            // tax/registration ids can never sneak in.
            if detected.isEmpty, let number = numberAfterPhoneLabel(in: line, terms: terms) {
                detected = [number]
            }
            guard !detected.isEmpty else { continue }
            if detected.count > 1 { sharedNumberLines.insert(i) }
            let labeledMobile = containsKeyword(line, keywords: terms.mobileLabels, cjkSubstrings: terms.usesCJKConventions)
                || folded.hasPrefix("m:") || folded.hasPrefix("m ") || folded.hasPrefix("c:")
            let kind: CardPhone.Kind = labeledFax ? .fax : (labeledMobile ? .mobile : .phone)
            // An extension belongs to the number it follows; on a line printing
            // two numbers there is no telling which, so claim none.
            let ext = detected.count == 1 ? extensionNumber(in: line, terms: terms) : ""

            for var number in detected {
                // NSDataDetector encodes extensions as ";8" — strip and re-attach as a
                // dialable pause ("," works in every dialer; ";" means wait and confuses users).
                if let sep = number.firstIndex(where: { $0 == ";" || $0 == "," }) {
                    number = String(number[..<sep])
                }
                number = trimmingGreedyTail(number, detector: detector)
                let digits = number.filter { $0.isNumber }
                guard digits.count >= 7 else { continue }
                // iOS's detector reads postal codes like "1000-001" as phone numbers;
                // don't let them steal the address line. Real phones with country
                // codes have 8+ digits and are unaffected.
                if digits.count < 8,
                   terms.postalPatterns.contains(where: { number.range(of: $0, options: .regularExpression) != nil }) { continue }
                candidates.append(PhoneCandidate(index: i, number: number, ext: ext, digits: digits, kind: kind))
            }
        }
        guard !candidates.isEmpty else { return sharedNumberLines }

        // Dedupe by digits — the same number printed twice (with and without an
        // extension) must not fill both phone and mobile. Prefer the entry with ext.
        var unique: [PhoneCandidate] = []
        for candidate in candidates {
            if let existing = unique.firstIndex(where: { $0.digits == candidate.digits }) {
                if !candidate.ext.isEmpty && unique[existing].ext.isEmpty {
                    unique[existing] = candidate
                }
            } else {
                unique.append(candidate)
            }
        }

        // The raw match is what `residueAfterExcising` looks for in the line,
        // so normalization happens here, on the way into storage, not on the
        // candidate. The extension rides behind the "," pause as before.
        func format(_ c: PhoneCandidate) -> String {
            let number = storedNumber(c.number)
            return c.ext.isEmpty ? number : "\(number),\(c.ext)"
        }

        // Every number survives, in card order, with the kind its label gave
        // it. Only one thing is guessed: when the card names no mobile, its
        // second voice number is the one to reach the person on — a direct
        // line beside a main line, or simply a mobile the card didn't label —
        // so it takes the mobile kind.
        var kinds = unique.map(\.kind)
        if kinds.count >= 2, !kinds.contains(.mobile),
           let second = kinds.indices.dropFirst().first(where: { kinds[$0] == .phone }) {
            kinds[second] = .mobile
        }
        card.phones = zip(unique, kinds).map { CardPhone(kind: $1, number: format($0)) }

        // Overlay attribution, per kind: every source line carrying a number
        // of that kind (duplicate printings included).
        for kind in CardPhone.Kind.allCases {
            let digits = Set(zip(unique, kinds).filter { $1 == kind }.map { $0.0.digits })
            let sources = candidates.filter { digits.contains($0.digits) }.map { originals[$0.index] }
            if !sources.isEmpty { card.sourceLineIndexes[kind.rawValue] = sources }
        }
        // Vision merges columns: "(571) 340-3445 2946Q Chain Bridge Road" must
        // not lose the street to the phone claim — leave the residue for the
        // address marker. Label-only leftovers ("Mobile /", "ext. 8") are not
        // residue; those lines are claimed whole, as before.
        var excised = Set<Int>()
        for index in candidates.map(\.index) where excised.insert(index).inserted {
            let numbers = candidates.filter { $0.index == index }.map(\.number)
            if let residue = residueAfterExcising(numbers, from: lines[index], terms: terms) {
                lines[index] = residue
            } else {
                claimed[index] = true
            }
        }
        return sharedNumberLines
    }

    /// The part of a line left after excising the claimed email or phone
    /// matches, or nil when nothing meaningful remains. Meaningful means some
    /// token of 4+ characters beyond phone/fax labels and extension markers —
    /// so a street or city sharing the line survives, while separators, labels,
    /// and stray extension digits don't resurrect the line.
    private static func residueAfterExcising(_ matches: [String], from line: String, terms: CardTerms) -> String? {
        var residue = line
        var excisedAny = false
        for match in matches {
            guard let range = residue.range(of: match) else { continue }
            residue.removeSubrange(range)
            excisedAny = true
        }
        guard excisedAny else { return nil }
        residue = residue.trimmingCharacters(in: columnSeparators)
        let labels = phoneLabels + terms.mobileLabels + terms.faxLabels
            + ["ext", "extension"] + phoneQualifiers
        let meaningful = residue.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .contains { $0.count >= 4 && !labels.contains($0.lowercased()) }
        return meaningful ? residue : nil
    }

    /// Characters that divide columns sharing one OCR line, trimmed off a
    /// residue's edges.
    private static let columnSeparators = CharacterSet(charactersIn: "|/&•·—–-,;:").union(.whitespaces)

    /// How a phone number is stored, wherever it was read: digits only, since
    /// printed dashes, dots, parentheses and spaces are typography rather than
    /// part of the number. A leading "+" is kept — it is dialing information,
    /// not formatting. Every path that stores a number goes through here, so
    /// scanned and dictated cards compare equal.
    static func storedNumber(_ raw: String) -> String {
        let digits = raw.filter(\.isNumber)
        return raw.contains("+") ? "+\(digits)" : digits
    }

    /// Where a merged OCR line is cut into the columns it came from. Narrower
    /// than `columnSeparators`: a comma or dash sits inside an address, and a
    /// slash inside "24/7" itself.
    private static let noteColumnSeparators = CharacterSet(charactersIn: "|•·")

    /// Whether the text prints an availability phrase from the language table.
    private static func matchesAvailability(_ text: String, terms: CardTerms) -> Bool {
        terms.availabilityPatterns.contains {
            text.range(of: $0, options: .regularExpression) != nil
        }
    }

    /// Whether the line opens with a specialty phrase ("Specializing in …").
    private static func isSpecialtyLine(_ line: String, terms: CardTerms) -> Bool {
        let folded = foldedForMatch(line)
        return terms.specialtyPrefixes.contains { folded.hasPrefix($0) }
    }

    /// Business/tax registration labels whose trailing digits are ids, not
    /// phones ("統編" is Taiwan's unified business number).
    private static let taxIdLabels = ["統編", "统编", "統一編號", "统一编号", "vat", "tax id"]

    /// Professional licence and registration labels whose trailing digits are
    /// id numbers, not phones — a home inspector's "NY LIC#: 1600116990" and a
    /// loan officer's "NMLS#1085033" are both ten digits long, exactly the
    /// shape the detector is looking for. Only labels that never introduce a
    /// telephone number belong here.
    private static let licenseIdLabels = ["lic", "licence", "license", "nmls"]

    /// Words that only ever qualify a phone label ("Phone (Main)", "Direct
    /// Line", "Toll Free", "Call:", "Non-emergency line"). Left behind when
    /// the number is claimed, they are label leftovers, not card content —
    /// without this the company scorer absorbs "Phone (Main)" as a subtitle,
    /// and "911 Non-emergency line" rides into the address.
    private static let phoneQualifiers = [
        "main", "direct", "office", "work", "home", "toll", "free", "line", "desk",
        "call", "emergency",
    ]

    /// Generic telephone labels seen on cards worldwide; mobile-specific
    /// labels live in `CardTerms.mobileLabels`.
    private static let phoneLabels = [
        "tel", "telephone", "phone", "telefon", "telefono", "teléfono",
        "telefone", "телефон", "тел", "هاتف", "电话", "電話"
    ]

    /// Vision can merge an address column onto the phone line and lose the
    /// divider ("(571) 340-3445 | 2946Q Chain Bridge Rd" reads as
    /// "(571) 340-3445 29460 Chain Bridge Rd"), and NSDataDetector then
    /// swallows the street number into the phone match. No phone without an
    /// international prefix carries more than 11 digits — drop trailing
    /// space-separated chunks while the head still detects as a phone on its own.
    private static func trimmingGreedyTail(_ number: String, detector: NSDataDetector?) -> String {
        var number = number
        while number.filter({ $0.isNumber }).count > 11,
              !number.hasPrefix("+"), !number.hasPrefix("00"),
              let cut = number.range(of: #"\s+\S+$"#, options: .regularExpression) {
            let head = String(number[..<cut.lowerBound])
            let range = NSRange(location: 0, length: head.utf16.count)
            guard let redetected = detector?.firstMatch(in: head, options: [], range: range)?.phoneNumber,
                  redetected.filter({ $0.isNumber }).count >= 7 else { return number }
            number = redetected
        }
        return number
    }

    /// "Mobile / 0921 000 000" → "0921 000 000". Anchored at both ends: a
    /// phone/mobile label, one optional separator, then digits with common
    /// grouping characters only — so a label followed by prose, or a non-phone
    /// label like "統編", never matches.
    private static func numberAfterPhoneLabel(in line: String, terms: CardTerms) -> String? {
        let labels = (phoneLabels + terms.mobileLabels)
            .map { NSRegularExpression.escapedPattern(for: $0) }
            .joined(separator: "|")
        let pattern = #"(?i)^\s*(?:"# + labels + #")\s*[/:.\-–|]?\s*(\+?[0-9][0-9\s().\-–]*)\s*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(location: 0, length: line.utf16.count)
        guard let m = regex.firstMatch(in: line, options: [], range: range),
              let r = Range(m.range(at: 1), in: line) else { return nil }
        return String(line[r]).trimmingCharacters(in: .whitespaces)
    }

    /// Extracts "ext. 8" / "extension 8" / "доб. 8" / "x8" from a line.
    private static func extensionNumber(in line: String, terms: CardTerms) -> String {
        // "x" needs a lookbehind, not \b: digit→x is not a word boundary, so
        // \bx could never match the compact "1234x8" form. The lookbehind
        // still rejects "x" inside words ("Box 8").
        let labels = terms.extensionLabels.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        let pattern = #"(?i)(?:\b(?:"# + labels + #")|(?<![A-Za-z])x)[\s.:#]*([0-9]{1,6})\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return "" }
        let range = NSRange(location: 0, length: line.utf16.count)
        guard let m = regex.firstMatch(in: line, options: [], range: range),
              let r = Range(m.range(at: 1), in: line) else { return "" }
        return String(line[r])
    }

    // MARK: - Line classification

    /// Opening hours ("Open: Fri-Sat. & Sun. 10-4", "Mon-Fri 9-5"). A day
    /// name alone is not enough — "Sun City, AZ" is a place — so the line
    /// must also carry an hours word or a clock range.
    static func isBusinessHours(_ line: String) -> Bool {
        let dayPattern = #"(?i)\b(mon|tue|tues|wed|weds|thu|thur|thurs|fri|sat|sun)\b"#
        guard line.range(of: dayPattern, options: .regularExpression) != nil else { return false }
        if line.range(of: #"(?i)\b(open|hours|closed)\b"#, options: .regularExpression) != nil { return true }
        // A clock range: "10-4", "9:00 - 5:30", "9am-5pm".
        return line.range(
            of: #"(?i)\b\d{1,2}(:\d{2})?\s*(am|pm)?\s*[-–—]\s*\d{1,2}(:\d{2})?\s*(am|pm)?\b"#,
            options: .regularExpression
        ) != nil
    }

    /// A quality-certification stamp ("ISO 9001:2015"). Factual business text,
    /// so it keeps as a note — but left on the table its digits anchor an
    /// address block around the logo it is printed inside.
    static func isCertification(_ line: String) -> Bool {
        line.range(of: #"(?i)\bISO\s?\d{3,5}\s*(:\s*\d{4})?\b"#, options: .regularExpression) != nil
    }

    private static func isSMSInstruction(_ line: String) -> Bool {
        let pattern = #"(?i)\btext\b.{0,40}?\bto\b[\s:]*[0-9]{3,6}\b"#
        return line.range(of: pattern, options: .regularExpression) != nil
    }

    private static func looksLikeAddress(_ line: String, terms: CardTerms) -> Bool {
        if containsKeyword(line, keywords: terms.streetKeywords, cjkSubstrings: terms.usesCJKConventions)
            && line.rangeOfCharacter(from: .decimalDigits) != nil { return true }
        if terms.streetNumberLeading {
            // "123 Main" / "12 rue de la Paix" leading street number, or a
            // range of them where a business holds several units
            // ("301-304, Princes' Business Skypark").
            if line.range(of: #"^\d{2,6}(-\d{1,6})?[,\s]\s*\p{L}"#, options: .regularExpression) != nil { return true }
            // A single leading digit is as often a map-pin glyph misread as a
            // house number ("9 Australia" under a locations row), so it needs
            // a second word to prove a street line ("5 Bryant Park Place").
            if line.range(of: #"^\d\s+\p{L}[\p{L}'’.-]*\s+\p{L}"#, options: .regularExpression) != nil { return true }
        } else {
            // "Musterstraße 12" / "ул. Ленина, 5" trailing house number
            if line.range(of: #"\p{L}[\s,.:]+\d{1,5}[A-Za-z]?\s*$"#, options: .regularExpression) != nil { return true }
        }
        // Postal code: shared 5-digit rule plus language-specific shapes
        if line.range(of: #"\b\d{5}(-\d{4})?\b"#, options: .regularExpression) != nil { return true }
        for pattern in terms.postalPatterns {
            if line.range(of: pattern, options: .regularExpression) != nil { return true }
        }
        // "City, ST" state abbreviation — but "Kambiz Tajkarimi, MD" has the
        // exact same shape (MD is both Maryland and a medical credential), so
        // a name-shaped line whose suffix is a known credential is a person,
        // not a place. Keying on the credential list keeps multi-word cities
        // ("Falls Church, VA") classified as addresses.
        if terms.usesStateAbbreviations,
           let match = line.range(of: #",\s*[A-Z]{2}\b"#, options: .regularExpression),
           !(credentialAbbreviations.contains(String(line[match].suffix(2)))
             && isLikelyName(line, terms: terms)) { return true }
        if line.lowercased().contains("p.o. box") || line.lowercased().contains("po box") { return true }
        return false
    }

    /// Two-letter credentials that collide with US state abbreviations on
    /// "Name, XX" lines. Only these exempt a name-shaped line from the
    /// state-abbreviation address rule.
    private static let credentialAbbreviations: Set<String> = [
        "MD", "DO", "RN", "NP", "PA", "OD", "JD", "DC", "EA",
    ]

    static func hasDigits(_ text: String) -> Bool {
        text.rangeOfCharacter(from: .decimalDigits) != nil
    }

    /// Stray bracket/separator characters OCR leaves at the edge of an address
    /// component (") Yeni Çarşı Cad." from a map-pin glyph read as a paren).
    private static let componentJunk = CharacterSet(charactersIn: ")]}>([{<.,;:|/•·—–").union(.whitespaces)

    private static func isAdjacentToAddress(_ index: Int, isAddress: [Bool]) -> Bool {
        !adjacentAddressIndexes(index, isAddress: isAddress).isEmpty
    }

    /// The address-marked neighbours of `index`, so callers can compare against
    /// the specific line that makes `index` address-adjacent.
    private static func adjacentAddressIndexes(_ index: Int, isAddress: [Bool]) -> [Int] {
        var result: [Int] = []
        if index > 0 && isAddress[index - 1] { result.append(index - 1) }
        if index + 1 < isAddress.count && isAddress[index + 1] { result.append(index + 1) }
        return result
    }

    /// A business card sets one field in one font at one size. Two OCR lines
    /// belong to the same field only when their glyph heights are within
    /// `fontSizeTolerance` of each other.
    ///
    /// Returns true when geometry is unavailable (pasted text, tests), so the
    /// text-only path behaves exactly as it did before heights existed.
    private static func sameFontSize(_ a: Int, _ b: Int, heights: [CGFloat?]) -> Bool {
        guard let ha = heights[a], let hb = heights[b], ha > 0, hb > 0 else { return true }
        return sameFontSizeStrict(a, b, heights: heights)
    }

    /// `sameFontSize` for callers whose whole argument is the geometry: a line
    /// joins a block because it is *measurably* set in the block's font. Without
    /// heights there is no such evidence, so this returns false rather than
    /// waving the line through.
    private static func sameFontSizeStrict(_ a: Int, _ b: Int, heights: [CGFloat?]) -> Bool {
        guard let ha = heights[a], let hb = heights[b], ha > 0, hb > 0 else { return false }
        return max(ha, hb) / min(ha, hb) <= 1 + fontSizeTolerance
    }

    /// Leading "Address:"-style labels ("Add: 123 Main St", "Адрес: ул.
    /// Ленина 5", "地址：..."). The label is redundant once the line lands in
    /// the address field. Recognized only with a following colon, so ordinary
    /// words at the start of a street line are never eaten.
    private static let addressLabelPattern =
        #"(?i)^\s*(?:address|addr|add|adresse|adres|direccion|dirección|endereco|endereço|адрес|адреса|العنوان|عنوان|地址)\s*[:：]\s*"#

    private static func strippingAddressLabel(_ line: String) -> String {
        guard let range = line.range(of: addressLabelPattern, options: .regularExpression) else { return line }
        return String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
    }

    /// Folds a line the way `CardTerms` entries are stored: lowercase, diacritics
    /// stripped, Turkish dotless ı mapped to i ("MÜDÜR" → "mudur", "Straße" →
    /// "strasse", "Дизайнер" → "дизаинер").
    static func foldedForMatch(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "ı", with: "i")
    }

    /// Word-boundary keyword check: case/diacritic-folded, punctuation-insensitive,
    /// supports multi-word keywords. With `cjkSubstrings`, keywords that contain
    /// CJK characters also match as plain substrings — Chinese has no spaces to
    /// bound on ("有限公司" inside "东方科技有限公司"). Latin keywords stay
    /// word-bounded in every mode, or "st" would match "consulting".
    static func containsKeyword(_ line: String, keywords: [String], cjkSubstrings: Bool = false) -> Bool {
        let normalized = " " + foldedForMatch(line)
            .map { $0.isLetter || $0.isNumber ? String($0) : " " }
            .joined()
            .split(separator: " ")
            .joined(separator: " ") + " "
        if keywords.contains(where: { normalized.contains(" \($0) ") }) { return true }
        guard cjkSubstrings else { return false }
        let folded = foldedForMatch(line)
        return keywords.contains { keyword in
            keyword.unicodeScalars.contains(where: isCJK) && folded.contains(keyword)
        }
    }

    /// A line that is nothing but the trade it names — "DENTAL", "LAW
    /// OFFICES". Never a company name on its own: whatever brand it belongs
    /// to is printed on another line.
    private static func isBareTradeWord(_ line: String, terms: CardTerms) -> Bool {
        let words = foldedForMatch(line)
            .map { $0.isLetter || $0.isNumber ? String($0) : " " }
            .joined()
            .split(separator: " ")
            .map(String.init)
        guard (1...2).contains(words.count) else { return false }
        return words.allSatisfy { terms.corpKeywords.contains($0) }
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        (0x3000...0x9FFF).contains(scalar.value) || (0xF900...0xFAFF).contains(scalar.value)
    }

    /// Writing systems distinguished for alternate-name detection. Coarse on
    /// purpose: it only needs to answer "is this line the same name in another
    /// script", not identify the language.
    enum NameScript {
        case latin, cyrillic, arabic, cjk, other
    }

    static func dominantScript(_ s: String) -> NameScript {
        var counts: [NameScript: Int] = [:]
        for scalar in s.unicodeScalars {
            let script: NameScript
            switch scalar.value {
            case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F: script = .latin
            case 0x400...0x4FF, 0x500...0x52F: script = .cyrillic
            case 0x600...0x6FF, 0x750...0x77F: script = .arabic
            default:
                guard isCJK(scalar) else { continue }
                script = .cjk
            }
            counts[script, default: 0] += 1
        }
        return counts.max { $0.value < $1.value }?.key ?? .other
    }

    /// Cross-script same-person check: both renderings romanized (ICU
    /// Any-Latin), diacritics stripped, compared as token sets — the smaller
    /// set must be contained in the larger. "Wang Wei" matches 王伟 ("wáng
    /// wěi") and "Ivan Petrov" matches Иван Петров, while another person's
    /// name shares at most a single token and is rejected.
    static func isSameNameTransliterated(_ a: String, as b: String) -> Bool {
        let ta = romanizedTokens(a)
        let tb = romanizedTokens(b)
        guard !ta.isEmpty, !tb.isEmpty else { return false }
        return ta.intersection(tb).count >= min(ta.count, tb.count)
    }

    private static func romanizedTokens(_ s: String) -> Set<String> {
        let latin = s.applyingTransform(StringTransform("Any-Latin"), reverse: false) ?? s
        let folded = latin.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        return Set(folded.split(whereSeparator: { !$0.isLetter }).map(String.init))
    }

    private static func letters(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter }
    }

    /// True when a line's words appear in the email's local part
    /// ("Jordan Reeves" vs "jordan.reeves@" or "jreeves@").
    private static func matchesEmailLocal(_ line: String, local: String) -> Bool {
        guard local.count >= 3 else { return false }
        let tokens = line.lowercased()
            .split(separator: " ")
            .map { letters(String($0)) }
            .filter { $0.count >= 3 }
        return tokens.contains { local.contains($0) || $0.contains(local) }
    }

    /// The longest label of the website/email host ("vantagelogistics.com" →
    /// "vantagelogistics", "lo.citizensbank.com/rsalem" → "citizensbank").
    private static func brandHostLabel(website: String, email: String) -> String {
        var host = website.lowercased()
        if host.isEmpty, let at = email.firstIndex(of: "@") {
            host = String(email[email.index(after: at)...]).lowercased()
        }
        guard !host.isEmpty else { return "" }
        host = host.replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
            .replacingOccurrences(of: "www.", with: "")
        if let slash = host.firstIndex(of: "/") { host = String(host[..<slash]) }
        return host.components(separatedBy: ".").max { $0.count < $1.count } ?? ""
    }

    /// Extracts the brand portion of the website/email domain ("vantagelogistics.com" → "vantagelogistics").
    private static func brandDomain(website: String, email: String) -> String {
        let brand = letters(brandHostLabel(website: website, email: email))
        return brand.count >= 4 ? brand : ""
    }

    /// `brandDomain` keeping the digits, which is what a logo set as a numeral
    /// spells ("m20associates.com" → "m20associates", so the "M 20" above
    /// "ASSOCIATES" can be recognized as the head of the brand).
    private static func brandDomainWithDigits(website: String, email: String) -> String {
        let brand = brandHostLabel(website: website, email: email)
            .filter { $0.isLetter || $0.isNumber }
        return brand.count >= 4 ? brand : ""
    }

    /// Marks a logo leaves at the edge of the company line: a registered-mark
    /// glyph read as an asterisk ("TeamLogicIT*"), a rule or bullet read as a
    /// dash ("- TeamLogicIT", "* Citizens"). Trimmed at the edges only —
    /// inside the name they are the name ("1-800-GOT-JUNK?") — and never the
    /// full stop of a legal abbreviation ("CDN Software Solutions Pvt. Ltd.").
    private static let logoJunk = CharacterSet(charactersIn: "*•·|—–-:;").union(.whitespaces)

    /// A logo whose opening letter is drawn as a graphic reads to OCR as the
    /// word without it (a stylized Ƶ leaves "eeba" for Zeeba). When the
    /// website or email brand carries the printed word one or two characters
    /// in, those characters are what the logo drew — restore them.
    private static func restoringLogoInitial(_ company: String, domain: String) -> String {
        let words = company.split(separator: " ").map(String.init)
        guard !domain.isEmpty, let first = words.first else { return company }
        // Only a word OCR read as starting mid-word can have lost its opening
        // glyph. One that starts on a capital is complete as printed, however
        // much more of the domain the brand spells elsewhere ("LOCAL LINK" on
        // a golocallink.com card is the company as the card sets it).
        // Nor one that starts lowercase but carries capitals of its own: what
        // a stylized initial leaves behind is read as body text, all in one
        // case ("eeba"), while "iPhone Repair" on an myiphonerepair.com card
        // is set that way on purpose.
        guard first.first?.isLowercase == true,
              !first.contains(where: { $0.isUppercase })
        else { return company }
        let condensed = letters(first)
        guard condensed.count >= 4, !domain.hasPrefix(condensed),
              let found = domain.range(of: condensed),
              (1...2).contains(domain.distance(from: domain.startIndex, to: found.lowerBound))
        else { return company }
        // The restored letters open the name, so they carry its capital.
        let missing = String(domain[domain.startIndex..<found.lowerBound])
        let restored = missing.prefix(1).uppercased() + missing.dropFirst() + first
        return ([restored] + words.dropFirst()).joined(separator: " ")
    }

    /// A one-letter misread in a display face ("akgee" for a logo whose card
    /// also prints akqee.com) respelled from the domain, which OCR read off
    /// body text and can be trusted. Only an exact single-letter difference
    /// over the whole company qualifies.
    private static func snappedToDomainSpelling(_ company: String, domain: String) -> String {
        let condensed = letters(company)
        guard condensed.count >= 4, condensed != domain,
              editDistance(condensed, domain) == 1,
              company.split(separator: " ").count == 1
        else { return company }
        guard let first = company.first else { return company }
        // The respelling changes one letter, not how the card sets the word:
        // a logo printed in caps stays in caps ("AKGEE" → "AKQEE").
        if isAllCaps(company) { return domain.uppercased() }
        return first.isUppercase ? domain.prefix(1).uppercased() + domain.dropFirst() : domain
    }

    /// Levenshtein distance, shared with `CardIntelligence`'s model guards.
    static func editDistance(_ a: String, _ b: String) -> Int {
        if a.isEmpty || b.isEmpty { return a.count + b.count }
        if a == b { return 0 }
        let a = Array(a), b = Array(b)
        var row = Array(0...b.count)
        for i in 1...a.count {
            var previous = row[0]
            row[0] = i
            for j in 1...b.count {
                let substitution = previous + (a[i - 1] == b[j - 1] ? 0 : 1)
                previous = row[j]
                row[j] = min(substitution, row[j] + 1, row[j - 1] + 1)
            }
        }
        return row[b.count]
    }

    /// True when a line plausibly names the same brand as the domain.
    private static func matchesDomain(_ line: String, domain: String) -> Bool {
        guard domain.count >= 4 else { return false }
        let condensed = letters(line)
        if condensed.count >= 4 && (domain.contains(condensed) || condensed.contains(domain)) { return true }
        let words = line.lowercased().split(separator: " ").map { letters(String($0)) }
        return words.contains { $0.count >= 4 && domain.contains($0) }
    }

    /// How many of the domain brand's letters a line accounts for — the whole
    /// condensed line when the domain contains it ("nuruziya" in
    /// "nuruziyasuites"), otherwise its longest contained word.
    private static func domainOverlap(_ line: String, domain: String) -> Int {
        guard domain.count >= 4 else { return 0 }
        let condensed = letters(line)
        if condensed.count >= 4, domain.contains(condensed) || condensed.contains(domain) {
            return min(condensed.count, domain.count)
        }
        return line.lowercased().split(separator: " ")
            .map { letters(String($0)) }
            .filter { $0.count >= 4 && domain.contains($0) }
            .map(\.count)
            .max() ?? 0
    }

    /// True when `index` sits inside a run of three or more consecutive
    /// all-caps lines set in one size — a logo lockup ("ALMOST HEAVEN" /
    /// "ANTIQUE CLOCK" / "MUSEUM"), which is brand, not card prose. Every
    /// line of the run qualifies, not just the first: the run is the unit.
    private static func inBrandLockup(_ index: Int, lines: [String], claimed: [Bool], heights: [CGFloat?]) -> Bool {
        guard isAllCaps(lines[index]) else { return false }
        var start = index
        while start > 0, !claimed[start - 1], isAllCaps(lines[start - 1]),
              sameFontSize(start - 1, start, heights: heights) {
            start -= 1
        }
        var run = 1
        var next = start + 1
        while next < lines.count, !claimed[next], isAllCaps(lines[next]),
              sameFontSize(start, next, heights: heights) {
            run += 1
            next += 1
        }
        return run >= 3
    }

    private static func isAllCaps(_ line: String) -> Bool {
        let letterChars = line.filter { $0.isLetter }
        return letterChars.count >= 3 && letterChars.allSatisfy { $0.isUppercase }
    }

    private static func firstMatch(in lines: [String], skipping claimed: [Bool], pattern: String) -> (Int, String)? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        for (i, line) in lines.enumerated() where !claimed[i] {
            let range = NSRange(location: 0, length: line.utf16.count)
            if let m = regex.firstMatch(in: line, options: [], range: range),
               let r = Range(m.range, in: line) {
                return (i, String(line[r]))
            }
        }
        return nil
    }

    // MARK: - Names

    /// Strips honorific prefixes (Dr., Herr, Sr.) and trailing credentials (, PhD / MBA).
    /// `honorifics` entries are dotless and folded; tokens are folded and
    /// dot-stripped before lookup, so one entry "dr" covers "Dr" and "Dr.".
    private static func cleanNameLine(_ line: String, honorifics: Set<String>) -> String {
        var working = line.trimmingCharacters(in: .whitespacesAndNewlines)
        // A nickname printed beside the legal name is an aside, not part of
        // either name half: parenthesized ("Bill (Guillem) Abril") or in
        // double quotes (Junyu "Cathy" Li). Removing it before anything else
        // keeps the line name-shaped for every check downstream. Single quotes
        // are left alone — on a card they are apostrophes ("Princes' Skypark",
        // "O'Brien"), not quotation marks.
        // Only a capitalized word reads as a nickname: an acronym in the same
        // brackets is part of what the line says ("Software (AI) Engineering"
        // is a service, and stripping the "(AI)" would leave a name shape).
        working = working.replacingOccurrences(
            of: #"\(\p{Lu}\p{Ll}+\)"#, with: " ", options: .regularExpression
        )
        working = working.replacingOccurrences(
            of: #"["“”][^"“”]*["“”]"#, with: " ", options: .regularExpression
        )
        if let commaRange = working.range(of: ",") {
            working = String(working[..<commaRange.lowerBound])
        }
        var parts = working.split(separator: " ").map(String.init)
        while let first = parts.first,
              honorifics.contains(foldedForMatch(first).trimmingCharacters(in: CharacterSet(charactersIn: "."))) {
            parts.removeFirst()
        }
        // The same credentials the comma form drops, printed without one
        // ("Nima Raoufinia DDS", "John Smith MD FACS"). Stripping stops at a
        // two-token name, so a surname is never taken for a credential.
        // Folded to letters, not merely stripped of dots: a card sets its
        // credential with the mark it was awarded under ("Anthony Mandile
        // CFP®"), and a surname is what "CFP®" would otherwise become.
        while parts.count > 2, let last = parts.last,
              nameCredentials.contains(letters(last)) {
            parts.removeLast()
        }
        return parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A middle initial is not part of the surname. "Michael E. Cattani" and
    /// "BRIAN H. KAPPOCK" store a last name of "E. Cattani" and "H. KAPPOCK"
    /// without this — which is what then goes into Contacts, a vCard, and
    /// every cross-side name match. Only a single letter between two real
    /// name words qualifies, so a particle ("de", "van") keeps its place.
    private static func middleInitialDropped(_ parts: [String]) -> [String] {
        guard parts.count == 3 else { return parts }
        let middle = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard middle.count == 1, middle.first?.isLetter == true else { return parts }
        return [parts[0], parts[2]]
    }

    /// The honorifics a line prints before the name ("Dr.", "Herr", "Dipl."),
    /// exactly as printed. `cleanNameLine` drops them so classification and
    /// cross-side matching work on the bare name; the claimed name keeps them.
    private static func honorificPrefix(_ line: String, honorifics: Set<String>) -> String {
        var prefix: [String] = []
        for part in line.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ").map(String.init) {
            guard honorifics.contains(
                foldedForMatch(part).trimmingCharacters(in: CharacterSet(charactersIn: "."))
            ) else { break }
            prefix.append(part)
        }
        return prefix.joined(separator: " ")
    }

    /// Splits a one-line "person, position" ("Dr. Joseph Janco, President")
    /// into its two halves. Only a line whose title keyword lives entirely
    /// after the comma, and whose head reads as a person, splits — a comma
    /// list of cities or a company with a legal suffix must stay whole.
    private static func nameTitleSplit(_ line: String, terms: CardTerms) -> (name: String, title: String)? {
        if let labelled = titleLabelledNameSplit(line, terms: terms) { return labelled }
        guard let comma = line.firstIndex(of: ",") else { return nil }
        let head = String(line[..<comma]).trimmingCharacters(in: .whitespaces)
        let tail = String(line[line.index(after: comma)...])
            .trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: ",."))
        guard !head.isEmpty, !tail.isEmpty else { return nil }
        guard containsKeyword(tail, keywords: terms.titleKeywords, cjkSubstrings: terms.usesCJKConventions),
              !containsKeyword(head, keywords: terms.titleKeywords, cjkSubstrings: terms.usesCJKConventions),
              !containsKeyword(tail, keywords: terms.corpKeywords, cjkSubstrings: terms.usesCJKConventions),
              isLikelyName(head, terms: terms)
        else { return nil }
        return (head, tail)
    }

    /// The mirror image of the comma form: a card that lists its people by
    /// role writes the role first and labels it ("President: Jasmine Burgos",
    /// "Vice President: Mike Bonilla"). Claiming the whole line as the title
    /// keeps the label and loses the person — and leaves the name pass to
    /// find somebody in whatever else the card prints, which on a roofer's
    /// card is the materials list ("Modified Bitumen").
    ///
    /// The colon is what makes this safe: a label introduces content, so the
    /// head has to be nothing but the role and the tail nothing but a person.
    private static func titleLabelledNameSplit(_ line: String, terms: CardTerms) -> (name: String, title: String)? {
        guard let colon = line.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return nil }
        let head = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
        let tail = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        guard !head.isEmpty, !tail.isEmpty, !hasDigits(head), !hasDigits(tail) else { return nil }
        // The label names a role and nothing else — a two-word cap keeps
        // "Certified Installers of" and other prose out.
        guard (1...2).contains(head.split(separator: " ").count),
              containsKeyword(head, keywords: terms.titleKeywords, cjkSubstrings: terms.usesCJKConventions),
              !containsKeyword(head, keywords: terms.corpKeywords, cjkSubstrings: terms.usesCJKConventions),
              isLikelyName(tail, terms: terms)
        else { return nil }
        return (tail, head)
    }

    /// Sentence-shaped marketing copy ("A haven for locals, and a hotspot for
    /// tourists!") — longer than any name, or ending in terminal punctuation
    /// no name ever carries. Word count is taken after honorifics and comma
    /// credentials are stripped: "Dr. John A. Smith, M.D., F.A.C.S." is six
    /// raw words but a three-word name.
    private static func isSloganLike(_ line: String, honorifics: Set<String>) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if let last = trimmed.last, "!?！？".contains(last) { return true }
        let cleaned = cleanNameLine(trimmed, honorifics: honorifics)
        if cleaned.split(separator: " ").count > 5 { return true }
        // A sentence word makes the line a phrase, not a name: "LIFE IS LITE"
        // set in display type reads as three capitalized words, and without a
        // model hint nothing else separates it from "Mary Jane Watson".
        return cleaned.lowercased()
            .split { !$0.isLetter }
            .contains { sentenceWords.contains(String($0)) }
    }

    /// A line that opens the way a tagline does — on a pronoun or an article
    /// ("Your Technology Advisor") rather than on the role itself. A job title
    /// names the role first; only marketing copy addresses the reader. Kept to
    /// the opening word so titles built around a preposition ("Chief of
    /// Police", "Head of VC and Family Office") are untouched.
    private static func opensLikeTagline(_ line: String, excluding: Set<String> = []) -> Bool {
        guard let first = foldedForMatch(line)
            .split(whereSeparator: { !$0.isLetter })
            .first,
            // A lone letter opening the line is an initial, not an article
            // ("A. Smith, President" is a person and their role).
            first.count >= 2
        else { return false }
        return taglineOpeners.subtracting(excluding).contains(String(first))
    }

    /// A social handle or bare path printed as one unspaced dotted token
    /// ("eduard.realtor", "linkedin.com/in/…"). It names an account, never a
    /// role, however many trade words it spells. A slash is not on its own
    /// evidence — a handle carries a dot as well, while a card writes a
    /// double role with nothing else ("Owner/Operator", "Founder/CEO").
    private static func isHandle(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 4, !trimmed.contains(" ") else { return false }
        return trimmed.contains(".") || trimmed.contains("@")
    }

    private static let taglineOpeners: Set<String> = [
        "your", "our", "we", "my", "us", "the", "a", "an", "this", "that",
        "every", "all",
    ]

    /// Professional credentials a card prints after the name. Latin
    /// abbreviations used on cards in every language, so they sit here rather
    /// than in the per-language `CardTerms`. Deliberately excludes the short
    /// ambiguous ones ("DO", "PA", "MA", "BA") that are also surnames.
    static let nameCredentials: Set<String> = [
        "md", "dds", "dmd", "dvm", "phd", "psyd", "edd", "pharmd", "dpt",
        "jd", "esq", "mba", "msc", "dsc", "cpa", "cfa", "cfp", "pmp",
        "rn", "lpn", "lcsw", "lmft", "otr", "facs", "faap", "aia",
        "gri", "abr", "crs", "sres", "ccim", "cfe",
    ]

    /// Whether a line is the card's tagline rather than a role — the shape
    /// `CardIntelligence.fillGaps` needs to refuse a job title by.
    ///
    /// `isSloganLike` is the wrong test here: a real title built around a
    /// preposition ("Head of VC and Family Office") reads as a sentence by
    /// that measure. What separates the two is the role word. Marketing copy
    /// joins nouns with a sentence word and never names the job ("Technology
    /// Strategies for Business Growth"); a title that puts one there says
    /// what the person does as well.
    static func readsAsTagline(_ line: String, terms: CardTerms) -> Bool {
        let words = foldedForMatch(line).split { !$0.isLetter }.map(String.init)
        guard words.count >= 4, words.contains(where: { sentenceWords.contains($0) }) else { return false }
        return !containsKeyword(line, keywords: terms.titleKeywords, cjkSubstrings: terms.usesCJKConventions)
    }

    /// Whether a line is nothing but credentials ("DDS", "MD FACS"). The
    /// letters after a dentist's name are not the job the card prints.
    static func isCredentialOnly(_ line: String) -> Bool {
        let parts = line.split { !$0.isLetter }.map(String.init)
        guard !parts.isEmpty else { return false }
        return parts.allSatisfy { nameCredentials.contains(foldedForMatch($0)) }
    }

    /// Whether a comma part *reads* as a credential even when the table doesn't
    /// list it: one or two short all-caps tokens ("EA", "LEED AP"). Shape, not
    /// vocabulary — no table can hold every licence a card prints. A place
    /// name fails on length or on being title-case rather than all-caps.
    private static func isCredentialShaped(_ part: String) -> Bool {
        let tokens = part.split { !$0.isLetter }.map(String.init)
        guard (1...2).contains(tokens.count) else { return false }
        return tokens.allSatisfy { token in
            nameCredentials.contains(foldedForMatch(token))
                || ((2...8).contains(token.count) && token.allSatisfy { $0.isUppercase })
        }
    }

    /// Words that appear in taglines but never inside a person's name.
    /// Deliberately excludes name particles ("de", "van", "von", "di") and
    /// words that are also given names ("Will", "May", "Can", "Art").
    private static let sentenceWords: Set<String> = [
        "is", "are", "was", "were", "am", "be", "the", "a", "an", "and", "or",
        "for", "with", "from", "this", "that", "these", "those", "it", "its",
        "at", "on", "in", "of", "to", "by", "we", "you", "your", "our", "us",
        "my", "me", "not", "no", "yes", "all", "every", "more", "best",
    ]

    private static func isLikelyName(_ line: String, terms: CardTerms) -> Bool {
        guard !isSloganLike(line, honorifics: terms.honorifics) else { return false }
        let cleaned = cleanNameLine(line, honorifics: terms.honorifics)
        let folded = foldedForMatch(cleaned)
        if terms.nameBadKeywords.contains(where: { folded.contains($0) }) { return false }
        if containsKeyword(cleaned, keywords: terms.titleKeywords, cjkSubstrings: terms.usesCJKConventions) { return false }
        if terms.usesCJKConventions, cleaned.unicodeScalars.contains(where: isCJK) {
            // Chinese names: 2–4 characters, usually no spaces to split on.
            return splitCJKName(cleaned) != nil
        }
        let parts = cleaned.split(separator: " ")
        guard (2...4).contains(parts.count) else { return false }
        for part in parts {
            guard let first = part.first, first.isLetter else { return false }
            // Caseless scripts (Arabic) have no uppercase; only reject a
            // lowercase start where the script actually distinguishes case.
            if first.isLowercase { return false }
            if part.contains(where: { $0.isNumber }) { return false }
        }
        return true
    }

    /// Chinese compound surnames that take two characters.
    private static let compoundSurnames: Set<String> = [
        "欧阳", "歐陽", "司马", "司馬", "诸葛", "諸葛", "上官", "夏侯",
        "皇甫", "尉迟", "尉遲", "长孙", "長孫", "慕容", "司徒", "端木"
    ]

    /// Splits a CJK name family-name-first: "王伟" → (王, 伟), "欧阳锋" → (欧阳, 锋).
    private static func splitCJKName(_ name: String) -> (family: String, given: String)? {
        let condensed = name.replacingOccurrences(of: " ", with: "")
        let chars = Array(condensed)
        guard (2...4).contains(chars.count),
              chars.allSatisfy({ $0.isLetter && !$0.isNumber }),
              condensed.unicodeScalars.contains(where: isCJK)
        else { return nil }
        let familyLength = compoundSurnames.contains(String(chars.prefix(2))) ? 2 : 1
        guard chars.count > familyLength else { return nil }
        return (String(chars.prefix(familyLength)), String(chars.dropFirst(familyLength)))
    }
}
