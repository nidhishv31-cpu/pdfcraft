import Combine
import Foundation
import PDFKit
import UIKit
import Vision

enum PDFEngine {
    static func open(_ url: URL) throws -> PDFDocument {
        guard let pdf = PDFDocument(url: url), pdf.isLocked || pdf.pageCount > 0 else { throw PDFIssue.unreadable }
        return pdf
    }

    static func open(_ url: URL, password: String?) throws -> PDFDocument {
        let pdf = try open(url)
        if pdf.isLocked {
            guard let password, pdf.unlock(withPassword: password) else { throw PDFIssue.badPassword }
        }
        return pdf
    }

    static func serialized(_ pdf: PDFDocument, options: [PDFDocumentWriteOption: Any] = [:]) throws -> Data {
        guard pdf.pageCount > 0 else { throw PDFIssue.noPages }
        guard let data = pdf.dataRepresentation(options: options),
              let check = PDFDocument(data: data),
              check.isLocked || check.pageCount == pdf.pageCount else { throw PDFIssue.writeFailed }
        return data
    }

    static func thumbnail(_ page: PDFPage, limit: CGFloat) -> UIImage? {
        let bounds = page.bounds(for: .cropBox)
        let side = max(bounds.width, bounds.height)
        guard side.isFinite, side > 0, bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = limit / side
        let size = CGSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
        return page.thumbnail(of: size, for: .cropBox)
    }

    static func extract(_ source: PDFDocument, indices: [Int]) throws -> PDFDocument {
        guard !indices.isEmpty else { throw PDFIssue.noPages }
        let result = PDFDocument()
        try append(source, indices: indices, to: result)
        return result
    }

    static func append(_ source: PDFDocument, indices: [Int], to destination: PDFDocument) throws {
        for index in indices {
            guard index >= 0, index < source.pageCount,
                  let page = source.page(at: index)?.copy() as? PDFPage else { throw PDFIssue.missingPage }
            destination.insert(page, at: destination.pageCount)
        }
    }

    static func watermark(_ pdf: PDFDocument, text: String) throws {
        let contents = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
        guard !contents.isEmpty else { return }
        for index in 0..<pdf.pageCount {
            guard let page = pdf.page(at: index) else { throw PDFIssue.missingPage }
            let box = page.bounds(for: .cropBox)
            guard box.width.isFinite, box.height.isFinite, box.width > 0, box.height > 0 else { throw PDFIssue.missingPage }
            let textSize = min(42, min(box.height * 0.09, box.width / max(7, CGFloat(contents.count) * 0.64)))
            let height = min(box.height, textSize * 1.7)
            let frame = CGRect(x: box.minX + box.width * 0.08, y: box.midY - height / 2,
                               width: box.width * 0.84, height: height)
            let annotation = PDFAnnotation(bounds: frame, forType: .freeText, withProperties: nil)
            annotation.contents = contents
            annotation.color = .clear
            annotation.font = .systemFont(ofSize: textSize, weight: .semibold)
            annotation.fontColor = .darkGray.withAlphaComponent(0.6)
            annotation.alignment = .center
            page.addAnnotation(annotation)
        }
    }

    enum Compression: String, CaseIterable, Identifiable {
        case low = "Low", medium = "Medium", high = "High"
        var id: Self { self }

        var description: String {
            switch self {
            case .low: return "Resize images for a smaller copy."
            case .medium: return "Re-encode images as JPEG."
            case .high: return "Keep the original image quality."
            }
        }

        var available: Bool {
            if #available(iOS 16.4, *) { return true }
            return self == .high
        }

        func writeOptions() throws -> [PDFDocumentWriteOption: Any] {
            if self == .high { return [:] }
            guard #available(iOS 16.4, *) else { throw PDFIssue.compressionUnavailable }
            switch self {
            case .low: return [.saveImagesAsJPEGOption: true, .optimizeImagesForScreenOption: true]
            case .medium: return [.saveImagesAsJPEGOption: true]
            case .high: return [:]
            }
        }
    }

    static func exportImages(_ source: URL, password: String?, indices: [Int]) throws -> [URL] {
        let pdf = try open(source, password: password)
        guard pdf.allowsCopying else { throw PDFIssue.ownerRequired }
        let folder = try exportFolder()
        do {
            return try indices.map { index in
                try Task.checkCancellation()
                return try autoreleasepool {
                    guard let page = pdf.page(at: index), let image = thumbnail(page, limit: 1_200),
                          let data = image.pngData() else { throw PDFIssue.missingPage }
                    let url = folder.appendingPathComponent("Page \(index + 1).png")
                    try data.write(to: url, options: .atomic)
                    return url
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    static func recognize(_ source: URL, password: String?, indices: [Int],
                          progress: @Sendable (Int) async -> Void) async throws -> String {
        let pdf = try open(source, password: password)
        guard pdf.allowsCopying else { throw PDFIssue.ownerRequired }
        var text: [String] = []
        for (offset, index) in indices.enumerated() {
            try Task.checkCancellation()
            let pageText = try autoreleasepool {
                guard let page = pdf.page(at: index), let image = thumbnail(page, limit: 1_600)?.cgImage else {
                    throw PDFIssue.missingPage
                }
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true
                try VNImageRequestHandler(cgImage: image).perform([request])
                let recognized = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                    .joined(separator: "\n")
                return recognized.isEmpty ? (page.string ?? "") : recognized
            }
            if !pageText.isEmpty {
                text.append(indices.count == 1 ? pageText : "Page \(index + 1)\n\n\(pageText)")
            }
            await progress(offset + 1)
        }
        return text.joined(separator: "\n\n")
    }

    static func exportFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}

@MainActor
final class PDFSession: ObservableObject {
    let url: URL
    @Published private(set) var document: PDFDocument
    @Published private(set) var revision = UUID()
    private(set) var password: String?
    private var version: FileVersion

    private struct FileVersion: Equatable {
        let date: Date?
        let bytes: Int?
        let generation: NSObject?

        init(_ url: URL) throws {
            // Use a new URL so an older cached resource value cannot mask an external change.
            let freshURL = URL(fileURLWithPath: url.path)
            let values = try freshURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .generationIdentifierKey])
            date = values.contentModificationDate
            bytes = values.fileSize
            generation = values.generationIdentifier as? NSObject
        }
    }

    init(url: URL) throws {
        self.url = url
        let before = try FileVersion(url)
        document = try PDFEngine.open(url)
        version = try FileVersion(url)
        guard before == version else { throw PDFIssue.documentChanged }
    }

    var editable: Bool { !document.isLocked && !document.isEncrypted }

    func unlock(_ password: String) throws {
        try checkVersion()
        let candidate = try PDFEngine.open(url)
        if candidate.isEncrypted, !candidate.unlock(withPassword: password) { throw PDFIssue.badPassword }
        self.password = password
        document = candidate
        revision = UUID()
    }

    func edit(_ change: (PDFDocument) throws -> Void) throws {
        guard editable else { throw PDFIssue.unlockFirst }
        try checkVersion()
        guard let candidate = PDFDocument(data: try PDFEngine.serialized(document)) else { throw PDFIssue.writeFailed }
        try change(candidate)
        try replace(with: PDFEngine.serialized(candidate))
    }

    func lock(_ password: String) throws {
        guard editable else { throw PDFIssue.unlockFirst }
        guard !password.isEmpty else { throw PDFIssue.badPassword }
        try checkVersion()
        let data = try PDFEngine.serialized(document, options: [.ownerPasswordOption: password, .userPasswordOption: password])
        guard let secured = PDFDocument(data: data), secured.isEncrypted, secured.isLocked else { throw PDFIssue.writeFailed }
        try replace(with: data)
    }

    func saveUnlockedCopy(_ password: String) throws -> URL {
        try checkVersion()
        let candidate = try PDFEngine.open(url)
        guard candidate.unlock(withPassword: password), candidate.permissionsStatus == .owner else {
            throw PDFIssue.ownerRequired
        }
        // PDFKit retains the encryption dictionary when reserializing the same document.
        let copy = try PDFEngine.extract(candidate, indices: Array(0..<candidate.pageCount))
        copy.documentAttributes = candidate.documentAttributes
        let data = try PDFEngine.serialized(copy)
        guard let unprotected = PDFDocument(data: data), !unprotected.isEncrypted else { throw PDFIssue.writeFailed }
        return try PDFLibrary.add(data, name: url.deletingPathExtension().lastPathComponent + " unlocked")
    }

    func saveForm() throws {
        guard editable else { throw PDFIssue.unlockFirst }
        try checkVersion()
        try replace(with: PDFEngine.serialized(document))
    }

    func checkVersion() throws {
        guard try FileVersion(url) == version else { throw PDFIssue.documentChanged }
    }

    private func replace(with data: Data) throws {
        guard let committed = PDFDocument(data: data) else { throw PDFIssue.writeFailed }
        var coordinationError: NSError?
        var result: Result<FileVersion, Error> = .failure(PDFIssue.writeFailed)
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
            result = Result {
                guard try FileVersion(target) == version else { throw PDFIssue.documentChanged }
                try data.write(to: target, options: .atomic)
                return try FileVersion(target)
            }
        }
        if let coordinationError { throw coordinationError }
        version = try result.get()
        password = nil
        document = committed
        revision = UUID()
    }
}
