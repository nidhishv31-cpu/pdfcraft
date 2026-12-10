import PDFKit
import SwiftUI
import UIKit

@MainActor
final class ReaderState: ObservableObject {
    @Published private(set) var page = 0
    @Published private(set) var matchCount = 0
    @Published private(set) var match = 0
    @Published private(set) var searching = false
    @Published private(set) var hasSelection = false
    weak var view: PDFView?
    private var matches: [PDFSelection] = []
    private var pendingQuery: String?

    func refreshPage() {
        guard let view, let current = view.currentPage, let pdf = view.document else { return }
        let index = pdf.index(for: current)
        if index < pdf.pageCount { page = index }
    }

    func refreshSelection() {
        hasSelection = view?.currentSelection?.string?.isEmpty == false
    }

    func go(to index: Int) {
        guard let view, let pdf = view.document, index >= 0, index < pdf.pageCount,
              let page = pdf.page(at: index) else { return }
        view.go(to: page)
        refreshPage()
    }

    func search(_ query: String) {
        guard let view, let pdf = view.document else { return }
        pendingQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        matches = []
        matchCount = 0
        match = 0
        view.highlightedSelections = nil
        view.clearSelection()
        if pdf.isFinding {
            pdf.cancelFindString()
        }
        if !pdf.isFinding { startPendingSearch() }
    }

    func startPendingSearch() {
        guard let pdf = view?.document, let query = pendingQuery else { return }
        pendingQuery = nil
        searching = !query.isEmpty
        if searching { pdf.beginFindString(query, withOptions: [.caseInsensitive, .diacriticInsensitive]) }
    }

    func found(_ selection: PDFSelection) {
        guard searching, pendingQuery == nil, matches.count < 10_000 else { return }
        matches.append(selection)
        matchCount = matches.count
    }

    func finished() {
        if pendingQuery != nil {
            startPendingSearch()
        } else if searching {
            searching = false
            view?.highlightedSelections = matches
            if !matches.isEmpty { showMatch(0) }
        }
    }

    func moveMatch(_ direction: Int) {
        guard !matches.isEmpty else { return }
        showMatch((match - 1 + matches.count + direction) % matches.count)
    }

    private func showMatch(_ index: Int) {
        guard matches.indices.contains(index), let view else { return }
        let selection = matches[index]
        match = index + 1
        view.setCurrentSelection(selection, animate: true)
        view.go(to: selection)
    }
}

struct PDFReader: UIViewRepresentable {
    let document: PDFDocument
    let reader: ReaderState
    let tap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(reader: reader, tap: tap) }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.075, alpha: 1) : .systemGray6 }
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.autoScales = true
        view.pageShadowsEnabled = true
        view.pageBreakMargins = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        let recognizer = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        recognizer.cancelsTouchesInView = false
        recognizer.delegate = context.coordinator
        view.addGestureRecognizer(recognizer)
        reader.view = view
        context.coordinator.observe(view)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        context.coordinator.tap = tap
        guard view.document !== document else { return }
        view.document?.cancelFindString()
        view.document?.delegate = nil
        view.document = document
        document.delegate = context.coordinator
        let index = min(reader.page, max(0, document.pageCount - 1))
        Task { @MainActor in
            guard view.document === document else { return }
            reader.go(to: index)
        }
    }

    static func dismantleUIView(_ view: PDFView, coordinator: Coordinator) {
        view.document?.cancelFindString()
        view.document?.delegate = nil
        NotificationCenter.default.removeObserver(coordinator)
    }

    @MainActor
    final class Coordinator: NSObject, @preconcurrency UIGestureRecognizerDelegate, @preconcurrency PDFDocumentDelegate {
        let reader: ReaderState
        var tap: () -> Void

        init(reader: ReaderState, tap: @escaping () -> Void) {
            self.reader = reader
            self.tap = tap
        }

        func observe(_ view: PDFView) {
            NotificationCenter.default.addObserver(self, selector: #selector(pageMoved),
                                                   name: .PDFViewPageChanged, object: view)
            NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged),
                                                   name: .PDFViewSelectionChanged, object: view)
        }

        @objc private func pageMoved() {
            Task { @MainActor in reader.refreshPage() }
        }

        @objc private func selectionChanged() {
            Task { @MainActor in reader.refreshSelection() }
        }

        @objc func tapped(_ recognizer: UITapGestureRecognizer) {
            guard let view = reader.view, !UIAccessibility.isVoiceOverRunning else { return }
            let point = recognizer.location(in: view)
            if let page = view.page(for: point, nearest: false),
               let annotation = page.annotation(at: view.convert(point, to: page)),
               annotation.action != nil || annotation.type == "Widget" {
                return
            }
            tap()
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        func didMatchString(_ instance: PDFSelection) {
            reader.found(instance)
        }

        func documentDidEndDocumentFind(_ notification: Notification) {
            reader.finished()
        }
    }
}
