import Foundation
import SwiftData

/// One finished read, from Goodreads or from finishing a book in Reader. Stats count these.
@Model
final class FinishedEntry {
    var id: UUID = UUID()
    var title: String = ""
    var author: String = ""
    var date: Date = Date()
    /// "goodreads" or "app".
    var source: String = "app"
    /// The library book, when finished in Reader.
    var bookID: UUID?

    init(title: String, author: String, date: Date, source: String, bookID: UUID? = nil) {
        self.id = UUID()
        self.title = title
        self.author = author
        self.date = date
        self.source = source
        self.bookID = bookID
    }
}

/// A book you want to read that isn't in the library (from Goodreads "to-read").
@Model
final class WantToRead {
    var id: UUID = UUID()
    var title: String = ""
    var series: String = ""
    var author: String = ""
    var isbn: String = ""
    var pages: Int = 0
    var year: Int = 0
    var added: Date = Date()
    var goodreadsID: String = ""
    // Filled in from Google Books / Open Library when the book is first opened.
    var summary: String = ""
    var categories: [String] = []
    var publisher: String = ""
    var published: String = ""
    var language: String = ""
    var rating: Double = 0
    var ratingsCount: Int = 0
    var hasCover: Bool = false
    var foundOnline: Bool = false
    var sources: String = ""
    var fetched: Date?

    var coverURL: URL { BookInfoFetcher.coverURL(for: id) }

    init(title: String, author: String) {
        self.id = UUID()
        self.title = title
        self.author = author
    }

    func deleteCover() {
        try? FileManager.default.removeItem(at: coverURL)
    }

    /// Removes entries for a book that has just been added to the library.
    @MainActor
    static func removeMatches(of book: Book, context: ModelContext) {
        let list = (try? context.fetch(FetchDescriptor<WantToRead>())) ?? []
        let t = GoodreadsImport.normalize(book.title)
        let authors = Set(([book.author] + book.authorList).map(GoodreadsImport.normalize))
        for w in list {
            let sameISBN = !w.isbn.isEmpty && w.isbn == book.isbn
            let sameTitle = GoodreadsImport.normalize(w.title) == t && authors.contains(GoodreadsImport.normalize(w.author))
            if sameISBN || sameTitle { w.deleteCover(); context.delete(w) }
        }
    }
}

enum FinishedLog {
    static let dnfTag = "Did not finish"

    @MainActor
    static func bookFinished(_ book: Book) {
        guard let ctx = book.modelContext else { return }
        ctx.insert(FinishedEntry(title: book.title, author: book.author, date: book.finishedDate ?? Date(), source: "app", bookID: book.id))
    }

    /// Undo for un-finishing a book in Reader: removes its latest entry made in the app.
    @MainActor
    static func bookUnfinished(_ book: Book) {
        guard let ctx = book.modelContext else { return }
        let id: UUID? = book.id
        let d = FetchDescriptor<FinishedEntry>(predicate: #Predicate { $0.bookID == id }, sortBy: [SortDescriptor(\.date, order: .reverse)])
        if let e = try? ctx.fetch(d).first { ctx.delete(e) }
    }

    /// Once: turn books already marked finished into entries.
    @MainActor
    static func seedIfNeeded(context: ModelContext) {
        let key = "finishedLogSeeded"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        let books = (try? context.fetch(FetchDescriptor<Book>())) ?? []
        for b in books where b.status == .finished {
            if let d = b.finishedDate {
                context.insert(FinishedEntry(title: b.title, author: b.author, date: d, source: "app", bookID: b.id))
            }
        }
        try? context.save()
        UserDefaults.standard.set(true, forKey: key)
    }
}

enum GoodreadsImport {
    struct Result {
        var imported = 0
        var noDate = 0
        var dnfTagged: [String] = []
        var dnfNotInLibrary = 0
        var wantToRead = 0
    }

    /// Replaces the whole finished history with the file's read books.
    @MainActor
    static func run(_ url: URL, context: ModelContext) throws -> Result {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        var data: Data?
        var err: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &err) { u in data = try? Data(contentsOf: u) }
        guard let data, var text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw ReaderError("Couldn't read the file.")
        }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let rows = parseCSV(text)
        guard let header = rows.first, header.contains("Exclusive Shelf"), header.contains("Title") else {
            throw ReaderError("This isn't a Goodreads library export.")
        }
        func col(_ name: String) -> Int? { header.firstIndex(of: name) }
        guard let iTitle = col("Title"), let iShelf = col("Exclusive Shelf") else { throw ReaderError("This isn't a Goodreads library export.") }
        let iAuthor = col("Author"), iRead = col("Date Read"), iIsbn = col("ISBN"), iIsbn13 = col("ISBN13")
        let iPages = col("Number of Pages"), iYear = col("Original Publication Year"), iYear2 = col("Year Published")
        let iAdded = col("Date Added"), iID = col("Book Id")

        // Clear the history and the want-to-read list, then fill them from the file.
        for e in (try? context.fetch(FetchDescriptor<FinishedEntry>())) ?? [] { context.delete(e) }
        for e in (try? context.fetch(FetchDescriptor<WantToRead>())) ?? [] { e.deleteCover(); context.delete(e) }

        let library = (try? context.fetch(FetchDescriptor<Book>())) ?? []
        var r = Result()
        for row in rows.dropFirst() {
            func v(_ i: Int?) -> String { guard let i, i < row.count else { return "" }; return row[i].trimmed }
            let title = v(iTitle)
            guard !title.isEmpty else { continue }
            let author = v(iAuthor)
            switch v(iShelf) {
            case "read":
                guard let d = parseDate(v(iRead)) else { r.noDate += 1; continue }
                context.insert(FinishedEntry(title: title, author: author, date: d, source: "goodreads"))
                r.imported += 1
            case "to-read":
                let isbns = [cleanISBN(v(iIsbn13)), cleanISBN(v(iIsbn))].filter { !$0.isEmpty }
                guard match(title: title, author: author, isbns: isbns, in: library) == nil else { continue }
                let (clean, series) = splitSeries(title)
                let w = WantToRead(title: clean, author: author)
                w.series = series
                w.isbn = isbns.first ?? ""
                w.pages = Int(v(iPages)) ?? 0
                w.year = Int(v(iYear)) ?? Int(v(iYear2)) ?? 0
                w.added = parseDate(v(iAdded)) ?? Date()
                w.goodreadsID = v(iID)
                context.insert(w)
                r.wantToRead += 1
            case "did-not-finish":
                let isbns = [cleanISBN(v(iIsbn)), cleanISBN(v(iIsbn13))].filter { !$0.isEmpty }
                if let b = match(title: title, author: author, isbns: isbns, in: library) {
                    if !b.tags.contains(FinishedLog.dnfTag) { b.tags.append(FinishedLog.dnfTag) }
                    r.dnfTagged.append(b.title)
                } else {
                    r.dnfNotInLibrary += 1
                }
            default:
                break
            }
        }
        try? context.save()
        return r
    }

    static func match(title: String, author: String, isbns: [String], in books: [Book]) -> Book? {
        if let b = books.first(where: { !$0.isbn.isEmpty && isbns.contains($0.isbn) }) { return b }
        let t = normalize(title), a = normalize(author)
        return books.first { normalize($0.title) == t && ($0.authorList.contains { normalize($0) == a } || normalize($0.author) == a) }
    }

    /// "Crystal Singer (Crystal Singer, #1)" → ("Crystal Singer", "Crystal Singer #1").
    static func splitSeries(_ title: String) -> (String, String) {
        guard let r = title.range(of: "\\s*\\(([^()]*#[^()]*)\\)\\s*$", options: .regularExpression) else { return (title, "") }
        let inner = title[r].trimmingCharacters(in: CharacterSet(charactersIn: " ()"))
        let series = inner.replacingOccurrences(of: ",\\s*#", with: " #", options: .regularExpression)
        return (String(title[..<r.lowerBound]), series)
    }

    /// "Crystal Singer (Crystal Singer, #1)" → "crystal singer".
    static func normalize(_ s: String) -> String {
        var x = s.replacingOccurrences(of: "\\s*\\([^)]*#[^)]*\\)\\s*$", with: "", options: .regularExpression)
        x = x.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        x = x.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " }.map(String.init).joined()
        return x.split(separator: " ").joined(separator: " ")
    }

    /// Goodreads writes ISBNs as ="9781582431604".
    static func cleanISBN(_ s: String) -> String {
        s.filter { $0.isNumber || $0 == "X" || $0 == "x" }
    }

    static func parseDate(_ s: String) -> Date? {
        guard !s.isEmpty else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        for fmt in ["yyyy/MM/dd", "yyyy-MM-dd", "yyyy/MM", "yyyy"] {
            f.dateFormat = fmt
            if let d = f.date(from: s) { return d }
        }
        return nil
    }

    /// RFC 4180: quoted fields may contain commas, quotes ("") and newlines.
    static func parseCSV(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var it = Array(text.unicodeScalars)[...]
        while let c = it.popFirst() {
            if quoted {
                if c == "\"" {
                    if it.first == "\"" { field.unicodeScalars.append("\""); it.removeFirst() } else { quoted = false }
                } else {
                    field.unicodeScalars.append(c)
                }
            } else {
                switch c {
                case "\"": quoted = true
                case ",": row.append(field); field = ""
                case "\r": break
                case "\n": row.append(field); rows.append(row); row = []; field = ""
                default: field.unicodeScalars.append(c)
                }
            }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }
}
