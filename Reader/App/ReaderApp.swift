import SwiftData
import SwiftUI

@main
struct ReaderApp: App {
    @StateObject private var app = AppState()
    @StateObject private var settings = ReaderSettings.shared
    @StateObject private var importer = BookImporter()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .environmentObject(settings)
                .environmentObject(importer)
        }
        .modelContainer(for: [Book.self, Annotation.self, BookCollection.self, ReadingDay.self, FinishedEntry.self, WantToRead.self])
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
        if book.status == .unread { book.status = .reading }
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
            WantToRead.pruneOwned(context: context)
            await PageEstimator.fillMissing(context: context)
        }
        .preferredColorScheme(appearance == 1 ? .light : appearance == 2 ? .dark : nil)
    }
}

struct ToastView: View {
    @EnvironmentObject private var importer: BookImporter
    var body: some View {
        VStack {
            if importer.busy {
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
