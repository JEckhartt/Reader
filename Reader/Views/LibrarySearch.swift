import SwiftData
import SwiftUI

/// Search across the whole library: authors, series, tags, books (title, author, series)
/// and book descriptions, grouped, with the matching words marked.
struct LibrarySearchResults: View {
    let query: String
    let books: [Book]
    let onBook: (Book) -> Void
    @State private var expanded: Set<String> = []

    private var q: String { query.trimmed }

    private func has(_ s: String) -> Bool { s.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil }

    private struct Group: Identifiable { let id: String; let books: [Book] }

    private func groups(_ keys: (Book) -> [String]) -> [Group] {
        var map: [String: [Book]] = [:]
        for b in books { for k in Set(keys(b)) where has(k) { map[k, default: []].append(b) } }
        return map.map { Group(id: $0.key, books: $0.value.sorted { $0.seriesIndex < $1.seriesIndex }) }
            .sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    var body: some View {
        let authors = groups { $0.authorList }
        let series = groups { $0.series.isEmpty ? [] : [$0.series] }
        let tags = groups { $0.tags }
        let direct = books.filter { has($0.title) || has($0.author) || has($0.series) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let directIDs = Set(direct.map(\.id))
        let inDescription = books.filter { !directIDs.contains($0.id) && has($0.summary) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

        VStack(alignment: .leading, spacing: 0) {
            Text("Searching titles, authors, series, tags and descriptions")
                .font(.footnote).foregroundStyle(.secondary)
                .padding(.bottom, 4)
            if authors.isEmpty && series.isEmpty && tags.isEmpty && direct.isEmpty && inDescription.isEmpty {
                Text("No matches.").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 60)
            }
            if !authors.isEmpty {
                header("AUTHORS", key: "authors", count: authors.count)
                ForEach(limited(authors, "authors")) { g in
                    NavigationLink { BookGroupView(kind: .authors, name: g.id) } label: {
                        groupRow(icon: initials(g.id), title: g.id,
                                 sub: "\(g.books.count) book\(g.books.count == 1 ? "" : "s") · \(g.books.filter { $0.status == .finished }.count) read")
                    }.buttonStyle(.plain)
                }
            }
            if !series.isEmpty {
                header("SERIES", key: "series", count: series.count)
                ForEach(limited(series, "series")) { g in
                    NavigationLink { BookGroupView(kind: .series, name: g.id) } label: {
                        groupRow(cover: g.books.first, title: g.id,
                                 sub: "\(LibraryView.mainAuthor(g.books)) · \(g.books.filter { $0.status == .finished }.count) of \(g.books.count) read")
                    }.buttonStyle(.plain)
                }
            }
            if !tags.isEmpty {
                header("TAGS", key: "tags", count: tags.count)
                ForEach(limited(tags, "tags")) { g in
                    NavigationLink { BookGroupView(kind: .tags, name: g.id) } label: {
                        groupRow(icon: nil, title: g.id, sub: "\(g.books.count) book\(g.books.count == 1 ? "" : "s")")
                    }.buttonStyle(.plain)
                }
            }
            if !direct.isEmpty {
                header("BOOKS", key: "books", count: direct.count)
                ForEach(limited(direct, "books")) { b in
                    Button { onBook(b) } label: { bookRow(b, snippet: nil) }.buttonStyle(.plain)
                }
            }
            if !inDescription.isEmpty {
                header("IN DESCRIPTIONS", key: "desc", count: inDescription.count)
                ForEach(limited(inDescription, "desc")) { b in
                    Button { onBook(b) } label: { bookRow(b, snippet: snippet(b.summary)) }.buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 24)
    }

    private func limited<T>(_ items: [T], _ key: String) -> [T] {
        expanded.contains(key) ? items : Array(items.prefix(5))
    }

    private func header(_ title: String, key: String, count: Int) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary).kerning(0.6)
            Spacer()
            if count > 5 {
                Button(expanded.contains(key) ? "Show less" : "All \(count)") {
                    withAnimation(.snappy) { if !expanded.insert(key).inserted { expanded.remove(key) } }
                }
                .font(.footnote)
            } else {
                Text("\(count)").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.top, 18)
        .padding(.bottom, 2)
    }

    private func initials(_ name: String) -> String {
        name.split(separator: " ").compactMap(\.first).prefix(2).map(String.init).joined()
    }

    private func groupRow(icon: String?, title: String, sub: String) -> some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(Color(uiColor: .tertiarySystemFill))
                if let icon {
                    Text(icon).font(.subheadline.weight(.bold)).foregroundStyle(Color.accentColor)
                } else {
                    Image(systemName: "tag").font(.subheadline).foregroundStyle(Color.accentColor)
                }
            }
            .frame(width: 40, height: 40)
            rowText(title: title, sub: sub)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private func groupRow(cover: Book?, title: String, sub: String) -> some View {
        HStack(spacing: 14) {
            if let cover { BookCover(book: cover).frame(width: 40) }
            rowText(title: title, sub: sub)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private func rowText(title: String, sub: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(marked(title)).font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading)
                Text(marked(sub)).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
    }

    private func bookRow(_ b: Book, snippet: String?) -> some View {
        HStack(spacing: 14) {
            BookCover(book: b).frame(width: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(marked(b.title)).font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading)
                Text(marked([b.displayAuthor, b.seriesLabel].compactMap { $0 }.joined(separator: " · ")))
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                if let snippet {
                    Text(marked(snippet)).font(.footnote).foregroundStyle(.secondary).lineLimit(2).padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    /// About 40 characters either side of the first match.
    private func snippet(_ text: String) -> String {
        let plain = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        guard let r = plain.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) else { return "" }
        let start = plain.index(r.lowerBound, offsetBy: -40, limitedBy: plain.startIndex) ?? plain.startIndex
        let end = plain.index(r.upperBound, offsetBy: 60, limitedBy: plain.endIndex) ?? plain.endIndex
        return (start > plain.startIndex ? "…" : "") + plain[start..<end].trimmingCharacters(in: .whitespaces) + (end < plain.endIndex ? "…" : "")
    }

    private func marked(_ s: String) -> AttributedString {
        var a = AttributedString(s)
        guard !q.isEmpty else { return a }
        var searchStart = a.startIndex
        while searchStart < a.endIndex,
              let r = a[searchStart...].range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) {
            a[r].backgroundColor = Color.accentColor.opacity(0.3)
            a[r].foregroundColor = .primary
            searchStart = r.upperBound
        }
        return a
    }
}
