import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct PageThumbnail: View {
    @ObservedObject var session: PDFSession
    let index: Int
    let height: CGFloat
    let selected: Bool
    @State private var image: UIImage?

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: AppTheme.Radius.thumbnail).fill(AppTheme.desk)
            Group {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                        .overlay { Rectangle().strokeBorder(AppTheme.paperBorder) }
                        .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                } else {
                    DocumentPlaceholder()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(AppTheme.Space.sm)
            Text("\(index + 1)")
                .font(.caption2.monospacedDigit().weight(.semibold))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(AppTheme.card, in: Capsule())
                .padding(AppTheme.Space.xs)
        }
        .frame(height: height)
        .frame(minWidth: height == 58 ? 48 : 0)
        .overlay {
            RoundedRectangle(cornerRadius: AppTheme.Radius.thumbnail)
                .strokeBorder(selected ? AppTheme.accent : AppTheme.paperBorder, lineWidth: selected ? 2 : 1)
        }
        .accessibilityHidden(true)
        .task(id: session.revision) {
            image = nil
            let result = await PDFThumbnailCache.shared.page(at: index, url: session.url, password: session.password,
                                                             version: session.revision.uuidString, limit: 320)
            if !Task.isCancelled { image = result }
        }
    }
}

struct PageOrganizerView: View {
    @ObservedObject var session: PDFSession
    let current: Int
    let jump: (Int) -> Void
    let notify: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selecting = false
    @State private var selected: Set<Int> = []
    @State private var merge = false
    @State private var delete = false
    @State private var busy = false
    @State private var error: String?
    @State private var toast: ToastMessage?
    @State private var splitFiles: ExportItems?
    @State private var dragKey = UUID()

    private var count: Int { session.document.pageCount }
    private var canEdit: Bool { session.editable && !busy }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: AppTheme.Space.md), count: 3),
                              spacing: AppTheme.Space.md) {
                        ForEach(0..<count, id: \.self) { index in
                            pageButton(index).id(index)
                        }
                    }
                    .padding(AppTheme.Space.lg)
                }
                .onAppear { proxy.scrollTo(current, anchor: .center) }
            }
            .background(AppTheme.canvas)
            .navigationTitle(selecting ? "\(selected.count) Selected" : "Organize Pages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .primaryAction) {
                    Button(selecting ? "Cancel" : "Select") {
                        selecting.toggle()
                        selected.removeAll()
                    }
                    .disabled(!canEdit)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { actions }
            .overlay {
                if busy {
                    ProgressView("Preparing PDFs…").padding(AppTheme.Space.lg)
                        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppTheme.Radius.card))
                }
            }
            .toast($toast)
        }
        .interactiveDismissDisabled(busy)
        .fileImporter(isPresented: $merge, allowedContentTypes: [.pdf]) { result in
            do { try mergePDF(result.get()) } catch { self.error = error.localizedDescription }
        }
        .sheet(item: $splitFiles) { items in ExportSheet(items: items) }
        .confirmationDialog("Delete selected pages?", isPresented: $delete, titleVisibility: .visible) {
            Button("Delete \(selected.count) Pages", role: .destructive) {
                let pages = selected.sorted(by: >)
                edit("Pages deleted") { pdf in
                    guard pages.count < pdf.pageCount else { throw PDFIssue.noPages }
                    pages.forEach { pdf.removePage(at: $0) }
                }
            }
        } message: {
            Text("This updates the PDF in your library.")
        }
        .alert("Organize Pages", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    @ViewBuilder private func pageButton(_ index: Int) -> some View {
        let tile = Button {
            if selecting {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.17)) {
                    if !selected.insert(index).inserted { selected.remove(index) }
                }
            } else {
                jump(index)
                dismiss()
            }
        } label: {
            PageThumbnail(session: session, index: index, height: 120,
                          selected: selecting ? selected.contains(index) : current == index)
                .overlay(alignment: .topLeading) {
                    if selected.contains(index) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(AppTheme.accent)
                            .padding(AppTheme.Space.sm)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Page \(index + 1)")
        .accessibilityAddTraits(selected.contains(index) ? .isSelected : [])
        .disabled(busy)
        if canEdit && !selecting {
            tile.draggable("\(dragKey.uuidString):\(index)")
                .dropDestination(for: String.self) { items, _ in
                    guard let item = items.first,
                          item.hasPrefix(dragKey.uuidString + ":"),
                          let source = Int(item.split(separator: ":").last ?? ""), source != index else { return false }
                    return move(source, to: index)
                }
                .contextMenu {
                    Button("Move Earlier") { _ = move(index, to: index - 1) }.disabled(index == 0)
                    Button("Move Later") { _ = move(index, to: index + 1) }.disabled(index + 1 == count)
                }
                .accessibilityAction(named: Text("Move Earlier")) { if index > 0 { _ = move(index, to: index - 1) } }
                .accessibilityAction(named: Text("Move Later")) { if index + 1 < count { _ = move(index, to: index + 1) } }
        } else {
            tile
        }
    }

    private var actions: some View {
        HStack(spacing: 0) {
            DockAction(title: "Rotate", symbol: "rotate.right") {
                let pages = selected
                edit("Pages rotated") { pdf in
                    for index in pages {
                        guard let page = pdf.page(at: index) else { throw PDFIssue.missingPage }
                        page.rotation = (page.rotation % 360 + 90) % 360
                    }
                }
            }
            .disabled(!canEdit || selected.isEmpty)
            Spacer(minLength: 0)
            Menu {
                Button("Extract Selected Pages") { extract(split: false) }.disabled(selected.isEmpty)
                Button("Split into Single Pages") { extract(split: true) }.disabled(count < 2)
            } label: {
                VStack(spacing: AppTheme.Space.xs) {
                    Image(systemName: "scissors").font(.body.weight(.semibold))
                    Text("Split / Extract").font(.caption2.weight(.semibold))
                }
                .frame(minWidth: 62, minHeight: 46)
            }
            .disabled(!canEdit || (selected.isEmpty && count < 2))
            Spacer(minLength: 0)
            DockAction(title: "Merge PDF", symbol: "doc.on.doc") { merge = true }.disabled(!canEdit)
            Spacer(minLength: 0)
            DockAction(title: "Delete", symbol: "trash") { delete = true }
                .disabled(!canEdit || selected.isEmpty || selected.count == count)
        }
        .padding(.horizontal, AppTheme.Space.lg)
        .padding(.vertical, AppTheme.Space.xs)
        .background(AppTheme.card)
        .overlay(alignment: .top) { Divider() }
    }

    @discardableResult private func move(_ source: Int, to destination: Int) -> Bool {
        edit("Page moved") { pdf in
            guard source >= 0, source < pdf.pageCount, destination >= 0, destination < pdf.pageCount else {
                throw PDFIssue.missingPage
            }
            pdf.exchangePage(at: source, withPageAt: destination)
            // Shift the displaced page back through the gap, keeping intervening pages in order.
            if source < destination {
                for index in source..<(destination - 1) { pdf.exchangePage(at: index, withPageAt: index + 1) }
            } else if destination + 1 < source {
                for index in stride(from: source, to: destination + 1, by: -1) { pdf.exchangePage(at: index, withPageAt: index - 1) }
            }
        }
    }

    @discardableResult private func edit(_ message: String, _ transform: (PDFDocument) throws -> Void) -> Bool {
        do {
            try session.edit(transform)
            selected.removeAll()
            selecting = false
            toast = ToastMessage(title: message)
            dragKey = UUID()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func mergePDF(_ url: URL) throws {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var read: Result<PDFDocument, Error> = .failure(PDFIssue.unreadable)
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordinationError) { file in
            read = Result {
                let pdf = try PDFEngine.open(file, password: nil)
                guard !pdf.isEncrypted else { throw PDFIssue.unlockFirst }
                return try PDFEngine.extract(pdf, indices: Array(0..<pdf.pageCount))
            }
        }
        if let coordinationError { throw coordinationError }
        let incoming = try read.get()
        edit("PDF merged") { pdf in
            try PDFEngine.append(incoming, indices: Array(0..<incoming.pageCount), to: pdf)
        }
    }

    private func extract(split: Bool) {
        busy = true
        let indices = selected.sorted()
        let url = session.url
        Task {
            defer { busy = false }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let pdf = try PDFEngine.open(url, password: nil)
                    guard !pdf.isEncrypted else { throw PDFIssue.unlockFirst }
                    if split {
                        let folder = try PDFEngine.exportFolder()
                        do {
                            return try (0..<pdf.pageCount).map { index in
                                try autoreleasepool {
                                    let part = try PDFEngine.extract(pdf, indices: [index])
                                    let output = folder.appendingPathComponent("Page \(index + 1).pdf")
                                    try PDFEngine.serialized(part).write(to: output, options: .atomic)
                                    return output
                                }
                            }
                        } catch {
                            try? FileManager.default.removeItem(at: folder)
                            throw error
                        }
                    }
                    let part = try PDFEngine.extract(pdf, indices: indices)
                    let name = url.deletingPathExtension().lastPathComponent + " extract"
                    return [try PDFLibrary.add(PDFEngine.serialized(part), name: name)]
                }.value
                if split {
                    splitFiles = ExportItems(title: "Split PDF", urls: result)
                } else {
                    toast = ToastMessage(title: "Saved to Library")
                    notify("Saved to Library")
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}
