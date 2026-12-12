import Foundation
import UIKit

// Kindle MOBI / AZW / AZW3 (KF8) reader.
// Written against the public format documentation (MobileRead wiki) with calibre and
// KindleUnpack as reference. Unpacks a DRM-free Kindle book into HTML chapters
// plus images, the same layout the reader uses for EPUB.

private extension Array where Element == UInt8 {
    func u8(_ o: Int) -> Int { (o >= 0 && o < count) ? Int(self[o]) : 0 }
    func u16(_ o: Int) -> Int { (o >= 0 && o + 2 <= count) ? (Int(self[o]) << 8 | Int(self[o + 1])) : 0 }
    func u32(_ o: Int) -> Int {
        guard o >= 0, o + 4 <= count else { return 0 }
        return Int(self[o]) << 24 | Int(self[o + 1]) << 16 | Int(self[o + 2]) << 8 | Int(self[o + 3])
    }
    func u64(_ o: Int) -> UInt64 {
        guard o >= 0, o + 8 <= count else { return 0 }
        var v: UInt64 = 0
        for i in 0..<8 { v = (v << 8) | UInt64(self[o + i]) }
        return v
    }
    func ascii(_ o: Int, _ n: Int) -> String {
        guard o >= 0, n > 0, o + n <= count else { return "" }
        return String(decoding: self[o..<(o + n)], as: UTF8.self)
    }
    func slice(_ s: Int, _ e: Int) -> [UInt8] {
        let a = Swift.max(0, Swift.min(s, count)), b = Swift.max(a, Swift.min(e, count))
        return Array(self[a..<b])
    }
}

private func varint(_ d: [UInt8], _ offset: Int) -> (consumed: Int, value: Int) {
    var value = 0, consumed = 0
    while offset + consumed < d.count {
        let v = Int(d[offset + consumed])
        consumed += 1
        value = (value << 7) | (v & 0x7F)
        if v & 0x80 != 0 { break }
    }
    return (consumed, value)
}

private final class HuffDecoder {
    private var dict1: [(Int, Bool, UInt64)] = []
    private var mincode: [UInt64] = [0]
    private var maxcode: [UInt64] = [(1 << 32) - 1]
    private var dictionary: [([UInt8], Bool)?] = []

    init(records: [[UInt8]]) throws {
        guard let h = records.first, h.ascii(0, 4) == "HUFF" else { throw ReaderError("Unsupported Kindle compression.") }
        let off1 = h.u32(8), off2 = h.u32(12)
        for i in 0..<256 {
            let v = UInt64(h.u32(off1 + i * 4))
            let codelen = Int(v & 0x1F)
            let term = v & 0x80 != 0
            let maxc = ((v >> 8) + 1) << UInt64(32 - codelen) &- 1
            dict1.append((codelen, term, maxc))
        }
        for k in 1...32 {
            let mn = UInt64(h.u32(off2 + (2 * (k - 1)) * 4))
            let mx = UInt64(h.u32(off2 + (2 * (k - 1) + 1) * 4))
            mincode.append(mn << UInt64(32 - k))
            maxcode.append(((mx + 1) << UInt64(32 - k)) &- 1)
        }
        for r in records.dropFirst() where r.ascii(0, 4) == "CDIC" {
            let phrases = r.u32(8), bits = r.u32(12)
            let n = Swift.min(1 << Swift.min(bits, 30), phrases - dictionary.count)
            guard n > 0 else { continue }
            for j in 0..<n {
                let off = r.u16(16 + j * 2)
                let blen = r.u16(16 + off)
                let start = 18 + off
                dictionary.append((r.slice(start, start + (blen & 0x7FFF)), blen & 0x8000 != 0))
            }
        }
    }

    func unpack(_ input: [UInt8], depth: Int = 0) -> [UInt8] {
        let data = input + [UInt8](repeating: 0, count: 8)
        var bitsLeft = input.count * 8
        var pos = 0
        var x = data.u64(pos)
        var n = 32
        var out: [UInt8] = []
        while true {
            if n <= 0 {
                pos += 4
                x = data.u64(pos)
                n += 32
            }
            let code = (x >> UInt64(n)) & 0xFFFF_FFFF
            var (codelen, term, maxc) = dict1[Int(code >> 24)]
            if !term {
                while codelen < 32 && code < mincode[codelen] { codelen += 1 }
                maxc = maxcode[codelen]
            }
            n -= codelen
            bitsLeft -= codelen
            if bitsLeft < 0 || codelen == 0 { break }
            let r = Int((maxc &- code) >> UInt64(32 - codelen))
            guard r >= 0, r < dictionary.count, let entry = dictionary[r] else { break }
            if entry.1 {
                out += entry.0
            } else {
                dictionary[r] = nil
                let s = depth < 32 ? unpack(entry.0, depth: depth + 1) : entry.0
                dictionary[r] = (s, true)
                out += s
            }
        }
        return out
    }
}

private struct MobiHeader {
    let rec0: [UInt8]
    var compression: Int { rec0.u16(0) }
    var textLength: Int { rec0.u32(4) }
    var textRecordCount: Int { rec0.u16(8) }
    var encryption: Int { rec0.u16(12) }
    var isMobi: Bool { rec0.ascii(16, 4) == "MOBI" }
    var headerLength: Int { rec0.u32(20) }
    var encoding: Int { rec0.u32(28) }
    var version: Int { rec0.u32(36) }
    var fullNameOffset: Int { rec0.u32(0x54) }
    var fullNameLength: Int { rec0.u32(0x58) }
    var firstImage: Int { rec0.u32(0x6C) }
    var huffOffset: Int { rec0.u32(0x70) }
    var huffCount: Int { rec0.u32(0x74) }
    var exthFlags: Int { rec0.u32(0x80) }
    var extraFlags: Int { headerLength >= 0xE4 ? rec0.u16(0xF2) : 0 }
    var fdst: Int { headerLength >= 0xE4 ? rec0.u32(0xC0) : 0xFFFF_FFFF }
    var ncx: Int { headerLength >= 0xE4 ? rec0.u32(0xF4) : 0xFFFF_FFFF }
    var fragIndex: Int { headerLength >= 0xE8 ? rec0.u32(0xF8) : 0xFFFF_FFFF }
    var skelIndex: Int { headerLength >= 0xEC ? rec0.u32(0xFC) : 0xFFFF_FFFF }

    var exth: [Int: [[UInt8]]] {
        var out: [Int: [[UInt8]]] = [:]
        guard exthFlags & 0x40 != 0 else { return out }
        let start = 16 + headerLength
        guard rec0.ascii(start, 4) == "EXTH" else { return out }
        let count = rec0.u32(start + 8)
        var p = start + 12
        for _ in 0..<count {
            let t = rec0.u32(p), l = rec0.u32(p + 4)
            guard l >= 8, p + l <= rec0.count else { break }
            out[t, default: []].append(rec0.slice(p + 8, p + l))
            p += l
        }
        return out
    }

    func string(_ b: [UInt8]) -> String {
        if encoding == 65001 { return String(decoding: b, as: UTF8.self) }
        return String(data: Data(b), encoding: .windowsCP1252) ?? String(decoding: b, as: UTF8.self)
    }
}

private struct IndexEntry {
    let name: String
    let tags: [Int: [Int]]
}

private struct ConvertedPart {
    var fileName: String
    var html: String
}

enum MobiConverter {
    static func isPalmDB(_ head: [UInt8]) -> Bool {
        let t = head.ascii(60, 8)
        return t == "BOOKMOBI" || t == "TEXtREAd"
    }

    static func convert(file: URL, into folder: URL, name: String) throws -> ProcessedBook {
        let bytes = [UInt8](try Data(contentsOf: file))
        guard bytes.count > 78, isPalmDB(bytes) else {
            if bytes.ascii(0, 4) == "CONT" || bytes.ascii(0, 4) == "\u{EA}DRM" {
                throw ReaderError("KFX books aren't supported. Convert it to AZW3 or EPUB with calibre first.")
            }
            throw ReaderError("“\(name)” isn't a valid Kindle book.")
        }
        let n = bytes.u16(76)
        let offsets = (0..<n).map { bytes.u32(78 + $0 * 8) }
        func record(_ i: Int) -> [UInt8] {
            guard i >= 0, i < n else { return [] }
            let s = offsets[i], e = i + 1 < n ? offsets[i + 1] : bytes.count
            return bytes.slice(s, e)
        }

        let h6 = MobiHeader(rec0: record(0))
        if h6.encryption != 0 {
            throw ReaderError("This Kindle book is DRM-protected and can't be opened.")
        }
        let exth = h6.exth
        func exthString(_ t: Int) -> String? {
            guard let v = exth[t]?.first else { return nil }
            let s = h6.string(v).trimmingCharacters(in: .whitespacesAndNewlines)
            return s.isEmpty ? nil : s
        }

        // KF8 detection: either a pure AZW3 (version 8) or a joint file with a boundary record.
        var k8i: Int? = nil
        if h6.version == 8 {
            k8i = 0
        } else if let b = exth[121]?.first, b.count >= 4 {
            let idx = b.u32(0)
            if idx > 0, idx < n, MobiHeader(rec0: record(idx)).isMobi { k8i = idx }
        }

        let content = folder.appendingPathComponent("content", isDirectory: true)
        let textDir = content.appendingPathComponent("text", isDirectory: true)
        let imageDir = content.appendingPathComponent("images", isDirectory: true)
        let styleDir = content.appendingPathComponent("styles", isDirectory: true)
        let fm = FileManager.default
        for d in [textDir, imageDir, styleDir] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }

        func extractText(_ h: MobiHeader, base: Int) throws -> [UInt8] {
            guard h.textRecordCount > 0 else { throw ReaderError("This Kindle book has no text.") }
            var huff: HuffDecoder? = nil
            if h.compression == 17480 {
                huff = try HuffDecoder(records: (0..<h.huffCount).map { record(base + h.huffOffset + $0) })
            } else if h.compression != 1 && h.compression != 2 {
                throw ReaderError("Unsupported Kindle compression.")
            }
            var out: [UInt8] = []
            out.reserveCapacity(h.textLength)
            for i in 1...h.textRecordCount {
                var r = record(base + i)
                let trail = trailingSize(r, flags: h.extraFlags)
                r = Array(r.prefix(Swift.max(0, r.count - trail)))
                switch h.compression {
                case 1: out += r
                case 2: out += palmDoc(r)
                default: out += huff?.unpack(r) ?? []
                }
            }
            if h.textLength > 0, out.count > h.textLength { out = Array(out.prefix(h.textLength)) }
            return out
        }

        // Resources (images). Index is 1-based relative to the first resource record.
        func imageExt(_ r: [UInt8]) -> String? {
            if r.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
            if r.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
            if r.starts(with: [0x47, 0x49, 0x46, 0x38]) { return "gif" }
            if r.starts(with: [0x42, 0x4D]) { return "bmp" }
            if r.ascii(0, 4) == "RIFF" && r.ascii(8, 4) == "WEBP" { return "webp" }
            return nil
        }
        func writeResources(base: Int, limit: Int) -> [Int: String] {
            var map: [Int: String] = [:]
            guard base > 0, base < n else { return map }
            var i = base
            while i < Swift.min(limit, n) {
                let r = record(i)
                if r.ascii(0, 4) == "EOF\u{0}" { break }
                if let ext = imageExt(r) {
                    let fileName = String(format: "res%05d.%@", i - base + 1, ext)
                    if (try? Data(r).write(to: imageDir.appendingPathComponent(fileName))) != nil {
                        map[i - base + 1] = fileName
                    }
                }
                i += 1
            }
            return map
        }

        var title = exthString(503) ?? ""
        if title.isEmpty {
            let fn = h6.rec0.slice(h6.fullNameOffset, h6.fullNameOffset + h6.fullNameLength)
            title = h6.string(fn).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if title.isEmpty { title = BookProcessor.cleanTitle(from: name) }
        let authors = (exth[100] ?? []).map { h6.string($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let summary = (exthString(103) ?? "").replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)

        var parts: [ConvertedPart] = []
        var toc: [TOCItem] = []
        var resources: [Int: String] = [:]

        if let k8 = k8i {
            let h8 = MobiHeader(rec0: record(k8))
            // Find the first resource record. Different writers store it absolute or relative to the KF8 header.
            let candidates = [h8.firstImage + k8, h8.firstImage, h6.firstImage].filter { $0 > 0 && $0 < n && $0 != 0xFFFF_FFFF }
            var resBase = candidates.first ?? 0
            for c in candidates {
                let tag = record(c).ascii(0, 4)
                if imageExt(record(c)) != nil || ["FONT", "RESC", "CRES", "kind"].contains(tag) { resBase = c; break }
            }
            resources = writeResources(base: resBase, limit: n)
            let raw = try extractText(h8, base: k8)
            let result = buildKF8(raw: raw, header: h8, base: k8, record: record, resources: resources, content: content)
            parts = result.parts
            toc = result.toc
        } else {
            let raw = try extractText(h6, base: 0)
            resources = writeResources(base: h6.firstImage, limit: n)
            let ncxEntries = h6.ncx != 0xFFFF_FFFF && h6.ncx > 0 ? readIndex(h6.ncx, record: record) : ([], [:])
            let result = buildMobi6(raw: raw, header: h6, resources: resources, ncx: ncxEntries)
            parts = result.parts
            toc = result.toc
        }

        guard !parts.isEmpty else { throw ReaderError("This Kindle book has no readable text.") }
        var spine: [String] = []
        for p in parts {
            try p.html.write(to: textDir.appendingPathComponent(p.fileName), atomically: true, encoding: .utf8)
            spine.append("content/text/" + p.fileName)
        }
        if toc.isEmpty {
            toc = parts.indices.map { TOCItem(id: $0, title: firstHeading(parts[$0].html) ?? "Section \($0 + 1)", level: 0, spineIndex: $0, fragment: nil) }
        }
        try JSONEncoder().encode(BookManifest(spine: spine, toc: toc)).write(to: folder.appendingPathComponent("book.json"))

        // Cover
        var hasCover = false
        var coverImage: UIImage? = nil
        if let c = exth[201]?.first, c.count >= 4 {
            let idx = c.u32(0) + 1
            if let f = resources[idx] { coverImage = UIImage(contentsOfFile: imageDir.appendingPathComponent(f).path) }
        }
        if coverImage == nil, let first = resources.keys.sorted().first, let f = resources[first] {
            if let img = UIImage(contentsOfFile: imageDir.appendingPathComponent(f).path), img.size.height > img.size.width { coverImage = img }
        }
        if let img = coverImage { hasCover = BookStorage.saveCover(img, to: folder.appendingPathComponent("cover.jpg")) }

        return ProcessedBook(id: UUID(uuidString: folder.lastPathComponent) ?? UUID(), folderName: folder.lastPathComponent,
                             title: title, author: authors.prefix(3).joined(separator: ", "), summary: summary,
                             publisher: exthString(101) ?? "", language: exthString(524) ?? "", format: .mobi,
                             fileSize: Int64(bytes.count), hasCover: hasCover)
    }

    // MARK: Decompression

    private static func trailingSize(_ d: [UInt8], flags: Int) -> Int {
        var num = 0
        let size = d.count
        var f = flags >> 1
        while f != 0 {
            if f & 1 != 0 {
                var bitpos = 0, result = 0, psize = size - num
                while psize > 0 {
                    let v = Int(d[psize - 1])
                    result |= (v & 0x7F) << bitpos
                    bitpos += 7
                    psize -= 1
                    if v & 0x80 != 0 || bitpos >= 28 { break }
                }
                num += result
                if num >= size { return size }
            }
            f >>= 1
        }
        if flags & 1 != 0 {
            let i = size - num - 1
            if i >= 0 && i < size { num += Int(d[i] & 0x3) + 1 }
        }
        return Swift.min(num, size)
    }

    private static func palmDoc(_ d: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(4096)
        var i = 0
        while i < d.count {
            let c = d[i]
            i += 1
            switch c {
            case 0x01...0x08:
                let end = Swift.min(i + Int(c), d.count)
                out.append(contentsOf: d[i..<end])
                i = end
            case 0x00, 0x09...0x7F:
                out.append(c)
            case 0x80...0xBF:
                guard i < d.count else { break }
                let pair = (Int(c) << 8 | Int(d[i])) & 0x3FFF
                i += 1
                let dist = pair >> 3, len = (pair & 7) + 3
                if dist > 0 && dist <= out.count {
                    let start = out.count - dist
                    for k in 0..<len { out.append(out[start + k]) }
                }
            default:
                out.append(0x20)
                out.append(c ^ 0x80)
            }
        }
        return out
    }

    // MARK: Index (INDX / TAGX / CNCX)

    private static func readIndex(_ idx: Int, record: (Int) -> [UInt8]) -> ([IndexEntry], [Int: String]) {
        let data = record(idx)
        guard data.ascii(0, 4) == "INDX" else { return ([], [:]) }
        let hdrLen = data.u32(4)
        let count = data.u32(24)
        let ncncx = data.u32(52)
        var cncx: [Int: String] = [:]
        if ncncx > 0 && ncncx < 64 {
            for j in 0..<ncncx {
                let rec = record(idx + count + 1 + j)
                var off = 0
                while off < rec.count {
                    if rec[off] == 0 { break }
                    let start = off
                    let (c, len) = varint(rec, off)
                    off += c
                    let end = Swift.min(off + len, rec.count)
                    cncx[start + j * 0x10000] = String(decoding: rec[off..<end], as: UTF8.self)
                    off = end
                }
            }
        }
        var tags: [(Int, Int, Int, Int)] = []
        var controlBytes = 0
        if data.ascii(hdrLen, 4) == "TAGX" {
            let first = data.u32(hdrLen + 4)
            controlBytes = data.u32(hdrLen + 8)
            var i = 12
            while i < first {
                let p = hdrLen + i
                tags.append((data.u8(p), data.u8(p + 1), data.u8(p + 2), data.u8(p + 3)))
                i += 4
            }
        }
        var entries: [IndexEntry] = []
        guard count > 0, count < 10_000 else { return (entries, cncx) }
        for i in (idx + 1)..<(idx + 1 + count) {
            let d = record(i)
            guard d.ascii(0, 4) == "INDX" else { continue }
            let idxt = d.u32(20)
            let ecount = d.u32(24)
            guard ecount < 100_000 else { continue }
            var positions = (0..<ecount).map { d.u16(idxt + 4 + 2 * $0) }
            positions.append(idxt)
            for j in 0..<ecount {
                let s = positions[j], e = positions[j + 1]
                guard s < e, e <= d.count else { continue }
                let rec = d.slice(s, e)
                let nlen = rec.u8(0)
                let nameEnd = Swift.min(1 + nlen, rec.count)
                let entryName = String(decoding: rec[1..<nameEnd], as: UTF8.self)
                entries.append(IndexEntry(name: entryName, tags: tagMap(controlBytes, tags, rec, start: nameEnd)))
            }
        }
        return (entries, cncx)
    }

    private static func tagMap(_ controlByteCount: Int, _ table: [(Int, Int, Int, Int)], _ d: [UInt8], start: Int) -> [Int: [Int]] {
        var found: [(tag: Int, count: Int?, bytes: Int?, perEntry: Int)] = []
        var cbIndex = 0
        var dataStart = start + controlByteCount
        for (tag, perEntry, mask0, endFlag) in table {
            if endFlag == 1 { cbIndex += 1; continue }
            let cbyte = d.u8(start + cbIndex)
            var mask = mask0
            var value = cbyte & mask
            guard value != 0, mask != 0 else { continue }
            if value == mask {
                if mask.nonzeroBitCount > 1 {
                    let (c, v) = varint(d, dataStart)
                    dataStart += c
                    found.append((tag, nil, v, perEntry))
                } else {
                    found.append((tag, 1, nil, perEntry))
                }
            } else {
                while mask & 1 == 0 { mask >>= 1; value >>= 1 }
                found.append((tag, value, nil, perEntry))
            }
        }
        var out: [Int: [Int]] = [:]
        for f in found {
            var values: [Int] = []
            if let count = f.count {
                for _ in 0..<(count * Swift.max(1, f.perEntry)) {
                    let (c, v) = varint(d, dataStart)
                    dataStart += c
                    values.append(v)
                }
            } else if let total = f.bytes {
                var consumed = 0
                while consumed < total && dataStart < d.count {
                    let (c, v) = varint(d, dataStart)
                    dataStart += c
                    consumed += c
                    values.append(v)
                }
            }
            out[f.tag] = values
        }
        return out
    }

    // MARK: HTML helpers

    private static let voidFix = try! NSRegularExpression(
        pattern: "<(?!(?:area|base|br|col|embed|hr|img|input|link|meta|param|source|track|wbr)\\b)([a-zA-Z][\\w:-]*)(\\s[^<>]*?)?\\s*/>",
        options: [])

    /// Makes XHTML-style self-closing tags safe for the HTML parser.
    private static func fixSelfClosing(_ s: String) -> String {
        let r = NSRange(s.startIndex..., in: s)
        return voidFix.stringByReplacingMatches(in: s, range: r, withTemplate: "<$1$2></$1>")
    }

    private static func firstHeading(_ html: String) -> String? {
        guard let r = html.range(of: "<h[1-4][^>]*>([\\s\\S]*?)</h[1-4]>", options: [.regularExpression, .caseInsensitive]) else { return nil }
        let text = String(html[r]).replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || text.count > 90 ? nil : text
    }

    private static func base32(_ s: String) -> Int {
        var v = 0
        for c in s.uppercased().unicodeScalars {
            let d: Int
            switch c.value {
            case 48...57: d = Int(c.value) - 48
            case 65...86: d = Int(c.value) - 55
            default: d = 0
            }
            v = v * 32 + d
        }
        return v
    }

    private static func replace(_ s: String, pattern: String, _ transform: ([String]) -> String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return s }
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            var groups: [String] = []
            for g in 0..<m.numberOfRanges {
                let r = m.range(at: g)
                groups.append(r.location == NSNotFound ? "" : ns.substring(with: r))
            }
            out += transform(groups)
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    private static func page(_ body: String, title: String) -> String {
        """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><title>\(title)</title>
        <style>img{max-width:100%;height:auto;} .mbppagebreak{display:block;}</style>
        </head><body>
        \(body)
        </body></html>
        """
    }

    // MARK: MOBI 6

    private static func buildMobi6(raw: [UInt8], header h: MobiHeader, resources: [Int: String],
                                   ncx: ([IndexEntry], [Int: String])) -> (parts: [ConvertedPart], toc: [TOCItem]) {
        // Work on a Latin-1 view so that string offsets equal byte offsets.
        let latin = String(decoding: raw.map { UInt16($0) }, as: UTF16.self)
        var targets = Set<Int>()
        if let re = try? NSRegularExpression(pattern: "filepos=[\"']?0*(\\d+)", options: [.caseInsensitive]) {
            let ns = latin as NSString
            for m in re.matches(in: latin, range: NSRange(location: 0, length: ns.length)) {
                if let v = Int(ns.substring(with: m.range(at: 1))) { targets.insert(v) }
            }
        }
        for e in ncx.0 { if let p = e.tags[1]?.first { targets.insert(p) } }

        // Insert anchors at byte positions (moved out of tags if needed).
        var bytes: [UInt8] = []
        bytes.reserveCapacity(raw.count + targets.count * 32)
        var prev = 0
        for t in targets.sorted() where t < raw.count {
            var p = t
            var j = p - 1
            while j >= 0 && j > p - 4096 {
                if raw[j] == UInt8(ascii: ">") { break }
                if raw[j] == UInt8(ascii: "<") { p = j; break }
                j -= 1
            }
            p = Swift.max(p, prev)
            bytes += raw[prev..<p]
            bytes += Array("<a id=\"filepos\(t)\"></a>".utf8)
            prev = p
        }
        bytes += raw[prev...]

        var text: String
        if h.encoding == 65001 {
            text = String(decoding: bytes, as: UTF8.self)
        } else {
            text = String(data: Data(bytes), encoding: .windowsCP1252) ?? String(decoding: bytes, as: UTF8.self)
        }

        text = replace(text, pattern: "filepos=[\"']?0*(\\d+)[\"']?") { g in "href=\"#filepos\(g[1])\"" }
        text = replace(text, pattern: "\\b(?:hi|lo)?recindex=[\"']?0*(\\d+)[\"']?") { g in
            if let i = Int(g[1]), let f = resources[i] { return "src=\"../images/\(f)\"" }
            return ""
        }
        if let r = text.range(of: "<body[^>]*>", options: [.regularExpression, .caseInsensitive]) { text = String(text[r.upperBound...]) }
        if let r = text.range(of: "</body>", options: [.caseInsensitive, .backwards]) { text = String(text[..<r.lowerBound]) }

        let chunks = text.components(separatedBy: "<mbp:pagebreak")
        var bodies: [String] = []
        for (i, c) in chunks.enumerated() {
            var b = c
            if i > 0, let close = b.firstIndex(of: ">") { b = String(b[b.index(after: close)...]) }
            let visible = b.replacingOccurrences(of: "<a id=\"filepos\\d+\"></a>", with: "", options: .regularExpression)
            let hasContent = visible.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false || visible.lowercased().contains("<img")
            if hasContent || bodies.isEmpty {
                bodies.append(b)
            } else if !bodies.isEmpty {
                bodies[bodies.count - 1] += b // keep its anchors
            }
        }
        var anchorPart: [String: Int] = [:]
        var parts: [ConvertedPart] = []
        for (i, b) in bodies.enumerated() {
            let name = String(format: "part%04d.html", i + 1)
            if let re = try? NSRegularExpression(pattern: "id=\"(filepos\\d+)\"") {
                let ns = b as NSString
                for m in re.matches(in: b, range: NSRange(location: 0, length: ns.length)) { anchorPart[ns.substring(with: m.range(at: 1))] = i }
            }
            parts.append(ConvertedPart(fileName: name, html: b))
        }
        for i in parts.indices {
            let body = replace(parts[i].html, pattern: "href=\"#(filepos\\d+)\"") { g in
                let target = anchorPart[g[1]] ?? i
                return "href=\"\(parts[target].fileName)#\(g[1])\""
            }
            parts[i].html = page(body, title: "")
        }

        var toc: [TOCItem] = []
        for e in ncx.0 {
            guard let pos = e.tags[1]?.first, let labelOff = e.tags[3]?.first, let label = ncx.1[labelOff] else { continue }
            let anchor = "filepos\(pos)"
            guard let part = anchorPart[anchor] else { continue }
            let level = e.tags[4]?.first ?? 0
            toc.append(TOCItem(id: toc.count, title: label, level: Swift.min(level, 4), spineIndex: part, fragment: anchor))
        }
        return (parts, toc)
    }

    // MARK: KF8

    private static func buildKF8(raw: [UInt8], header h: MobiHeader, base: Int, record: (Int) -> [UInt8],
                                 resources: [Int: String], content: URL) -> (parts: [ConvertedPart], toc: [TOCItem]) {
        func abs(_ v: Int) -> Int? { (v == 0xFFFF_FFFF || v == 0) ? nil : v + base }

        // Flows
        var flows: [[UInt8]] = []
        if let f = abs(h.fdst) {
            let r = record(f)
            if r.ascii(0, 4) == "FDST" {
                let cnt = r.u32(8)
                for k in 0..<Swift.min(cnt, 1000) {
                    flows.append(raw.slice(r.u32(12 + k * 8), r.u32(16 + k * 8)))
                }
            }
        }
        if flows.isEmpty { flows = [raw] }
        let text = flows[0]

        // Skeletons and fragments
        var skels: [(count: Int, pos: Int, len: Int)] = []
        if let si = abs(h.skelIndex) {
            for e in readIndex(si, record: record).0 {
                let six = e.tags[6] ?? []
                skels.append((e.tags[1]?.first ?? 0, six.count > 0 ? six[0] : 0, six.count > 1 ? six[1] : 0))
            }
        }
        var frags: [(insert: Int, file: Int, len: Int)] = []
        if let fi = abs(h.fragIndex) {
            for e in readIndex(fi, record: record).0 {
                let six = e.tags[6] ?? []
                frags.append((Int(e.name) ?? 0, e.tags[3]?.first ?? 0, six.count > 1 ? six[1] : 0))
            }
        }

        var partBytes: [[UInt8]] = []
        var partRanges: [(Int, Int)] = []
        var fragLocation: [Int: (part: Int, pos: Int)] = [:]
        if skels.isEmpty {
            partBytes = [text]
            partRanges = [(0, text.count)]
        } else {
            var fragPtr = 0
            for (pi, sk) in skels.enumerated() {
                var baseptr = sk.pos + sk.len
                var skeleton = text.slice(sk.pos, baseptr)
                for _ in 0..<sk.count {
                    guard fragPtr < frags.count else { break }
                    let f = frags[fragPtr]
                    let ins = Swift.max(0, Swift.min(f.insert - sk.pos, skeleton.count))
                    skeleton.insert(contentsOf: text.slice(baseptr, baseptr + f.len), at: ins)
                    fragLocation[fragPtr] = (pi, ins)
                    baseptr += f.len
                    fragPtr += 1
                }
                partBytes.append(skeleton)
                partRanges.append((sk.pos, baseptr))
            }
        }
        let names = partBytes.indices.map { String(format: "part%04d.html", $0 + 1) }

        func anchorID(part: Int, pos: Int) -> String? {
            let b = partBytes[part]
            var end = Swift.min(pos, b.count)
            while end < b.count && end < pos + 2000 && b[end] != UInt8(ascii: ">") { end += 1 }
            let prefix = String(decoding: b.slice(Swift.max(0, end - 6000), end + 1), as: UTF8.self)
            guard let re = try? NSRegularExpression(pattern: "<[^<>]*?\\s(?:id|name)=[\"']([^\"']+)[\"'][^<>]*>") else { return nil }
            let ns = prefix as NSString
            let matches = re.matches(in: prefix, range: NSRange(location: 0, length: ns.length))
            return matches.last.map { ns.substring(with: $0.range(at: 1)) }
        }
        func target(fid: Int, off: Int) -> (part: Int, anchor: String?)? {
            guard let loc = fragLocation[fid] else { return nil }
            return (loc.part, anchorID(part: loc.part, pos: loc.pos + off))
        }
        func partFor(position: Int) -> Int {
            for (i, r) in partRanges.enumerated() where position >= r.0 && position < r.1 { return i }
            return 0
        }

        // Write flows (CSS / SVG)
        var flowFiles: [Int: String] = [:]
        for k in flows.indices.dropFirst() {
            var s = String(decoding: flows[k], as: UTF8.self)
            let isSVG = s.contains("<svg")
            s = replace(s, pattern: "kindle:embed:([0-9A-V]{4})(\\?mime=[^\"')\\s]*)?") { g in
                if let f = resources[base32(g[1])] { return "../images/\(f)" }
                return ""
            }
            let name = String(format: "flow%04d.%@", k, isSVG ? "svg" : "css")
            let dir = isSVG ? "images" : "styles"
            flowFiles[k] = "../\(dir)/\(name)"
            try? s.write(to: content.appendingPathComponent(dir).appendingPathComponent(name), atomically: true, encoding: .utf8)
        }

        var parts: [ConvertedPart] = []
        for (i, b) in partBytes.enumerated() {
            var s = String(decoding: b, as: UTF8.self)
            s = replace(s, pattern: "kindle:pos:fid:([0-9A-V]{4}):off:([0-9A-V]{10})") { g in
                guard let t = target(fid: base32(g[1]), off: base32(g[2])) else { return "#" }
                return names[t.part] + (t.anchor.map { "#\($0)" } ?? "")
            }
            s = replace(s, pattern: "kindle:embed:([0-9A-V]{4})(\\?mime=[^\"')\\s]*)?") { g in
                if let f = resources[base32(g[1])] { return "../images/\(f)" }
                return ""
            }
            s = replace(s, pattern: "kindle:flow:([0-9A-V]{4})(\\?mime=[^\"')\\s]*)?") { g in
                flowFiles[base32(g[1])] ?? ""
            }
            s = s.replacingOccurrences(of: "<\\?xml[^>]*\\?>", with: "", options: .regularExpression)
            if !s.lowercased().contains("<!doctype") { s = "<!DOCTYPE html>\n" + s }
            if !s.lowercased().contains("<meta charset") {
                s = s.replacingOccurrences(of: "<head>", with: "<head><meta charset=\"utf-8\">", options: .caseInsensitive)
            }
            parts.append(ConvertedPart(fileName: names[i], html: fixSelfClosing(s)))
        }

        var toc: [TOCItem] = []
        if let ni = abs(h.ncx) {
            let (entries, cncx) = readIndex(ni, record: record)
            for e in entries {
                guard let lo = e.tags[3]?.first, let label = cncx[lo] else { continue }
                let level = e.tags[4]?.first ?? 0
                var part = 0
                var anchor: String? = nil
                if let pf = e.tags[6], pf.count >= 2, let t = target(fid: pf[0], off: pf[1]) {
                    part = t.part
                    anchor = t.anchor
                } else if let p = e.tags[1]?.first {
                    part = partFor(position: p)
                }
                toc.append(TOCItem(id: toc.count, title: label, level: Swift.min(level, 4), spineIndex: part, fragment: anchor))
            }
        }
        return (parts, toc)
    }
}
