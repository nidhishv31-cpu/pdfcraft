import PDFKit
import SwiftUI
import UIKit

struct PDFToolsSheet: View {
    @ObservedObject var session: PDFSession
    let page: Int
    let notify: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var detent: PresentationDetent = .large
    @State private var password = ""
    @State private var confirmation = ""
    @State private var watermark = ""
    @State private var preview: UIImage?
    @State private var quality: PDFEngine.Compression = PDFEngine.Compression.medium.available ? .medium : .high
    @State private var busy = false
    @State private var error: String?
    @State private var toast: ToastMessage?
    @State private var export: ExportItems?
    @State private var statistics: CompressionStats?

    private struct CompressionStats {
        let before: Int
        let after: Int
        let saved: Bool
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Edit") {
                    NavigationLink {
                        RedactionView(session: session, busy: $busy, notify: { message in
                            notify(message)
                            dismiss()
                        }, page: page)
                    } label: { ToolLabel(title: "Redact", icon: "rectangle.fill", tint: .primary) }
                        .disabled(!session.editable || busy)
                    Button {
                        do {
                            try session.saveForm()
                            notify("Form Saved")
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    } label: { ToolLabel(title: "Save Form Changes", icon: "checkmark.square", tint: .green) }
                        .disabled(!session.editable || busy)
                }
                Section("Security") {
                    NavigationLink {
                        securityForm(removing: false)
                    } label: { ToolLabel(title: "Lock PDF", icon: "lock", tint: .indigo) }
                        .disabled(!session.editable || busy)
                    NavigationLink {
                        securityForm(removing: true)
                    } label: { ToolLabel(title: "Unlock PDF", icon: "lock.open", tint: .blue) }
                        .disabled(!session.document.isEncrypted || busy)
                }
                Section {
                    NavigationLink { watermarkForm } label: { ToolLabel(title: "Watermark", icon: "drop", tint: .purple) }
                        .disabled(!session.editable || busy)
                    NavigationLink { compressionForm } label: { ToolLabel(title: "Compress", icon: "arrow.down.right.and.arrow.up.left", tint: .orange) }
                        .disabled(!session.editable || busy)
                } header: {
                    Text("Enhance")
                } footer: {
                    if !session.editable { Text("Save an unlocked copy to edit or compress this PDF.") }
                }
                Section("Export") {
                    Menu {
                        Button("Current Page") { exportImages([page]) }
                        Button("All Pages") { exportImages(Array(0..<session.document.pageCount)) }
                    } label: {
                        ToolLabel(title: "Export Pages as Images", icon: "photo.on.rectangle", tint: .teal)
                    }
                    .disabled(!session.document.allowsCopying || busy)
                    Button(action: flatten) {
                        ToolLabel(title: "Save Flattened Copy", icon: "square.stack.3d.down.right", tint: .indigo)
                    }
                    .disabled(!session.editable || busy)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Tools")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(busy) } }
            .overlay {
                if busy {
                    ProgressView("Preparing Export…")
                        .padding(AppTheme.Space.lg)
                        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppTheme.Radius.card))
                }
            }
            .toast($toast)
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .interactiveDismissDisabled(busy)
        .sheet(item: $export) { items in ExportSheet(items: items) }
        .alert("PDF Tools", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func securityForm(removing: Bool) -> some View {
        Form {
            Section {
                SecureField(removing ? "Owner Password" : "New Password", text: $password)
                if !removing { SecureField("Confirm Password", text: $confirmation) }
            } footer: {
                Text(removing ? "Save the pages as a new PDF without a password. Your protected PDF stays in the library."
                     : "The password is required each time someone opens this PDF.")
            }
            Button(removing ? "Save Unlocked Copy" : "Lock PDF") {
                do {
                    if removing { _ = try session.saveUnlockedCopy(password) } else { try session.lock(password) }
                    password = ""
                    confirmation = ""
                    notify(removing ? "Unlocked Copy Saved" : "PDF Locked")
                    dismiss()
                } catch { self.error = error.localizedDescription }
            }
            .disabled(password.isEmpty || (!removing && password != confirmation))
        }
        .navigationTitle(removing ? "Unlock PDF" : "Lock PDF")
        .onDisappear { password = ""; confirmation = "" }
    }

    private var watermarkForm: some View {
        Form {
            Section("Preview") {
                ZStack {
                    AppTheme.desk
                    if let preview {
                        Image(uiImage: preview).resizable().scaledToFit()
                            .overlay {
                                Text(watermark).font(.system(.headline).weight(.semibold))
                                    .foregroundStyle(Color(white: 0.3).opacity(0.6))
                                    .lineLimit(1).minimumScaleFactor(0.15).padding(AppTheme.Space.md)
                            }
                            .shadow(color: .black.opacity(0.18), radius: 3, y: 2)
                            .padding(AppTheme.Space.lg)
                    }
                }
                .frame(height: 180)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.thumbnail))
                .accessibilityHidden(true)
            }
            Section {
                TextField("Watermark Text", text: $watermark)
                    .onChange(of: watermark) { text in if text.count > 100 { watermark = String(text.prefix(100)) } }
                Button("Apply to All Pages") {
                    do {
                        try session.edit { try PDFEngine.watermark($0, text: watermark) }
                        notify("Watermark Applied")
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }
                .disabled(watermark.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !session.editable)
            }
        }
        .navigationTitle("Watermark")
        .task(id: session.revision) {
            if let current = session.document.page(at: page) { preview = PDFEngine.thumbnail(current, limit: 480) }
        }
    }

    private var compressionForm: some View {
        Form {
            Section {
                ForEach(PDFEngine.Compression.allCases) { choice in
                    Button {
                        quality = choice
                        statistics = nil
                    } label: {
                        HStack(spacing: AppTheme.Space.md) {
                            VStack(alignment: .leading, spacing: AppTheme.Space.xs) {
                                Text(choice.rawValue).font(.headline)
                                Text(choice.description).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: quality == choice ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(quality == choice ? AppTheme.accent : Color.secondary)
                        }
                        .padding(AppTheme.Space.md)
                        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppTheme.Radius.card))
                        .overlay {
                            RoundedRectangle(cornerRadius: AppTheme.Radius.card)
                                .strokeBorder(quality == choice ? AppTheme.accent : AppTheme.paperBorder)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(quality == choice ? .isSelected : [])
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .disabled(busy || !choice.available)
                }
            } header: {
                Text("Image Quality")
            } footer: {
                if !PDFEngine.Compression.medium.available {
                    Text(PDFIssue.compressionUnavailable.localizedDescription)
                }
            }
            Section {
                Button("Save Compressed Copy", action: compress).disabled(busy || !session.editable)
                if let statistics {
                    LabeledContent("Original", value: ByteCountFormatter.string(fromByteCount: Int64(statistics.before), countStyle: .file))
                        .font(AppTheme.metric)
                    LabeledContent("Compressed", value: ByteCountFormatter.string(fromByteCount: Int64(statistics.after), countStyle: .file))
                        .font(AppTheme.metric)
                    Text(statistics.saved ? "The copy is in your library." : "These settings did not produce a smaller PDF.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if busy { ProgressView("Compressing…") }
            }
        }
        .navigationTitle("Compress")
        .navigationBarBackButtonHidden(busy)
    }

    private func compress() {
        let url = session.url
        let quality = quality
        busy = true
        Task {
            defer { busy = false }
            do {
                statistics = try await Task.detached(priority: .userInitiated) {
                    let pdf = try PDFEngine.open(url)
                    guard !pdf.isEncrypted else { throw PDFIssue.unlockFirst }
                    let original = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    let data = try PDFEngine.serialized(pdf, options: quality.writeOptions())
                    let smaller = data.count < original
                    if smaller {
                        _ = try PDFLibrary.add(data, name: url.deletingPathExtension().lastPathComponent + " compressed")
                    }
                    return CompressionStats(before: original, after: data.count, saved: smaller)
                }.value
                if statistics?.saved == true { toast = ToastMessage(title: "Saved to Library") }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func flatten() {
        busy = true
        let url = session.url
        Task {
            defer { busy = false }
            do {
                try session.checkVersion()
                let snapshot = try PDFEngine.serialized(session.document)
                let data = try await Task.detached(priority: .userInitiated) {
                    guard let pdf = PDFDocument(data: snapshot) else { throw PDFIssue.unreadable }
                    return try PDFEngine.flattened(pdf, masks: [:])
                }.value
                _ = try PDFLibrary.add(data, name: url.deletingPathExtension().lastPathComponent + " flattened")
                notify("Flattened Copy Saved")
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }

    private func exportImages(_ pages: [Int]) {
        busy = true
        let url = session.url
        let password = session.password
        Task {
            defer { busy = false }
            do {
                let urls = try await Task.detached(priority: .userInitiated) {
                    try PDFEngine.exportImages(url, password: password, indices: pages)
                }.value
                export = ExportItems(title: "Export Pages as Images", urls: urls)
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct ToolLabel: View {
    let title: String
    let icon: String
    let tint: Color

    var body: some View {
        Label {
            Text(title).foregroundStyle(Color.primary)
        } icon: {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 9))
        }
    }
}

struct ExportItems: Identifiable {
    let id = UUID()
    let title: String
    let urls: [URL]
}

struct ExportSheet: View {
    let items: ExportItems
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ShareLink(items: items.urls) { Label("Share All Files", systemImage: "square.and.arrow.up") }
                ForEach(items.urls, id: \.self) { url in
                    ShareLink(item: url) { Label(url.lastPathComponent, systemImage: "doc") }
                }
            }
            .navigationTitle(items.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
