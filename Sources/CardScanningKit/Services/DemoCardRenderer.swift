#if canImport(UIKit)
import UIKit

/// Renders a synthetic business-card photo plus matching recognition-overlay
/// data so the recognition-source feature can be demonstrated in the
/// simulator, where the real camera pipeline isn't available.
public enum DemoCardRenderer {
    public struct Output {
        public let imageData: Data?
        public let overlayData: Data?
    }

    private struct DemoLine {
        let text: String
        let font: UIFont
        let color: UIColor
        let origin: CGPoint
        let field: OverlayField?
    }

    public static func make() -> Output {
        let size = CGSize(width: 1050, height: 600)

        let serifBold = UIFont(descriptor: UIFont.systemFont(ofSize: 58, weight: .semibold)
            .fontDescriptor.withDesign(.serif) ?? UIFont.systemFont(ofSize: 58, weight: .semibold).fontDescriptor, size: 58)
        let body = UIFont.systemFont(ofSize: 30, weight: .regular)
        let small = UIFont.systemFont(ofSize: 26, weight: .regular)
        let caps = UIFont.systemFont(ofSize: 26, weight: .semibold)

        let ink = UIColor(red: 0.075, green: 0.063, blue: 0.039, alpha: 1)
        let gold = UIColor(red: 0.68, green: 0.48, blue: 0.13, alpha: 1)
        let gray = UIColor(red: 0.35, green: 0.33, blue: 0.29, alpha: 1)

        let lines: [DemoLine] = [
            DemoLine(text: "JORDAN REEVES", font: serifBold, color: ink, origin: CGPoint(x: 90, y: 110), field: .name),
            DemoLine(text: "Director of Operations", font: body, color: gray, origin: CGPoint(x: 90, y: 190), field: .jobTitle),
            DemoLine(text: "VANTAGE LOGISTICS", font: caps, color: gold, origin: CGPoint(x: 90, y: 250), field: .company),
            DemoLine(text: "T +1 (415) 555-0102", font: small, color: ink, origin: CGPoint(x: 90, y: 360), field: .phone),
            DemoLine(text: "M +1 (415) 555-0177", font: small, color: ink, origin: CGPoint(x: 90, y: 405), field: .mobile),
            DemoLine(text: "jordan@vantagelogistics.com", font: small, color: ink, origin: CGPoint(x: 90, y: 450), field: .email),
            DemoLine(text: "vantagelogistics.com", font: small, color: ink, origin: CGPoint(x: 560, y: 360), field: .website),
            DemoLine(text: "550 Market Street, Suite 800", font: small, color: gray, origin: CGPoint(x: 560, y: 405), field: .address),
            DemoLine(text: "San Francisco, CA", font: small, color: gray, origin: CGPoint(x: 560, y: 450), field: .address),
            DemoLine(text: "EST. 2012", font: small, color: gray, origin: CGPoint(x: 850, y: 110), field: nil),
        ]

        var overlayLines: [OverlayLine] = []

        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { context in
            UIColor(red: 0.95, green: 0.92, blue: 0.86, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))

            gold.setFill()
            context.fill(CGRect(x: 0, y: size.height - 14, width: size.width, height: 14))

            for line in lines {
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: line.font,
                    .foregroundColor: line.color,
                ]
                let string = NSAttributedString(string: line.text, attributes: attributes)
                let bounds = string.boundingRect(
                    with: CGSize(width: size.width, height: size.height),
                    options: [.usesLineFragmentOrigin],
                    context: nil
                )
                string.draw(at: line.origin)

                overlayLines.append(
                    OverlayLine(
                        text: line.text,
                        x: Double(line.origin.x / size.width),
                        y: Double(line.origin.y / size.height),
                        width: Double(bounds.width / size.width),
                        height: Double(bounds.height / size.height),
                        field: line.field
                    )
                )
            }
        }

        return Output(
            imageData: image.jpegData(compressionQuality: 0.85),
            overlayData: RecognitionOverlay.encode(overlayLines)
        )
    }
}
#endif
