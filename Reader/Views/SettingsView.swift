import SwiftData
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: ReaderSettings
    @Environment(\.dismiss) private var dismiss
    @Query private var books: [Book]
    @AppStorage("appearance") private var appearance = 0
    @EnvironmentObject private var importer: BookImporter
    @Environment(\.modelContext) private var context
    @State private var confirmReset = false
    @State private var orphanCount = 0
    @State private var exportDoc: BackupDocument?
    @State private var exporting = false
    @State private var pickBackup = false
    @State private var pendingRestore: LibraryBackup.File?
    @State private var lastBackup: Date?
    /// Settings is a sheet, so the app's toasts would be hidden behind it: show results here.
    @State private var notice: String?
    @State private var rebuilding = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Appearance") {
                    Picker("App theme", selection: $appearance) {
                        Text("System").tag(0)
                        Text("Light").tag(1)
                        Text("Dark").tag(2)
                    }
                }
                Section("Reading") {
                    NavigationLink("Text & Layout") { ReaderAppearanceForm(isPDF: false).navigationTitle("Text & Layout") }
                    Toggle("Tap left edge for previous page", isOn: $settings.prefs.tapLeftGoesBack)
                    Toggle("Keep screen on while reading", isOn: $settings.prefs.keepAwake)
                    Toggle("Invert PDFs in dark themes", isOn: $settings.prefs.invertPDFInDark)
                }
                Section {
                    LabeledContent("Books", value: "\(books.count)")
                    LabeledContent("Space used", value: ByteCountFormatter.string(fromByteCount: BookStorage.size(of: BookStorage.booksDirectory), countStyle: .file))
                    if orphanCount > 0 || rebuilding {
                        Button {
                            rebuilding = true
                            Task {
                                let n = await LibraryRebuild.run(context: context)
                                rebuilding = false
                                orphanCount = LibraryRebuild.orphans(known: Set(books.map(\.folderName))).count
                                notice = ("\(n) book\(n == 1 ? "" : "s") added back to the library.")
                            }
                        } label: {
                            HStack {
                                Text(rebuilding ? "Rebuilding…" : "Rebuild Library (\(orphanCount) found)")
                                if rebuilding { Spacer(); ProgressView() }
                            }
                        }
                        .disabled(rebuilding)
                    }
                } header: {
                    Text("Storage")
                } footer: {
                    if orphanCount > 0 {
                        Text("\(orphanCount) book\(orphanCount == 1 ? " is" : "s are") stored on this iPhone but missing from the library. Rebuild adds them back from what's stored, without importing anything. Reading progress, stats and highlights can't be recovered.")
                    }
                }
                Section {
                    Button("Back Up Now") {
                        do {
                            try LibraryBackup.saveToFolder(context: context)
                            lastBackup = LibraryBackup.lastBackup
                            notice = ("Backup saved. You'll find it in Files › On My iPhone › Reader › Backups.")
                        } catch { notice = ("Backup failed: \(error.localizedDescription)") }
                    }
                    Button("Export Backup…") {
                        do {
                            exportDoc = BackupDocument(data: try LibraryBackup.encode(LibraryBackup.make(context: context)))
                            exporting = true
                        } catch { notice = ("Export failed: \(error.localizedDescription)") }
                    }
                    Button("Restore from Backup…") { pickBackup = true }
                } header: {
                    Text("Backup")
                } footer: {
                    Text("A backup holds your library list, progress, highlights, collections, reading time and finished history, not the book files. One is made automatically each day; the last 7 are kept in Files › On My iPhone › Reader › Backups.\(lastBackup.map { " Last backup: \($0.formatted(date: .abbreviated, time: .shortened))." } ?? "")")
                }
                Section {
                    Button("Reset Everything", role: .destructive) { confirmReset = true }
                } footer: {
                    Text("Deletes all books, highlights, collections, stats and settings, and forgets the library folder. Your files and Calibre folder aren't touched.")
                }
                Section {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
                }
            }
            .confirmationDialog("Reset everything?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Reset Everything", role: .destructive) {
                    resetEverything()
                    dismiss()
                }
            } message: {
                Text("This can't be undone.")
            }
            .task {
                orphanCount = LibraryRebuild.orphans(known: Set(books.map(\.folderName))).count
                lastBackup = LibraryBackup.lastBackup
            }
            .fileExporter(isPresented: $exporting, document: exportDoc, contentType: .json, defaultFilename: LibraryBackup.fileName) { result in
                if case .failure(let e) = result { notice = ("Export failed: \(e.localizedDescription)") }
            }
            .fileImporter(isPresented: $pickBackup, allowedContentTypes: [.json, .plainText, .data]) { result in
                var file: LibraryBackup.File?
                var message: String?
                switch result {
                case .success(let url):
                    let ok = url.startAccessingSecurityScopedResource()
                    defer { if ok { url.stopAccessingSecurityScopedResource() } }
                    do { file = try LibraryBackup.decode(try Data(contentsOf: url)) }
                    catch { message = error.localizedDescription }
                case .failure(let e):
                    message = "Couldn't open the backup: \(e.localizedDescription)"
                }
                // Wait until the file picker has closed: a question or message shown while it's
                // still closing is dropped by iOS, which made Restore look like it did nothing.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(600))
                    if let file { pendingRestore = file } else { notice = message }
                }
            }
            .confirmationDialog("Restore this backup?", isPresented: Binding(get: { pendingRestore != nil }, set: { if !$0 { pendingRestore = nil } }), titleVisibility: .visible) {
                Button("Restore") {
                    guard let f = pendingRestore else { return }
                    let r = LibraryBackup.restore(f, context: context)
                    pendingRestore = nil
                    orphanCount = LibraryRebuild.orphans(known: Set(books.map(\.folderName))).count
                    var msg = "Restored \(r.books) book\(r.books == 1 ? "" : "s")"
                    if r.highlights > 0 { msg += " · \(r.highlights) highlights" }
                    if r.missingFiles > 0 { msg += " · \(r.missingFiles) skipped (book files no longer on this iPhone)" }
                    notice = msg
                }
            } message: {
                if let f = pendingRestore {
                    Text("Backup from \(f.created.formatted(date: .abbreviated, time: .shortened)) with \(f.books.count) books. Progress, status and details of those books are set to the backup's; highlights, collections, reading time and finished history are added. Nothing is deleted.")
                }
            }
            .alert(notice ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                Button("OK", role: .cancel) {}
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func resetEverything() {
        func wipe<T: PersistentModel>(_ type: T.Type) {
            for o in (try? context.fetch(FetchDescriptor<T>())) ?? [] { context.delete(o) }
        }
        wipe(Annotation.self)
        wipe(BookCollection.self)
        wipe(Book.self)
        wipe(ReadingDay.self)
        wipe(FinishedEntry.self)
        wipe(WantToRead.self)
        try? context.save()

        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(at: BookStorage.booksDirectory, includingPropertiesForKeys: nil) {
            for u in items { try? fm.removeItem(at: u) }
        }
        try? fm.removeItem(at: fm.temporaryDirectory)
        try? fm.removeItem(at: WantToRead.oldCoversDirectory)

        if let id = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: id)
        }
        settings.prefs = ReaderPrefs()
        importer.libraryFolderName = nil
        importer.report = nil
        CoverVersion.shared.value += 1
        importer.show("Everything has been reset.")
    }
}
