import PDFKit
import UIKit
import XCTest
@testable import PdfCraft

final class PDFEngineTests: XCTestCase {
    @MainActor
    func testCommittedEditKeepsPagesAndRejectsExternalReplacement() throws {
        let (source, folder) = try sample()
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = try PDFSession(url: source)
        try session.edit { pdf in
            pdf.exchangePage(at: 0, withPageAt: 1)
            try PDFEngine.watermark(pdf, text: "Review")
        }

        let reopened = try PDFEngine.open(source)
        XCTAssertEqual(reopened.pageCount, 2)
        XCTAssertEqual(reopened.page(at: 0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), "Second")
        XCTAssertEqual(reopened.page(at: 1)?.annotations.first?.contents, "Review")

        let changed = try PDFEngine.extract(reopened, indices: [1])
        try PDFEngine.serialized(changed).write(to: source, options: .atomic)
        XCTAssertThrowsError(try session.edit { $0.removePage(at: 0) }) { error in
            guard case PDFIssue.documentChanged = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertEqual(try PDFEngine.open(source).pageCount, 1)
    }

    @MainActor
    func testPasswordRoundTripPreservesProtectedOriginal() throws {
        let (source, folder) = try sample()
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = try PDFSession(url: source)
        try session.lock("synthetic password")
        XCTAssertTrue(try PDFEngine.open(source).isLocked)
        XCTAssertThrowsError(try session.unlock("incorrect"))
        try session.unlock("synthetic password")
        XCTAssertEqual(session.document.pageCount, 2)
        XCTAssertThrowsError(try session.edit { $0.removePage(at: 0) })
        XCTAssertThrowsError(try session.saveUnlockedCopy("incorrect"))
        let unprotected = try session.saveUnlockedCopy("synthetic password")
        defer { try? PDFLibrary.delete(unprotected) }
        let reopened = try PDFEngine.open(unprotected)
        XCTAssertFalse(reopened.isEncrypted)
        XCTAssertEqual(reopened.pageCount, 2)
        XCTAssertEqual(reopened.page(at: 0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), "First")
        XCTAssertTrue(try PDFEngine.open(source).isLocked)
    }

    @MainActor
    func testExtractAndMergeCopyPagesAndKeepSourceIntact() throws {
        let (source, folder) = try sample()
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = try PDFEngine.open(source)
        let extracted = try PDFEngine.extract(original, indices: [1])
        try PDFEngine.append(original, indices: [0], to: extracted)
        let encoded = try PDFEngine.serialized(extracted)
        let reopened = try XCTUnwrap(PDFDocument(data: encoded))
        XCTAssertEqual(reopened.page(at: 0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), "Second")
        XCTAssertEqual(reopened.page(at: 1)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), "First")
        XCTAssertEqual(original.page(at: 0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), "First")
        XCTAssertThrowsError(try PDFEngine.extract(original, indices: [2]))
    }

    @MainActor
    private func sample() throws -> (URL, URL) {
        let folder = try PDFEngine.exportFolder()
        let url = folder.appendingPathComponent("Synthetic.pdf")
        // Build the fixture in memory without committing a PDF or bundling a font.
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 420)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            for text in ["First", "Second"] {
                context.beginPage()
                (text as NSString).draw(at: CGPoint(x: 40, y: 60), withAttributes: [.font: UIFont.systemFont(ofSize: 20)])
            }
        }
        try data.write(to: url, options: .atomic)
        return (url, folder)
    }
}
