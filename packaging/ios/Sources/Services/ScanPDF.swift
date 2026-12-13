import Foundation
import PDFKit
import UIKit
import VisionKit

extension PDFLibrary {
    static func saveScan(_ scan: VNDocumentCameraScan) throws -> URL {
        guard scan.pageCount > 0 else { throw PDFIssue.noPages }
        let document = PDFDocument()
        for index in 0..<scan.pageCount {
            try autoreleasepool {
                let image = scan.imageOfPage(at: index)
                let side = max(image.size.width, image.size.height)
                guard side.isFinite, side > 0 else { throw PDFIssue.missingPage }
                let scale = 792 / side
                let mediaBox = CGRect(x: 0, y: 0, width: image.size.width * scale, height: image.size.height * scale)
                guard let page = PDFPage(image: image, options: [
                    .mediaBox: NSValue(cgRect: mediaBox),
                    .compressionQuality: 0.9
                ]) else { throw PDFIssue.missingPage }
                document.insert(page, at: index)
            }
        }
        let date = Date.now.formatted(.iso8601.year().month().day())
        return try add(PDFEngine.serialized(document), name: "Scan \(date)")
    }
}
