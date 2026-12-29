#if canImport(UIKit)
import Foundation
import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins

public nonisolated enum HDREnhancer {
    /// Applies an HDR-style enhancement pipeline that lifts shadows, boosts local
    /// contrast, and sharpens edges. This dramatically improves OCR results on
    /// dark or low-contrast business cards.
    public static func enhance(_ image: UIImage) -> UIImage {
        guard let cgInput = image.cgImage else { return image }
        let ciInput = CIImage(cgImage: cgInput)
        let context = CIContext(options: [.useSoftwareRenderer: false])

        // 1. Lift shadows / pull highlights
        let highlightShadow = CIFilter.highlightShadowAdjust()
        highlightShadow.inputImage = ciInput
        highlightShadow.shadowAmount = 0.9
        highlightShadow.highlightAmount = 0.4
        highlightShadow.radius = 8

        var working: CIImage? = highlightShadow.outputImage

        // 2. Boost contrast and saturation slightly
        if let img = working {
            let color = CIFilter.colorControls()
            color.inputImage = img
            color.contrast = 1.25
            color.saturation = 0.85
            color.brightness = 0.04
            working = color.outputImage
        }

        // 3. Tone curve — pulls midtones up so faint dark text becomes legible
        if let img = working {
            let tone = CIFilter.toneCurve()
            tone.inputImage = img
            tone.point0 = CGPoint(x: 0.00, y: 0.05)
            tone.point1 = CGPoint(x: 0.25, y: 0.30)
            tone.point2 = CGPoint(x: 0.50, y: 0.58)
            tone.point3 = CGPoint(x: 0.75, y: 0.82)
            tone.point4 = CGPoint(x: 1.00, y: 1.00)
            working = tone.outputImage
        }

        // 4. Unsharp mask for edge clarity
        if let img = working {
            let sharpen = CIFilter.unsharpMask()
            sharpen.inputImage = img
            sharpen.radius = 2.2
            sharpen.intensity = 0.6
            working = sharpen.outputImage
        }

        guard let output = working,
              let cgOutput = context.createCGImage(output, from: ciInput.extent)
        else { return image }
        return UIImage(cgImage: cgOutput, scale: image.scale, orientation: image.imageOrientation)
    }
}
#endif
