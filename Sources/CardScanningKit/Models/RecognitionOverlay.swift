import Foundation
import CoreGraphics

/// Which parsed field an OCR line was attributed to. Raw values match the keys
/// used in `ParsedCard.sourceLineIndexes`.
public nonisolated enum OverlayField: String, Codable, CaseIterable, Sendable {
    case name
    case jobTitle
    case company
    case phone
    case mobile
    case email
    case website
    case address
    case notes

    public var label: String {
        switch self {
        case .name: return I18n.string("field.name")
        case .jobTitle: return I18n.string("field.title")
        case .company: return I18n.string("field.company")
        case .phone: return I18n.string("field.phone")
        case .mobile: return I18n.string("field.mobile")
        case .email: return I18n.string("field.email")
        case .website: return I18n.string("field.website")
        case .address: return I18n.string("field.address")
        case .notes: return I18n.string("field.notes")
        }
    }
}

/// One OCR line with its normalized (top-left origin) bounding box and the
/// field it was parsed into (nil = recognized but unused).
public nonisolated struct OverlayLine: Codable, Sendable {
    public let text: String
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
    public let field: OverlayField?

    public init(text: String, x: Double, y: Double, width: Double, height: Double, field: OverlayField?) {
        self.text = text
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.field = field
    }

    public var rect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

public extension OverlayLine {
    /// A field name this build doesn't know decodes as "recognized but unused"
    /// instead of throwing.
    ///
    /// Overlays ride on the CloudKit-mirrored card, so a card scanned on a
    /// newer build reaches a device running an older one, and the whole array
    /// is decoded in a single call: without this, one line attributed to a
    /// field added later would take every box on the card down with it. Written
    /// as an extension so the memberwise initializer stays synthesized.
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = try container.decode(String.self, forKey: .text)
        x = try container.decode(Double.self, forKey: .x)
        y = try container.decode(Double.self, forKey: .y)
        width = try container.decode(Double.self, forKey: .width)
        height = try container.decode(Double.self, forKey: .height)
        field = try container.decodeIfPresent(String.self, forKey: .field)
            .flatMap(OverlayField.init(rawValue:))
    }
}

public nonisolated enum RecognitionOverlay {
    /// Joins OCR observations with the parser's field attribution into a
    /// serializable overlay, persisted alongside the card for later inspection.
    public static func build(ocrLines: [OCRLine], sources: [String: [Int]]) -> [OverlayLine] {
        var fieldByIndex: [Int: OverlayField] = [:]
        for (key, indexes) in sources {
            guard let field = OverlayField(rawValue: key) else { continue }
            for index in indexes {
                fieldByIndex[index] = field
            }
        }
        return ocrLines.enumerated().map { index, line in
            OverlayLine(
                text: line.text,
                x: line.box.origin.x,
                y: line.box.origin.y,
                width: line.box.width,
                height: line.box.height,
                field: fieldByIndex[index]
            )
        }
    }

    public static func encode(_ lines: [OverlayLine]) -> Data? {
        guard !lines.isEmpty else { return nil }
        return try? JSONEncoder().encode(lines)
    }

    public static func decode(_ data: Data) -> [OverlayLine] {
        (try? JSONDecoder().decode([OverlayLine].self, from: data)) ?? []
    }
}
