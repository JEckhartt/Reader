import Foundation
import SwiftData
import UIKit

/// Looks up details for a Want to Read book: description etc. from Google Books,
/// cover from Open Library (Google's thumbnail as fallback). Only runs when the book is opened.
enum BookInfoFetcher {
    struct Info: Sendable {
        var summary = ""
        var categories: [String] = []
        var publisher = ""
        var published = ""
        var language = ""
        var pages = 0
        var rating: Double = 0
        var ratingsCount = 0
        var googleThumbnail: URL?
        var sources: [String] = []
    }

    static var coversDirectory: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WantCovers", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func coverURL(for id: UUID) -> URL {
        coversDirectory.appendingPathComponent(id.uuidString + ".jpg")
    }

    private static func get(_ url: URL) async throws -> (Data, Int) {
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("Reader/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        return (data, (resp as? HTTPURLResponse)?.statusCode ?? 0)
    }

    static func google(isbn: String, title: String, author: String) async throws -> Info {
        var queries: [String] = []
        if !isbn.isEmpty { queries.append("isbn:\(isbn)") }
        var t = "intitle:\(title)"
        if !author.isEmpty { t += " inauthor:\(author)" }
        queries.append(t)
        for q in queries {
            var c = URLComponents(string: "https://www.googleapis.com/books/v1/volumes")!
            c.queryItems = [URLQueryItem(name: "q", value: q), URLQueryItem(name: "maxResults", value: "1")]
            guard let url = c.url else { continue }
            let (data, status) = try await get(url)
            guard status == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let items = json["items"] as? [[String: Any]],
                  let v = items.first?["volumeInfo"] as? [String: Any] else { continue }
            var info = Info()
            info.sources = ["Google Books"]
            info.summary = OPFMetadata.plain(v["description"] as? String ?? "")
            info.categories = v["categories"] as? [String] ?? []
            info.publisher = v["publisher"] as? String ?? ""
            info.published = v["publishedDate"] as? String ?? ""
            info.language = v["language"] as? String ?? ""
            info.pages = v["pageCount"] as? Int ?? 0
            info.rating = (v["averageRating"] as? NSNumber)?.doubleValue ?? 0
            info.ratingsCount = v["ratingsCount"] as? Int ?? 0
            if let links = v["imageLinks"] as? [String: Any],
               let s = (links["thumbnail"] as? String) ?? (links["smallThumbnail"] as? String) {
                info.googleThumbnail = URL(string: s.replacingOccurrences(of: "http://", with: "https://"))
            }
            return info
        }
        return Info()
    }

    private static func json(_ url: URL) async -> [String: Any]? {
        guard let (data, status) = try? await get(url), status == 200 else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Open Library: the edition by ISBN (else a title/author search), then its work for description and subjects.
    static func openLibrary(isbn: String, title: String, author: String) async -> Info? {
        var info = Info()
        var workKey: String?
        if !isbn.isEmpty, let url = URL(string: "https://openlibrary.org/isbn/\(isbn).json"), let ed = await json(url) {
            workKey = (ed["works"] as? [[String: Any]])?.first?["key"] as? String
            info.pages = ed["number_of_pages"] as? Int ?? 0
            info.publisher = (ed["publishers"] as? [String])?.first ?? ""
            info.published = ed["publish_date"] as? String ?? ""
            if let lang = (ed["languages"] as? [[String: Any]])?.first?["key"] as? String {
                info.language = String(lang.split(separator: "/").last ?? "")
            }
        }
        if workKey == nil {
            var c = URLComponents(string: "https://openlibrary.org/search.json")!
            c.queryItems = [URLQueryItem(name: "title", value: title), URLQueryItem(name: "limit", value: "1"),
                            URLQueryItem(name: "fields", value: "key,first_publish_year,number_of_pages_median,publisher,language")]
            if !author.isEmpty { c.queryItems?.append(URLQueryItem(name: "author", value: author)) }
            if let url = c.url, let res = await json(url), let doc = (res["docs"] as? [[String: Any]])?.first {
                workKey = doc["key"] as? String
                if info.pages == 0 { info.pages = doc["number_of_pages_median"] as? Int ?? 0 }
                if info.publisher.isEmpty { info.publisher = (doc["publisher"] as? [String])?.first ?? "" }
                if info.language.isEmpty { info.language = (doc["language"] as? [String])?.first ?? "" }
            }
        }
        guard let workKey, let url = URL(string: "https://openlibrary.org\(workKey).json"), let work = await json(url) else {
            return info.pages > 0 || !info.publisher.isEmpty ? info : nil
        }
        let desc: String
        if let d = work["description"] as? String { desc = d }
        else if let d = work["description"] as? [String: Any], let v = d["value"] as? String { desc = v }
        else { desc = "" }
        info.summary = cleanOpenLibraryText(desc)
        let subjects = (work["subjects"] as? [String]) ?? []
        info.categories = Array(subjects.filter { !$0.contains("(") && !$0.contains(",") && $0.count <= 30 }.prefix(6))
        if let r = URL(string: "https://openlibrary.org\(workKey)/ratings.json"), let rj = await json(r),
           let summary = rj["summary"] as? [String: Any] {
            info.rating = (summary["average"] as? NSNumber)?.doubleValue ?? 0
            info.ratingsCount = summary["count"] as? Int ?? 0
        }
        info.sources = ["Open Library"]
        return info
    }

    /// Drops Open Library's "----------" source notes and turns [text](url) links into text.
    static func cleanOpenLibraryText(_ s: String) -> String {
        var t = s
        if let r = t.range(of: "\n-{3,}", options: .regularExpression) { t = String(t[..<r.lowerBound]) }
        t = t.replacingOccurrences(of: "\\[([^\\]]+)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\[([^\\]]+)\\]\\[\\d+\\]", with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: "\r", with: "")
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Open Library cover by ISBN; nil when it has none.
    static func openLibraryCover(isbn: String) async -> Data? {
        guard !isbn.isEmpty, let url = URL(string: "https://covers.openlibrary.org/b/isbn/\(isbn)-L.jpg?default=false"),
              let (data, status) = try? await get(url), status == 200, UIImage(data: data) != nil else { return nil }
        return data
    }

    /// Fetches and stores everything for one entry.
    @MainActor
    static func fetch(_ w: WantToRead) async throws {
        let isbn = w.isbn, title = w.title, author = w.author, id = w.id
        var info = await openLibrary(isbn: isbn, title: title, author: author) ?? Info()
        // Google Books fills what Open Library lacks. Without an API key its shared quota is often used up: ignore failures.
        if info.summary.isEmpty || info.pages == 0 || info.categories.isEmpty,
           let g = try? await google(isbn: isbn, title: title, author: author), !g.sources.isEmpty {
            var used = false
            if info.summary.isEmpty && !g.summary.isEmpty { info.summary = g.summary; used = true }
            if info.categories.isEmpty && !g.categories.isEmpty { info.categories = g.categories; used = true }
            if info.pages == 0 && g.pages > 0 { info.pages = g.pages; used = true }
            if info.publisher.isEmpty { info.publisher = g.publisher }
            if info.published.isEmpty { info.published = g.published }
            if info.language.isEmpty { info.language = g.language }
            if info.rating == 0 && g.rating > 0 { info.rating = g.rating; info.ratingsCount = g.ratingsCount; used = true }
            info.googleThumbnail = g.googleThumbnail
            if used { info.sources.append("Google Books") }
        }
        if info.sources.isEmpty && !info.publisher.isEmpty { info.sources = ["Open Library"] }
        var cover = await openLibraryCover(isbn: isbn)
        if cover == nil, let thumb = info.googleThumbnail, let (data, status) = try? await get(thumb), status == 200 {
            cover = data
        }
        if let cover, let img = UIImage(data: cover) {
            w.hasCover = BookStorage.saveCover(img, to: coverURL(for: id))
            CoverCache.shared.remove(coverURL(for: id))
        }
        w.summary = info.summary
        w.categories = info.categories
        w.publisher = info.publisher
        w.published = info.published
        w.language = info.language
        if w.pages == 0 { w.pages = info.pages }
        w.rating = info.rating
        w.ratingsCount = info.ratingsCount
        w.fetched = Date()
        w.sources = info.sources.joined(separator: " and ")
        w.foundOnline = !info.sources.isEmpty || w.hasCover
        try? w.modelContext?.save()
    }
}
