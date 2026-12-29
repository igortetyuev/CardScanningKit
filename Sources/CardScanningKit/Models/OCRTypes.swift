import CoreGraphics
import Foundation

/// A single recognized text line with its position on the source image.
/// `box` is normalized to the image with a TOP-LEFT origin (unlike Vision's
/// bottom-left convention), so it can be mapped straight onto a SwiftUI overlay.
public nonisolated struct OCRLine: Sendable {
    public let text: String
    public let box: CGRect

    public nonisolated init(text: String, box: CGRect) {
        self.text = text
        self.box = box
    }
}

/// How the card image was rotated to make its text horizontal.
public nonisolated enum CardRotation: Sendable {
    case none
    case clockwise
    case counterclockwise
}

