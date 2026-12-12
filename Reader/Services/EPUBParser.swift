import Foundation

struct EPUBPackageInfo {
    var title = ""
    var author = ""
    var summary = ""
    var publisher = ""
    var language = ""
    var spine: [URL] = []
    var toc: [(title: String, level: Int, url: URL, fragment: String?)] = []
    var coverURL: URL?
}

struct ReaderError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum EPUBParser {
    static func resolve(_ href: String, base: URL) -> (url: URL, fragment: String?)? {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let rawPath = parts.isEmpty ? "" : String(parts[0])
        let fragment = parts.count > 1 ? String(parts[1]) : nil
        let path = rawPath.removingPercentEncoding ?? rawPath
        guard !path.isEmpty, !path.contains("://") else { return nil }
        let url = base.appendingPathComponent(path).standardizedFileURL
        return (url, fragment?.removingPercentEncoding ?? fragment)
    }

    static func findOPF(root: URL) -> URL? {
        let container = root.appendingPathComponent("META-INF/container.xml")
        if let data = try? Data(contentsOf: container) {
            let tree = XMLTreeBuilder.parse(data)
            if let path = tree.first("rootfile")?.attr("full-path"),
               let r = resolve(path, base: root), FileManager.default.fileExists(atPath: r.url.path) {
                return r.url
            }
        }
        if let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) {
            for case let f as URL in e where f.pathExtension.lowercased() == "opf" { return f }
        }
        return nil
    }

    static func parse(root: URL) throws -> EPUBPackageInfo {
        // DRM detection
        let fm = FileManager.default
        if fm.fileExists(atPath: root.appendingPathComponent("META-INF/rights.xml").path) {
            throw ReaderError("This book is DRM-protected and can't be opened.")
        }
        if let enc = try? String(contentsOf: root.appendingPathComponent("META-INF/encryption.xml"), encoding: .utf8) {
            let lower = enc.lowercased()
            if lower.contains(".xhtml") || lower.contains(".html") {
                throw ReaderError("This book is DRM-protected and can't be opened.")
            }
        }

        guard let opfURL = findOPF(root: root), let opfData = try? Data(contentsOf: opfURL) else {
            throw ReaderError("This doesn't look like a valid EPUB (no package file).")
        }
        let opf = XMLTreeBuilder.parse(opfData)
        let base = opfURL.deletingLastPathComponent()
        var info = EPUBPackageInfo()

        if let meta = opf.first("metadata") {
            info.title = meta.first("title")?.cleanText ?? ""
            let creators = meta.all("creator").map { $0.cleanText }.filter { !$0.isEmpty }
            info.author = creators.prefix(3).joined(separator: ", ")
            let desc = meta.first("description")?.allText ?? ""
            info.summary = desc.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            info.publisher = meta.first("publisher")?.cleanText ?? ""
            info.language = meta.first("language")?.cleanText ?? ""
        }

        struct Item { let id: String; let href: String; let mediaType: String; let properties: String }
        var items: [String: Item] = [:]
        var orderedItems: [Item] = []
        for node in (opf.first("manifest")?.all("item") ?? []) {
            guard let id = node.attr("id"), let href = node.attr("href") else { continue }
            let item = Item(id: id, href: href, mediaType: (node.attr("media-type") ?? "").lowercased(), properties: (node.attr("properties") ?? "").lowercased())
            items[id] = item
            orderedItems.append(item)
        }

        let spineNode = opf.first("spine")
        let htmlTypes = ["application/xhtml+xml", "text/html", "application/xml", "text/xml", ""]
        for ref in (spineNode?.all("itemref") ?? []) {
            guard let idref = ref.attr("idref"), let item = items[idref] else { continue }
            guard htmlTypes.contains(item.mediaType) || item.href.lowercased().hasSuffix("html") else { continue }
            if let r = resolve(item.href, base: base), fm.fileExists(atPath: r.url.path) {
                info.spine.append(r.url)
            }
        }
        guard !info.spine.isEmpty else { throw ReaderError("This EPUB has no readable chapters.") }

        // Cover
        var coverItem = orderedItems.first { $0.properties.contains("cover-image") }
        if coverItem == nil {
            for m in (opf.first("metadata")?.all("meta") ?? []) where m.attr("name")?.lowercased() == "cover" {
                if let cid = m.attr("content"), let it = items[cid] { coverItem = it }
            }
        }
        if coverItem == nil {
            coverItem = orderedItems.first { $0.id.lowercased().contains("cover") && $0.mediaType.hasPrefix("image/") }
        }
        if let c = coverItem, c.mediaType.hasPrefix("image/") || ["jpg", "jpeg", "png", "gif", "webp"].contains((c.href as NSString).pathExtension.lowercased()) {
            info.coverURL = resolve(c.href, base: base)?.url
        }

        // Table of contents
        let ncxItem = (spineNode?.attr("toc")).flatMap { items[$0] } ?? orderedItems.first { $0.mediaType == "application/x-dtbncx+xml" }
        if let ncx = ncxItem, let r = resolve(ncx.href, base: base), let data = try? Data(contentsOf: r.url) {
            info.toc = parseNCX(XMLTreeBuilder.parseLenient(data), base: r.url.deletingLastPathComponent())
        }
        if info.toc.isEmpty, let nav = orderedItems.first(where: { $0.properties.split(separator: " ").contains("nav") }),
           let r = resolve(nav.href, base: base), let data = try? Data(contentsOf: r.url) {
            info.toc = parseNav(XMLTreeBuilder.parseLenient(data), base: r.url.deletingLastPathComponent())
        }
        return info
    }

    private static func parseNCX(_ tree: XNode, base: URL) -> [(title: String, level: Int, url: URL, fragment: String?)] {
        var out: [(title: String, level: Int, url: URL, fragment: String?)] = []
        func walk(_ node: XNode, level: Int) {
            for np in node.children(named: "navpoint") {
                let label = np.child(named: "navlabel")?.first("text")?.cleanText ?? ""
                if let src = np.child(named: "content")?.attr("src"), let r = resolve(src, base: base), !label.isEmpty {
                    out.append((label, level, r.url, r.fragment))
                }
                walk(np, level: level + 1)
            }
        }
        if let map = tree.first("navmap") { walk(map, level: 0) }
        return out
    }

    private static func parseNav(_ tree: XNode, base: URL) -> [(title: String, level: Int, url: URL, fragment: String?)] {
        var out: [(title: String, level: Int, url: URL, fragment: String?)] = []
        let navs = tree.all("nav")
        guard let nav = navs.first(where: { ($0.attr("epub:type") ?? $0.attr("type") ?? "").contains("toc") }) ?? navs.first,
              let ol = nav.first("ol") else { return out }
        func walk(_ list: XNode, level: Int) {
            for li in list.children(named: "li") {
                let a = li.child(named: "a") ?? li.child(named: "span")
                let label = a?.cleanText ?? ""
                if let href = a?.attr("href"), let r = resolve(href, base: base), !label.isEmpty {
                    out.append((label, level, r.url, r.fragment))
                }
                if let sub = li.child(named: "ol") { walk(sub, level: level + 1) }
            }
        }
        walk(ol, level: 0)
        return out
    }
}
