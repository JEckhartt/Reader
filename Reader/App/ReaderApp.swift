import SwiftData
import SwiftUI

@main
struct ReaderApp: App {
    @StateObject private var app = AppState()
    @StateObject private var settings = ReaderSettings.shared
    @StateObject private var importer = BookImporter()
    @StateObject private var drive = GoogleDrive.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .environmentObject(settings)
                .environmentObject(importer)
                .environmentObject(drive)
        }
        .modelContainer(for: [Book.self, Annotation.self, BookCollection.self])
    }
}

enum AppTab: Hashable { case home, library }

@MainActor
final class AppState: ObservableObject {
    @Published var readingBook: Book?
    @Published var tab: AppTab = .home
    @Published var showImport = false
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
    @EnvironmentObject private var drive: GoogleDrive
    @Environment(\.modelContext) private var context
    @AppStorage("appearance") private var appearance = 0

    var body: some View {
        TabView(selection: $app.tab) {
            HomeView()
                .tabItem { Label("Home", systemImage: "house") }
                .tag(AppTab.home)
            LibraryView()
                .tabItem { Label("Library", systemImage: "books.vertical") }
                .tag(AppTab.library)
        }
        .fullScreenCover(item: $app.readingBook) { book in
            ReaderView(book: book)
                .environmentObject(settings)
                .environmentObject(app)
                .environment(\.modelContext, context)
        }
        .sheet(isPresented: $app.showImport) {
            ImportView()
                .environmentObject(importer)
                .environmentObject(drive)
                .environmentObject(app)
                .environment(\.modelContext, context)
        }
        .sheet(isPresented: $app.showSettings) {
            SettingsView()
                .environmentObject(settings)
                .environmentObject(drive)
                .environment(\.modelContext, context)
        }
        .overlay(alignment: .bottom) { ToastView() }
        .onOpenURL { url in
            guard url.isFileURL else { return }
            importer.importFiles([url], context: context)
        }
        .task { BookStorage.prepare() }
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
                    .onTapGesture { importer.toast = nil }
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
