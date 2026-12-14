import Foundation
import PDFKit
import SwiftData

/// Re-creates library entries for book folders that are on disk but missing from the
/// database. Nothing is imported or copied: it reads the folders already in
/// Application Support/Books. Reading progress, stats and highlights can't be recovered.
enum LibraryRebuild {
    struct Found: @unchecked Sendable {
        var folderName: String
        var id: UUID
        var title: String
        var author: String
        var summary = ""
        var publisher = ""
        var language = ""
        var format: BookFormat
        var size: Int64 = 0
        var hasCover = false
        var added = Date()
        var metadata: BookMetadata?
    }

    /// Folder names in the books directory that no book points to.
    static func orphans(known: Set<String>) -> [String] {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(atPath: BookStorage.booksDirectory.path)) ?? []
        return items.filter { name in
            guard !known.contains(name), !name.hasPrefix(".") else { return false }
            let dir = BookStorage.booksDirectory.appendingPathComponent(name)
            return fm.fileExists(atPath: dir.appendingPathComponent("book.json").path)
                || fm.fileExists(atPath: dir.appendingPathComponent("book.pdf").path)
        }
    }

    nonisolated static func read(_ name: String) -> Found? {
        let fm = FileManager.default
        let folder = BookStorage.booksDirectory.appendingPathComponent(name, isDirectory: true)
        let content = folder.appendingPathComponent("content", isDirectory: true)
        let id = UUID(uuidString: name) ?? UUID()
        var f: Found

        if fm.fileExists(atPath: folder.appendingPathComponent("book.pdf").path) {
            let doc = PDFDocument(url: folder.appendingPathComponent("book.pdf"))
            let attrs = doc?.documentAttributes ?? [:]
            let title = (attrs[PDFDocumentAttribute.titleAttribute] as? String ?? "").trimmed
            let author = (attrs[PDFDocumentAttribute.authorAttribute] as? String ?? "").trimmed
            f = Found(folderName: name, id: id, title: title.isEmpty ? "Untitled PDF" : title, author: author, format: .pdf)
        } else if fm.fileExists(atPath: content.appendingPathComponent("META-INF/container.xml").path),
                  let info = try? EPUBParser.parse(root: content) {
            f = Found(folderName: name, id: id, title: info.title.isEmpty ? "Untitled" : info.title, author: info.author, format: .epub)
            f.summary = info.summary
            f.publisher = info.publisher
            f.language = info.language
            // Calibre writes series, tags, its UUID and the rest into the book's own OPF.
            if let opfURL = EPUBParser.findOPF(root: content), let data = try? Data(contentsOf: opfURL),
               let opf = OPFMetadata.parse(data) {
                if let t = opf.title, !t.isEmpty { f.title = t }
                if let a = opf.author, !a.isEmpty { f.author = a }
                if let s = opf.summary, !s.isEmpty { f.summary = s }
                if let p = opf.publisher, !p.isEmpty { f.publisher = p }
                if let l = opf.language, !l.isEmpty { f.language = l }
                if !opf.metadata.isEmpty { f.metadata = opf.metadata }
            }
        } else {
            let isMobi = fm.fileExists(atPath: content.appendingPathComponent("text").path)
            var title = ""
            if let m = try? BookProcessor.loadManifest(for: folder), let first = m.toc.first?.title,
               !first.hasPrefix("Section ") { title = first }
            f = Found(folderName: name, id: id, title: title.isEmpty ? "Untitled" : title, author: "", format: isMobi ? .mobi : .txt)
        }
        f.hasCover = fm.fileExists(atPath: folder.appendingPathComponent("cover.jpg").path)
        f.size = BookStorage.size(of: folder)
        if let d = (try? fm.attributesOfItem(atPath: folder.path))?[.creationDate] as? Date { f.added = d }
        return f
    }

    /// Returns how many books were added back.
    @MainActor
    static func run(context: ModelContext) async -> Int {
        let books = (try? context.fetch(FetchDescriptor<Book>())) ?? []
        let names = orphans(known: Set(books.map(\.folderName)))
        guard !names.isEmpty else { return 0 }
        let found = await Task.detached(priority: .userInitiated) { names.compactMap { read($0) } }.value
        for f in found {
            let b = Book(id: f.id, title: f.title, author: f.author, format: f.format, folderName: f.folderName)
            b.summary = f.summary
            b.publisher = f.publisher
            b.language = f.language
            b.fileSize = f.size
            b.hasCover = f.hasCover
            b.dateAdded = f.added
            if let m = f.metadata { b.extraMetadata = m; b.syncMetadataColumns() }
            context.insert(b)
        }
        try? context.save()
        CoverVersion.shared.value += 1
        await PageEstimator.fillMissing(context: context)
        return found.count
    }
}
