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

    /// The number in Goodreads' "(Series, #1)", if any.
    static func seriesNumber(_ t: String) -> Double? {
        let series = GoodreadsImport.splitSeries(t).1
        guard let hash = series.lastIndex(of: "#") else { return nil }
        return Double(series[series.index(after: hash)...].trimmingCharacters(in: .whitespaces))
    }

    static func seriesKey(_ series: String, _ number: Double) -> String {
        key(series) + "#" + String(number)
    }

    /// "Wayward (Wayward Pines #2)" → the key for series "Wayward Pines", number 2.
    static func seriesKey(fromGoodreads t: String) -> String? {
        let series = GoodreadsImport.splitSeries(t).1
        guard let hash = series.lastIndex(of: "#"), let n = seriesNumber(t) else { return nil }
        let name = series[..<hash].trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : seriesKey(name, n)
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

    /// Full author name, in any order: its letters, lowercased and sorted. "Cixin Liu",
    /// "Liu Cixin" and "Liu, Cixin" are the same; so are "J.R.R. Tolkien" and "J. R. R. Tolkien".
    static func authorKey(_ a: String) -> String {
        String(GoodreadsImport.normalize(a).filter { $0 != " " }.sorted())
    }

    /// Matches on title and author only: the same title (without Goodreads' series in
    /// brackets) and the same full author name.
    struct Index {
        private var byTitle: [String: [Book]] = [:]
        private var bySeries: [String: [Book]] = [:]
        private var authors: [UUID: Set<String>] = [:]

        init(_ books: [Book]) {
            for b in books {
                byTitle[BookMatch.fullKey(b.title), default: []].append(b)
                if !b.series.isEmpty, b.seriesIndex > 0 {
                    bySeries[BookMatch.seriesKey(b.series, b.seriesIndex), default: []].append(b)
                }
                authors[b.id] = Set(([b.author] + b.authorList).flatMap { $0.components(separatedBy: " & ") }
                    .map(BookMatch.authorKey).filter { !$0.isEmpty })
            }
        }

        /// Every library copy of the book (it can be there in more than one format).
        /// `author` may list several names, separated by commas (Goodreads "Additional Authors").
        func findAll(title: String, author: String, others: String = "") -> [Book] {
            findAll(titleKey: BookMatch.fullKey(title), author: author, others: others)
        }

        func findAll(titleKey: String, author: String, others: String = "") -> [Book] {
            byAuthor(byTitle[titleKey] ?? [], author: author, others: others)
        }

        /// Library books in that series with that number, by the same author.
        func findAll(seriesKey: String, author: String, others: String = "") -> [Book] {
            byAuthor(bySeries[seriesKey] ?? [], author: author, others: others)
        }

        private func byAuthor(_ books: [Book], author: String, others: String) -> [Book] {
            let names = [author] + others.components(separatedBy: ",")
            let keys = Set(names.map(BookMatch.authorKey).filter { !$0.isEmpty })
            guard !keys.isEmpty else { return [] }
            return books.filter { !(authors[$0.id] ?? []).isDisjoint(with: keys) }
        }

        func find(title: String, author: String, isbns: [String] = []) -> Book? {
            findAll(title: title, author: author).first
        }
    }
}

enum FinishedLog {
    static let dnfTag = "Did not finish"

    /// Sets (or clears) a book's finish date and keeps its entry in the finished history in step.
    @MainActor
    static func setFinishDate(_ date: Date?, for book: Book) {
        guard let ctx = book.modelContext else { book.finishedDate = date; return }
        let id: UUID? = book.id
        let d = FetchDescriptor<FinishedEntry>(predicate: #Predicate { $0.bookID == id }, sortBy: [SortDescriptor(\.date, order: .reverse)])
        let current = book.finishedDate.flatMap { fd in (try? ctx.fetch(d))?.first { $0.date == fd } }
        switch (date, current) {
        case let (date?, e?): e.date = date
        case let (date?, nil): ctx.insert(FinishedEntry(title: book.title, author: book.author, date: date, source: "app", bookID: book.id))
        case let (nil, e?): ctx.delete(e)
        case (nil, nil): break
        }
        book.finishedDate = date
    }

    /// Un-finishing a book in Reader removes the history entry for its current finish date only.
    @MainActor
    static func bookUnfinished(_ book: Book) {
        setFinishDate(nil, for: book)
    }

    /// Once: clear the finish dates Reader stamped with today's date (14 Dec 2026) when it
    /// marked books finished; the books stay finished, just without a date.
    @MainActor
    static func clearStampedDates(context: ModelContext) {
        let key = "clearedStampedFinishDates"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        let cal = Calendar.current
        let day = cal.date(from: DateComponents(year: 2026, month: 12, day: 14))!
        let entries = (try? context.fetch(FetchDescriptor<FinishedEntry>())) ?? []
        for e in entries where e.source == "app" && cal.isDate(e.date, inSameDayAs: day) { context.delete(e) }
        let books = (try? context.fetch(FetchDescriptor<Book>())) ?? []
        for b in books { if let d = b.finishedDate, cal.isDate(d, inSameDayAs: day) { b.finishedDate = nil } }
        try? context.save()
        UserDefaults.standard.set(true, forKey: key)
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
        let iPages = col("Number of Pages"), iOthers = col("Additional Authors")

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
        // Read books with no library book of exactly that title, for the subtitle pass below.
        var unmatched: [(title: String, author: String, others: String, date: Date?, entry: FinishedEntry?)] = []
        var exactHits = Set<UUID>()
        var readHits = Set<UUID>()
        // Read without a date in Goodreads: finished, no finish date.
        func finish(_ matches: [Book], on d: Date?, entry e: FinishedEntry?) {
            if let e, e.bookID == nil { e.bookID = matches.first?.id }
            for b in matches {
                b.status = .finished
                readHits.insert(b.id)
                if let d, (latestRead[b.id] ?? .distantPast) < d { latestRead[b.id] = d; b.finishedDate = d }
                else if latestRead[b.id] == nil { b.finishedDate = nil }
            }
        }
        for row in rows.dropFirst() {
            func v(_ i: Int?) -> String { guard let i, i < row.count else { return "" }; return row[i].trimmed }
            let title = v(iTitle)
            guard !title.isEmpty else { continue }
            let author = v(iAuthor)
            switch v(iShelf) {
            case "read":
                let d = parseDate(v(iRead))
                if d == nil { r.noDate += 1 }
                let e = d.map { FinishedEntry(title: title, author: author, date: $0, source: "goodreads") }
                e?.pages = Int(v(iPages)) ?? 0
                // A library book you've read (same title and author): finished on the
                // Goodreads date, whatever its status was. Read more than once: the latest date.
                let matches = library.findAll(title: title, author: author, others: v(iOthers))
                if matches.isEmpty {
                    unmatched.append((title, author, v(iOthers), d, e))
                } else {
                    finish(matches, on: d, entry: e)
                    exactHits.formUnion(matches.map(\.id))
                }
                if let e { context.insert(e); r.imported += 1 }
            case "did-not-finish":
                let matches = library.findAll(title: title, author: author, others: v(iOthers))
                for b in matches where !b.tags.contains(FinishedLog.dnfTag) {
                    b.tags.append(FinishedLog.dnfTag)
                    r.dnfTagged.append(b.title)
                }
                if matches.isEmpty {
                    r.dnfNotInLibrary += 1
                }
            default:
                break
            }
        }
        // Subtitles: "Tales from the Gas Station: Volume One" in Goodreads, "Tales From the
        // Gas Station" in the library. Same author; the series number must agree when both
        // have one; and only when no other Goodreads title lands on the same book.
        var candidates: [UUID: [(title: String, date: Date?, entry: FinishedEntry?)]] = [:]
        for u in unmatched {
            guard let short = BookMatch.shortKey(u.title) else { continue }
            let number = BookMatch.seriesNumber(u.title)
            for b in library.findAll(titleKey: short, author: u.author, others: u.others) where !exactHits.contains(b.id) {
                if let n = number, b.seriesIndex > 0, n != b.seriesIndex { continue }
                candidates[b.id, default: []].append((u.title, u.date, u.entry))
            }
        }
        // Wrong title in Calibre, right series: "Wayward Pines" vs "Wayward (Wayward Pines #2)".
        for u in unmatched {
            guard let sk = BookMatch.seriesKey(fromGoodreads: u.title) else { continue }
            for b in library.findAll(seriesKey: sk, author: u.author, others: u.others) where !exactHits.contains(b.id) {
                if candidates[b.id]?.contains(where: { $0.title == u.title }) == true { continue }
                candidates[b.id, default: []].append((u.title, u.date, u.entry))
            }
        }
        for (id, list) in candidates {
            guard let b = byID[id], Set(list.map { BookMatch.fullKey($0.title) }).count == 1 else { continue }
            for c in list { finish([b], on: c.date, entry: c.entry) }
        }

        for id in finishedByImport where !readHits.contains(id) {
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
        x = x.replacingOccurrences(of: "&", with: " and ")   // "Cut & Run" = "Cut and Run"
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
