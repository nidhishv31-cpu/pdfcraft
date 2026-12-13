import PDFKit
import SwiftUI
import UIKit

extension PDFEngine {
    // Render the same visible crop used for positioning the masks. Only the final
    // opaque pixels enter the output PDF, so the covered text cannot be selected.
    static func pageImage(_ page: PDFPage) throws -> UIImage {
        let bounds = page.bounds(for: .cropBox)
        guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0 else {
            throw PDFIssue.missingPage
        }
        let rotated = page.rotation % 180 != 0
        let width = rotated ? bounds.height : bounds.width
        let height = rotated ? bounds.width : bounds.height
        let scale = min(2.5, 2400 / max(width, height))
        let target = CGSize(width: max(1, width * scale), height: max(1, height * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { renderer in
            UIColor.white.setFill()
            renderer.fill(CGRect(origin: .zero, size: target))
            let context = renderer.cgContext
            context.translateBy(x: 0, y: target.height)
            context.scaleBy(x: scale, y: -scale)
            page.draw(with: .cropBox, to: context)
        }
    }

    static func flattened(_ pdf: PDFDocument, masks: [Int: [CGRect]]) throws -> Data {
        guard pdf.pageCount > 0, !pdf.isEncrypted else { throw PDFIssue.unlockFirst }
        guard masks.keys.allSatisfy({ (0..<pdf.pageCount).contains($0) }) else { throw PDFIssue.missingPage }
        let output = NSMutableData()
        guard let consumer = CGDataConsumer(data: output as CFMutableData),
              let writer = CGContext(consumer: consumer, mediaBox: nil, nil) else { throw PDFIssue.writeFailed }
        for index in 0..<pdf.pageCount {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let page = pdf.page(at: index) else { throw PDFIssue.missingPage }
                let source = try pageImage(page)
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                format.opaque = true
                let rendered = UIGraphicsImageRenderer(size: source.size, format: format).image { context in
                    source.draw(at: .zero)
                    UIColor.black.setFill()
                    for rect in masks[index] ?? [] {
                        let pixels = rect.applying(CGAffineTransform(scaleX: source.size.width, y: source.size.height))
                        context.fill(pixels.integral)
                    }
                }
                guard let image = rendered.cgImage else { throw PDFIssue.writeFailed }
                let box = page.bounds(for: .cropBox)
                let size = page.rotation % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
                var media = CGRect(origin: .zero, size: size)
                let value = Data(bytes: &media, count: MemoryLayout<CGRect>.size)
                writer.beginPDFPage([kCGPDFContextMediaBox as String: value] as CFDictionary)
                writer.draw(image, in: media)
                writer.endPDFPage()
            }
        }
        writer.closePDF()
        let data = output as Data
        guard let checked = PDFDocument(data: data), checked.pageCount == pdf.pageCount else { throw PDFIssue.writeFailed }
        return data
    }
}

struct RedactionView: View {
    @ObservedObject var session: PDFSession
    @Binding var busy: Bool
    let notify: (String) -> Void
    @State var page: Int
    @State private var masks: [Int: [CGRect]] = [:]
    @State private var preview: UIImage?
    @GestureState private var drag: CGRect?
    @State private var error: String?

    var body: some View {
        VStack(spacing: AppTheme.Space.md) {
            HStack {
                Button { page -= 1 } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                    .accessibilityLabel("Previous Page").disabled(page == 0)
                Spacer()
                Text("Page \(page + 1) of \(session.document.pageCount)").font(AppTheme.metric)
                Spacer()
                Button { page += 1 } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                    .accessibilityLabel("Next Page").disabled(page + 1 >= session.document.pageCount)
            }
            if let preview {
                Image(uiImage: preview).resizable().scaledToFit()
                    .overlay { GeometryReader { proxy in maskLayer(size: proxy.size) } }
                    .shadow(color: .black.opacity(0.15), radius: 5, y: 3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxHeight: .infinity)
            }
            Text("Drag over private areas. The new PDF contains page images only. Text, forms and links become part of the image.")
                .font(AppTheme.detail).foregroundStyle(.secondary)
            HStack {
                Button("Undo") { _ = masks[page]?.popLast() }
                    .disabled(masks[page]?.isEmpty != false)
                Spacer()
                Button("Save Redacted Copy") {
                    save()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!masks.values.contains { !$0.isEmpty })
            }
            if busy { ProgressView("Saving…") }
        }
        .disabled(busy)
        .padding(.horizontal, AppTheme.Space.lg)
        .padding(.bottom, AppTheme.Space.md)
        .background(AppTheme.canvas)
        .navigationTitle("Redact")
        .navigationBarBackButtonHidden(busy)
        .task(id: page) {
            preview = nil
            do {
                guard let item = session.document.page(at: page) else { throw PDFIssue.missingPage }
                preview = try PDFEngine.pageImage(item)
            } catch { self.error = error.localizedDescription }
        }
        .alert("Redact", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func maskLayer(size: CGSize) -> some View {
        let scale = CGAffineTransform(scaleX: size.width, y: size.height)
        return ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(Array((masks[page] ?? []).enumerated()), id: \.offset) { _, rect in
                Path(rect.applying(scale)).fill(Color.black)
            }
            if let drag { Path(drag).fill(Color.black.opacity(0.8)) }
        }
        .contentShape(Rectangle())
        .clipped()
        .gesture(DragGesture(minimumDistance: 2)
            .updating($drag) { value, state, _ in
                state = CGRect(origin: value.startLocation, size: value.translation).standardized
            }
            .onEnded { value in
                guard size.width > 0, size.height > 0 else { return }
                let area = CGRect(origin: value.startLocation, size: value.translation).standardized
                    .intersection(CGRect(origin: .zero, size: size))
                guard !area.isEmpty else { return }
                masks[page, default: []].append(area.applying(scale.inverted()))
            })
    }

    private func save() {
        busy = true
        let regions = masks
        let url = session.url
        Task {
            defer { busy = false }
            do {
                try session.checkVersion()
                let snapshot = try PDFEngine.serialized(session.document)
                let data = try await Task.detached(priority: .userInitiated) {
                    guard let pdf = PDFDocument(data: snapshot) else { throw PDFIssue.unreadable }
                    return try PDFEngine.flattened(pdf, masks: regions)
                }.value
                try session.checkVersion()
                _ = try PDFLibrary.add(data, name: url.deletingPathExtension().lastPathComponent + " redacted")
                notify("Redacted Copy Saved")
            } catch { self.error = error.localizedDescription }
        }
    }
}
