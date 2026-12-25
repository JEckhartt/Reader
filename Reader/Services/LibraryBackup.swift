import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// The whole library database as a JSON file: books (all fields, progress, status, tags…),
/// highlights and bookmarks, collections, reading time per day and finished history.
/// The book files themselves aren't included; they stay in the app's own storage.
enum LibraryBackup {
    struct File: Codable {
        var version = 1
        var created = Date()
        var books: [BookData] = []
        var annotations: [AnnotationData] = []
        var collections: [CollectionData] = []
        var days: [DayData] = []
        var finished: [FinishedData] = []
    }

    struct BookData: Codable {
        var id: UUID, title: String, author: String, formatRaw: String, folderName: String
        var dateAdded: Date, lastOpened: Date?, progress: Double, chapterIndex: Int, chapterOffset: Int
        var chapterProgress: Double, pdfPage: Int, statusRaw: String, finishedDate: Date?
        var summary: String, publisher: String, language: String, fileSize: Int64, hasCover: Bool
        var metadataJSON: String, series: String, seriesIndex: Double, tags: [String]
        var calibreUUID: String, isbn: String, sourcePath: String, fileName: String, calibreAdded: Date?
        var currentChapterTitle: String, chapterMinutesLeft: Int, estimatedPages: Int, readingSeconds: Double
        var trackedProgress: Double?
        var startedDate: Date?
    }

    struct AnnotationData: Codable {
        var id: UUID, bookID: UUID?, kindRaw: String, chapterIndex: Int, startOffset: Int, endOffset: Int
        var progress: Double, text: String, colorRaw: String, created: Date, pdfPage: Int, chapterTitle: String
    }

    struct CollectionData: Codable { var id: UUID, name: String, created: Date, bookIDs: [UUID] }
    struct DayData: Codable { var day: String, seconds: Double }
    struct FinishedData: Codable { var id: UUID, title: String, author: String, date: Date, source: String, bookID: UUID?, pages: Int? }

    // MARK: Making

    @MainActor
    static func make(context: ModelContext) -> File {
        var f = File()
        f.books = ((try? context.fetch(FetchDescriptor<Book>())) ?? []).map { b in
            BookData(id: b.id, title: b.title, author: b.author, formatRaw: b.formatRaw, folderName: b.folderName,
                     dateAdded: b.dateAdded, lastOpened: b.lastOpened, progress: b.progress, chapterIndex: b.chapterIndex,
                     chapterOffset: b.chapterOffset, chapterProgress: b.chapterProgress, pdfPage: b.pdfPage,
                     statusRaw: b.statusRaw, finishedDate: b.finishedDate, summary: b.summary, publisher: b.publisher,
                     language: b.language, fileSize: b.fileSize, hasCover: b.hasCover, metadataJSON: b.metadataJSON,
                     series: b.series, seriesIndex: b.seriesIndex, tags: b.tags, calibreUUID: b.calibreUUID, isbn: b.isbn,
                     sourcePath: b.sourcePath, fileName: b.fileName, calibreAdded: b.calibreAdded,
                     currentChapterTitle: b.currentChapterTitle, chapterMinutesLeft: b.chapterMinutesLeft,
                     estimatedPages: b.estimatedPages, readingSeconds: b.readingSeconds, trackedProgress: b.trackedProgress, startedDate: b.startedDate)
        }
        f.annotations = ((try? context.fetch(FetchDescriptor<Annotation>())) ?? []).map { a in
            AnnotationData(id: a.id, bookID: a.book?.id, kindRaw: a.kindRaw, chapterIndex: a.chapterIndex,
                           startOffset: a.startOffset, endOffset: a.endOffset, progress: a.progress, text: a.text,
                           colorRaw: a.colorRaw, created: a.created, pdfPage: a.pdfPage, chapterTitle: a.chapterTitle)
        }
        f.collections = ((try? context.fetch(FetchDescriptor<BookCollection>())) ?? []).map {
            CollectionData(id: $0.id, name: $0.name, created: $0.created, bookIDs: $0.books.map(\.id))
        }
        f.days = ((try? context.fetch(FetchDescriptor<ReadingDay>())) ?? []).map { DayData(day: $0.day, seconds: $0.seconds) }
        f.finished = ((try? context.fetch(FetchDescriptor<FinishedEntry>())) ?? []).map {
            FinishedData(id: $0.id, title: $0.title, author: $0.author, date: $0.date, source: $0.source, bookID: $0.bookID, pages: $0.pages)
        }
        return f
    }

    static func encode(_ f: File) throws -> Data {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(f)
    }

    static func decode(_ data: Data) throws -> File {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        guard let f = try? d.decode(File.self, from: data) else { throw ReaderError("This isn't a Reader backup.") }
        return f
    }

    static var fileName: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm"
        return "Reader Backup \(f.string(from: Date())).json"
    }

    // MARK: Backups folder (Files › On My iPhone › Reader › Backups)

    static var backupsDirectory: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Backups", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var lastBackup: Date? {
        let items = (try? FileManager.default.contentsOfDirectory(at: backupsDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return items.compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max()
    }

    /// Writes a backup to the Backups folder and keeps the newest `keep` files.
    @MainActor
    @discardableResult
    static func saveToFolder(context: ModelContext, keep: Int = 7) throws -> URL {
        let file = make(context: context)
        let data = try encode(file)
        let url = backupsDirectory.appendingPathComponent(fileName)
        try data.write(to: url, options: .atomic)
        let fm = FileManager.default
        let items = ((try? fm.contentsOfDirectory(at: backupsDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.pathExtension == "json" }
            .sorted { (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast) ?? .distantPast
                    > (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast) ?? .distantPast }
        for old in items.dropFirst(keep) { try? fm.removeItem(at: old) }
        return url
    }

    /// Once a day at launch, if the library isn't empty.
    @MainActor
    static func automaticIfDue(context: ModelContext) {
        guard ((try? context.fetchCount(FetchDescriptor<Book>())) ?? 0) > 0 else { return }
        if let last = lastBackup, Date().timeIntervalSince(last) < 24 * 3600 { return }
        try? saveToFolder(context: context)
    }

    // MARK: Restoring

    struct RestoreResult { var books = 0; var missingFiles = 0; var highlights = 0 }

    /// Merges a backup into the library. Books are matched by ID, then by Calibre ID or title +
    /// author (books imported again); a book not in the library is only restored if its stored
    /// files are still on this iPhone. Nothing in the library is deleted.
    @MainActor
    static func restore(_ f: File, context: ModelContext) -> RestoreResult {
        var r = RestoreResult()
        let fm = FileManager.default
        let all = (try? context.fetch(FetchDescriptor<Book>())) ?? []
        var books = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Books imported again after a reset get new IDs: find them by Calibre ID, else title + author.
        let byCalibre = Dictionary(all.filter { !$0.calibreUUID.isEmpty }.map { ($0.calibreUUID, $0) }, uniquingKeysWith: { a, _ in a })
        let index = BookMatch.Index(all)
        var claimed = Set<UUID>()

        for d in f.books {
            let b: Book
            if let existing = books[d.id] {
                b = existing
            } else if let match = (d.calibreUUID.isEmpty ? nil : byCalibre[d.calibreUUID])
                        ?? index.findAll(title: d.title, author: d.author).first(where: { !claimed.contains($0.id) }),
                      !claimed.contains(match.id), f.books.allSatisfy({ $0.id != match.id }) {
                // Same book, new copy: take the backup's reading data, keep this copy's files.
                b = match
                books[d.id] = match
                claimed.insert(match.id)
                b.lastOpened = d.lastOpened; b.progress = d.progress
                b.chapterIndex = d.chapterIndex; b.chapterOffset = d.chapterOffset; b.chapterProgress = d.chapterProgress
                b.pdfPage = d.pdfPage; b.statusRaw = d.statusRaw; b.finishedDate = d.finishedDate
                b.tags = d.tags; b.dateAdded = d.dateAdded
                b.currentChapterTitle = d.currentChapterTitle; b.chapterMinutesLeft = d.chapterMinutesLeft
                b.readingSeconds = d.readingSeconds; b.trackedProgress = d.trackedProgress ?? 0
                b.startedDate = d.startedDate
                r.books += 1
                continue
            } else {
                guard fm.fileExists(atPath: BookStorage.booksDirectory.appendingPathComponent(d.folderName).path) else {
                    r.missingFiles += 1; continue
                }
                b = Book(id: d.id, title: d.title, author: d.author, format: BookFormat(rawValue: d.formatRaw) ?? .epub, folderName: d.folderName)
                context.insert(b)
                books[d.id] = b
            }
            b.title = d.title; b.author = d.author; b.formatRaw = d.formatRaw; b.folderName = d.folderName
            b.dateAdded = d.dateAdded; b.lastOpened = d.lastOpened; b.progress = d.progress
            b.chapterIndex = d.chapterIndex; b.chapterOffset = d.chapterOffset; b.chapterProgress = d.chapterProgress
            b.pdfPage = d.pdfPage; b.statusRaw = d.statusRaw; b.finishedDate = d.finishedDate
            b.summary = d.summary; b.publisher = d.publisher; b.language = d.language; b.fileSize = d.fileSize
            b.hasCover = d.hasCover; b.metadataJSON = d.metadataJSON; b.series = d.series; b.seriesIndex = d.seriesIndex
            b.tags = d.tags; b.calibreUUID = d.calibreUUID; b.isbn = d.isbn; b.sourcePath = d.sourcePath
            b.fileName = d.fileName; b.calibreAdded = d.calibreAdded; b.currentChapterTitle = d.currentChapterTitle
            b.chapterMinutesLeft = d.chapterMinutesLeft; b.estimatedPages = d.estimatedPages; b.readingSeconds = d.readingSeconds
            b.trackedProgress = d.trackedProgress ?? 0
            b.startedDate = d.startedDate
            r.books += 1
        }

        let annotations = Set(((try? context.fetch(FetchDescriptor<Annotation>())) ?? []).map(\.id))
        for d in f.annotations where !annotations.contains(d.id) {
            guard let id = d.bookID, let book = books[id] else { continue }
            let a = Annotation(kind: AnnotationKind(rawValue: d.kindRaw) ?? .highlight)
            a.id = d.id; a.chapterIndex = d.chapterIndex; a.startOffset = d.startOffset; a.endOffset = d.endOffset
            a.progress = d.progress; a.text = d.text; a.colorRaw = d.colorRaw; a.created = d.created
            a.pdfPage = d.pdfPage; a.chapterTitle = d.chapterTitle
            context.insert(a)
            a.book = book
            r.highlights += 1
        }

        var collections = Dictionary(((try? context.fetch(FetchDescriptor<BookCollection>())) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for d in f.collections {
            let c = collections[d.id] ?? {
                let n = BookCollection(name: d.name)
                n.id = d.id
                context.insert(n)
                return n
            }()
            collections[d.id] = c
            c.name = d.name; c.created = d.created
            let have = Set(c.books.map(\.id))
            for id in d.bookIDs where !have.contains(id) { if let b = books[id] { c.books.append(b) } }
        }

        var days = Dictionary(((try? context.fetch(FetchDescriptor<ReadingDay>())) ?? []).map { ($0.day, $0) }, uniquingKeysWith: { a, _ in a })
        for d in f.days {
            if let e = days[d.day] { e.seconds = max(e.seconds, d.seconds) }
            else { let n = ReadingDay(day: d.day); n.seconds = d.seconds; context.insert(n); days[d.day] = n }
        }

        let finished = Set(((try? context.fetch(FetchDescriptor<FinishedEntry>())) ?? []).map(\.id))
        for d in f.finished where !finished.contains(d.id) {
            let e = FinishedEntry(title: d.title, author: d.author, date: d.date, source: d.source, bookID: d.bookID.flatMap { books[$0]?.id } ?? d.bookID)
            e.id = d.id
            e.pages = d.pages ?? 0
            context.insert(e)
        }

        try? context.save()
        CoverVersion.shared.value += 1
        return r
    }
}

/// For "Export Backup…".
struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
