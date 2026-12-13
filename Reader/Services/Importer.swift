import Foundation
import SwiftData
import SwiftUI

enum RemoteSource {
    static func resolve(_ input: String) -> URL? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.lowercased().hasPrefix("http") { s = "https://" + s }
        guard let url = URL(string: s), url.host != nil else { return nil }
        return url
    }

    static func download(_ url: URL) async throws -> (URL, String) {
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        let (tmp, response) = try await URLSession.shared.download(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ReaderError("Download failed (HTTP \(http.statusCode)).")
        }
        var name = response.suggestedFilename ?? url.lastPathComponent
        if name.isEmpty || name == "download" || name == "export" { name = "Book" }
        let dir = try BookStorage.makeTempDirectory()
        let dest = dir.appendingPathComponent(name)
        try FileManager.default.moveItem(at: tmp, to: dest)
        if (response.mimeType ?? "").contains("html") && BookProcessor.sniff(dest) != .epub && BookProcessor.sniff(dest) != .pdf {
            throw ReaderError("That link opened a web page, not a book file.")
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
            try? await Task.sleep(nanoseconds: 6_000_000_000)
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

    private func insert(_ p: ProcessedBook, context: ModelContext, authorFallback: String? = nil, sidecar: Sidecar? = nil, quiet: Bool = false) -> String? {
        var author = p.author
        if let a = sidecar?.author, !a.isEmpty { author = a }
        if author.trimmed.isEmpty, let f = authorFallback?.trimmed, !f.isEmpty { author = f }
        let title = sidecar?.title.flatMap { $0.isEmpty ? nil : $0 } ?? p.title
        let existing = (try? context.fetch(FetchDescriptor<Book>())) ?? []
        if existing.contains(where: { $0.title.lowercased() == title.lowercased() && $0.author.lowercased() == author.lowercased() && $0.format == p.format }) {
            try? FileManager.default.removeItem(at: BookStorage.booksDirectory.appendingPathComponent(p.folderName))
            if !quiet { show("“\(title)” is already in your library.") }
            return nil
        }
        let book = Book(id: p.id, title: title, author: author, format: p.format, folderName: p.folderName)
        book.summary = sidecar?.summary.flatMap { $0.isEmpty ? nil : $0 } ?? p.summary
        book.publisher = sidecar?.publisher.flatMap { $0.isEmpty ? nil : $0 } ?? p.publisher
        book.language = sidecar?.language.flatMap { $0.isEmpty ? nil : $0 } ?? p.language
        book.fileSize = p.fileSize
        book.hasCover = p.hasCover || sidecar?.hasCover == true
        context.insert(book)
        try? context.save()
        return title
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
        Task { await runFolderImport(folder, context: context, cleanup: false, displayName: folder.lastPathComponent) }
    }

    private func runFolderImport(_ folder: URL, context: ModelContext, cleanup: Bool, displayName: String) async {
        busy = true
        progressText = "Scanning “\(displayName)”…"
        let accessing = folder.startAccessingSecurityScopedResource()
        defer {
            if accessing { folder.stopAccessingSecurityScopedResource() }
            if cleanup { try? FileManager.default.removeItem(at: folder) }
            busy = false
            progressText = nil
        }
        let items = await Task.detached(priority: .userInitiated) { BookImporter.collectBooks(in: folder) }.value
        guard !items.isEmpty else {
            show("No books found in “\(displayName)”.")
            return
        }
        var added = 0, duplicates = 0, failed = 0
        for (i, item) in items.enumerated() {
            progressText = "Importing \(i + 1) of \(items.count)…"
            do {
                let (processed, sidecar) = try await Task.detached(priority: .userInitiated) { () throws -> (ProcessedBook, Sidecar?) in
                    let local = try BookImporter.copyIn(item.url)
                    defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
                    let processed = try BookProcessor.process(fileAt: local, originalName: item.name)
                    let sidecar = Sidecar.load(besides: item.url, into: BookStorage.booksDirectory.appendingPathComponent(processed.folderName))
                    return (processed, sidecar)
                }.value
                if insert(processed, context: context, authorFallback: item.author, sidecar: sidecar, quiet: true) != nil { added += 1 } else { duplicates += 1 }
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

/// Calibre-style files next to a book: metadata.opf and cover.jpg in the same folder.
struct Sidecar: Sendable {
    var title: String?
    var author: String?
    var summary: String?
    var publisher: String?
    var language: String?
    var hasCover = false

    /// Reads metadata.opf / cover.jpg from the book's folder. The cover is saved into the
    /// book's storage folder, replacing the one taken from the book file.
    static func load(besides bookURL: URL, into folder: URL) -> Sidecar? {
        let dir = bookURL.deletingLastPathComponent()
        var out = Sidecar()
        var found = false

        if let data = read(dir.appendingPathComponent("metadata.opf")) {
            found = true
            let root = XMLTreeBuilder.parseLenient(data)
            if let meta = root.first("metadata") {
                out.title = meta.first("title")?.cleanText
                let creators = meta.all("creator")
                let authors = creators.filter { ($0.attr("role") ?? "aut") == "aut" }.map(\.cleanText).filter { !$0.isEmpty }
                if !authors.isEmpty { out.author = authors.prefix(3).joined(separator: " & ") }
                if let desc = meta.first("description")?.allText {
                    out.summary = plain(desc)
                }
                out.publisher = meta.first("publisher")?.cleanText
                out.language = meta.first("language")?.cleanText
            }
        }

        let coverNames = ["cover.jpg", "cover.jpeg", "cover.png"]
        for name in coverNames {
            if let data = read(dir.appendingPathComponent(name)), let img = UIImage(data: data) {
                found = true
                let dest = folder.appendingPathComponent("cover.jpg")
                CoverCache.shared.remove(dest)
                out.hasCover = BookStorage.saveCover(img, to: dest)
                break
            }
        }
        return found ? out : nil
    }

    private static func read(_ url: URL) -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var result: Data?
        var err: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &err) { u in
            result = try? Data(contentsOf: u)
        }
        return result
    }

    /// Calibre stores the description as HTML.
    private static func plain(_ html: String) -> String {
        var s = html.replacingOccurrences(of: "<(br|/p|/div|/li)[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (k, v) in ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'"] {
            s = s.replacingOccurrences(of: k, with: v)
        }
        s = s.replacingOccurrences(of: "[ \t]+", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\s*\n\\s*(\n\\s*)+", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
