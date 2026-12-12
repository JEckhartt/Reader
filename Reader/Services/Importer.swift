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
    private var toastTask: Task<Void, Never>?

    func show(_ message: String) {
        toast = message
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
        Task { await runImport(urls, context: context, deleteSources: deleteSources) }
    }

    @discardableResult
    func runImport(_ urls: [URL], context: ModelContext, deleteSources: Bool) async -> Int {
        busy = true
        defer { busy = false }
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
        defer { busy = false }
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
        defer { busy = false }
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

    private func insert(_ p: ProcessedBook, context: ModelContext) -> String? {
        let existing = (try? context.fetch(FetchDescriptor<Book>())) ?? []
        if existing.contains(where: { $0.title.lowercased() == p.title.lowercased() && $0.author.lowercased() == p.author.lowercased() && $0.format == p.format }) {
            try? FileManager.default.removeItem(at: BookStorage.booksDirectory.appendingPathComponent(p.folderName))
            show("“\(p.title)” is already in your library.")
            return nil
        }
        let book = Book(id: p.id, title: p.title, author: p.author, format: p.format, folderName: p.folderName)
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

}
