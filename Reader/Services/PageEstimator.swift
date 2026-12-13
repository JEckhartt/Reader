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

    nonisolated static func textLength(_ html: String) -> Int {
        var s = html
        if let body = s.range(of: "<body", options: .caseInsensitive) { s = String(s[body.lowerBound...]) }
        s = s.replacingOccurrences(of: "<(script|style)[^>]*>[\\s\\S]*?</\\1>", with: " ", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "&[#a-zA-Z0-9]+;", with: "x", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespaces).count
    }

    /// Fills in the estimate for every book that doesn't have one yet.
    @MainActor
    static func fillMissing(context: ModelContext) async {
        let books = ((try? context.fetch(FetchDescriptor<Book>())) ?? []).filter { $0.estimatedPages == 0 && $0.format != .pdf }
        for book in books {
            let folder = book.folderURL
            let pages = await Task.detached(priority: .utility) { estimate(folder: folder) }.value
            if pages > 0 { book.estimatedPages = pages }
        }
        if !books.isEmpty { try? context.save() }
    }
}
