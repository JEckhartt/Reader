import Foundation
import SwiftData
import SwiftUI

enum RemoteSource {
    static func driveID(from url: URL) -> String? {
        let comps = url.pathComponents
        if let i = comps.firstIndex(of: "d"), i + 1 < comps.count { return comps[i + 1] }
        if let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "id" })?.value {
            return q
        }
        return nil
    }

    static func resolve(_ input: String) -> URL? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.lowercased().hasPrefix("http") { s = "https://" + s }
        guard let url = URL(string: s), let host = url.host?.lowercased() else { return nil }
        if host == "docs.google.com", url.path.contains("/document/"), let id = driveID(from: url) {
            return URL(string: "https://docs.google.com/document/d/\(id)/export?format=epub")
        }
        if host.hasSuffix("drive.google.com") || host == "drive.usercontent.google.com" || (host == "docs.google.com" && url.path.contains("/file/")),
           let id = driveID(from: url) {
            return URL(string: "https://drive.usercontent.google.com/download?id=\(id)&export=download&confirm=t")
        }
        if host.hasSuffix("dropbox.com"), var c = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            var items = (c.queryItems ?? []).filter { $0.name != "dl" }
            items.append(URLQueryItem(name: "dl", value: "1"))
            c.queryItems = items
            return c.url
        }
        return url
    }

    static func download(_ url: URL) async throws -> (URL, String) {
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        let (tmp, response) = try await URLSession.shared.download(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ReaderError("Download failed (HTTP \(http.statusCode)). Is the file shared publicly?")
        }
        var name = response.suggestedFilename ?? url.lastPathComponent
        if name.isEmpty || name == "download" || name == "export" { name = "Book" }
        let dir = try BookStorage.makeTempDirectory()
        let dest = dir.appendingPathComponent(name)
        try FileManager.default.moveItem(at: tmp, to: dest)
        if (response.mimeType ?? "").contains("html") && BookProcessor.sniff(dest) != .epub && BookProcessor.sniff(dest) != .pdf {
            throw ReaderError("That link opened a web page, not a file. For Google Drive, set sharing to “Anyone with the link”.")
        }
        return (dest, name)
    }
}

@MainActor
final class BookImporter: ObservableObject {
    @Published var busy = false
    @Published var toast: String?
    /// Last import outcome, shown inside the Add Books sheet.
    @Published var lastResult: String?
    private var toastTask: Task<Void, Never>?

    func show(_ message: String) {
        toast = message
        lastResult = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            if !Task.isCancelled { self?.toast = nil }
        }
    }

    /// Copies a (possibly security-scoped / cloud) file into a private temp location.
    nonisolated static func copyIn(_ url: URL) throws -> URL {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let dir = try BookStorage.makeTempDirectory()
        let dest = dir.appendingPathComponent(url.lastPathComponent)
        var coordError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordError) { readURL in
            do { try FileManager.default.copyItem(at: readURL, to: dest) } catch { copyError = error }
        }
        if let e = coordError { throw e }
        if let e = copyError { throw e }
        return dest
    }

    func importFiles(_ urls: [URL], context: ModelContext, deleteSources: Bool = false) {
        guard !urls.isEmpty else { return }
        busy = true
        progressText = urls.count == 1 ? "Importing “\(urls[0].lastPathComponent)”…" : "Importing \(urls.count) books…"
        Task { await runImport(urls, context: context, deleteSources: deleteSources) }
    }

    @discardableResult
    func runImport(_ urls: [URL], context: ModelContext, deleteSources: Bool) async -> Int {
        busy = true
        defer { busy = false; progressText = nil }
        var added: [String] = []
        var failures: [String] = []
        for url in urls {
            do {
                let processed = try await Task.detached(priority: .userInitiated) { () throws -> ProcessedBook in
                    let local = try BookImporter.copyIn(url)
                    defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
                    return try BookProcessor.process(fileAt: local, originalName: url.lastPathComponent)
                }.value
                if let title = insert(processed, context: context) { added.append(title) }
                if deleteSources { try? FileManager.default.removeItem(at: url) }
            } catch {
                failures.append(error.localizedDescription)
                if deleteSources { try? FileManager.default.removeItem(at: url) }
            }
        }
        report(added: added, failures: failures)
        return added.count
    }

    func importRemote(_ input: String, context: ModelContext) async -> Bool {
        guard let url = RemoteSource.resolve(input) else {
            show("That doesn't look like a link.")
            return false
        }
        busy = true
        defer { busy = false; progressText = nil }
        do {
            let (file, name) = try await RemoteSource.download(url)
            let processed = try await Task.detached(priority: .userInitiated) { () throws -> ProcessedBook in
                defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
                return try BookProcessor.process(fileAt: file, originalName: name)
            }.value
            if let title = insert(processed, context: context) {
                report(added: [title], failures: [])
                return true
            }
            report(added: [], failures: [])
            return false
        } catch {
            show(error.localizedDescription)
            return false
        }
    }

    /// Imports a file that's already downloaded to a private temp folder (deleted afterwards).
    func importDownloaded(_ file: URL, name: String, context: ModelContext) async -> Bool {
        busy = true
        defer { busy = false; progressText = nil }
        do {
            let processed = try await Task.detached(priority: .userInitiated) { () throws -> ProcessedBook in
                defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
                return try BookProcessor.process(fileAt: file, originalName: name)
            }.value
            if let title = insert(processed, context: context) {
                report(added: [title], failures: [])
                return true
            }
        } catch {
            show(error.localizedDescription)
        }
        return false
    }

    private func insert(_ p: ProcessedBook, context: ModelContext, authorFallback: String? = nil, quiet: Bool = false) -> String? {
        var author = p.author
        if author.trimmed.isEmpty, let f = authorFallback?.trimmed, !f.isEmpty { author = f }
        let existing = (try? context.fetch(FetchDescriptor<Book>())) ?? []
        if existing.contains(where: { $0.title.lowercased() == p.title.lowercased() && $0.author.lowercased() == author.lowercased() && $0.format == p.format }) {
            try? FileManager.default.removeItem(at: BookStorage.booksDirectory.appendingPathComponent(p.folderName))
            if !quiet { show("“\(p.title)” is already in your library.") }
            return nil
        }
        let book = Book(id: p.id, title: p.title, author: author, format: p.format, folderName: p.folderName)
        book.summary = p.summary
        book.publisher = p.publisher
        book.language = p.language
        book.fileSize = p.fileSize
        book.hasCover = p.hasCover
        context.insert(book)
        try? context.save()
        return p.title
    }

    private func report(added: [String], failures: [String]) {
        if let f = failures.first, added.isEmpty {
            show(f)
        } else if added.count == 1 {
            show("Added “\(added[0])”" + (failures.isEmpty ? "" : " · \(failures.count) failed"))
        } else if added.count > 1 {
            show("Added \(added.count) books" + (failures.isEmpty ? "" : " · \(failures.count) failed"))
        }
    }


    // MARK: Folder import

    @Published var progressText: String?

    struct FolderItem: Sendable {
        let url: URL
        let name: String
        let author: String?
    }

    /// Recursively lists supported books. The name of the folder a book sits in is kept as an author fallback.
    nonisolated static func collectBooks(in root: URL) -> [FolderItem] {
        let fm = FileManager.default
        var out: [FolderItem] = []
        let rootPath = root.standardizedFileURL.path
        var coordError: NSError?
        var urls: [URL] = []
        NSFileCoordinator().coordinate(readingItemAt: root, options: [.immediatelyAvailableMetadataOnly], error: &coordError) { dir in
            guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsPackageDescendants]) else { return }
            for case let u as URL in e { urls.append(u) }
        }
        for u in urls {
            var name = u.lastPathComponent
            var fileURL = u
            if name.hasPrefix(".") {
                // iCloud placeholder: ".Book.epub.icloud"
                guard name.hasSuffix(".icloud") else { continue }
                name = String(name.dropFirst().dropLast(7))
                fileURL = u.deletingLastPathComponent().appendingPathComponent(name)
            }
            let ext = (name as NSString).pathExtension.lowercased()
            guard BookProcessor.supportedExtensions.contains(ext) else { continue }
            if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && ext != "epub" { continue }
            // Author = first-level subfolder under the chosen folder (Author/Series/Book.epub → Author).
            var author: String? = nil
            let full = fileURL.standardizedFileURL.path
            if full.hasPrefix(rootPath + "/") {
                let rel = full.dropFirst(rootPath.count + 1).split(separator: "/")
                if rel.count > 1 { author = String(rel[0]) }
            }
            out.append(FolderItem(url: fileURL, name: name, author: author))
        }
        return out.sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
    }

    func importFolder(_ folder: URL, context: ModelContext) {
        busy = true
        progressText = "Scanning “\(folder.lastPathComponent)”…"
        Task { await runFolderImport(folder, context: context) }
    }

    private func runFolderImport(_ folder: URL, context: ModelContext) async {
        busy = true
        progressText = "Scanning folder…"
        let accessing = folder.startAccessingSecurityScopedResource()
        defer {
            if accessing { folder.stopAccessingSecurityScopedResource() }
            // The picker hands over a private copy of the folder; remove it once imported.
            if DocumentPicker.isOwnCopy(folder) { try? FileManager.default.removeItem(at: folder) }
            busy = false
            progressText = nil
        }
        let items = await Task.detached(priority: .userInitiated) { BookImporter.collectBooks(in: folder) }.value
        guard !items.isEmpty else {
            show("No books found in “\(folder.lastPathComponent)”.")
            return
        }
        var added = 0, duplicates = 0, failed = 0
        for (i, item) in items.enumerated() {
            progressText = "Importing \(i + 1) of \(items.count)…"
            do {
                let processed = try await Task.detached(priority: .userInitiated) { () throws -> ProcessedBook in
                    let local = try BookImporter.copyIn(item.url)
                    defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
                    return try BookProcessor.process(fileAt: local, originalName: item.name)
                }.value
                if insert(processed, context: context, authorFallback: item.author, quiet: true) != nil { added += 1 } else { duplicates += 1 }
            } catch {
                failed += 1
            }
        }
        var parts = ["Added \(added) book\(added == 1 ? "" : "s")"]
        if duplicates > 0 { parts.append("\(duplicates) already in library") }
        if failed > 0 { parts.append("\(failed) couldn't be opened") }
        show(parts.joined(separator: " · "))
    }

    /// Imports every book in a Google Drive folder and all its subfolders.
    func importDriveFolder(id: String, name: String, drive: GoogleDrive, context: ModelContext) async {
        guard !busy else { return }
        busy = true
        progressText = "Scanning “\(name)”…"
        defer { busy = false; progressText = nil }
        var queue: [(id: String, name: String, depth: Int, top: String?)] = [(id, name, 0, nil)]
        var files: [(DriveFile, String?)] = []
        do {
            while !queue.isEmpty {
                let f = queue.removeFirst()
                let list = try await drive.list(.folder(id: f.id, name: f.name))
                for item in list {
                    if item.isFolder {
                        if f.depth < 12 { queue.append((item.id, item.name, f.depth + 1, f.top ?? item.name)) }
                    } else {
                        files.append((item, f.top))
                    }
                }
                progressText = "Scanning… \(files.count) books found"
            }
        } catch {
            show(error.localizedDescription)
            return
        }
        guard !files.isEmpty else {
            show("No books found in “\(name)”.")
            return
        }
        var added = 0, duplicates = 0, failed = 0
        for (i, entry) in files.enumerated() {
            progressText = "Importing \(i + 1) of \(files.count)…"
            do {
                let (url, fileName) = try await drive.download(entry.0)
                let processed = try await Task.detached(priority: .userInitiated) { () throws -> ProcessedBook in
                    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                    return try BookProcessor.process(fileAt: url, originalName: fileName)
                }.value
                if insert(processed, context: context, authorFallback: entry.1, quiet: true) != nil { added += 1 } else { duplicates += 1 }
            } catch {
                failed += 1
            }
        }
        var parts = ["Added \(added) book\(added == 1 ? "" : "s")"]
        if duplicates > 0 { parts.append("\(duplicates) already in library") }
        if failed > 0 { parts.append("\(failed) couldn't be opened") }
        show(parts.joined(separator: " · "))
    }
}
