import SwiftUI

struct ReaderSettingsSheet: View {
    var isPDF: Bool
    var body: some View {
        NavigationStack {
            ReaderAppearanceForm(isPDF: isPDF)
                .navigationTitle("Appearance")
                .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct ReaderAppearanceForm: View {
    var isPDF: Bool
    @EnvironmentObject private var settings: ReaderSettings
    @State private var brightness = Double(UIScreen.main.brightness)

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "sun.min")
                    Slider(value: $brightness, in: 0...1)
                        .onChange(of: brightness) { _, v in UIScreen.main.brightness = CGFloat(v) }
                    Image(systemName: "sun.max")
                }
                .foregroundStyle(.secondary)
                HStack(spacing: 0) {
                    ForEach(ReaderTheme.allCases) { t in
                        Button { settings.prefs.theme = t } label: {
                            VStack(spacing: 6) {
                                Text("Aa")
                                    .font(.system(size: 17, weight: .medium, design: .serif))
                                    .foregroundStyle(t.foreground)
                                    .frame(width: 50, height: 50)
                                    .background(t.background, in: Circle())
                                    .overlay(Circle().strokeBorder(settings.prefs.theme == t ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: settings.prefs.theme == t ? 2.5 : 1))
                                Text(t.name).font(.caption2).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }

            if !isPDF {
                Section {
                    HStack {
                        Button { settings.prefs.fontSize = max(12, settings.prefs.fontSize - 1) } label: {
                            Text("A").font(.system(size: 15)).frame(maxWidth: .infinity)
                        }
                        Divider()
                        Text("\(Int(settings.prefs.fontSize))").monospacedDigit().frame(width: 44)
                        Divider()
                        Button { settings.prefs.fontSize = min(40, settings.prefs.fontSize + 1) } label: {
                            Text("A").font(.system(size: 24)).frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.borderless)
                    Picker("Font", selection: $settings.prefs.font) {
                        ForEach(ReaderFont.allCases) { f in
                            Text(f.name).font(f.preview(17)).tag(f)
                        }
                    }
                    .pickerStyle(.navigationLink)
                }
                Section("Layout") {
                    LabeledSlider(title: "Line spacing", value: $settings.prefs.lineHeight, range: 1.1...2.2, step: 0.05, format: { String(format: "%.2f", $0) })
                    LabeledSlider(title: "Margins", value: $settings.prefs.margin, range: 8...64, step: 2, format: { "\(Int($0))" })
                    Toggle("Justify text", isOn: $settings.prefs.justify)
                    Toggle("Hyphenation", isOn: $settings.prefs.hyphenate)
                    Toggle("Bold text", isOn: $settings.prefs.boldText)
                }
            }
            Section {
                Toggle("Scroll instead of pages", isOn: Binding(get: { !settings.prefs.paginated }, set: { settings.prefs.paginated = !$0 }))
                if !isPDF { Toggle("Page turn animation", isOn: $settings.prefs.pageAnimation) }
            }
        }
    }
}

private struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: (Double) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(format(value)).foregroundStyle(.secondary).monospacedDigit()
            }
            Slider(value: $value, in: range, step: step)
        }
    }
}

struct ContentsSheet: View {
    let items: [TOCItem]
    let currentID: Int?
    let book: Book
    var onItem: (TOCItem) -> Void
    var onAnnotation: (Annotation) -> Void
    var onDelete: (Annotation) -> Void
    @State private var tab = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $tab) {
                    Text("Contents").tag(0)
                    Text("Bookmarks").tag(1)
                    Text("Highlights").tag(2)
                }
                .pickerStyle(.segmented)
                .padding()

                switch tab {
                case 0:
                    ScrollViewReader { proxy in
                        List(items) { item in
                            Button { onItem(item) } label: {
                                HStack {
                                    Text(item.title)
                                        .font(item.level == 0 ? .body : .subheadline)
                                        .foregroundStyle(item.id == currentID ? Color.accentColor : .primary)
                                        .fontWeight(item.id == currentID ? .semibold : .regular)
                                    Spacer()
                                }
                                .padding(.leading, CGFloat(item.level) * 16)
                            }
                            .id(item.id)
                        }
                        .listStyle(.plain)
                        .onAppear { if let c = currentID { proxy.scrollTo(c, anchor: .center) } }
                    }
                case 1:
                    annotationList(book.bookmarks, empty: "No bookmarks. Tap the bookmark icon while reading.")
                default:
                    annotationList(book.highlights, empty: "No highlights. Select text to highlight it.")
                }
            }
            .navigationTitle(book.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                if tab == 2 && !book.highlights.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        ShareLink(item: book.highlightsMarkdown, subject: Text(book.title)) {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func annotationList(_ list: [Annotation], empty: String) -> some View {
        if list.isEmpty {
            Text(empty).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(40)
            Spacer()
        } else {
            List {
                ForEach(list) { a in
                    Button { onAnnotation(a) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(book.format == .pdf ? "Page \(a.pdfPage + 1)" : a.chapterTitle)
                                Spacer()
                                Text(a.created.formatted(date: .abbreviated, time: .omitted))
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            Text(a.text.isEmpty ? "Bookmark" : a.text)
                                .font(.system(.subheadline, design: .serif))
                                .foregroundStyle(.primary)
                                .lineLimit(4)
                                .padding(.leading, a.kind == .highlight ? 10 : 0)
                                .overlay(alignment: .leading) {
                                    if a.kind == .highlight { Rectangle().fill(a.color.color).frame(width: 3) }
                                }
                        }
                        .padding(.vertical, 4)
                    }
                }
                .onDelete { idx in for i in idx { onDelete(list[i]) } }
            }
            .listStyle(.plain)
        }
    }
}

struct SearchHit: Identifiable {
    let id = UUID()
    let chapter: Int
    let occurrence: Int
    let query: String
    let before: String
    let match: String
    let after: String
}

enum BookSearcher {
    static func plainText(_ url: URL) -> String {
        guard let data = try? Data(contentsOf: url) else { return "" }
        var html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        if let r = html.range(of: "<body", options: .caseInsensitive) { html = String(html[r.lowerBound...]) }
        html = html.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
        return decodeEntities(html)
    }

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}", "mdash": "—", "ndash": "–",
                     "hellip": "…", "rsquo": "’", "lsquo": "‘", "rdquo": "”", "ldquo": "“"]
        guard let re = try? NSRegularExpression(pattern: "&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);") else { return s }
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let body = ns.substring(with: m.range(at: 1))
            var rep: String? = named[body]
            if body.hasPrefix("#x"), let v = UInt32(body.dropFirst(2), radix: 16), let u = Unicode.Scalar(v) { rep = String(Character(u)) }
            else if body.hasPrefix("#"), let v = UInt32(body.dropFirst()), let u = Unicode.Scalar(v) { rep = String(Character(u)) }
            out += rep ?? ns.substring(with: m.range)
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    private static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }

    static func search(_ query: String, in spine: [URL]) -> [SearchHit] {
        var hits: [SearchHit] = []
        for (i, url) in spine.enumerated() {
            let text = plainText(url)
            var from = text.startIndex
            var n = 0
            while let r = text.range(of: query, options: [.caseInsensitive], range: from..<text.endIndex) {
                let lo: String.Index = text.index(r.lowerBound, offsetBy: -50, limitedBy: text.startIndex) ?? text.startIndex
                let hi: String.Index = text.index(r.upperBound, offsetBy: 70, limitedBy: text.endIndex) ?? text.endIndex
                let before: String = clean(String(text[lo..<r.lowerBound]))
                let after: String = clean(String(text[r.upperBound..<hi]))
                hits.append(SearchHit(chapter: i, occurrence: n, query: query, before: before, match: String(text[r]), after: after))
                n += 1
                from = r.upperBound
                if hits.count >= 500 { return hits }
            }
        }
        return hits
    }
}

struct BookSearchSheet: View {
    let spine: [URL]
    let titleFor: (Int) -> String
    var onSelect: (SearchHit) -> Void
    @State private var query = ""
    @State private var hits: [SearchHit] = []
    @State private var searching = false
    @State private var searched = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if searched && hits.isEmpty && !searching {
                    Text("No results").foregroundStyle(.secondary)
                }
                ForEach(hits) { h in
                    Button { onSelect(h) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(titleFor(h.chapter)).font(.caption).foregroundStyle(.secondary)
                            (Text("…" + h.before) + Text(h.match).bold().foregroundColor(.accentColor) + Text(h.after + "…"))
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .lineLimit(3)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .overlay { if searching { ProgressView() } }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search in book")
            .onSubmit(of: .search, run)
            .navigationTitle(hits.isEmpty ? "Search" : "\(hits.count >= 500 ? "500+" : "\(hits.count)") results")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func run() {
        let q = query.trimmed
        guard q.count >= 2 else { return }
        searching = true
        let urls = spine
        Task {
            let result = await Task.detached { BookSearcher.search(q, in: urls) }.value
            hits = result
            searching = false
            searched = true
        }
    }
}
