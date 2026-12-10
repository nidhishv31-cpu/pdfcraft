import PDFKit
import PencilKit
import SwiftUI
import UIKit

@MainActor
final class PencilDraft: ObservableObject {
    struct Stroke {
        let points: [CGPoint]
        let marker: Bool
    }

    @Published var highlighter = false
    @Published private(set) var hasInk = false
    @Published private(set) var canUndo = false
    weak var canvas: PKCanvasView?

    func update() {
        hasInk = !(canvas?.drawing.strokes.isEmpty ?? true)
        canUndo = canvas?.undoManager?.canUndo == true
    }

    func reset() {
        canvas?.drawing = PKDrawing()
        canvas?.undoManager?.removeAllActions()
        highlighter = false
        update()
    }

    func undo() {
        canvas?.undoManager?.undo()
        update()
    }

    func strokes() -> [Stroke] {
        guard let canvas, canvas.bounds.width > 0, canvas.bounds.height > 0 else { return [] }
        return canvas.drawing.strokes.map { stroke in
            let points = stroke.path.interpolatedPoints(by: .distance(2)).map { sample in
                let point = sample.location.applying(stroke.transform)
                return CGPoint(x: point.x / canvas.bounds.width, y: point.y / canvas.bounds.height)
            }
            return Stroke(points: points, marker: stroke.ink.inkType == .marker)
        }
    }

    static func apply(_ strokes: [Stroke], to page: PDFPage) throws {
        let box = page.bounds(for: .cropBox)
        guard box.width.isFinite, box.height.isFinite, box.width > 0, box.height > 0 else {
            throw PDFIssue.missingPage
        }
        for stroke in strokes {
            let points = stroke.points.filter { $0.x.isFinite && $0.y.isFinite }.map { point in
                let x = max(0, min(1, point.x))
                let y = max(0, min(1, point.y))
                let normal: CGPoint
                switch (page.rotation % 360 + 360) % 360 {
                case 90: normal = CGPoint(x: y, y: x)
                case 180: normal = CGPoint(x: 1 - x, y: y)
                case 270: normal = CGPoint(x: 1 - y, y: 1 - x)
                default: normal = CGPoint(x: x, y: 1 - y)
                }
                return CGPoint(x: box.minX + normal.x * box.width, y: box.minY + normal.y * box.height)
            }
            guard let first = points.first else { continue }
            let width: CGFloat = stroke.marker ? 12 : 2.2
            let path = UIBezierPath()
            path.move(to: first)
            if points.count == 1 { path.addLine(to: CGPoint(x: first.x + 0.1, y: first.y)) }
            for point in points.dropFirst() { path.addLine(to: point) }
            let bounds = path.bounds.insetBy(dx: -width, dy: -width)
            path.apply(CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
            let annotation = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
            let border = PDFBorder()
            border.lineWidth = width
            annotation.border = border
            annotation.color = stroke.marker ? .systemYellow.withAlphaComponent(0.38) : .systemRed
            annotation.add(path)
            page.addAnnotation(annotation)
        }
    }
}

struct PencilPage: View {
    let page: PDFPage
    @ObservedObject var draft: PencilDraft
    @State private var preview: UIImage?

    var body: some View {
        GeometryReader { proxy in
            if let preview, preview.size.width > 0, preview.size.height > 0 {
                let available = CGSize(width: max(1, proxy.size.width - 24), height: max(1, proxy.size.height - 80))
                let scale = min(available.width / preview.size.width, available.height / preview.size.height)
                Image(uiImage: preview)
                    .resizable()
                    .frame(width: preview.size.width * scale, height: preview.size.height * scale)
                    .shadow(color: .black.opacity(0.2), radius: 6, y: 3)
                    .overlay { PencilCanvas(draft: draft) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(AppTheme.desk)
        .task { preview = PDFEngine.thumbnail(page, limit: 1_200) }
    }
}

private struct PencilCanvas: UIViewRepresentable {
    @ObservedObject var draft: PencilDraft

    func makeCoordinator() -> Coordinator { Coordinator(draft) }

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        canvas.drawingPolicy = .anyInput
        canvas.delegate = context.coordinator
        draft.canvas = canvas
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        canvas.tool = draft.highlighter
            ? PKInkingTool(.marker, color: .systemYellow.withAlphaComponent(0.38), width: 14)
            : PKInkingTool(.pen, color: .systemRed, width: 3)
    }

    @MainActor
    final class Coordinator: NSObject, @preconcurrency PKCanvasViewDelegate {
        let draft: PencilDraft
        init(_ draft: PencilDraft) { self.draft = draft }
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) { draft.update() }
    }
}
