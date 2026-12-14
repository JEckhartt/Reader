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
                                importer.show("\(n) book\(n == 1 ? "" : "s") added back to the library.")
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
            .task { orphanCount = LibraryRebuild.orphans(known: Set(books.map(\.folderName))).count }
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
