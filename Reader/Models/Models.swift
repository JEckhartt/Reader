import Foundation
import SwiftData
import SwiftUI

enum BookFormat: String, Codable, CaseIterable {
    case epub, pdf, txt, mobi

    var label: String {
        switch self {
        case .epub: return "EPUB"
        case .pdf: return "PDF"
        case .txt: return "Text"
        case .mobi: return "Kindle"
        }
    }
}

enum ReadingStatus: String, Codable, CaseIterable, Identifiable {
    case unread, reading, finished
    var id: String { rawValue }

    var label: String {
        switch self {
        case .unread: return "Unread"
        case .reading: return "Reading"
        case .finished: return "Finished"
        }
    }

    var icon: String {
        switch self {
        case .unread: return "bookmark"
        case .reading: return "book"
        case .finished: return "checkmark.circle"
        }
    }
}

enum AnnotationKind: String, Codable {
    case highlight, bookmark
}

enum HighlightColor: String, CaseIterable, Identifiable, Codable {
    case yellow, green, blue, pink, underline
    var id: String { rawValue }

    var uiColor: UIColor {
        switch self {
        case .yellow: return UIColor(hex: 0xF5C84C)
        case .green: return UIColor(hex: 0x8CC084)
        case .blue: return UIColor(hex: 0x7FAEE0)
        case .pink: return UIColor(hex: 0xEE8FA8)
        case .underline: return UIColor(hex: 0xE39400)
        }
    }

    var color: Color { Color(uiColor: uiColor) }
}

@Model
final class Book {
    var id: UUID = UUID()
    var title: String = ""
    var author: String = ""
    var formatRaw: String = BookFormat.epub.rawValue
    var folderName: String = ""
    var dateAdded: Date = Date()
    var lastOpened: Date?
    var progress: Double = 0
    var chapterIndex: Int = 0
    var chapterOffset: Int = 0
    var chapterProgress: Double = 0
    var pdfPage: Int = 0
    var statusRaw: String = ReadingStatus.unread.rawValue
    var finishedDate: Date?
    /// When you started reading: set when a book is first opened, cleared when marked unread.
    var startedDate: Date?
    var summary: String = ""
    var publisher: String = ""
    var language: String = ""
    var fileSize: Int64 = 0
    var hasCover: Bool = false
    /// JSON-encoded BookMetadata (series, tags, identifiers, Calibre columns, …).
    var metadataJSON: String = ""
    /// Copied out of the metadata so the library can sort and group on them.
    var series: String = ""
    var seriesIndex: Double = 0
    var tags: [String] = []
    var calibreUUID: String = ""
    var isbn: String = ""
    /// Path of the source file relative to the library folder (empty if not imported from it).
    var sourcePath: String = ""
    /// Name of the file the book was imported from, e.g. "You Are Here.azw3".
    var fileName: String = ""
    /// Date the book was added to Calibre (from metadata.opf), if known.
    var calibreAdded: Date?
    /// Where the reader was last: chapter title (or "Page 12 of 300") and minutes left in it (-1 unknown).
    var currentChapterTitle: String = ""
    var chapterMinutesLeft: Int = -1
    /// Estimated printed pages from the text (0 = not known; never set for PDFs).
    var estimatedPages: Int = 0
    /// Total time spent reading, in seconds.
    var readingSeconds: Double = 0
    /// Progress made by reading page by page in Reader (jumps don't count). With
    /// readingSeconds it gives this book's reading pace.
    var trackedProgress: Double = 0

    @Relationship(deleteRule: .cascade, inverse: \Annotation.book)
    var annotations: [Annotation] = []

    var collections: [BookCollection] = []

    init(id: UUID, title: String, author: String, format: BookFormat, folderName: String) {
        self.id = id
        self.title = title
        self.author = author
        self.formatRaw = format.rawValue
        self.folderName = folderName
        self.dateAdded = Date()
    }

    var format: BookFormat {
        get { BookFormat(rawValue: formatRaw) ?? .epub }
        set { formatRaw = newValue.rawValue }
    }

    var status: ReadingStatus {
        get { ReadingStatus(rawValue: statusRaw) ?? .unread }
        set { statusRaw = newValue.rawValue }
    }

    var folderURL: URL {
        BookStorage.booksDirectory.appendingPathComponent(folderName, isDirectory: true)
    }

    var coverURL: URL { folderURL.appendingPathComponent("cover.jpg") }

    var extraMetadata: BookMetadata {
        get {
            guard !metadataJSON.isEmpty, let m = try? JSONDecoder().decode(BookMetadata.self, from: Data(metadataJSON.utf8)) else { return BookMetadata() }
            return m
        }
        set {
            metadataJSON = newValue.isEmpty ? "" : (try? String(decoding: JSONEncoder().encode(newValue), as: UTF8.self)) ?? ""
        }
    }

    /// Sets the reading position's progress; small forward steps count towards the pace.
    func noteProgress(_ new: Double) {
        let d = new - progress
        if d > 0 && d < 0.05 { trackedProgress += d }
        progress = new
    }

    /// Reading at 99% or more counts as finished, dated today.
    @MainActor
    func finishIfNearEnd() {
        if progress >= 0.99 && status != .finished { LibraryActions.setStatus(.finished, for: self) }
    }

    /// Tagged "Did not finish" (from Goodreads).
    var isDNF: Bool { tags.contains(FinishedLog.dnfTag) }

    /// Individual authors: from the OPF when known, else the author field.
    var authorList: [String] {
        let m = extraMetadata.authors
        if !m.isEmpty { return m }
        let a = author.trimmed
        return a.isEmpty ? [] : a.components(separatedBy: " & ").map { $0.trimmed }.filter { !$0.isEmpty }
    }

    var seriesLabel: String? {
        guard !series.isEmpty else { return nil }
        guard seriesIndex > 0 else { return series }
        let n = seriesIndex == seriesIndex.rounded() ? String(Int(seriesIndex)) : String(seriesIndex)
        return "\(series) #\(n)"
    }

    /// Copies series/tags/IDs from the stored metadata into their own columns.
    func syncMetadataColumns() {
        let m = extraMetadata
        series = m.series
        seriesIndex = Double(m.seriesIndex) ?? 0
        // Tags set in Reader (Goodreads "did not finish") survive a metadata refresh.
        tags = m.tags + tags.filter { $0 == FinishedLog.dnfTag && !m.tags.contains($0) }
        calibreUUID = m.identifiers.first { $0.label == "UUID" }?.value ?? ""
        calibreAdded = m.calibreAdded
        isbn = (m.identifiers.first { $0.label == "ISBN" }?.value ?? "").filter { $0.isNumber || $0 == "X" || $0 == "x" }
    }

    /// When the book was added: to Calibre if known, else to Reader.
    var addedDate: Date { calibreAdded ?? dateAdded }

    var sourceFileName: String {
        if !fileName.isEmpty { return fileName }
        if let last = sourcePath.split(separator: "/").last { return String(last) }
        return ""
    }

    var displayAuthor: String { author.isEmpty ? "Unknown author" : author }

    var percentText: String { "\(Int((progress * 100).rounded()))%" }

    var highlights: [Annotation] {
        annotations.filter { $0.kind == .highlight }.sorted { ($0.chapterIndex, $0.pdfPage, $0.startOffset) < ($1.chapterIndex, $1.pdfPage, $1.startOffset) }
    }

    /// All highlights as Markdown, grouped by chapter (or page for PDFs).
    var highlightsMarkdown: String {
        var out = "# \(title)\n"
        if !author.isEmpty { out += "*\(author)*\n" }
        var lastHeading: String?
        for h in highlights {
            let heading = format == .pdf ? "Page \(h.pdfPage + 1)" : (h.chapterTitle.isEmpty ? "Highlights" : h.chapterTitle)
            if heading != lastHeading {
                out += "\n## \(heading)\n"
                lastHeading = heading
            }
            let text = h.text.trimmed.replacingOccurrences(of: "\n", with: "\n> ")
            out += "\n> \(text)\n"
        }
        return out
    }

    var bookmarks: [Annotation] {
        annotations.filter { $0.kind == .bookmark }.sorted { ($0.chapterIndex, $0.pdfPage, $0.startOffset) < ($1.chapterIndex, $1.pdfPage, $1.startOffset) }
    }
}

@Model
final class Annotation {
    var id: UUID = UUID()
    var kindRaw: String = AnnotationKind.highlight.rawValue
    var chapterIndex: Int = 0
    var startOffset: Int = 0
    var endOffset: Int = 0
    var progress: Double = 0
    var text: String = ""
    var colorRaw: String = HighlightColor.yellow.rawValue
    var created: Date = Date()
    var pdfPage: Int = 0
    var chapterTitle: String = ""
    var book: Book?

    init(kind: AnnotationKind) {
        self.id = UUID()
        self.kindRaw = kind.rawValue
        self.created = Date()
    }

    var kind: AnnotationKind {
        get { AnnotationKind(rawValue: kindRaw) ?? .highlight }
        set { kindRaw = newValue.rawValue }
    }

    var color: HighlightColor {
        get { HighlightColor(rawValue: colorRaw) ?? .yellow }
        set { colorRaw = newValue.rawValue }
    }
}

@Model
final class BookCollection {
    var id: UUID = UUID()
    var name: String = ""
    var created: Date = Date()

    @Relationship(inverse: \Book.collections)
    var books: [Book] = []

    init(name: String) {
        self.id = UUID()
        self.name = name
        self.created = Date()
    }
}

/// Seconds read on one calendar day.
@Model
final class ReadingDay {
    var day: String = ""        // yyyy-MM-dd, local time
    var seconds: Double = 0

    init(day: String) { self.day = day }

    static func key(for date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    var date: Date? { Self.date(from: day) }

    static func date(from day: String) -> Date? {
        let p = day.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }
}

struct BookManifest: Codable {
    var spine: [String]
    var toc: [TOCItem]
}

struct TOCItem: Codable, Identifiable, Hashable {
    var id: Int
    var title: String
    var level: Int
    var spineIndex: Int
    var fragment: String?
}
