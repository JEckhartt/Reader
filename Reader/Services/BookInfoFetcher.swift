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
        var foundInGoogle = false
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
            info.foundInGoogle = true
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
        let info = try await google(isbn: isbn, title: title, author: author)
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
        w.foundOnline = info.foundInGoogle || w.hasCover
        try? w.modelContext?.save()
    }
}
