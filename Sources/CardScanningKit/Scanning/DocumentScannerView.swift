#if canImport(UIKit)
import SwiftUI
import VisionKit
import UIKit

public struct DocumentScannerView: UIViewControllerRepresentable {
    public let onComplete: ([UIImage]) -> Void
    public let onCancel: () -> Void
    public var onError: ((Error) -> Void)? = nil

    public init(onComplete: @escaping ([UIImage]) -> Void, onCancel: @escaping () -> Void, onError: ((Error) -> Void)? = nil) {
        self.onComplete = onComplete
        self.onCancel = onCancel
        self.onError = onError
    }

    public func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    public func updateUIViewController(_ uiViewController: VNDocumentCameraViewController, context: Context) {}

    public func makeCoordinator() -> Coordinator { Coordinator(self) }

    public final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let parent: DocumentScannerView
        init(_ parent: DocumentScannerView) { self.parent = parent }

        public nonisolated func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            let images = (0..<scan.pageCount).map { scan.imageOfPage(at: $0) }
            Task { @MainActor in self.parent.onComplete(images) }
        }

        public nonisolated func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            Task { @MainActor in self.parent.onCancel() }
        }

        public nonisolated func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            // A camera failure is not a user cancel — surface it when the
            // host cares, so the scanner doesn't just silently close.
            Task { @MainActor in
                if let onError = self.parent.onError {
                    onError(error)
                } else {
                    self.parent.onCancel()
                }
            }
        }
    }
}
#endif
