import Foundation
import PDFKit
import UIKit

struct LibraryFile: Identifiable, Hashable {
    let url: URL
    let modified: Date
    let size: Int64
    let pages: Int?
    let locked: Bool

    var id: URL { url }
    var name: String { url.deletingPathExtension().lastPathComponent }
    var sizeLabel: String { ByteCountFormatter.string(fromByteCount: size, countStyle: .file) }
}

enum PDFIssue: LocalizedError {
    case unreadable, invalidName, nameTaken, badPassword, unlockFirst, ownerRequired
    case documentChanged, writeFailed, missingPage, noPages, cameraUnavailable, cameraDenied
    case compressionUnavailable

    var errorDescription: String? {
        switch self {
        case .unreadable: return "This file could not be opened as a PDF."
        case .invalidName: return "Enter a file name without slashes or control characters."
        case .nameTaken: return "A PDF with this name already exists."
        case .badPassword: return "Enter the correct password to open this PDF."
        case .unlockFirst: return "Save an unlocked copy before editing this PDF."
        case .ownerRequired: return "Enter the owner password to change this PDF’s security."
        case .documentChanged: return "The PDF changed in Files. Reopen it before making edits."
        case .writeFailed: return "PdfCraft could not save the PDF. Check the available storage and try again."
        case .missingPage: return "This page could not be read."
        case .noPages: return "Keep at least one page in the PDF."
        case .cameraUnavailable: return "Document scanning is unavailable on this device. You can import a PDF from Files."
        case .cameraDenied: return "Allow camera access for PdfCraft in Settings to scan documents."
        case .compressionUnavailable: return "Image compression requires iOS 16.4 or later."
        }
    }
}

enum PDFLibrary {
    private static let files = FileManager.default

    static func documents() throws -> URL {
        try files.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    }

    static func list() throws -> [LibraryFile] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]
        return try files.contentsOfDirectory(at: documents(), includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
            .compactMap { url in
                guard url.pathExtension.lowercased() == "pdf",
                      let values = try? url.resourceValues(forKeys: keys),
                      values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
                return autoreleasepool {
                    let pdf = PDFDocument(url: url)
                    let locked = pdf?.isLocked == true
                    return LibraryFile(url: url, modified: values.contentModificationDate ?? .distantPast,
                                       size: Int64(values.fileSize ?? 0), pages: locked ? nil : pdf?.pageCount, locked: locked)
                }
            }
    }

    struct ImportResult {
        let url: URL
        let created: Bool
    }

    private static let importLock = NSLock()

    static func importFile(_ source: URL) throws -> ImportResult {
        let folder = try documents()
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        if source.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL {
            _ = try PDFEngine.open(source)
            return ImportResult(url: source, created: false)
        }

        let staged = folder.appendingPathComponent(".import-\(UUID().uuidString).pdf")
        defer { try? files.removeItem(at: staged) }
        var coordinationError: NSError?
        var result: Result<Void, Error> = .failure(PDFIssue.unreadable)
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: source, options: [], error: &coordinationError) { readable in
            result = Result { try files.copyItem(at: readable, to: staged) }
        }
        if let coordinationError { throw coordinationError }
        try result.get()
        _ = try PDFEngine.open(staged)
        importLock.lock()
        defer { importLock.unlock() }
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
        let size = try staged.resourceValues(forKeys: keys).fileSize
        let entries = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                   options: .skipsHiddenFiles)
        for entry in entries where entry.pathExtension.lowercased() == "pdf" {
            guard let info = try? entry.resourceValues(forKeys: keys),
                  info.isRegularFile == true, info.isSymbolicLink != true, info.fileSize == size else { continue }
            if files.contentsEqual(atPath: entry.path, andPath: staged.path) {
                return ImportResult(url: entry, created: false)
            }
        }
        let url = try placeNewFile(staged, in: folder, name: source.deletingPathExtension().lastPathComponent)
        return ImportResult(url: url, created: true)
    }

    static func rename(_ source: URL, to input: String) throws {
        let name = try validName(input)
        let target = source.deletingLastPathComponent().appendingPathComponent(name).appendingPathExtension("pdf")
        guard target != source else { return }
        guard !files.fileExists(atPath: target.path) else { throw PDFIssue.nameTaken }
        try files.moveItem(at: source, to: target)
    }

    static func duplicate(_ source: URL) throws -> URL {
        let folder = try documents()
        let staged = folder.appendingPathComponent(".copy-\(UUID().uuidString).pdf")
        defer { try? files.removeItem(at: staged) }
        try files.copyItem(at: source, to: staged)
        return try placeNewFile(staged, in: folder, name: "\(source.deletingPathExtension().lastPathComponent) copy")
    }

    static func delete(_ source: URL) throws {
        try files.removeItem(at: source)
    }

    static func add(_ data: Data, name: String) throws -> URL {
        let folder = try documents()
        let staged = folder.appendingPathComponent(".write-\(UUID().uuidString).pdf")
        defer { try? files.removeItem(at: staged) }
        try data.write(to: staged, options: .atomic)
        return try placeNewFile(staged, in: folder, name: name)
    }

    private static func placeNewFile(_ staged: URL, in folder: URL, name: String) throws -> URL {
        let stem = String(((try? validName(name)) ?? "Document").prefix(64))
        for index in 1...1_000 {
            let candidate = index == 1 ? stem : "\(stem) \(index)"
            let target = folder.appendingPathComponent(candidate).appendingPathExtension("pdf")
            do {
                try files.moveItem(at: staged, to: target)
                return target
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
        throw PDFIssue.nameTaken
    }

    private static func validName(_ input: String) throws -> String {
        let cleaned = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = cleaned.lowercased().hasSuffix(".pdf") ? String(cleaned.dropLast(4)) : cleaned
        let illegal = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))
        guard !name.isEmpty, !name.hasPrefix("."), name.utf8.count <= 240,
              name.rangeOfCharacter(from: illegal) == nil else { throw PDFIssue.invalidName }
        return name
    }
}

final class PDFThumbnailCache: @unchecked Sendable {
    static let shared = PDFThumbnailCache()
    private let cache = NSCache<NSURL, UIImage>()
    private let renderQueue = DispatchQueue(label: "PdfCraft.thumbnails", qos: .userInitiated)

    private init() {
        cache.totalCostLimit = 24 * 1_024 * 1_024
    }

    func cover(for file: LibraryFile) async -> UIImage? {
        guard !file.locked else { return nil }
        let version = "\(file.modified.timeIntervalSinceReferenceDate)-\(file.size)"
        return await page(at: 0, url: file.url, password: nil, version: version, limit: 640)
    }

    func page(at index: Int, url: URL, password: String?, version: String, limit: CGFloat) async -> UIImage? {
        return await withCheckedContinuation { continuation in
            renderQueue.async {
                // A different file revision must never reuse the old cover at the same path.
                var key = URLComponents(url: url, resolvingAgainstBaseURL: false)
                key?.fragment = "\(version)-\(index)-\(limit)"
                guard let keyURL = key?.url else {
                    continuation.resume(returning: nil)
                    return
                }
                let cacheKey = keyURL as NSURL
                if password == nil, let cached = self.cache.object(forKey: cacheKey) {
                    continuation.resume(returning: cached)
                    return
                }
                let rendered = autoreleasepool { () -> UIImage? in
                    guard let pdf = try? PDFEngine.open(url, password: password), index < pdf.pageCount,
                          let page = pdf.page(at: index) else { return nil }
                    return PDFEngine.thumbnail(page, limit: limit)
                }
                if password == nil, let rendered, let pixels = rendered.cgImage {
                    self.cache.setObject(rendered, forKey: cacheKey, cost: pixels.bytesPerRow * pixels.height)
                }
                continuation.resume(returning: rendered)
            }
        }
    }
}
