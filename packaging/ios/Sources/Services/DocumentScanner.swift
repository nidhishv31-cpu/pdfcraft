import Foundation
import SwiftUI
import UIKit
import VisionKit

/// The same camera controller can be presented by SwiftUI or by PdfCraft's UIKit window.
@MainActor
struct DocumentScanner: UIViewControllerRepresentable {
    var completion: (Result<VNDocumentCameraScan?, Error>) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(completion: completion)
    }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        makeController(delegate: context.coordinator)
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {
        context.coordinator.completion = completion
    }

    func makeController(delegate: Coordinator) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = delegate
        return controller
    }

    @MainActor
    final class Coordinator: NSObject, @preconcurrency VNDocumentCameraViewControllerDelegate {
        var completion: ((Result<VNDocumentCameraScan?, Error>) -> Void)?

        init(completion: @escaping (Result<VNDocumentCameraScan?, Error>) -> Void) {
            self.completion = completion
        }

        func documentCameraViewController(
            _ controller: VNDocumentCameraViewController,
            didFinishWith scan: VNDocumentCameraScan
        ) {
            finish(.success(scan))
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            finish(.success(nil))
        }

        func documentCameraViewController(
            _ controller: VNDocumentCameraViewController,
            didFailWithError error: Error
        ) {
            finish(.failure(error))
        }

        private func finish(_ result: Result<VNDocumentCameraScan?, Error>) {
            let callback = completion
            completion = nil
            callback?(result)
        }
    }
}
