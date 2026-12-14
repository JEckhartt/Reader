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
    /// Page count from Goodreads (0 = unknown).
    var pages: Int = 0

    init(title: String, author: String, date: Date, source: String, bookID: UUID? = nil) {
        self.id = UUID()
        self.title = title
        self.author = author
        self.date = date
        self.source = source
        self.bookID = bookID
    }
}

/// The old Want to Read list (removed). The model stays so existing libraries open
/// without a migration; its rows are deleted at launch.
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

    init() {}

    static var oldCoversDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WantCovers", isDirectory: true)
    }

    /// Deletes what the old Want to Read list left behind.
    @MainActor
    static func cleanUp(context: ModelContext) {
        try? FileManager.default.removeItem(at: oldCoversDirectory)
        let list = (try? context.fetch(FetchDescriptor<WantToRead>())) ?? []
        guard !list.isEmpty else { return }
        for w in list { context.delete(w) }
        try? context.save()
    }
}

/// Decides whether a Goodreads title/author/ISBN is a library book. Lenient on purpose:
/// ignores subtitles, series in brackets, leading "The/A/An", punctuation, "Last, First"
/// and spacing in initials ("J.R.R." = "J. R. R."), and compares authors by surname.
enum BookMatch {
    static func isbn13(_ s: String) -> String {
        let d = GoodreadsImport.cleanISBN(s).uppercased()
        if d.count == 13 { return d }
        guard d.count == 10 else { return "" }
        let core = "978" + d.prefix(9)
        let sum = core.enumerated().reduce(0) { $0 + (Int(String($1.element)) ?? 0) * ($1.offset % 2 == 0 ? 1 : 3) }
        return core + String((10 - sum % 10) % 10)
    }

    /// The whole title, without series in brackets, a leading "The/A/An", punctuation or spaces.
    static func fullKey(_ t: String) -> String {
        key(GoodreadsImport.splitSeries(t).0)
    }

    /// The title before a subtitle ("Dune: Messiah" → "dune"), or nil when there's no subtitle.
    static func shortKey(_ t: String) -> String? {
        let noSeries = GoodreadsImport.splitSeries(t).0
        for sep in [":", " - ", " — "] {
            if let r = noSeries.range(of: sep) {
                let k = key(String(noSeries[..<r.lowerBound]))
                return k.count >= 3 && k != fullKey(t) ? k : nil
            }
        }
        return nil
    }

    private static func key(_ s: String) -> String {
        var n = GoodreadsImport.normalize(s)
        for a in ["the ", "a ", "an "] where n.hasPrefix(a) { n.removeFirst(a.count) }
        return n.replacingOccurrences(of: " ", with: "")
    }

    /// Surname, lowercased: "Hobb, Robin" and "Robin Hobb" both give "hobb".
    static func surname(_ a: String) -> String {
        let s = a.trimmed
        if let comma = s.firstIndex(of: ",") { return GoodreadsImport.normalize(String(s[..<comma])).replacingOccurrences(of: " ", with: "") }
        return GoodreadsImport.normalize(s).split(separator: " ").last.map(String.init) ?? ""
    }

    static func same(_ book: Book, title: String, author: String, isbns: [String]) -> Bool {
        Index([book]).find(title: title, author: author, isbns: isbns) != nil
    }

    /// Matches in order of certainty: ISBN; the same whole title; then a title against the
    /// other's title-without-subtitle ("Dune" = "Dune: Book One"). Never subtitle-less
    /// against subtitle-less, which would make every "Series: X" the same book. Authors must
    /// share a surname; a less-than-exact title must point at exactly one book.
    struct Index {
        private var byISBN: [String: Book] = [:]
        private var byFull: [String: [Book]] = [:]
        private var byShort: [String: [Book]] = [:]
        private var surnames: [UUID: Set<String>] = [:]

        init(_ books: [Book]) {
            for b in books {
                let i = BookMatch.isbn13(b.isbn)
                if !i.isEmpty { byISBN[i] = b }
                byFull[BookMatch.fullKey(b.title), default: []].append(b)
                if let k = BookMatch.shortKey(b.title) { byShort[k, default: []].append(b) }
                surnames[b.id] = Set(([b.author] + b.authorList).flatMap { $0.components(separatedBy: " & ") }.map(BookMatch.surname).filter { !$0.isEmpty })
            }
        }

        func find(title: String, author: String, isbns: [String]) -> Book? {
            for s in isbns { let i = BookMatch.isbn13(s); if !i.isEmpty, let b = byISBN[i] { return b } }
            let last = BookMatch.surname(author)
            func sameAuthor(_ b: Book) -> Bool {
                let s = surnames[b.id] ?? []
                return last.isEmpty || s.isEmpty || s.contains(last)
            }
            let full = BookMatch.fullKey(title)
            // Same whole title. Several (the same book in two formats): any of them.
            let exact = (byFull[full] ?? []).filter(sameAuthor)
            if let b = exact.first, !last.isEmpty || exact.count == 1 { return b }
            guard !last.isEmpty else { return nil }
            // "Title: Subtitle" here, "Title" in the library.
            if let short = BookMatch.shortKey(title) {
                let c = (byFull[short] ?? []).filter(sameAuthor)
                if Set(c.map(\.title)).count == 1 { return c.first }
            }
            // "Title" here, "Title: Subtitle" in the library.
            let c = (byShort[full] ?? []).filter(sameAuthor)
            if Set(c.map(\.title)).count == 1 { return c.first }
            return nil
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
        /// Books an earlier import wrongly marked finished, put back.
        var unfinished = 0
        var dnfNotInLibrary = 0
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
        let iPages = col("Number of Pages")

        let books = (try? context.fetch(FetchDescriptor<Book>())) ?? []
        let byID = Dictionary(books.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let oldEntries = (try? context.fetch(FetchDescriptor<FinishedEntry>())) ?? []

        // Books an earlier import marked finished (linked entry, same date). If this file no
        // longer matches them, that was a wrong match: they're put back below.
        var finishedByImport = Set<UUID>()
        for e in oldEntries where e.source == "goodreads" {
            if let id = e.bookID, let b = byID[id], b.status == .finished, b.finishedDate == e.date { finishedByImport.insert(id) }
        }

        // Clear the history and every "Did not finish" tag, then fill them from the file.
        for e in oldEntries { context.delete(e) }
        for b in books where b.tags.contains(FinishedLog.dnfTag) {
            b.tags.removeAll { $0 == FinishedLog.dnfTag }
        }

        let library = BookMatch.Index(books)
        var r = Result()
        var latestRead: [UUID: Date] = [:]
        for row in rows.dropFirst() {
            func v(_ i: Int?) -> String { guard let i, i < row.count else { return "" }; return row[i].trimmed }
            let title = v(iTitle)
            guard !title.isEmpty else { continue }
            let author = v(iAuthor)
            switch v(iShelf) {
            case "read":
                guard let d = parseDate(v(iRead)) else { r.noDate += 1; continue }
                let e = FinishedEntry(title: title, author: author, date: d, source: "goodreads")
                e.pages = Int(v(iPages)) ?? 0
                let isbns = [cleanISBN(v(iIsbn13)), cleanISBN(v(iIsbn))].filter { !$0.isEmpty }
                // A library book you've read: link it, and mark it finished on that date
                // (not a book you're reading again right now).
                if let b = library.find(title: title, author: author, isbns: isbns) {
                    e.bookID = b.id
                    if b.status != .reading {
                        b.status = .finished
                        // Read more than once: the latest date.
                        if (latestRead[b.id] ?? .distantPast) < d { latestRead[b.id] = d; b.finishedDate = d }
                    }
                }
                context.insert(e)
                r.imported += 1
            case "did-not-finish":
                let isbns = [cleanISBN(v(iIsbn)), cleanISBN(v(iIsbn13))].filter { !$0.isEmpty }
                if let b = library.find(title: title, author: author, isbns: isbns) {
                    if !b.tags.contains(FinishedLog.dnfTag) {
                        b.tags.append(FinishedLog.dnfTag)
                        r.dnfTagged.append(b.title)
                    }
                } else {
                    r.dnfNotInLibrary += 1
                }
            default:
                break
            }
        }
        for id in finishedByImport where latestRead[id] == nil {
            guard let b = byID[id] else { continue }
            b.status = b.progress > 0.001 ? .reading : .unread
            b.finishedDate = nil
            r.unfinished += 1
        }
        try? context.save()
        return r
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
