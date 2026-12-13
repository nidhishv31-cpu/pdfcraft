import PDFKit
import UIKit
import SwiftUI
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
    func testRepeatedImportsReuseBytesAndExplicitDuplicatesSurvive() throws {
        let (source, folder) = try sample()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try PDFLibrary.importFile(source)
        defer { if first.created { try? PDFLibrary.delete(first.url) } }
        let renamed = folder.appendingPathComponent("Renamed.pdf")
        try FileManager.default.copyItem(at: source, to: renamed)
        let second = try PDFLibrary.importFile(renamed)
        XCTAssertFalse(second.created)
        XCTAssertEqual(first.url.standardizedFileURL.path, second.url.standardizedFileURL.path)
        let copy = try PDFLibrary.duplicate(first.url)
        defer { try? PDFLibrary.delete(copy) }
        XCTAssertNotEqual(first.url, copy)
        let changed = try PDFEngine.extract(PDFEngine.open(source), indices: [0])
        try PDFEngine.serialized(changed).write(to: source, options: .atomic)
        let different = try PDFLibrary.importFile(source)
        defer { if different.created { try? PDFLibrary.delete(different.url) } }
        XCTAssertNotEqual(first.url, different.url)
        XCTAssertEqual(try PDFEngine.open(different.url).pageCount, 1)
    }

    @MainActor
    func testFlatteningBurnsMaskIntoPixelsAndRemovesSourceText() throws {
        let (source, folder) = try sample()
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = try PDFEngine.open(source)
        let mask = CGRect(x: 0, y: 0, width: 1, height: 0.5)
        let data = try PDFEngine.flattened(original, masks: [0: [mask]])
        let output = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(output.pageCount, 2)
        let page = try XCTUnwrap(output.page(at: 0))
        XCTAssertFalse(page.string?.contains("First") == true)
        XCTAssertTrue(page.annotations.isEmpty)
        let rendered = try PDFEngine.pageImage(page)
        let pixels = try XCTUnwrap(rendered.cgImage)
        func grayLevel(atY y: Int) throws -> UInt8 {
            let point = CGRect(x: pixels.width / 2, y: y, width: 1, height: 1)
            let sample = try XCTUnwrap(pixels.cropping(to: point))
            let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                                  bytesPerRow: 16, space: CGColorSpaceCreateDeviceGray(),
                                                  bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return try XCTUnwrap(context.data).load(as: UInt8.self)
        }
        XCTAssertLessThan(try grayLevel(atY: pixels.height / 4), 20)
        XCTAssertGreaterThan(try grayLevel(atY: pixels.height * 3 / 4), 230)
        XCTAssertTrue(original.page(at: 0)?.string?.contains("First") == true)
    }

    @MainActor
    func testReaderAndToolsLayOutAtPhoneAndTabletSizes() throws {
        let (source, folder) = try sample()
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = try PDFSession(url: source)
        for size in [CGSize(width: 320, height: 568), CGSize(width: 1024, height: 768)] {
            let screens = [
                AnyView(NavigationStack { PDFWorkspaceView(session: session, initialTool: nil) }),
                AnyView(PageOrganizerView(session: session, current: 0, jump: { _ in }, notify: { _ in })),
                AnyView(PDFToolsSheet(session: session, page: 0, notify: { _ in })),
                AnyView(OCRSheet(session: session, page: 0))
            ]
            for screen in screens {
                let sizeClass: UserInterfaceSizeClass = size.width < 600 ? .compact : .regular
                let controller = UIHostingController(rootView: screen.environment(\.horizontalSizeClass, sizeClass))
                let measured = controller.sizeThatFits(in: size)
                XCTAssertTrue(measured.width.isFinite && measured.width > 0)
                XCTAssertTrue(measured.height.isFinite && measured.height > 0)
            }
        }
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
