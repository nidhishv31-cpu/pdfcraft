import SwiftUI
import UIKit
import UniformTypeIdentifiers
import VisionKit
import AVFoundation

struct LibraryView: View {
    private enum Layout: String, CaseIterable {
        case grid = "Grid", list = "List"
        var icon: String { self == .grid ? "square.grid.2x2" : "list.bullet" }
    }

    private enum Sort: String, CaseIterable {
        case newest = "Newest", name = "Name", size = "Size", pages = "Page Count"

        func before(_ lhs: LibraryFile, _ rhs: LibraryFile) -> Bool {
            switch self {
            case .newest where lhs.modified != rhs.modified: return lhs.modified > rhs.modified
            case .size where lhs.size != rhs.size: return lhs.size > rhs.size
            case .pages where lhs.pages != rhs.pages: return (lhs.pages ?? -1) > (rhs.pages ?? -1)
            default: return lhs.url.lastPathComponent.localizedStandardCompare(rhs.url.lastPathComponent) == .orderedAscending
            }
        }
    }

    private struct Route: Hashable {
        let url: URL
        var tool: WorkspaceTool?
    }

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("library.layout") private var layout = Layout.grid
    @AppStorage("library.sort") private var sort = Sort.newest
    @State private var files: [LibraryFile] = []
    @State private var path: [Route] = []
    @State private var query = ""
    @State private var reload = UUID()
    @State private var loaded = false
    @State private var scan = false
    @State private var importing = false
    @State private var busy = false
    @State private var about = false
    @State private var editing: LibraryFile?
    @State private var deleting: LibraryFile?
    @State private var name = ""
    @State private var error: String?
    @State private var toast: ToastMessage?

    private var visibleFiles: [LibraryFile] {
        files.filter { query.isEmpty || $0.name.localizedStandardContains(query) }.sorted(by: sort.before)
    }

    var body: some View {
        NavigationStack(path: $path) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppTheme.canvas.ignoresSafeArea())
                .navigationTitle("PdfCraft")
                .disabled(busy)
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search PDFs")
                .toolbar { ToolbarItem(placement: .navigationBarTrailing) { options } }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if busy {
                        ProgressView("Saving to Library…").padding().background(AppTheme.card, in: Capsule())
                    } else if !files.isEmpty {
                        dock
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(.horizontal, AppTheme.Space.lg)
                            .padding(.bottom, AppTheme.Space.sm)
                    }
                }
                .navigationDestination(for: Route.self) { route in
                    WorkspaceEntry(url: route.url, tool: route.tool)
                }
                .onAppear { reload = UUID() }
                .toast($toast)
        }
        .task(id: reload) {
            do {
                let snapshot = try await Task.detached(priority: .userInitiated) { try PDFLibrary.list() }.value
                guard !Task.isCancelled else { return }
                files = snapshot
                loaded = true
            } catch {
                guard !Task.isCancelled else { return }
                loaded = true
                self.error = error.localizedDescription
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active { reload = UUID() }
        }
        .onOpenURL { importFiles([$0], openFirst: true) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): importFiles(urls)
            case .failure(let failure): error = failure.localizedDescription
            }
        }
        .fullScreenCover(isPresented: $scan) {
            DocumentScanner { result in
                scan = false
                if let capture = try? result.get(), capture.pageCount > 0 {
                    perform("Saved to Library") { _ = try PDFLibrary.saveScan(capture) }
                } else if case .failure(let failure) = result {
                    error = failure.localizedDescription
                }
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $about) { aboutSheet }
        .alert("Rename PDF", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                if let editing {
                    let newName = name
                    perform("PDF renamed") { try PDFLibrary.rename(editing.url, to: newName) }
                }
            }
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog("Delete PDF?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { file in
            Button("Delete", role: .destructive) {
                perform("PDF deleted") { try PDFLibrary.delete(file.url) }
            }
        } message: { file in
            Text("“\(file.name)” will be removed from Documents.")
        }
        .alert("PdfCraft", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private var columns: [GridItem] {
        if typeSize.isAccessibilitySize { return [GridItem(.flexible())] }
        if sizeClass == .compact {
            return Array(repeating: GridItem(.flexible(), spacing: AppTheme.Space.md, alignment: .top), count: 2)
        }
        return [GridItem(.adaptive(minimum: 180), spacing: AppTheme.Space.lg, alignment: .top)]
    }

    @ViewBuilder private var content: some View {
        if !loaded {
            ProgressView("Loading PDFs…")
        } else if files.isEmpty {
            if #available(iOS 17.0, *) {
                ContentUnavailableView {
                    Label("No PDFs Yet", systemImage: "doc.on.doc")
                } description: {
                    Text("Scan a document or bring in a PDF from Files.")
                } actions: {
                    emptyActions
                }
            } else {
                VStack(spacing: AppTheme.Space.md) {
                    Image(systemName: "doc.on.doc").font(.largeTitle).foregroundStyle(.secondary)
                    Text("No PDFs Yet").font(.title2.bold())
                    Text("Scan a document or bring in a PDF from Files.").foregroundStyle(.secondary)
                    emptyActions
                }
                .multilineTextAlignment(.center)
                .padding(AppTheme.Space.xxl)
            }
        } else if visibleFiles.isEmpty {
            if #available(iOS 17.0, *) {
                ContentUnavailableView.search(text: query)
            } else {
                Label("No Matching PDFs", systemImage: "magnifyingglass").foregroundStyle(.secondary)
            }
        } else if layout == .grid {
            ScrollView {
                LazyVGrid(columns: columns,
                          alignment: .leading, spacing: AppTheme.Space.md) {
                    ForEach(visibleFiles) { file in
                        fileButton(file, grid: true)
                            .contextMenu { fileActions(file) }
                    }
                }
                .padding(.horizontal, AppTheme.Space.lg)
                .padding(.vertical, AppTheme.Space.md)
            }
            .refreshable { reload = UUID() }
        } else {
            List(visibleFiles) { file in
                fileButton(file, grid: false)
                    .contextMenu { fileActions(file) }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) { deleting = file } label: { Label("Delete", systemImage: "trash") }
                        Button { startRename(file) } label: { Label("Rename", systemImage: "pencil") }.tint(.indigo)
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        Button { perform("PDF duplicated") { _ = try PDFLibrary.duplicate(file.url) } }
                            label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                            .tint(.teal)
                    }
                    .listRowBackground(AppTheme.card)
            }
            .listStyle(.insetGrouped)
            .refreshable { reload = UUID() }
        }
    }

    private func fileButton(_ file: LibraryFile, grid: Bool) -> some View {
        Button { open(file) } label: { LibraryDocument(file: file, grid: grid) }
            .buttonStyle(.plain)
            .accessibilityLabel(file.name)
            .accessibilityValue(metadata(file))
            .disabled(busy)
    }

    @ViewBuilder private func fileActions(_ file: LibraryFile) -> some View {
        Button { open(file) } label: { Label("Open", systemImage: "arrow.up.right") }
        Button { startRename(file) } label: { Label("Rename", systemImage: "pencil") }
        Button { perform("PDF duplicated") { _ = try PDFLibrary.duplicate(file.url) } }
            label: { Label("Duplicate", systemImage: "plus.square.on.square") }
        Button { open(file, tool: .pages) } label: { Label("Organize Pages", systemImage: "square.grid.2x2") }
        Button { open(file, tool: .ocr) } label: { Label("OCR", systemImage: "text.viewfinder") }
        ShareLink(item: file.url)
        Button(role: .destructive) { deleting = file } label: { Label("Delete", systemImage: "trash") }
    }

    private var options: some View {
        Menu {
            Picker("Sort", selection: $sort) {
                ForEach(Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("View Mode", selection: $layout) {
                ForEach(Layout.allCases, id: \.self) { Label($0.rawValue, systemImage: $0.icon).tag($0) }
            }
            Button { about = true } label: { Label("About PdfCraft", systemImage: "info.circle") }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("Library Options")
    }

    private var dock: some View {
        FloatingControls {
            HStack(spacing: AppTheme.Space.xs) {
                scanDockButton
                Button { importing = true } label: {
                    Image(systemName: "square.and.arrow.down")
                        .font(.body.weight(.semibold))
                        .frame(width: 46, height: 46)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Import PDF")
            }
            .padding(AppTheme.Space.xs)
            .modifier(AdaptiveGlass())
        }
    }

    @ViewBuilder private var scanDockButton: some View {
        if #available(iOS 26.0, *) {
            Button(action: startScan) { scanLabel }
                .buttonStyle(.glassProminent)
        } else {
            Button(action: startScan) { scanLabel }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
        }
    }

    private var scanLabel: some View {
        Label("Scan", systemImage: "doc.viewfinder")
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, AppTheme.Space.sm)
            .frame(minHeight: 38)
    }

    private var emptyActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppTheme.Space.sm) { emptyScan; emptyImport }
            VStack(spacing: AppTheme.Space.sm) { emptyScan; emptyImport }
        }
        .controlSize(.large)
    }

    private var emptyScan: some View {
        Button(action: startScan) { Label("Scan", systemImage: "doc.viewfinder") }.buttonStyle(.borderedProminent)
    }

    private var emptyImport: some View {
        Button { importing = true } label: { Label("Import", systemImage: "square.and.arrow.down") }.buttonStyle(.bordered)
    }

    private var aboutSheet: some View {
        NavigationStack {
            Form {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                LabeledContent("Build", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "")
            }
            .navigationTitle("About PdfCraft").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { about = false } } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func open(_ file: LibraryFile, tool: WorkspaceTool? = nil) {
        path.append(Route(url: file.url, tool: tool))
    }

    private func startRename(_ file: LibraryFile) {
        name = file.name
        editing = file
    }

    private func startScan() {
        Task {
            guard VNDocumentCameraViewController.isSupported else {
                error = PDFIssue.cameraUnavailable.localizedDescription
                return
            }
            let status = AVCaptureDevice.authorizationStatus(for: .video)
            let allowed: Bool
            if status == .notDetermined {
                allowed = await AVCaptureDevice.requestAccess(for: .video)
            } else {
                allowed = status == .authorized
            }
            if allowed { scan = true } else { error = PDFIssue.cameraDenied.localizedDescription }
        }
    }

    private func importFiles(_ urls: [URL], openFirst: Bool = false) {
        guard !urls.isEmpty, !busy else { return }
        busy = true
        Task {
            let results = await Task.detached(priority: .userInitiated) {
                urls.map { url in Result { try PDFLibrary.importFile(url) } }
            }.value
            busy = false
            reload = UUID()
            let imported = results.compactMap { try? $0.get() }
            let existing = imported.filter { !$0.created }.count
            if existing > 0 {
                let added = imported.count - existing
                toast = ToastMessage(title: added == 0 ? "Already in Library" : "\(added) saved, \(existing) already in Library")
            } else if !imported.isEmpty {
                toast = ToastMessage(title: "Saved to Library")
            }
            if openFirst, let first = imported.first { path = [Route(url: first.url)] }
            for result in results {
                if case .failure(let failure) = result {
                    error = failure.localizedDescription
                    break
                }
            }
        }
    }

    private func perform(_ message: String, _ operation: @escaping @Sendable () throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false; reload = UUID() }
            do {
                try await Task.detached(priority: .userInitiated, operation: operation).value
                toast = ToastMessage(title: message)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func metadata(_ file: LibraryFile) -> String {
        [file.locked ? "Locked" : file.pages.map { "\($0) pages" }, file.sizeLabel].compactMap { $0 }.joined(separator: ", ")
    }
}

private struct LibraryDocument: View {
    let file: LibraryFile
    let grid: Bool
    @State private var cover: UIImage?

    var body: some View {
        Group {
            if grid {
                VStack(alignment: .leading, spacing: AppTheme.Space.md) {
                    paper.frame(height: 170)
                        .overlay(alignment: .topTrailing) {
                            if file.locked {
                                Image(systemName: "lock.fill").font(.caption2.weight(.semibold))
                                    .padding(AppTheme.Space.sm).background(AppTheme.card, in: Capsule())
                                    .padding(AppTheme.Space.sm).accessibilityHidden(true)
                            }
                        }
                    details.padding(.horizontal, AppTheme.Space.xs)
                }
                .padding(AppTheme.Space.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppTheme.Radius.card))
            } else {
                HStack(spacing: AppTheme.Space.md) {
                    paper.frame(width: 46, height: 54)
                    details
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .padding(.vertical, AppTheme.Space.xs)
            }
        }
        .contentShape(Rectangle())
        .task(id: file) {
            cover = nil
            let image = await PDFThumbnailCache.shared.cover(for: file)
            if !Task.isCancelled { cover = image }
        }
    }

    private var paper: some View {
        ZStack {
            AppTheme.desk
            if let cover {
                Image(uiImage: cover).resizable().scaledToFit()
                    .overlay { Rectangle().strokeBorder(AppTheme.paperBorder) }
                    .shadow(color: .black.opacity(0.17), radius: 3, y: 2)
                    .padding(grid ? AppTheme.Space.md : AppTheme.Space.xs)
            } else {
                DocumentPlaceholder(symbol: file.locked ? "lock.doc" : "doc")
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.thumbnail))
        .accessibilityHidden(true)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: AppTheme.Space.xs) {
            Text(file.name).font(.subheadline.weight(.semibold)).lineLimit(2)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppTheme.Space.sm) { pageLabel; Text(file.sizeLabel) }
                VStack(alignment: .leading, spacing: 2) { pageLabel; Text(file.sizeLabel) }
            }
            .font(AppTheme.metric)
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var pageLabel: some View {
        if file.locked {
            Label("Locked", systemImage: "lock.fill")
        } else if let pages = file.pages {
            Text(pages == 1 ? "1 page" : "\(pages) pages")
        }
    }
}
