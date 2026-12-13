import Foundation
import SwiftData

/// Estimates a book's length in printed pages from its text: about 2,400 characters per
/// paperback page, the same rule Calibre's Count Pages plugin uses. Not used for PDFs.
enum PageEstimator {
    static let charsPerPage = 2400.0

    nonisolated static func estimate(folder: URL) -> Int {
        guard let manifest = try? BookProcessor.loadManifest(for: folder) else { return 0 }
        var chars = 0
        for item in manifest.spine {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(item)) else { continue }
            let html = String(decoding: data, as: UTF8.self)
            chars += textLength(html)
        }
        guard chars > 0 else { return 0 }
        return max(1, Int((Double(chars) / charsPerPage).rounded()))
    }

    /// Visible characters in an XHTML chapter: one pass, no regex. Skips tags, script and
    /// style blocks; an entity counts as one character; runs of whitespace count as one.
    nonisolated static func textLength(_ html: String) -> Int {
        let u = Array(html.utf8)
        let n = u.count
        var i = 0
        // Start at <body if there is one.
        if let b = find(u, Array("<body".utf8), from: 0, caseInsensitive: true) { i = b }
        var count = 0
        var lastSpace = true
        while i < n {
            let c = u[i]
            if c == 0x3C { // <
                if matches(u, i + 1, "script") || matches(u, i + 1, "style") {
                    let close = matches(u, i + 1, "script") ? "</script" : "</style"
                    if let e = find(u, Array(close.utf8), from: i, caseInsensitive: true) { i = e + close.utf8.count }
                    else { break }
                }
                while i < n && u[i] != 0x3E { i += 1 } // to >
                i += 1
                if !lastSpace { count += 1; lastSpace = true }
                continue
            }
            if c == 0x26 { // & entity
                var j = i + 1
                while j < n && j - i < 10 && u[j] != 0x3B && u[j] != 0x3C && u[j] != 0x20 { j += 1 }
                if j < n && u[j] == 0x3B { i = j + 1 } else { i += 1 }
                count += 1; lastSpace = false
                continue
            }
            if c == 0x20 || c == 0x0A || c == 0x0D || c == 0x09 {
                if !lastSpace { count += 1; lastSpace = true }
            } else if c & 0xC0 != 0x80 { // first byte of a character
                count += 1; lastSpace = false
            }
            i += 1
        }
        return count
    }

    private nonisolated static func matches(_ u: [UInt8], _ at: Int, _ word: String) -> Bool {
        let w = Array(word.utf8)
        guard at + w.count <= u.count else { return false }
        for k in 0..<w.count where u[at + k] | 0x20 != w[k] { return false }
        return true
    }

    private nonisolated static func find(_ u: [UInt8], _ w: [UInt8], from: Int, caseInsensitive: Bool) -> Int? {
        guard w.count <= u.count, from <= u.count - w.count else { return nil }
        var i = from
        let last = u.count - w.count
        while i <= last {
            var ok = true
            for k in 0..<w.count {
                let a = caseInsensitive ? u[i + k] | 0x20 : u[i + k]
                let b = caseInsensitive ? w[k] | 0x20 : w[k]
                if a != b { ok = false; break }
            }
            if ok { return i }
            i += 1
        }
        return nil
    }

    /// Fills in the estimate for every book that doesn't have one yet, 20 books at a time:
    /// counted off the main thread at low priority, saved after each batch so nothing is
    /// lost if the app closes. Books that can't be counted get -1 and aren't tried again.
    @MainActor
    static func fillMissing(context: ModelContext) async {
        let books = ((try? context.fetch(FetchDescriptor<Book>())) ?? []).filter { $0.estimatedPages == 0 && $0.format != .pdf }
        var start = 0
        while start < books.count {
            let batch = Array(books[start..<min(start + 20, books.count)])
            start += batch.count
            let folders = batch.map(\.folderURL)
            let counts = await Task.detached(priority: .background) { folders.map { estimate(folder: $0) } }.value
            for (book, pages) in zip(batch, counts) where book.modelContext != nil {
                book.estimatedPages = pages > 0 ? pages : -1
            }
            try? context.save()
        }
    }
}
