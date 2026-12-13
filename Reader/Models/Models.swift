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
        case .unread: return "Want to Read"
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
    var summary: String = ""
    var publisher: String = ""
    var language: String = ""
    var fileSize: Int64 = 0
    var hasCover: Bool = false
    /// JSON-encoded BookMetadata (series, tags, identifiers, Calibre columns, …).
    var metadataJSON: String = ""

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

    var displayAuthor: String { author.isEmpty ? "Unknown author" : author }

    var percentText: String { "\(Int((progress * 100).rounded()))%" }

    var highlights: [Annotation] {
        annotations.filter { $0.kind == .highlight }.sorted { ($0.chapterIndex, $0.pdfPage, $0.startOffset) < ($1.chapterIndex, $1.pdfPage, $1.startOffset) }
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
