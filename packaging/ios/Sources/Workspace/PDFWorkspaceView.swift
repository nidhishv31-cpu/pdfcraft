import PDFKit
import SwiftUI
import UIKit

enum WorkspaceTool: String, Identifiable {
    case pages, ocr, tools
    var id: Self { self }
}

struct WorkspaceEntry: View {
    let url: URL
    let tool: WorkspaceTool?
    @State private var session: PDFSession?
    @State private var error: String?

    var body: some View {
        Group {
            if let session {
                PDFWorkspaceView(session: session, initialTool: tool)
            } else if let error {
                VStack(spacing: AppTheme.Space.md) {
                    Label("PDF Unavailable", systemImage: "doc.badge.exclamationmark").font(.title2.bold())
                    Text(error).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .padding(AppTheme.Space.xxl)
            } else {
                ProgressView("Opening PDF…")
            }
        }
        .task {
            guard session == nil else { return }
            do { session = try PDFSession(url: url) } catch { self.error = error.localizedDescription }
        }
    }
}

struct PDFWorkspaceView: View {
    @ObservedObject var session: PDFSession
    let initialTool: WorkspaceTool?
    @StateObject private var reader = ReaderState()
    @StateObject private var pencil = PencilDraft()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass
    @FocusState private var searchFocus: Bool
    @State private var controls = true
    @State private var strip = false
    @State private var search = false
    @State private var query = ""
    @State private var markup = false
    @State private var drawing = false
    @State private var discard = false
    @State private var initial = true
    @State private var tool: WorkspaceTool?
    @State private var password = ""
    @State private var toast: ToastMessage?
    @State private var error: String?

    private var title: String { session.url.deletingPathExtension().lastPathComponent }
    private var unlocked: Bool { !session.document.isLocked }
    private var count: Int { session.document.pageCount }
    private var showControls: Bool { controls || !unlocked || drawing }

    var body: some View {
        Group {
            if unlocked {
                PDFReader(document: session.document, reader: reader, tap: toggleControls)
                    .overlay {
                        if drawing, let page = session.document.page(at: reader.page) {
                            PencilPage(page: page, draft: pencil)
                        }
                    }
                    .ignoresSafeArea(edges: showControls ? [] : [.top, .bottom])
            } else {
                lockedDocument
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.desk.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(showControls ? .visible : .hidden, for: .navigationBar)
        .navigationBarBackButtonHidden(drawing)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    if unlocked {
                        Text("Page \(min(reader.page + 1, count)) of \(count)")
                            .font(AppTheme.metric).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if unlocked, !drawing {
                    Button(action: toggleSearch) {
                        Image(systemName: "magnifyingglass")
                    }
                    .accessibilityLabel("Find in PDF")
                }
                if !drawing { ShareLink(item: session.url) }
            }
        }
        .overlay(alignment: .top) {
            if search && showControls && unlocked { searchBar.padding(AppTheme.Space.md) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if unlocked {
                FloatingControls {
                    if showControls {
                        bottomControls
                    } else {
                        Button(action: toggleControls) {
                            Text("\(min(reader.page + 1, count)) / \(count)")
                                .font(AppTheme.metric.weight(.semibold))
                                .padding(.horizontal, AppTheme.Space.lg)
                                .frame(minHeight: 44)
                                .modifier(AdaptiveGlass())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Show Reader Controls")
                        .padding(.bottom, AppTheme.Space.xxl)
                    }
                }
                .padding(.horizontal, AppTheme.Space.sm)
            }
        }
        .onAppear { openInitialTool() }
        .onChange(of: session.revision) { _ in
            if search { toggleSearch() }
            if session.document.isLocked {
                search = false
                markup = false
                strip = false
                controls = true
            }
            openInitialTool()
        }
        .sheet(item: $tool) { selection in
            Group {
                switch selection {
                case .pages:
                    PageOrganizerView(session: session, current: reader.page, jump: reader.go, notify: notify)
                case .ocr:
                    OCRSheet(session: session, page: reader.page)
                case .tools:
                    PDFToolsSheet(session: session, page: reader.page, notify: notify)
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .confirmationDialog("Discard unsaved markup?", isPresented: $discard, titleVisibility: .visible) {
            Button("Discard Markup", role: .destructive) { stopDrawing() }
        }
        .alert("PdfCraft", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
        .toast($toast)
    }

    private var lockedDocument: some View {
        VStack(alignment: .leading, spacing: AppTheme.Space.md) {
            Image(systemName: "lock.doc").font(.largeTitle.weight(.light)).foregroundStyle(AppTheme.accent)
            Text("Locked PDF").font(.title2.bold())
            Text("Enter the document password to read this PDF.").foregroundStyle(.secondary)
            SecureField("Password", text: $password)
                .textFieldStyle(.roundedBorder)
                .onSubmit(unlock)
            Button("Open PDF", action: unlock).buttonStyle(.borderedProminent)
        }
        .padding(AppTheme.Space.xxl)
        .frame(maxWidth: 400, alignment: .leading)
    }

    private var searchBar: some View {
        HStack(spacing: AppTheme.Space.xs) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find in PDF", text: $query)
                .focused($searchFocus)
                .submitLabel(.search)
                .onSubmit { searchFocus = false }
                .accessibilityLabel("Find in PDF")
            if reader.searching {
                ProgressView().accessibilityLabel("Searching")
            } else if !query.isEmpty {
                Text(reader.matchCount == 0 ? "0" : "\(reader.match)/\(reader.matchCount)")
                    .font(AppTheme.metric)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(reader.matchCount) matches")
            }
            iconButton("Previous Match", "chevron.up") { reader.moveMatch(-1) }
                .disabled(reader.matchCount == 0)
            iconButton("Next Match", "chevron.down") { reader.moveMatch(1) }
                .disabled(reader.matchCount == 0)
            iconButton("Close Search", "xmark") { toggleSearch() }
        }
        .padding(.horizontal, AppTheme.Space.md)
        .modifier(AdaptiveGlass(capsule: false))
        .frame(maxWidth: 560)
        .task(id: query) {
            try? await Task.sleep(nanoseconds: 230_000_000)
            if !Task.isCancelled { reader.search(query) }
        }
    }

    private var bottomControls: some View {
        VStack(spacing: AppTheme.Space.sm) {
            if strip && !drawing { scrubber }
            if markup { markupBar }
            if !drawing {
                HStack(spacing: AppTheme.Space.xs) {
                    DockAction(title: "Pages", symbol: "square.grid.2x2") { tool = .pages }
                    DockAction(title: "Markup", symbol: "pencil.tip", active: markup) { markup.toggle() }
                        .disabled(!session.editable)
                    DockAction(title: "OCR", symbol: "text.viewfinder") { tool = .ocr }
                        .disabled(!session.document.allowsCopying)
                    DockAction(title: "Tools", symbol: "slider.horizontal.3") { tool = .tools }
                    iconButton(strip ? "Hide Page Thumbnails" : "Show Page Thumbnails", strip ? "chevron.down" : "rectangle.bottomthird.inset.filled") {
                        withAnimation(reduceMotion ? nil : .spring(response: 0.32)) { strip.toggle() }
                    }
                }
                .padding(AppTheme.Space.xs)
                .modifier(AdaptiveGlass())
            }
        }
        .padding(.bottom, AppTheme.Space.sm)
        .opacity(searchFocus ? 0 : 1)
        .allowsHitTesting(!searchFocus)
        .accessibilityHidden(searchFocus)
    }

    private var markupBar: some View {
        HStack(spacing: AppTheme.Space.xs) {
            if drawing {
                iconButton("Cancel Drawing", "xmark") {
                    if pencil.hasInk { discard = true } else { stopDrawing() }
                }
                iconButton("Undo Stroke", "arrow.uturn.backward") { pencil.undo() }
                    .disabled(!pencil.canUndo)
                iconButton("Pen", "pencil.tip") { pencil.highlighter = false }
                    .foregroundStyle(pencil.highlighter ? Color.primary : AppTheme.accent)
                iconButton("Highlighter", "highlighter") { pencil.highlighter = true }
                    .foregroundStyle(pencil.highlighter ? AppTheme.accent : Color.primary)
                Button("Save", action: saveDrawing).font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
                    .padding(.horizontal, AppTheme.Space.sm)
                    .disabled(!pencil.hasInk)
            } else {
                Button { startDrawing() } label: { Label("Draw", systemImage: "pencil.tip") }
                Menu {
                    Button("Highlight") { markText(.highlight) }
                    Button("Underline") { markText(.underline) }
                    Button("Strike Through") { markText(.strikeOut) }
                } label: { Label("Mark Text", systemImage: "highlighter") }
                .disabled(!reader.hasSelection || search)
            }
        }
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal, AppTheme.Space.md)
        .frame(minHeight: 48)
        .modifier(AdaptiveGlass())
    }

    private var scrubber: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: AppTheme.Space.sm) {
                    ForEach(0..<count, id: \.self) { index in
                        Button { reader.go(to: index) } label: {
                            PageThumbnail(session: session, index: index, height: 58, selected: reader.page == index)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Page \(index + 1)")
                        .accessibilityAddTraits(reader.page == index ? .isSelected : [])
                        .id(index)
                    }
                }
                .padding(AppTheme.Space.sm)
            }
            .scrollIndicators(.hidden)
            .frame(height: 74)
            .onAppear { proxy.scrollTo(reader.page, anchor: .center) }
            .onChange(of: reader.page) { index in proxy.scrollTo(index, anchor: .center) }
        }
        .frame(maxWidth: sizeClass == .regular ? 560 : .infinity)
        .modifier(AdaptiveGlass(interactive: false, capsule: false))
    }

    private func iconButton(_ name: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.subheadline.weight(.semibold)).frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }

    private func openInitialTool() {
        if initial && unlocked {
            initial = false
            tool = initialTool
        }
    }

    private func toggleControls() {
        guard !drawing else { return }
        searchFocus = false
        withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86)) { controls.toggle() }
    }

    private func toggleSearch() {
        search.toggle()
        searchFocus = search
        if !search {
            query = ""
            reader.search("")
        }
    }

    private func startDrawing() {
        if search { toggleSearch() }
        pencil.reset()
        drawing = true
    }

    private func stopDrawing() {
        drawing = false
        pencil.reset()
    }

    private func saveDrawing() {
        do {
            let index = reader.page
            let ink = pencil.strokes()
            try session.edit { pdf in
                guard let page = pdf.page(at: index) else { throw PDFIssue.missingPage }
                try PencilDraft.apply(ink, to: page)
            }
            stopDrawing()
            notify("Markup saved")
        } catch { self.error = error.localizedDescription }
    }

    private func markText(_ style: PDFAnnotationSubtype) {
        guard let selection = reader.view?.currentSelection else { return }
        let marks = selection.selectionsByLine().flatMap { line in
            line.pages.map { (session.document.index(for: $0), line.bounds(for: $0)) }
        }
        do {
            try session.edit { pdf in
                for (index, bounds) in marks {
                    guard index < pdf.pageCount, let page = pdf.page(at: index) else { throw PDFIssue.missingPage }
                    let mark = PDFAnnotation(bounds: bounds, forType: style, withProperties: nil)
                    mark.color = style == .highlight ? .systemYellow.withAlphaComponent(0.45) : .systemRed
                    page.addAnnotation(mark)
                }
            }
            notify("Markup saved")
        } catch { self.error = error.localizedDescription }
    }

    private func unlock() {
        defer { password = "" }
        do { try session.unlock(password) } catch { self.error = error.localizedDescription }
    }

    private func notify(_ message: String) { toast = ToastMessage(title: message) }
}
