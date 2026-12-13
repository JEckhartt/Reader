import Foundation
import PDFKit
import UIKit
import ZIPFoundation

struct ProcessedBook: Sendable {
    let id: UUID
    let folderName: String
    let title: String
    let author: String
    let summary: String
    let publisher: String
    let language: String
    let format: BookFormat
    let fileSize: Int64
    let hasCover: Bool
}

/// Turns a local file into a book folder inside Application Support/Books.
enum BookProcessor {
    static let supportedExtensions = ["epub", "pdf", "txt", "text", "md", "markdown", "mobi", "azw", "azw3", "prc", "kf8"]

    static func sniff(_ url: URL) -> BookFormat? {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            return FileManager.default.fileExists(atPath: url.appendingPathComponent("META-INF/container.xml").path) ? .epub : nil
        }
        let ext = url.pathExtension.lowercased()
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let head = handle.readData(ofLength: 4096)
        let bytes = [UInt8](head)
        if bytes.starts(with: [0x25, 0x50, 0x44, 0x46]) { return .pdf }
        if bytes.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return .epub }
        if MobiConverter.isPalmDB(bytes) || ["mobi", "azw", "azw3", "prc", "kf8", "kfx"].contains(ext) { return .mobi }
        if ["txt", "text", "md", "markdown"].contains(ext) { return .txt }
        if !bytes.isEmpty, !bytes.contains(0) {
            let s = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !s.hasPrefix("<!doctype") && !s.hasPrefix("<html") { return .txt }
        }
        return nil
    }

    static func format(forExtension ext: String) -> BookFormat? {
        switch ext.lowercased() {
        case "epub": return .epub
        case "pdf": return .pdf
        case "txt", "text", "md", "markdown": return .txt
        case "mobi", "azw", "azw3", "prc", "kf8": return .mobi
        default: return nil
        }
    }

    static func cleanTitle(from fileName: String) -> String {
        var name = (fileName as NSString).deletingPathExtension
        name = name.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "  ", with: " ")
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "Untitled" : t
    }

    static func process(fileAt url: URL, originalName: String) throws -> ProcessedBook {
        guard let format = sniff(url) else {
            throw ReaderError("“\(originalName)” isn't a supported book. Use EPUB, MOBI, AZW3, PDF or TXT.")
        }
        let id = UUID()
        let folderName = id.uuidString
        let folder = BookStorage.booksDirectory.appendingPathComponent(folderName, isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let result: ProcessedBook
            switch format {
            case .epub: result = try processEPUB(url, folder: folder, id: id, name: originalName)
            case .pdf: result = try processPDF(url, folder: folder, id: id, name: originalName)
            case .txt: result = try processText(url, folder: folder, id: id, name: originalName)
            case .mobi: result = try MobiConverter.convert(file: url, into: folder, name: originalName)
            }
            return result
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }

    private static func relativePath(_ url: URL, folder: URL) -> String {
        let full = url.standardizedFileURL.path
        let base = folder.standardizedFileURL.path + "/"
        if full.hasPrefix(base) { return String(full.dropFirst(base.count)) }
        if let r = full.range(of: "/content/") { return "content/" + full[r.upperBound...] }
        return url.lastPathComponent
    }

    private static func processEPUB(_ url: URL, folder: URL, id: UUID, name: String) throws -> ProcessedBook {
        let fm = FileManager.default
        let content = folder.appendingPathComponent("content", isDirectory: true)
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            try fm.copyItem(at: url, to: content)
        } else {
            try fm.createDirectory(at: content, withIntermediateDirectories: true)
            do {
                try fm.unzipItem(at: url, to: content)
            } catch {
                throw ReaderError("Couldn't unpack “\(name)”. The file may be damaged.")
            }
        }
        let info = try EPUBParser.parse(root: content)

        let spine = info.spine.map { relativePath($0, folder: folder) }
        var spineIndex: [String: Int] = [:]
        for (i, u) in info.spine.enumerated() { spineIndex[u.standardizedFileURL.path] = i }
        var toc: [TOCItem] = []
        for entry in info.toc {
            guard let idx = spineIndex[entry.url.standardizedFileURL.path] else { continue }
            toc.append(TOCItem(id: toc.count, title: entry.title, level: min(entry.level, 4), spineIndex: idx, fragment: entry.fragment))
        }
        if toc.isEmpty {
            toc = info.spine.indices.map { TOCItem(id: $0, title: "Section \($0 + 1)", level: 0, spineIndex: $0, fragment: nil) }
        }
        let manifest = BookManifest(spine: spine, toc: toc)
        try JSONEncoder().encode(manifest).write(to: folder.appendingPathComponent("book.json"))

        var hasCover = false
        if let c = info.coverURL, let data = try? Data(contentsOf: c), let img = UIImage(data: data) {
            hasCover = BookStorage.saveCover(img, to: folder.appendingPathComponent("cover.jpg"))
        }
        let title = info.title.isEmpty ? cleanTitle(from: name) : info.title
        return ProcessedBook(id: id, folderName: folder.lastPathComponent, title: title, author: info.author,
                             summary: info.summary, publisher: info.publisher, language: info.language,
                             format: .epub, fileSize: BookStorage.size(of: url), hasCover: hasCover)
    }

    private static func processPDF(_ url: URL, folder: URL, id: UUID, name: String) throws -> ProcessedBook {
        let dest = folder.appendingPathComponent("book.pdf")
        try FileManager.default.copyItem(at: url, to: dest)
        guard let doc = PDFDocument(url: dest) else { throw ReaderError("Couldn't open “\(name)” as a PDF.") }
        let attrs = doc.documentAttributes ?? [:]
        var title = (attrs[PDFDocumentAttribute.titleAttribute] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty || title.lowercased().hasPrefix("microsoft word") || title.lowercased() == "untitled" {
            title = cleanTitle(from: name)
        }
        let author = (attrs[PDFDocumentAttribute.authorAttribute] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var hasCover = false
        if !doc.isLocked, let page = doc.page(at: 0) {
            let thumb = page.thumbnail(of: CGSize(width: 600, height: 900), for: .cropBox)
            hasCover = BookStorage.saveCover(thumb, to: folder.appendingPathComponent("cover.jpg"))
        }
        return ProcessedBook(id: id, folderName: folder.lastPathComponent, title: title, author: author,
                             summary: "", publisher: "", language: "", format: .pdf,
                             fileSize: BookStorage.size(of: dest), hasCover: hasCover)
    }

    // MARK: Plain text

    private static func decode(_ data: Data) -> String {
        if let s = String(data: data, encoding: .utf8) { return s }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let s = String(data: data, encoding: .utf16) { return s }
        if let s = String(data: data, encoding: .windowsCP1252) { return s }
        return String(decoding: data, as: UTF8.self)
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static let headingRegex = try! NSRegularExpression(
        pattern: "^(chapter|hoofdstuk|part|deel|book|boek|prologue|proloog|epilogue|epiloog|kapitel|chapitre|capítulo|capitolo)\\b.*$|^[IVXLC]{1,7}\\.?$|^\\d{1,3}\\.?$",
        options: [.caseInsensitive])

    private static func isHeading(_ p: String) -> Bool {
        guard p.count <= 70, !p.hasSuffix(","), !p.hasSuffix(";") else { return false }
        let range = NSRange(p.startIndex..., in: p)
        return headingRegex.firstMatch(in: p, range: range) != nil
    }

    private static func processText(_ url: URL, folder: URL, id: UUID, name: String) throws -> ProcessedBook {
        let raw = decode(try Data(contentsOf: url)).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let hasBlankLines = raw.contains("\n\n")
        var paragraphs: [String] = []
        if hasBlankLines {
            paragraphs = raw.components(separatedBy: "\n\n").map {
                $0.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        } else {
            paragraphs = raw.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        paragraphs = paragraphs.filter { !$0.isEmpty }
        guard !paragraphs.isEmpty else { throw ReaderError("“\(name)” is empty.") }

        let content = folder.appendingPathComponent("content", isDirectory: true)
        try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
        let title = cleanTitle(from: name)

        var chunks: [(title: String?, html: String)] = []
        var currentTitle: String? = nil
        var current = ""
        func flush() {
            if !current.isEmpty || currentTitle != nil { chunks.append((currentTitle, current)) }
            current = ""
            currentTitle = nil
        }
        for p in paragraphs {
            if isHeading(p) {
                flush()
                currentTitle = p
                current += "<h2>\(escape(p))</h2>\n"
            } else {
                if current.utf8.count > 120_000 { flush() }
                current += "<p>\(escape(p))</p>\n"
            }
        }
        flush()

        var spine: [String] = []
        var toc: [TOCItem] = []
        for (i, chunk) in chunks.enumerated() {
            let file = String(format: "part%04d.html", i + 1)
            let html = """
            <!DOCTYPE html>
            <html><head><meta charset="utf-8"><title>\(escape(chunk.title ?? title))</title>
            <style>h2{text-align:center;margin:1.5em 0 1.2em;font-weight:600;} p{margin:0;text-indent:1.4em;} h2 + p{text-indent:0;}</style>
            </head><body>
            \(chunk.html)
            </body></html>
            """
            try html.write(to: content.appendingPathComponent(file), atomically: true, encoding: .utf8)
            spine.append("content/" + file)
            if let t = chunk.title {
                toc.append(TOCItem(id: toc.count, title: t, level: 0, spineIndex: i, fragment: nil))
            }
        }
        if toc.isEmpty {
            toc = spine.indices.map { TOCItem(id: $0, title: spine.count == 1 ? title : "Part \($0 + 1)", level: 0, spineIndex: $0, fragment: nil) }
        } else if toc.first?.spineIndex != 0 {
            toc.insert(TOCItem(id: -1, title: "Beginning", level: 0, spineIndex: 0, fragment: nil), at: 0)
            toc = toc.enumerated().map { TOCItem(id: $0.offset, title: $0.element.title, level: 0, spineIndex: $0.element.spineIndex, fragment: nil) }
        }
        try JSONEncoder().encode(BookManifest(spine: spine, toc: toc)).write(to: folder.appendingPathComponent("book.json"))
        return ProcessedBook(id: id, folderName: folder.lastPathComponent, title: title, author: "",
                             summary: "", publisher: "", language: "", format: .txt,
                             fileSize: BookStorage.size(of: url), hasCover: false)
    }

    static func loadManifest(for folder: URL) throws -> BookManifest {
        let data = try Data(contentsOf: folder.appendingPathComponent("book.json"))
        return try JSONDecoder().decode(BookManifest.self, from: data)
    }
}
