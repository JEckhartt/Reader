import Foundation

/// Everything from a Calibre metadata.opf that doesn't have its own column on Book.
struct BookMetadata: Codable, Sendable, Equatable {
    struct Field: Codable, Sendable, Equatable, Hashable {
        var label: String
        var value: String
    }

    var authors: [String] = []
    var authorSort = ""
    var titleSort = ""
    var series = ""
    var seriesIndex = ""
    var rating: Double?          // 0–5 stars
    var published: Date?
    var tags: [String] = []
    var identifiers: [Field] = []
    var contributors: [Field] = []
    var rights = ""
    var calibreAdded: Date?
    var custom: [Field] = []
    var other: [Field] = []

    var isEmpty: Bool { self == BookMetadata() }
}

enum OPFMetadata {
    struct Result {
        var title: String?
        var author: String?
        var summary: String?
        var publisher: String?
        var language: String?
        var metadata = BookMetadata()
        /// Kobo Utilities "% Read" column, 0–100.
        var percentRead: Double?
        /// Kobo Utilities "Last Read" column.
        var lastRead: Date?
        /// Kobo Utilities "Reading Location", e.g. "OEBPS/ch05.xhtml#kobo.12.1".
        var koboLocation: String?
    }

    static func parse(_ data: Data) -> Result? {
        let root = XMLTreeBuilder.parseLenient(data)
        guard let meta = root.first("metadata") else { return nil }
        var r = Result()
        var m = BookMetadata()
        let handledMeta: Set<String> = ["cover"]

        // Dublin Core
        let titles = meta.children(named: "title").map(\.cleanText).filter { !$0.isEmpty }
        r.title = titles.first
        for extra in titles.dropFirst() { m.other.append(.init(label: "Title", value: extra)) }

        for c in meta.children(named: "creator") {
            let name = c.cleanText
            guard !name.isEmpty else { continue }
            let role = c.attr("role") ?? "aut"
            if role == "aut" {
                m.authors.append(name)
                if m.authorSort.isEmpty, let fa = c.attr("file-as"), !fa.isEmpty { m.authorSort = fa }
            } else {
                m.contributors.append(.init(label: roleName(role), value: name))
            }
        }
        for c in meta.children(named: "contributor") {
            let name = c.cleanText
            guard !name.isEmpty else { continue }
            let role = c.attr("role") ?? "ctb"
            // Calibre stamps itself as book producer on every book.
            if role == "bkp" && name.lowercased().hasPrefix("calibre") { continue }
            m.contributors.append(.init(label: roleName(role), value: name))
        }
        if !m.authors.isEmpty { r.author = m.authors.prefix(3).joined(separator: " & ") }

        if let d = meta.first("description")?.allText, !d.trimmed.isEmpty { r.summary = plain(d) }
        r.publisher = meta.children(named: "publisher").first?.cleanText
        let langs = meta.children(named: "language").map(\.cleanText).filter { !$0.isEmpty }
        r.language = langs.joined(separator: ", ")
        m.tags = meta.children(named: "subject").map(\.cleanText).filter { !$0.isEmpty }
        m.rights = meta.children(named: "rights").map(\.cleanText).joined(separator: "\n")

        for d in meta.children(named: "date") {
            let event = (d.attr("event") ?? "").lowercased()
            guard let date = parseDate(d.cleanText) else { continue }
            if event.isEmpty || event == "publication" || event == "original-publication" {
                if m.published == nil { m.published = date; continue }
            }
            m.other.append(.init(label: event.isEmpty ? "Date" : event.capitalized + " date",
                                 value: date.formatted(date: .abbreviated, time: .omitted)))
        }

        for i in meta.children(named: "identifier") {
            let value = i.cleanText
            guard !value.isEmpty else { continue }
            var scheme = i.attr("scheme") ?? ""
            var v = value
            if scheme.isEmpty, let colon = value.firstIndex(of: ":"), !value.hasPrefix("http") {
                scheme = String(value[..<colon]); v = String(value[value.index(after: colon)...])
            }
            m.identifiers.append(.init(label: identifierName(scheme), value: v))
        }

        let dcHandled: Set<String> = ["title", "creator", "contributor", "description", "publisher", "language",
                                      "subject", "rights", "date", "identifier", "meta"]
        for el in meta.elementChildren where !dcHandled.contains(el.name) {
            let v = el.cleanText
            if !v.isEmpty { m.other.append(.init(label: el.name.capitalized, value: v)) }
        }

        // <meta name="…" content="…"> (OPF 2) and <meta property="…">value</meta> (OPF 3)
        var seriesIndexOPF3 = ""
        for el in meta.children(named: "meta") {
            let name = el.attr("name") ?? el.attr("property") ?? ""
            let content = el.attr("content") ?? el.cleanText
            guard !name.isEmpty, !handledMeta.contains(name) else { continue }
            switch name {
            case "calibre:series", "belongs-to-collection":
                if m.series.isEmpty { m.series = content }
            case "calibre:series_index":
                m.seriesIndex = trimNumber(content)
            case "group-position":
                seriesIndexOPF3 = trimNumber(content)
            case "calibre:rating":
                if let v = Double(content), v > 0 { m.rating = v / 2 }
            case "calibre:title_sort":
                m.titleSort = content
            case "calibre:timestamp":
                m.calibreAdded = parseDate(content)
            case "calibre:author_link_map", "calibre:link_maps", "calibre:user_categories":
                let s = content.trimmed
                if !s.isEmpty, s != "{}", s != "[]" { m.other.append(.init(label: prettyMetaName(name), value: s)) }
            default:
                if name.hasPrefix("calibre:user_metadata:") {
                    let key = String(name.dropFirst("calibre:user_metadata:".count)).lowercased()
                    if key.contains("percent_read"), let n = rawValue(content) as? NSNumber { r.percentRead = n.doubleValue }
                    if key.contains("last_read"), let raw = rawValue(content), let d = dateValue(raw) { r.lastRead = d }
                    if key.contains("reading_location"), let loc = rawValue(content) as? String, !loc.trimmed.isEmpty { r.koboLocation = loc.trimmed }
                    if let f = customColumn(content, key: String(name.dropFirst("calibre:user_metadata:".count))) {
                        m.custom.append(f)
                    }
                } else if name == "calibre:user_metadata" {
                    m.custom.append(contentsOf: customColumns(content))
                } else if !content.trimmed.isEmpty {
                    m.other.append(.init(label: prettyMetaName(name), value: content))
                }
            }
        }
        if m.seriesIndex.isEmpty { m.seriesIndex = seriesIndexOPF3 }
        if m.series.isEmpty { m.seriesIndex = "" }

        r.metadata = m
        return r
    }

    // MARK: Calibre custom columns

    private static func customColumns(_ json: String) -> [BookMetadata.Field] {
        guard let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return dict.keys.sorted().compactMap { key in
            guard let col = dict[key] as? [String: Any] else { return nil }
            return customField(col, key: key)
        }
    }

    private static func rawValue(_ json: String) -> Any? {
        guard let data = json.data(using: .utf8),
              let col = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let v = col["#value#"], !(v is NSNull) else { return nil }
        return v
    }

    /// "eng" / "en" / "en-US" → "English" / "English (United States)".
    static func languageName(_ code: String) -> String {
        let english = Locale(identifier: "en")
        let parts = code.split(separator: ",").map { String($0).trimmed }.filter { !$0.isEmpty }
        return parts.map { raw -> String in
            let pieces = raw.replacingOccurrences(of: "_", with: "-").split(separator: "-").map(String.init)
            guard var lang = pieces.first?.lowercased() else { return raw }
            lang = iso639_2[lang] ?? lang
            let id = ([lang] + pieces.dropFirst()).joined(separator: "-")
            if let name = english.localizedString(forIdentifier: id), name.lowercased() != id.lowercased() { return name }
            if let name = english.localizedString(forLanguageCode: lang), name.lowercased() != lang { return name }
            return raw
        }.joined(separator: ", ")
    }

    private static let iso639_2: [String: String] = [
        "eng": "en", "dut": "nl", "nld": "nl", "ger": "de", "deu": "de", "fre": "fr", "fra": "fr",
        "spa": "es", "ita": "it", "por": "pt", "swe": "sv", "nor": "no", "nob": "nb", "nno": "nn",
        "dan": "da", "fin": "fi", "pol": "pl", "rus": "ru", "jpn": "ja", "chi": "zh", "zho": "zh",
        "kor": "ko", "ara": "ar", "tur": "tr", "gre": "el", "ell": "el", "cze": "cs", "ces": "cs",
        "hun": "hu", "rum": "ro", "ron": "ro", "ukr": "uk", "heb": "he", "hin": "hi", "ind": "id",
        "ice": "is", "isl": "is", "gle": "ga", "wel": "cy", "cym": "cy", "lat": "la", "afr": "af",
        "cat": "ca", "slo": "sk", "slk": "sk", "slv": "sl", "hrv": "hr", "srp": "sr", "bul": "bg",
        "est": "et", "lav": "lv", "lit": "lt", "vie": "vi", "tha": "th", "fry": "fy", "epo": "eo",
    ]

    private static func customColumn(_ json: String, key: String) -> BookMetadata.Field? {
        guard let data = json.data(using: .utf8),
              let col = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return customField(col, key: key)
    }

    private static func customField(_ col: [String: Any], key: String) -> BookMetadata.Field? {
        let label = (col["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? key.replacingOccurrences(of: "#", with: "")
        let datatype = col["datatype"] as? String ?? ""
        guard let raw = col["#value#"], !(raw is NSNull) else { return nil }
        var value: String
        switch datatype {
        case "bool":
            value = ((raw as? Bool) ?? ((raw as? NSNumber)?.boolValue ?? false)) ? "Yes" : "No"
        case "rating":
            guard let n = (raw as? NSNumber)?.doubleValue, n > 0 else { return nil }
            value = stars(n / 2)
        case "datetime":
            guard let d = dateValue(raw) else { return nil }
            value = d.formatted(date: .abbreviated, time: .omitted)
        case "comments":
            value = plain(stringify(raw))
        case "series":
            value = stringify(raw)
            if let idx = col["#extra#"], !(idx is NSNull) { value += " #\(trimNumber(stringify(idx)))" }
        default:
            value = stringify(raw)
        }
        value = value.trimmed
        return value.isEmpty ? nil : .init(label: label, value: value)
    }

    private static func dateValue(_ raw: Any) -> Date? {
        if let s = raw as? String { return parseDate(s) }
        if let d = raw as? [String: Any], let s = d["__value__"] as? String { return parseDate(s) }
        return nil
    }

    private static func stringify(_ raw: Any) -> String {
        switch raw {
        case let s as String: return s
        case let a as [Any]: return a.map(stringify).filter { !$0.isEmpty }.joined(separator: ", ")
        case let d as [String: Any]:
            if let v = d["__value__"] { return stringify(v) }
            return d.keys.sorted().map { "\($0): \(stringify(d[$0]!))" }.joined(separator: ", ")
        case let n as NSNumber: return trimNumber(n.stringValue)
        case is NSNull: return ""
        default: return "\(raw)"
        }
    }

    // MARK: Helpers

    static func stars(_ value: Double) -> String {
        let full = Int(value)
        let half = value - Double(full) >= 0.5
        return String(repeating: "★", count: full) + (half ? "½" : "")
    }

    private static func trimNumber(_ s: String) -> String {
        guard let d = Double(s.trimmed) else { return s.trimmed }
        return d == d.rounded() ? String(Int(d)) : String(d)
    }

    static func parseDate(_ s: String) -> Date? {
        let str = s.trimmed
        guard !str.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        for opts: ISO8601DateFormatter.Options in [[.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime], [.withFullDate]] {
            iso.formatOptions = opts
            if let d = iso.date(from: str) { return valid(d) }
        }
        // Python-style microseconds: 2023-05-01T12:34:56.123456+00:00
        let trimmed = str.replacingOccurrences(of: "\\.\\d+", with: "", options: .regularExpression)
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: trimmed) { return valid(d) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for fmt in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd", "yyyy-MM", "yyyy"] {
            f.dateFormat = fmt
            if let d = f.date(from: str) { return valid(d) }
        }
        return nil
    }

    /// Calibre writes year 101 for "unknown".
    private static func valid(_ d: Date) -> Date? {
        Calendar(identifier: .gregorian).component(.year, from: d) < 1000 ? nil : d
    }

    private static func roleName(_ role: String) -> String {
        let names = ["aut": "Author", "edt": "Editor", "trl": "Translator", "ill": "Illustrator",
                     "bkp": "Book producer", "nrt": "Narrator", "aui": "Introduction", "aft": "Afterword",
                     "ctb": "Contributor", "pbl": "Publisher", "art": "Artist", "cov": "Cover designer",
                     "ann": "Annotator", "com": "Compiler", "dsr": "Designer", "red": "Redactor"]
        return names[role.lowercased()] ?? role
    }

    private static func identifierName(_ scheme: String) -> String {
        let names = ["isbn": "ISBN", "calibre": "Calibre ID", "uuid": "UUID", "amazon": "Amazon",
                     "goodreads": "Goodreads", "google": "Google Books", "mobi-asin": "ASIN", "asin": "ASIN",
                     "doi": "DOI", "issn": "ISSN", "barnesnoble": "Barnes & Noble", "kobo": "Kobo",
                     "openlibrary": "Open Library", "url": "URL", "uri": "URI"]
        let key = scheme.lowercased()
        if key.isEmpty { return "Identifier" }
        return names[key] ?? (key.hasPrefix("amazon_") ? "Amazon (\(key.dropFirst(7)))" : scheme)
    }

    private static func prettyMetaName(_ name: String) -> String {
        var n = name
        if let c = n.lastIndex(of: ":") { n = String(n[n.index(after: c)...]) }
        n = n.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        return n.prefix(1).uppercased() + n.dropFirst()
    }

    /// Calibre stores descriptions and comment columns as HTML.
    static func plain(_ html: String) -> String {
        var s = html.replacingOccurrences(of: "<(br|/p|/div|/li|/h[1-6])[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (k, v) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&amp;", "&")] {
            s = s.replacingOccurrences(of: k, with: v)
        }
        s = s.replacingOccurrences(of: "[ \t]+", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\s*\n\\s*(\n\\s*)+", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
