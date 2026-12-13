import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct ImportView: View {
    @EnvironmentObject private var importer: BookImporter
    @EnvironmentObject private var drive: GoogleDrive
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var showDrive = false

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
                    Button { showDrive = true } label: {
                        row("Google Drive", drive.isSignedIn ? (drive.accountEmail ?? "Signed in") : "Sign in to browse your Drive", "externaldrive.badge.icloud")
                    }
                    Button(action: pickFiles) {
                        row("Files", "Pick one or more books", "doc")
                    }
                    Button(action: pickFolder) {
                        row("Folder", "Import every book in a folder and all its subfolders", "folder")
                    }
                }
                Section {
                    TextField("Paste a link", text: $link)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(download)
                    Button(action: download) {
                        HStack {
                            Text("Download")
                            if importer.busy { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(link.trimmed.isEmpty || importer.busy)
                } header: {
                    Text("From a link")
                } footer: {
                    Text("Direct links, public Google Drive or Dropbox links, and Google Docs (saved as EPUB).")
                }
                Section {
                    Text("Supported: EPUB, MOBI, AZW, AZW3, PDF and TXT. DRM-protected and KFX books can't be opened. You can also share a book to Reader from any app.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .onAppear { importer.lastResult = nil }
            .navigationTitle("Add Books")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .navigationDestination(isPresented: $showDrive) { DriveRootView() }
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

// MARK: Google Drive

struct DriveRootView: View {
    @EnvironmentObject private var drive: GoogleDrive
    @State private var error: String?
    @State private var signingIn = false
    @State private var search = ""

    var body: some View {
        Group {
            if !drive.isConfigured {
                DriveSetupView()
            } else if !drive.isSignedIn {
                VStack(spacing: 16) {
                    Image(systemName: "externaldrive.badge.icloud").font(.system(size: 44)).foregroundStyle(.secondary)
                    Text("Sign in to browse your Google Drive and import books.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    Button {
                        signingIn = true
                        Task {
                            do { try await drive.signIn() } catch { self.error = error.localizedDescription }
                            signingIn = false
                        }
                    } label: {
                        if signingIn { ProgressView() } else { Text("Sign in with Google") }
                    }
                    .buttonStyle(.borderedProminent)
                    if let e = error { Text(e).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center) }
                }
                .padding(32)
            } else if !search.trimmed.isEmpty {
                DriveListView(location: .search(search.trimmed), title: "Search")
            } else {
                List {
                    NavigationLink { DriveListView(location: .folder(id: "root", name: "My Drive"), title: "My Drive") } label: {
                        Label("My Drive", systemImage: "folder")
                    }
                    NavigationLink { DriveListView(location: .shared, title: "Shared with me") } label: {
                        Label("Shared with me", systemImage: "person.2")
                    }
                    NavigationLink { DriveListView(location: .recent, title: "Recent") } label: {
                        Label("Recent", systemImage: "clock")
                    }
                }
            }
        }
        .navigationTitle("Google Drive")
        .searchable(text: $search, prompt: "Search Drive")
    }
}

struct DriveSetupView: View {
    @EnvironmentObject private var drive: GoogleDrive
    var body: some View {
        Form {
            Section {
                TextField("…apps.googleusercontent.com", text: $drive.clientID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.footnote.monospaced())
            } header: { Text("OAuth client ID") } footer: {
                Text("Google requires your own client ID for Drive access. One-time setup — see SETUP-GOOGLE-DRIVE.md in the GitHub repo:\n1. console.cloud.google.com → new project\n2. Enable the Google Drive API\n3. OAuth consent screen → External, add your Gmail as test user\n4. Credentials → OAuth client ID → iOS, bundle ID com.jeckhartt.reader\n5. Paste the client ID here.")
            }
        }
    }
}

struct DriveListView: View {
    let location: GoogleDrive.Location
    let title: String
    @EnvironmentObject private var drive: GoogleDrive
    @EnvironmentObject private var importer: BookImporter
    @Environment(\.modelContext) private var context
    @State private var files: [DriveFile] = []
    @State private var loading = true
    @State private var error: String?
    @State private var downloading: Set<String> = []
    @State private var done: Set<String> = []

    var body: some View {
        List {
            if let e = error {
                Text(e).foregroundStyle(.red).font(.footnote)
            } else if !loading && files.isEmpty {
                Text("No books or folders here.").foregroundStyle(.secondary)
            }
            ForEach(files) { f in
                if f.isFolder {
                    NavigationLink { DriveListView(location: .folder(id: f.id, name: f.name), title: f.name) } label: {
                        Label(f.name, systemImage: "folder.fill").foregroundStyle(.primary)
                    }
                } else {
                    Button { fetch(f) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: icon(f)).foregroundStyle(Color.accentColor).frame(width: 26)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(f.name).foregroundStyle(.primary).lineLimit(2)
                                if let s = f.byteSize {
                                    Text(ByteCountFormatter.string(fromByteCount: s, countStyle: .file)).font(.caption).foregroundStyle(.secondary)
                                } else if f.isGoogleDoc {
                                    Text("Google Doc · imports as EPUB").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if downloading.contains(f.id) { ProgressView() }
                            else if done.contains(f.id) { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                            else { Image(systemName: "arrow.down.circle").foregroundStyle(Color.accentColor) }
                        }
                    }
                    .disabled(downloading.contains(f.id))
                }
            }
        }
        .overlay { if loading { ProgressView() } }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let folder = folderInfo {
                    Button("Import All") {
                        Task { await importer.importDriveFolder(id: folder.id, name: folder.name, drive: drive, context: context) }
                    }
                    .disabled(importer.busy || loading)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if importer.busy, let p = importer.progressText {
                HStack(spacing: 10) { ProgressView(); Text(p).monospacedDigit() }
                    .font(.subheadline)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 8)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task(id: title) { await load() }
    }

    private var folderInfo: (id: String, name: String)? {
        if case .folder(let id, let name) = location { return (id, name) }
        return nil
    }

    private func icon(_ f: DriveFile) -> String {
        switch f.ext {
        case "pdf": return "doc.richtext"
        case "txt", "md", "text": return "doc.plaintext"
        default: return "book.closed"
        }
    }

    private func load() async {
        loading = true
        do {
            files = try await drive.list(location)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }

    private func fetch(_ f: DriveFile) {
        downloading.insert(f.id)
        Task {
            do {
                let (url, name) = try await drive.download(f)
                if await importer.importDownloaded(url, name: name, context: context) { done.insert(f.id) }
            } catch {
                importer.show(error.localizedDescription)
            }
            downloading.remove(f.id)
        }
    }
}
