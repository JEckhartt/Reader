import SwiftData
import SwiftUI

struct ImportView: View {
    @EnvironmentObject private var importer: BookImporter
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""

    var body: some View {
        NavigationStack {
            List {
                if importer.busy || importer.lastResult != nil {
                    Section {
                        if importer.busy {
                            HStack(spacing: 12) {
                                ProgressView()
                                Text(importer.progressText ?? "Importing…").monospacedDigit()
                            }
                        } else if let r = importer.lastResult {
                            Label(r, systemImage: "info.circle")
                        }
                    }
                }
                Section {
                    Button(action: pickFiles) {
                        row("Files", "Pick one or more books, or a .zip of a whole folder", "doc")
                    }
                    .disabled(importer.busy)
                    Button(action: pickFolder) {
                        row("Folder", "Import every book in a folder and all its subfolders", "folder")
                    }
                    .disabled(importer.busy)
                } footer: {
                    Text("If a cloud folder can't be opened, compress it in the Files app (long-press › Compress) and pick the .zip under Files instead.")
                }
                Section {
                    TextField("Paste a link", text: $link)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(download)
                    Button(action: download) { Text("Download") }
                        .disabled(link.trimmed.isEmpty || importer.busy)
                } header: {
                    Text("From a link")
                } footer: {
                    Text("A direct download link to a book file.")
                }
                Section {
                    Text("Supported: EPUB, MOBI, AZW, AZW3, PDF, TXT and ZIP archives of books. DRM-protected and KFX books can't be opened. You can also share a book to Reader from any app.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .onAppear { importer.lastResult = nil }
            .navigationTitle("Add Books")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func row(_ title: String, _ subtitle: String, _ icon: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title3).frame(width: 30).foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(.primary)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
    }

    private func pickFiles() {
        DocumentPicker.shared.present { urls in
            guard !urls.isEmpty else { return }
            importer.importFiles(urls, context: context, deleteSources: urls.allSatisfy { DocumentPicker.isOwnCopy($0) })
        }
    }

    private func pickFolder() {
        DocumentPicker.shared.presentFolder { url in
            importer.importFolder(url, context: context)
        }
    }

    private func download() {
        let l = link.trimmed
        guard !l.isEmpty else { return }
        Task {
            if await importer.importRemote(l, context: context) { link = "" }
        }
    }
}
