import AVFoundation
import Foundation
import PDFKit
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

private enum ScanStatus: Int32 {
    case cancelled = 0
    case saved = 1
    case unavailable = 2
    case permissionDenied = 3
    case writeFailed = 4
    case captureFailed = 5
}

typealias ScanCompletion = @convention(c) (Int32, UnsafePointer<CChar>?) -> Void

/// Called by rfd's asynchronous iOS backend. All presentation runs on the main actor.
@_cdecl("pdfcraft_start_scan")
func startScan(_ completion: @escaping ScanCompletion) {
    Task { @MainActor in
        guard VNDocumentCameraViewController.isSupported else {
            completion(ScanStatus.unavailable.rawValue, nil)
            return
        }

        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                completion(ScanStatus.permissionDenied.rawValue, nil)
                return
            }
        } else if AVCaptureDevice.authorizationStatus(for: .video) != .authorized {
            completion(ScanStatus.permissionDenied.rawValue, nil)
            return
        }

        guard let presenter = scanPresenter(), presenter.presentedViewController == nil else {
            completion(ScanStatus.captureFailed.rawValue, nil)
            return
        }

        let scanner = DocumentScanner { result in
            presenter.dismiss(animated: true) {
                CameraPresentation.delegate = nil
                finishScan(result, completion: completion)
            }
        }
        let delegate = scanner.makeCoordinator()
        let controller = scanner.makeController(delegate: delegate)
        CameraPresentation.delegate = delegate
        controller.modalPresentationStyle = .fullScreen
        controller.isModalInPresentation = true
        presenter.present(controller, animated: true)
    }
}

@MainActor
private enum CameraPresentation {
    // The VisionKit delegate is weak. Keep it alive until dismissal has finished.
    static var delegate: DocumentScanner.Coordinator?
}

@MainActor
private func scanPresenter() -> UIViewController? {
    let app = UIApplication.shared
    let window = app.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .filter { $0.activationState == .foregroundActive }
        .compactMap(\.keyWindow)
        .first
        ?? app.windows.first(where: \.isKeyWindow) // winit uses the app delegate lifecycle.
    return window?.rootViewController
}

private func finishScan(
    _ result: Result<VNDocumentCameraScan?, Error>,
    completion: @escaping ScanCompletion
) {
    switch result {
    case .success(let scan?) where scan.pageCount > 0:
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let url = try savePDF(scan)
                url.path.withCString { completion(ScanStatus.saved.rawValue, $0) }
            } catch {
                completion(ScanStatus.writeFailed.rawValue, nil)
            }
        }
    case .success:
        completion(ScanStatus.cancelled.rawValue, nil)
    case .failure:
        completion(ScanStatus.captureFailed.rawValue, nil)
    }
}

private func savePDF(_ scan: VNDocumentCameraScan) throws -> URL {
    let files = FileManager.default
    guard let documents = files.urls(for: .documentDirectory, in: .userDomainMask).first else {
        throw CocoaError(.fileNoSuchFile)
    }
    try files.createDirectory(at: documents, withIntermediateDirectories: true)

    let document = PDFDocument()
    for index in 0..<scan.pageCount {
        try autoreleasepool {
            let image = scan.imageOfPage(at: index)
            let longestSide = max(image.size.width, image.size.height)
            guard longestSide > 0 else { throw CocoaError(.fileWriteUnknown) }
            // Keep the scanned aspect ratio with a PDF page size suitable for printing and OCR.
            let scale = 792 / longestSide
            let bounds = CGRect(x: 0, y: 0, width: image.size.width * scale, height: image.size.height * scale)
            let page: PDFPage?
            if #available(iOS 16, *) {
                page = PDFPage(image: image, options: [.mediaBox: NSValue(cgRect: bounds), .compressionQuality: 0.9])
            } else {
                let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { renderer in
                    renderer.beginPage()
                    image.draw(in: bounds)
                }
                page = PDFDocument(data: data)?.page(at: 0)
            }
            guard let page else {
                throw CocoaError(.fileWriteUnknown)
            }
            document.insert(page, at: index)
        }
    }

    let id = UUID().uuidString
    let stamp = Date.now.formatted(.iso8601.year().month().day())
    let staging = documents.appendingPathComponent(".scan-\(id).pdf")
    let destination = documents.appendingPathComponent("Scan \(stamp) \(id.prefix(8)).pdf")
    defer { try? files.removeItem(at: staging) }
    guard document.write(to: staging) else { throw CocoaError(.fileWriteUnknown) }
    try files.moveItem(at: staging, to: destination)
    return destination
}
