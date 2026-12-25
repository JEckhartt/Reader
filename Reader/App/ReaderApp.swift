import SwiftData
import SwiftUI
import UIKit

@main
struct ReaderApp: App {
    @StateObject private var app = AppState()
    @StateObject private var settings = ReaderSettings.shared
    @StateObject private var importer = BookImporter()
    @StateObject private var store = LibraryStore()

    init() { SignedIdentity.fixFilePicker() }

    var body: some Scene {
        WindowGroup {
            if let container = store.container {
                RootView()
                    .environmentObject(app)
                    .environmentObject(settings)
                    .environmentObject(importer)
                    .modelContainer(container)
            } else {
                StoreErrorView(store: store)
            }
        }
    }
}

/// Opens the library database at a fixed path in the app's OWN container:
/// Application Support/Reader.store. Never the default location: when a signing tool adds
/// an App Group, SwiftData's default puts "default.store" in the group folder that every
/// app signed with the same profile shares, and another app can overwrite it.
/// If it can't be opened, the app shows the error instead of starting with an empty
/// library, and a copy is put in Files › On My iPhone › Reader › Database Backup.
@MainActor
final class LibraryStore: ObservableObject {
    @Published var container: ModelContainer?
    @Published var error: String?

    static let schema = Schema([Book.self, Annotation.self, BookCollection.self, ReadingDay.self, FinishedEntry.self, WantToRead.self])

    private static var appSupport: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var storeURL: URL { appSupport.appendingPathComponent("Reader.store") }

    init() { load() }

    /// Builds before this one used Application Support/default.store in this app's own
    /// container; move it to Reader.store once. Only this app's sandbox is touched.
    private static func moveOldStore() {
        let fm = FileManager.default
        let old = appSupport.appendingPathComponent("default.store")
        guard !fm.fileExists(atPath: storeURL.path), fm.fileExists(atPath: old.path) else { return }
        for suffix in ["", "-wal", "-shm"] {
            let src = URL(fileURLWithPath: old.path + suffix)
            guard fm.fileExists(atPath: src.path) else { continue }
            try? fm.moveItem(at: src, to: URL(fileURLWithPath: storeURL.path + suffix))
        }
    }

    func load() {
        Self.moveOldStore()
        do {
            container = try ModelContainer(for: Self.schema, configurations: ModelConfiguration(schema: Self.schema, url: Self.storeURL))
            error = nil
        } catch {
            self.error = String(describing: error)
            container = nil
            Self.backUp()
        }
    }

    /// Copies the database files to Documents/Database Backup (visible in the Files app).
    /// Never overwrites an earlier backup.
    static func backUp() {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let dir = docs.appendingPathComponent("Database Backup", isDirectory: true).appendingPathComponent(stamp, isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for suffix in ["", "-wal", "-shm"] {
            let src = URL(fileURLWithPath: storeURL.path + suffix)
            guard fm.fileExists(atPath: src.path) else { continue }
            try? fm.copyItem(at: src, to: dir.appendingPathComponent(src.lastPathComponent))
        }
    }
}

struct StoreErrorView: View {
    @ObservedObject var store: LibraryStore
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(Color.accentColor)
                Text("Your library couldn't be opened").font(.title2.bold())
                Text("Nothing has been deleted. Your books and the library database are still on this iPhone, and a copy of the database was saved in Files › On My iPhone › Reader › Database Backup. Don't import or rescan anything until this is fixed.")
                    .foregroundStyle(.secondary)
                Text(store.error ?? "")
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                HStack {
                    Button("Copy Error") { UIPasteboard.general.string = store.error }
                        .buttonStyle(.bordered)
                    Button("Try Again") { store.load() }
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(24)
        }
    }
}

enum AppTab: Hashable { case home, library, stats }

@MainActor
final class AppState: ObservableObject {
    @Published var readingBook: Book?
    @Published var tab: AppTab = .home
    @Published var showPicker = false
    @Published var pickerMode: PickerMode = .files

    func present(_ mode: PickerMode) {
        pickerMode = mode
        showPicker = true
    }
    @Published var showSettings = false

    func open(_ book: Book) {
        book.lastOpened = Date()
        if book.status == .unread { LibraryActions.setStatus(.reading, for: book) }
        if book.startedDate == nil && book.status == .reading { book.startedDate = Date() }
        readingBook = book
    }
}

struct RootView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var importer: BookImporter
    @EnvironmentObject private var settings: ReaderSettings
    @Environment(\.modelContext) private var context
    @AppStorage("appearance") private var appearance = 0

    var body: some View {
        TabView(selection: $app.tab) {
            HomeView()
                .tabItem { Label("Reading Now", systemImage: "book") }
                .tag(AppTab.home)
            LibraryView()
                .tabItem { Label("Library", systemImage: "books.vertical") }
                .tag(AppTab.library)
            StatsView()
                .tabItem { Label("Stats", systemImage: "chart.bar") }
                .tag(AppTab.stats)
        }
        .fullScreenCover(item: $app.readingBook) { book in
            ReaderView(book: book)
                .environmentObject(settings)
                .environmentObject(app)
                .environment(\.modelContext, context)
        }
        .fileImporter(isPresented: $app.showPicker,
                      allowedContentTypes: app.pickerMode == .folder ? [.folder] : BookTypes.all,
                      allowsMultipleSelection: app.pickerMode == .files) { result in
            switch result {
            case .success(let urls):
                guard !urls.isEmpty else { importer.show("No file was selected."); return }
                if app.pickerMode == .folder {
                    importer.importFolder(urls[0], context: context)
                } else {
                    importer.importFiles(urls, context: context)
                }
            case .failure(let error):
                importer.show("Couldn't open the selection: \(error.localizedDescription)")
            }
        }
        .sheet(isPresented: $importer.showReport) {
            if let r = importer.report { ImportReportView(report: r) }
        }
        .sheet(isPresented: $app.showSettings) {
            SettingsView()
                .environmentObject(settings)
                .environmentObject(importer)
                .environment(\.modelContext, context)
        }
        .overlay(alignment: .bottom) { ToastView() }
        .onOpenURL { url in
            guard url.isFileURL else { return }
            importer.importFiles([url], context: context)
        }
        .task {
            BookStorage.prepare()
            // Books imported before series/tags/IDs had their own columns.
            let books = (try? context.fetch(FetchDescriptor<Book>())) ?? []
            var changed = false
            for b in books where !b.metadataJSON.isEmpty && ((b.series.isEmpty && b.tags.isEmpty && b.calibreUUID.isEmpty) || b.calibreAdded == nil) {
                b.syncMetadataColumns()
                changed = true
            }
            if changed { try? context.save() }
            FinishedLog.seedIfNeeded(context: context)
            FinishedLog.clearStampedDates(context: context)
            WantToRead.cleanUp(context: context)
            LibraryBackup.automaticIfDue(context: context)
            await PageEstimator.fillMissing(context: context)
            importer.rescanAtLaunch(context: context)
        }
        .preferredColorScheme(appearance == 1 ? .light : appearance == 2 ? .dark : nil)
    }
}

struct ToastView: View {
    @EnvironmentObject private var importer: BookImporter
    @EnvironmentObject private var app: AppState
    var body: some View {
        VStack {
            if let n = importer.newBooksNotice, !importer.busy {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.triangle.2.circlepath").font(.title3).foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(n) new book\(n == 1 ? "" : "s") from \(importer.libraryFolderName ?? "your library folder")")
                            .font(.subheadline.weight(.semibold))
                        Text("Found when the app opened").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button("View") {
                        UserDefaults.standard.set(LibraryBrowse.books.rawValue, forKey: "libraryBrowse")
                        UserDefaults.standard.set(LibrarySort.added.rawValue, forKey: "librarySort")
                        app.tab = .library
                        importer.newBooksNotice = nil
                    }
                    .font(.subheadline.weight(.bold))
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(Color.black)
                    Button { importer.newBooksNotice = nil } label: { Image(systemName: "xmark").font(.caption.weight(.bold)) }
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Dismiss")
                }
                .padding(.leading, 16).padding(.trailing, 12).padding(.vertical, 12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .shadow(color: .black.opacity(0.2), radius: 14, y: 6)
                .padding(.horizontal, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task {
                    try? await Task.sleep(nanoseconds: 12_000_000_000)
                    importer.newBooksNotice = nil
                }
            } else if importer.busy {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(importer.progressText ?? "Importing…").monospacedDigit()
                }
                .toastStyle()
            } else if let t = importer.toast {
                Text(t).multilineTextAlignment(.center).toastStyle()
                    .onTapGesture {
                        if importer.report != nil { importer.showReport = true }
                        importer.toast = nil
                    }
            }
        }
        .padding(.bottom, 64)
        .animation(.spring(duration: 0.3), value: importer.toast)
        .animation(.spring(duration: 0.3), value: importer.busy)
        .animation(.spring(duration: 0.3), value: importer.newBooksNotice)
    }
}

extension View {
    func toastStyle() -> some View {
        self.font(.subheadline.weight(.medium))
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .background(.regularMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
            .padding(.horizontal, 24)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

struct ImportReportView: View {
    let report: ImportReport
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if !report.failed.isEmpty {
                    Section("Couldn't be opened (\(report.failed.count))") {
                        ForEach(report.failed, id: \.self) { f in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(f.path).font(.subheadline)
                                Text(f.reason).font(.caption).foregroundStyle(.secondary)
                            }
                            .textSelection(.enabled)
                        }
                    }
                }
                if !report.already.isEmpty {
                    Section("Already in library (\(report.already.count))") {
                        ForEach(report.already, id: \.self) { p in
                            Text(p).font(.subheadline).textSelection(.enabled)
                        }
                    }
                }
            }
            .navigationTitle(report.folder)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) {
                    ShareLink(item: text) { Image(systemName: "square.and.arrow.up") }
                }
            }
        }
    }

    private var text: String {
        var out = ""
        if !report.failed.isEmpty {
            out += "Couldn't be opened:\n" + report.failed.map { "- \($0.path): \($0.reason)" }.joined(separator: "\n") + "\n\n"
        }
        if !report.already.isEmpty {
            out += "Already in library:\n" + report.already.map { "- \($0)" }.joined(separator: "\n")
        }
        return out
    }
}
