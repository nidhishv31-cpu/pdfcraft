# PdfCraft for iPhone and iPad

The native app in `Sources/` uses SwiftUI, PDFKit, VisionKit, Vision, and PencilKit.
The application target builds with Swift 5 language mode, an iOS 16 minimum, and no
third-party libraries or signing capabilities. iOS 26 adds Liquid Glass to the
floating controls. iOS 16 through 18 use material for those controls.

## Unsigned IPA

[Build unsigned iOS IPA](../../.github/workflows/build-unsigned-ipa.yml) runs on
pull requests that touch iOS, on pushes to `main`, and on demand. It runs the
simulator tests, builds the Release device target, and uploads
`PdfCraft-unsigned.ipa` in the **PdfCraft-unsigned** artifact.

The bundle identifier is `ai.storyteller.pdfcraft`. Imported and scanned PDFs
use the app's existing `Documents` directory, visible in **Files › On My
iPhone/iPad › PdfCraft**. For an in-place update in SideStore or LiveContainer,
use the same signing identity or guest container as the previous installation.

## Workflows

- The library opens existing PDFs and supports camera scans, import, search,
  sorting, renaming, duplication, sharing, and deletion.
- The reader supports PDFKit navigation, text search, sharing, text highlights,
  and PencilKit pen and highlighter strokes saved as PDF ink annotations.
- Organize Pages supports reordering, rotation, deletion, extraction, splitting,
  and merging. OCR recognizes text on the current page or the whole document
  and exports plain text.
- Tools manage passwords, add watermarks, create compressed copies, and export
  pages as images. Remove password protection before making persistent edits to
  an encrypted PDF.

The earlier Rust-based IPA provides additional desktop workflows, including
redaction, standards conversion, and digital signatures. Those workflows are
outside the current Swift app's coverage.

## Xcode project

With Xcode 26 or later and XcodeGen installed, run `xcodegen generate` from
`packaging/ios`, then open `PdfCraft.xcodeproj`. Generation copies the existing
attributed PdfCraft icon into the asset catalog. The `PdfCraft` scheme includes
the simulator tests under `Tests/`.
