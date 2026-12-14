import Foundation
import SwiftData
import SwiftUI

@MainActor
final class BookImporter: ObservableObject {
    @Published var busy = false
    @Published var toast: String?
    /// Last import outcome, shown inside the Add Books sheet.
    @Published var lastResult: String?
    private var toastTask: Task<Void, Never>?
    /// Details of the last folder import; the toast offers to show them.
    @Published var report: ImportReport?
    @Published var showReport = false

    func show(_ message: String, seconds: UInt64 = 6) {
        toast = message
        lastResult = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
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
                if let title = insert(processed, context: context, fileName: url.lastPathComponent) { added.append(title) }
                if deleteSources { try? FileManager.default.removeItem(at: url) }
            } catch {
                failures.append(error.localizedDescription)
                if deleteSources { try? FileManager.default.removeItem(at: url) }
            }
        }
        report(added: added, failures: failures)
        await PageEstimator.fillMissing(context: context)
        return added.count
    }

    /// Adds a processed book. Returns nil (and removes its files) when it's already in the library;
    /// in that case the existing copy is linked to `sourcePath` if it wasn't yet.
    @discardableResult
    private func insert(_ p: ProcessedBook, context: ModelContext, authorFallback: String? = nil, sidecar: Sidecar? = nil,
                        sourcePath: String = "", fileName: String = "", quiet: Bool = false) -> String? {
        var author = p.author
        if let a = sidecar?.author, !a.isEmpty { author = a }
        if author.trimmed.isEmpty, let f = authorFallback?.trimmed, !f.isEmpty { author = f }
        let title = sidecar?.title.flatMap { $0.isEmpty ? nil : $0 } ?? p.title

        let probe = Book(id: p.id, title: title, author: author, format: p.format, folderName: p.folderName)
        if let m = sidecar?.metadata { probe.extraMetadata = m; probe.syncMetadataColumns() }
        let existing = (try? context.fetch(FetchDescriptor<Book>())) ?? []
        if let dup = Self.duplicate(of: probe, in: existing) {
            try? FileManager.default.removeItem(at: BookStorage.booksDirectory.appendingPathComponent(p.folderName))
            if dup.sourcePath.isEmpty && !sourcePath.isEmpty { dup.sourcePath = sourcePath; try? context.save() }
            if !quiet { show("“\(title)” is already in your library.") }
            return nil
        }
        let book = probe
        book.summary = sidecar?.summary.flatMap { $0.isEmpty ? nil : $0 } ?? p.summary
        book.publisher = sidecar?.publisher.flatMap { $0.isEmpty ? nil : $0 } ?? p.publisher
        book.language = sidecar?.language.flatMap { $0.isEmpty ? nil : $0 } ?? p.language
        book.fileSize = p.fileSize
        book.hasCover = p.hasCover || sidecar?.hasCover == true
        book.sourcePath = sourcePath
        book.fileName = fileName
        if let sidecar { Self.applyKobo(sidecar, to: book) }
        context.insert(book)
        try? context.save()
        return title
    }

    /// Same format, and the same Calibre UUID, ISBN, or title + author.
    static func duplicate(of b: Book, in books: [Book]) -> Book? {
        books.first { e in
            guard e.id != b.id, e.format == b.format else { return false }
            if !b.calibreUUID.isEmpty && e.calibreUUID == b.calibreUUID { return true }
            if !b.isbn.isEmpty && e.isbn == b.isbn { return true }
            return e.title.lowercased() == b.title.lowercased() && e.author.lowercased() == b.author.lowercased()
        }
    }

    /// Status from Kobo "% Read", position from Kobo "Reading Location".
    /// Only touches books that haven't been opened in Reader yet.
    static func applyKobo(_ s: Sidecar, to book: Book) {
        guard book.lastOpened == nil, let pct = s.percentRead else { return }
        if pct >= 100 {
            if book.status != .finished {
                book.status = .finished
                book.finishedDate = s.lastRead ?? Date()
            }
            book.progress = 1
        } else if pct > 0 {
            if book.status != .finished { book.status = .reading }
            book.progress = pct / 100
            if let loc = s.koboLocation, book.format == .epub,
               let manifest = try? BookProcessor.loadManifest(for: book.folderURL),
               let idx = koboChapter(loc, spine: manifest.spine) {
                book.chapterIndex = idx
                book.chapterOffset = 0
                book.chapterProgress = 0
            }
        }
    }

    /// Finds the spine item a Kobo location points at, by matching the end of the file path.
    static func koboChapter(_ location: String, spine: [String]) -> Int? {
        var path = location
        if let h = path.firstIndex(of: "#") { path = String(path[..<h]) }
        if let bang = path.lastIndex(of: "!") { path = String(path[path.index(after: bang)...]) }
        path = (path.removingPercentEncoding ?? path).lowercased()
        let wanted = path.split(separator: "/").map(String.init)
        guard !wanted.isEmpty else { return nil }
        var best: (index: Int, score: Int)?
        for (i, item) in spine.enumerated() {
            let parts = ((item.removingPercentEncoding ?? item).lowercased()).split(separator: "/").map(String.init)
            var score = 0
            while score < min(parts.count, wanted.count),
                  parts[parts.count - 1 - score] == wanted[wanted.count - 1 - score] { score += 1 }
            if score > 0, score > (best?.score ?? 0) { best = (i, score) }
        }
        return best?.index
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
    /// Name of the remembered library folder, if any.
    @Published var libraryFolderName: String? = LibraryFolder.name

    struct FolderItem: Sendable {
        let url: URL
        let name: String
        let author: String?
        /// Path relative to the chosen folder.
        let relativePath: String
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
            var rel = name
            let full = fileURL.standardizedFileURL.path
            if full.hasPrefix(rootPath + "/") {
                rel = String(full.dropFirst(rootPath.count + 1))
                let comps = rel.split(separator: "/")
                if comps.count > 1 { author = String(comps[0]) }
            }
            out.append(FolderItem(url: fileURL, name: name, author: author, relativePath: rel))
        }
        return out.sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
    }

    /// Imports a folder picked by the user and remembers it as the library folder.
    func importFolder(_ folder: URL, context: ModelContext) {
        let accessing = folder.startAccessingSecurityScopedResource()
        LibraryFolder.save(folder)
        if accessing { folder.stopAccessingSecurityScopedResource() }
        libraryFolderName = LibraryFolder.name
        busy = true
        Task { await runFolderImport(folder, context: context, rescan: false) }
    }

    /// Number of books the scan at launch added; shown with a View button.
    @Published var newBooksNotice: Int?

    /// At launch: quietly imports books added to the library folder. Says nothing unless
    /// it found new books.
    func rescanAtLaunch(context: ModelContext) {
        guard !busy, let folder = LibraryFolder.resolve() else { return }
        Task { await runFolderImport(folder, context: context, rescan: true, quiet: true) }
    }

    /// Imports books added to the library folder since the last import.
    func rescanLibraryFolder(context: ModelContext) {
        guard let folder = LibraryFolder.resolve() else {
            show("Can't reach the library folder anymore. Use Import Folder to pick it again.")
            return
        }
        busy = true
        Task { await runFolderImport(folder, context: context, rescan: true) }
    }

    private func runFolderImport(_ folder: URL, context: ModelContext, rescan: Bool, quiet: Bool = false) async {
        let displayName = folder.lastPathComponent
        if !quiet {
            busy = true
            progressText = "Scanning “\(displayName)”…"
        }
        let accessing = folder.startAccessingSecurityScopedResource()
        defer {
            if accessing { folder.stopAccessingSecurityScopedResource() }
            if !quiet {
                busy = false
                progressText = nil
            }
        }
        let items = await Task.detached(priority: quiet ? .utility : .userInitiated) { BookImporter.collectBooks(in: folder) }.value
        guard !items.isEmpty else {
            if !quiet { show("No books found in “\(displayName)”.") }
            return
        }
        let existing = (try? context.fetch(FetchDescriptor<Book>())) ?? []
        let linked = Set(existing.map(\.sourcePath).filter { !$0.isEmpty })
        var removed = rescan ? LibraryFolder.removedPaths : []
        if quiet { removed.formUnion(LibraryFolder.failedPaths) }
        var added = 0
        var rep = ImportReport(folder: displayName)
        let todo = items.filter { !linked.contains($0.relativePath) && !removed.contains($0.relativePath) }
        if !rescan {
            rep.already = items.filter { linked.contains($0.relativePath) }.map(\.relativePath)
        }
        for (i, item) in todo.enumerated() {
            if !quiet { progressText = "Importing \(i + 1) of \(todo.count)…" }
            // Cheap check first: a Calibre book we already have (matched by UUID/ISBN/title) only gets linked.
            let opf = await Task.detached(priority: .userInitiated) { Sidecar.loadOPF(besides: item.url) }.value
            if let opf, let format = BookProcessor.format(forExtension: (item.name as NSString).pathExtension) {
                let probe = Book(id: UUID(), title: opf.title ?? "", author: opf.author ?? "", format: format, folderName: "")
                probe.extraMetadata = opf.metadata
                probe.syncMetadataColumns()
                if !probe.title.isEmpty, let dup = Self.duplicate(of: probe, in: existing) {
                    if dup.sourcePath.isEmpty { dup.sourcePath = item.relativePath }
                    rep.already.append(item.relativePath)
                    continue
                }
            }
            do {
                let (processed, sidecar) = try await Task.detached(priority: .userInitiated) { () throws -> (ProcessedBook, Sidecar?) in
                    let local = try BookImporter.copyIn(item.url)
                    defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
                    let processed = try BookProcessor.process(fileAt: local, originalName: item.name)
                    let sidecar = Sidecar.load(besides: item.url, into: BookStorage.booksDirectory.appendingPathComponent(processed.folderName))
                    return (processed, sidecar)
                }.value
                if insert(processed, context: context, authorFallback: item.author, sidecar: sidecar,
                          sourcePath: item.relativePath, fileName: item.name, quiet: true) != nil {
                    added += 1
                } else {
                    rep.already.append(item.relativePath)
                }
            } catch {
                rep.failed.append(.init(path: item.relativePath, reason: error.localizedDescription))
            }
        }
        try? context.save()
        if quiet {
            LibraryFolder.failedPaths.formUnion(rep.failed.map(\.path))
        } else {
            LibraryFolder.failedPaths = Set(rep.failed.map(\.path))
        }
        if !quiet { progressText = "Counting pages…" }
        await PageEstimator.fillMissing(context: context)
        if quiet {
            if added > 0 { newBooksNotice = added }
            return
        }
        if rescan && added == 0 && rep.failed.isEmpty && rep.already.isEmpty {
            show("No new books in “\(displayName)”.")
            return
        }
        var parts = ["Added \(added) book\(added == 1 ? "" : "s")"]
        if !rep.already.isEmpty { parts.append("\(rep.already.count) already in library") }
        if !rep.failed.isEmpty { parts.append("\(rep.failed.count) couldn't be opened") }
        if rep.isEmpty {
            report = nil
            show(parts.joined(separator: " · "))
        } else {
            report = rep
            show(parts.joined(separator: " · ") + "\nTap for details", seconds: 20)
        }
    }

    // MARK: Refresh metadata

    /// Re-reads metadata.opf and the cover for every book linked to the library folder.
    func refreshMetadata(context: ModelContext) {
        guard let folder = LibraryFolder.resolve() else {
            show("No library folder yet. Use Import Folder first.")
            return
        }
        busy = true
        Task { await runRefresh(folder, context: context) }
    }

    private func runRefresh(_ folder: URL, context: ModelContext) async {
        progressText = "Reading metadata…"
        let accessing = folder.startAccessingSecurityScopedResource()
        defer {
            if accessing { folder.stopAccessingSecurityScopedResource() }
            busy = false
            progressText = nil
        }
        let books = ((try? context.fetch(FetchDescriptor<Book>())) ?? []).filter { !$0.sourcePath.isEmpty }
        let unlinked = ((try? context.fetchCount(FetchDescriptor<Book>())) ?? 0) - books.count
        var updated = 0
        for (i, book) in books.enumerated() {
            progressText = "Updating \(i + 1) of \(books.count)…"
            let src = folder.appendingPathComponent(book.sourcePath)
            let dest = book.folderURL
            guard let sidecar = await Task.detached(priority: .userInitiated, operation: { Sidecar.load(besides: src, into: dest) }).value else { continue }
            if let t = sidecar.title, !t.isEmpty { book.title = t }
            if let a = sidecar.author, !a.isEmpty { book.author = a }
            if let v = sidecar.summary { book.summary = v }
            if let v = sidecar.publisher { book.publisher = v }
            if let v = sidecar.language { book.language = v }
            if let m = sidecar.metadata { book.extraMetadata = m; book.syncMetadataColumns() }
            if sidecar.hasCover { book.hasCover = true; CoverCache.shared.remove(book.coverURL) }
            Self.applyKobo(sidecar, to: book)
            updated += 1
        }
        try? context.save()
        CoverVersion.shared.value += 1
        var msg = "Updated \(updated) book\(updated == 1 ? "" : "s")"
        if unlinked > 0 { msg += " · \(unlinked) not from the library folder" }
        show(msg)
    }
}

/// What a folder import skipped, by path inside the folder.
struct ImportReport {
    struct Failure: Hashable {
        let path: String
        let reason: String
    }
    let folder: String
    var already: [String] = []
    var failed: [Failure] = []
    var isEmpty: Bool { already.isEmpty && failed.isEmpty }
}

/// The folder last picked with Import Folder, kept as a bookmark so it can be rescanned.
enum LibraryFolder {
    private static let bookmarkKey = "libraryFolderBookmark"
    private static let removedKey = "libraryFolderRemoved"

    static func save(_ url: URL) {
        if let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(data, forKey: bookmarkKey)
            UserDefaults.standard.removeObject(forKey: removedKey)
        }
    }

    static func resolve() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        if stale {
            let accessing = url.startAccessingSecurityScopedResource()
            save(url)
            if accessing { url.stopAccessingSecurityScopedResource() }
        }
        return url
    }

    static var name: String? { resolve()?.lastPathComponent }

    /// Books removed from Reader that a rescan shouldn't bring back.
    static var removedPaths: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: removedKey) ?? [])
    }

    private static let failedKey = "libraryFolderFailed"

    /// Files that couldn't be imported; the scan at launch skips them (a manual rescan retries).
    static var failedPaths: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: failedKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: failedKey) }
    }

    static func markRemoved(_ path: String) {
        guard !path.isEmpty else { return }
        var s = removedPaths
        s.insert(path)
        UserDefaults.standard.set(Array(s), forKey: removedKey)
    }
}

/// Calibre-style files next to a book: metadata.opf and cover.jpg in the same folder.
struct Sidecar: Sendable {
    var title: String?
    var author: String?
    var summary: String?
    var publisher: String?
    var language: String?
    var metadata: BookMetadata?
    var percentRead: Double?
    var lastRead: Date?
    var koboLocation: String?
    var hasCover = false

    static func loadOPF(besides bookURL: URL) -> OPFMetadata.Result? {
        guard let data = read(bookURL.deletingLastPathComponent().appendingPathComponent("metadata.opf")) else { return nil }
        return OPFMetadata.parse(data)
    }

    /// Reads metadata.opf / cover.jpg from the book's folder. The cover is saved into the
    /// book's storage folder, replacing the one taken from the book file.
    static func load(besides bookURL: URL, into folder: URL) -> Sidecar? {
        let dir = bookURL.deletingLastPathComponent()
        var out = Sidecar()
        var found = false

        if let opf = loadOPF(besides: bookURL) {
            found = true
            out.title = opf.title
            out.author = opf.author
            out.summary = opf.summary
            out.publisher = opf.publisher
            out.language = opf.language
            out.metadata = opf.metadata
            out.percentRead = opf.percentRead
            out.lastRead = opf.lastRead
            out.koboLocation = opf.koboLocation
        }

        for name in ["cover.jpg", "cover.jpeg", "cover.png"] {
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
}
