import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct OCRSheet: View {
    enum Scope: String, CaseIterable { case page = "Current Page", document = "All Pages" }

    @ObservedObject var session: PDFSession
    let page: Int
    @Environment(\.dismiss) private var dismiss
    @State private var scope = Scope.page
    @State private var worker: Task<String, Error>?
    @State private var progress = 0
    @State private var total = 0
    @State private var result: String?
    @State private var error: String?
    @State private var toast: ToastMessage?
    @State private var export = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Space.lg) {
                    Picker("Pages to Recognize", selection: $scope) {
                        ForEach(Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(worker != nil)
                    .onChange(of: scope) { _ in result = nil }
                    if worker != nil {
                        VStack(alignment: .leading, spacing: AppTheme.Space.md) {
                            Label("Recognizing Text", systemImage: "text.viewfinder").font(.headline)
                            ProgressView(value: Double(progress), total: Double(max(total, 1)))
                            Text("\(progress) of \(total) pages").font(AppTheme.metric).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                        .padding(AppTheme.Space.lg)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppTheme.Radius.card))
                    } else if let result {
                        if result.isEmpty {
                            Label("No Text Found", systemImage: "text.viewfinder")
                                .font(.headline).foregroundStyle(.secondary)
                        } else {
                            Text(result)
                                .font(AppTheme.reading)
                                .lineSpacing(5)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(AppTheme.Space.xl)
                                .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppTheme.Radius.card))
                        }
                    } else {
                        Text("Recognize text in scanned or image-based pages.")
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(AppTheme.Space.lg)
            }
            .background(AppTheme.canvas)
            .navigationTitle("Recognize Text")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .safeAreaInset(edge: .bottom, spacing: 0) { actions }
            .toast($toast)
        }
        .onDisappear { worker?.cancel() }
        .fileExporter(isPresented: $export, document: TextExport(text: result ?? ""), contentType: .plainText,
                      defaultFilename: session.url.deletingPathExtension().lastPathComponent + " OCR.txt") { response in
            if case .failure(let failure) = response { error = failure.localizedDescription }
        }
        .alert("Recognize Text", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppTheme.Space.sm) { actionButtons }
            VStack(spacing: AppTheme.Space.sm) { actionButtons }
        }
        .controlSize(.large)
        .frame(maxWidth: .infinity)
        .padding(AppTheme.Space.md)
        .background(AppTheme.card)
        .overlay(alignment: .top) { Divider() }
    }

    @ViewBuilder private var actionButtons: some View {
        if let worker {
            Button("Cancel Scan", role: .cancel) { worker.cancel() }.buttonStyle(.bordered)
        } else if let result, !result.isEmpty {
            Button {
                UIPasteboard.general.string = result
                toast = ToastMessage(title: "OCR Text Copied", symbol: "doc.on.doc")
            } label: { Label("Copy All", systemImage: "doc.on.doc") }
            .buttonStyle(.borderedProminent)
            Button { export = true } label: { Label("Export .txt", systemImage: "square.and.arrow.up") }
                .buttonStyle(.bordered)
        } else {
            Button(action: recognize) { Label("Recognize Text", systemImage: "text.viewfinder") }
                .buttonStyle(.borderedProminent)
                .disabled(!session.document.allowsCopying)
        }
    }

    private func recognize() {
        let indices = scope == .page ? [page] : Array(0..<session.document.pageCount)
        let url = session.url
        let password = session.password
        progress = 0
        total = indices.count
        result = nil
        let task = Task.detached(priority: .userInitiated) {
            try await PDFEngine.recognize(url, password: password, indices: indices) { completed in
                await MainActor.run { progress = completed }
            }
        }
        worker = task
        Task {
            defer { worker = nil }
            do {
                let text = try await task.value
                if !task.isCancelled { result = text }
            } catch is CancellationError {
                // A cancelled scan does not replace an existing result.
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct TextExport: FileDocument {
    static let readableContentTypes: [UTType] = [.plainText]
    let text: String

    init(text: String) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents, let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.text = text
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
