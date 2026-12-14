import CoreImage
import SwiftData
import SwiftUI

struct BookInfoView: View {
    @Bindable var book: Book
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var collections = false
    @State private var allHighlights = false
    @State private var editDates = false
    @Query private var library: [Book]

    private var meta: BookMetadata { book.extraMetadata }

    private var details: [BookMetadata.Field] {
        var f: [BookMetadata.Field] = []
        func add(_ l: String, _ v: String?) { if let v, !v.isEmpty { f.append(.init(label: l, value: v)) } }
        if meta.authors.count > 3 { add("All authors", meta.authors.joined(separator: " & ")) }
        add("Series", book.seriesLabel)
        if let r = meta.rating { add("Rating", OPFMetadata.stars(r)) }
        add("Published", meta.published?.formatted(date: .abbreviated, time: .omitted))
        add("Publisher", book.publisher)
        if book.estimatedPages > 0 { add("Pages", "~\(book.estimatedPages) (estimated)") }
        add("File", book.sourceFileName.isEmpty ? book.format.label : book.sourceFileName)
        add("Size", ByteCountFormatter.string(fromByteCount: book.fileSize, countStyle: .file))
        add("Added", book.dateAdded.formatted(date: .abbreviated, time: .omitted))
        add("Added to Calibre", meta.calibreAdded?.formatted(date: .abbreviated, time: .omitted))
        add("Last read", book.lastOpened?.formatted(.relative(presentation: .named)))
        if book.readingSeconds >= 60 { add("Time read", StatsView.duration(book.readingSeconds)) }
        add("Bookmarks", book.bookmarks.isEmpty ? nil : "\(book.bookmarks.count)")
        return f
    }

    private var calibre: [BookMetadata.Field] {
        var f: [BookMetadata.Field] = []
        if !meta.titleSort.isEmpty { f.append(.init(label: "Title sort", value: meta.titleSort)) }
        if !meta.authorSort.isEmpty { f.append(.init(label: "Author sort", value: meta.authorSort)) }
        return f + meta.custom
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    actions.padding(.horizontal).padding(.top, 18)
                    facts.padding(.horizontal).padding(.top, 16)
                    if let est = estimate {
                        Text(paceText(est))
                            .font(.caption).foregroundStyle(.secondary)
                            .padding(.horizontal).padding(.top, 8)
                    }
                    Button { editDates = true } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "calendar").foregroundStyle(Color.accentColor)
                            Text(datesText).foregroundStyle(book.startedDate == nil && book.finishedDate == nil ? .secondary : .primary)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .font(.subheadline)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 46)
                        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal).padding(.top, 12)
                    .accessibilityHint("Edit start and finish dates")
                    if !book.highlights.isEmpty {
                        section("Highlights", trailing: book.highlights.count > 3 ? "All \(book.highlights.count)" : nil, onTrailing: { allHighlights = true }) {
                            Text("Tap one to jump to it in the book").font(.caption).foregroundStyle(.secondary)
                            VStack(spacing: 0) {
                                ForEach(Array(book.highlights.prefix(3).enumerated()), id: \.element.id) { i, h in
                                    HighlightRow(annotation: h, format: book.format) { jump(to: h) }
                                    if i < min(3, book.highlights.count) - 1 { Divider() }
                                }
                            }
                        }
                    }
                    if !book.summary.isEmpty {
                        section("About") {
                            Text(book.summary).font(.body).foregroundStyle(.secondary).lineSpacing(3).textSelection(.enabled)
                        }
                    }
                    if !book.tags.isEmpty {
                        section("Tags", footer: "Long-press a tag to remove it.") {
                            FlowLayout(spacing: 8) {
                                ForEach(book.tags, id: \.self) { tag in
                                    Text(tag)
                                        .font(.subheadline)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                                        .contextMenu {
                                            Button(role: .destructive) { removeTag(tag) } label: {
                                                Label("Remove Tag", systemImage: "tag.slash")
                                            }
                                        }
                                }
                            }
                        }
                    }
                    card("Details", details)
                    card("Contributors", meta.contributors)
                    card("Identifiers", meta.identifiers)
                    card("Calibre", calibre)
                    card("Other", meta.other)
                    if !meta.rights.isEmpty {
                        section("Rights") { Text(meta.rights).font(.footnote).foregroundStyle(.secondary) }
                    }
                }
                .padding(.bottom, 32)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Close")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { editing = true } label: { Label("Edit Details", systemImage: "pencil") }
                        Button { collections = true } label: { Label("Add to Collection", systemImage: "rectangle.stack.badge.plus") }
                        if !book.highlights.isEmpty {
                            ShareLink(item: book.highlightsMarkdown, subject: Text(book.title)) {
                                Label("Export Highlights", systemImage: "square.and.arrow.up")
                            }
                        }
                    } label: { Image(systemName: "ellipsis") }
                    .accessibilityLabel("More")
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $editing) { EditDetailsView(book: book) }
            .sheet(isPresented: $collections) { CollectionPicker(book: book) }
            .sheet(isPresented: $editDates) { ReadingDatesEditor(book: book) }
            .sheet(isPresented: $allHighlights) {
                NavigationStack {
                    List(book.highlights) { h in
                        HighlightRow(annotation: h, format: book.format) {
                            allHighlights = false
                            jump(to: h)
                        }
                    }
                    .listStyle(.plain)
                    .navigationTitle("Highlights")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { allHighlights = false } } }
                }
            }
        }
    }

    private var header: some View {
        VStack(spacing: 0) {
            BookCover(book: book).frame(width: 128)
                .shadow(color: .black.opacity(0.35), radius: 16, y: 10)
            Text(book.title)
                .font(.title2.weight(.heavy))
                .multilineTextAlignment(.center)
                .padding(.top, 18)
            Text(book.displayAuthor)
                .font(.body)
                .foregroundStyle(Color.accentColor)
                .multilineTextAlignment(.center)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 22)
        .background {
            (CoverTint.color(for: book) ?? Color(uiColor: .secondarySystemBackground))
                .opacity(0.45)
                .ignoresSafeArea(edges: .top)
                .padding(.top, -200)
        }
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button {
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { app.open(book) }
            } label: {
                VStack(spacing: 1) {
                    Label(book.progress > 0 ? "Continue · \(book.percentText)" : "Read", systemImage: "play.fill")
                        .font(.headline)
                    if let est = estimate {
                        Text("About \(ReadingEstimate.long(est.seconds)) left")
                            .font(.caption.weight(.semibold)).opacity(0.75)
                    }
                }
                    .frame(maxWidth: .infinity)
                    .frame(height: estimate == nil ? 50 : 54)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(Color.black)
            }
            .buttonStyle(.plain)
            Menu {
                Picker("Status", selection: Binding(get: { book.status }, set: { LibraryActions.setStatus($0, for: book) })) {
                    ForEach(ReadingStatus.allCases) { Label($0.label, systemImage: $0.icon).tag($0) }
                }
            } label: {
                Image(systemName: book.status == .finished ? "checkmark.circle.fill" : "checkmark")
                    .font(.title3.weight(.semibold))
                    .frame(width: estimate == nil ? 50 : 54, height: estimate == nil ? 50 : 54)
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(book.status == .finished ? Color.accentColor : Color.primary)
            }
            .accessibilityLabel("Reading status: \(book.status.label)")
        }
    }

    private var facts: some View {
        HStack(spacing: 0) {
            fact("FORMAT", book.format.label)
            Divider().frame(height: 30)
            fact("LANGUAGE", book.language.isEmpty ? "—" : OPFMetadata.languageName(book.language))
            Divider().frame(height: 30)
            if book.estimatedPages > 0 {
                fact("PAGES", "~\(book.estimatedPages)")
                Divider().frame(height: 30)
            }
            if let est = estimate {
                fact("TIME LEFT", ReadingEstimate.short(est.seconds), accent: true)
            } else {
                fact("STATUS", book.status.label)
            }
            Divider().frame(height: 30)
            fact("HIGHLIGHTS", "\(book.highlights.count)")
        }
        .padding(.vertical, 12)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func fact(_ label: String, _ value: String, accent: Bool = false) -> some View {
        VStack(spacing: 3) {
            Text(label).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            Text(value).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                .foregroundStyle(accent ? Color.accentColor : Color.primary)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 4)
    }

    private var datesText: String {
        func f(_ d: Date) -> String { d.formatted(date: .abbreviated, time: .omitted) }
        let finished = book.status == .finished ? book.finishedDate : nil
        switch (book.startedDate, finished) {
        case let (s?, e?): return "Started \(f(s)) · Finished \(f(e))"
        case let (s?, nil): return "Started \(f(s))"
        case let (nil, e?): return "Finished \(f(e))"
        default: return "Add start and finish dates"
        }
    }

    private var estimate: ReadingEstimate.Result? { ReadingEstimate.timeLeft(for: book, library: library) }

    private func paceText(_ e: ReadingEstimate.Result) -> String {
        let pace = e.pagesPerMinute.map { String(format: " About %.1f pages a minute.", $0) } ?? ""
        return (e.ownPace ? "Based on how fast you read this book." : "Based on your reading speed in other books.") + pace
    }

    /// Closes the overview and opens the book at the highlight.
    private func jump(to h: Annotation) {
        if book.format == .pdf {
            book.pdfPage = h.pdfPage
        } else {
            book.chapterIndex = h.chapterIndex
            book.chapterOffset = max(1, h.startOffset)
            book.chapterProgress = 0
        }
        try? book.modelContext?.save()
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { app.open(book) }
    }

    private func section<Content: View>(_ title: String, footer: String? = nil, trailing: String? = nil, onTrailing: (() -> Void)? = nil,
                                         @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                Spacer()
                if let trailing, let onTrailing {
                    Button(trailing, action: onTrailing).font(.subheadline)
                }
            }
            content()
            if let footer { Text(footer).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(.horizontal)
        .padding(.top, 22)
    }

    @ViewBuilder private func card(_ title: String, _ items: [BookMetadata.Field]) -> some View {
        if !items.isEmpty {
            section(title) {
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.offset) { i, field in
                        HStack(alignment: .firstTextBaseline, spacing: 16) {
                            Text(field.label).foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            Text(field.value).multilineTextAlignment(.trailing).textSelection(.enabled)
                        }
                        .font(.subheadline)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                        .contextMenu {
                            Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = field.value }
                        }
                        if i < items.count - 1 { Divider() }
                    }
                }
                .padding(.horizontal, 16)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }

    private func removeTag(_ tag: String) {
        book.tags.removeAll { $0 == tag }
        var m = book.extraMetadata
        if m.tags.contains(tag) {
            m.tags.removeAll { $0 == tag }
            book.extraMetadata = m
        }
        try? book.modelContext?.save()
    }
}

private struct EditDetailsView: View {
    @Bindable var book: Book
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                TextField("Title", text: $book.title)
                TextField("Author", text: $book.author)
            }
            .navigationTitle("Edit Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { try? book.modelContext?.save(); dismiss() } } }
        }
        .presentationDetents([.medium])
    }
}

/// Average colour of a book's cover, cached.
@MainActor
enum CoverTint {
    private static var cache: [String: Color] = [:]
    private static let context = CIContext(options: [.workingColorSpace: NSNull()])

    static func color(for book: Book) -> Color? {
        guard book.hasCover else { return nil }
        let key = book.coverURL.path
        if let c = cache[key] { return c }
        guard let img = CoverCache.shared.image(at: book.coverURL), let ci = CIImage(image: img),
              let filter = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: ci, kCIInputExtentKey: CIVector(cgRect: ci.extent)]),
              let out = filter.outputImage else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        context.render(out, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        let c = Color(red: Double(px[0]) / 255, green: Double(px[1]) / 255, blue: Double(px[2]) / 255)
        cache[key] = c
        return c
    }
}

/// Lays out children left to right, wrapping onto new lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, maxX: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > width { x = 0; y += row + spacing; row = 0 }
            x += s.width + spacing
            maxX = max(maxX, x - spacing)
            row = max(row, s.height)
        }
        return CGSize(width: proposal.width ?? maxX, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            row = max(row, s.height)
        }
    }
}

/// A highlight with its colour, text and where it is; tapping opens the book there.
struct HighlightRow: View {
    let annotation: Annotation
    let format: BookFormat
    let onTap: () -> Void

    private var location: String {
        let pct = "\(Int((annotation.progress * 100).rounded()))%"
        if format == .pdf { return "Page \(annotation.pdfPage + 1)" }
        let ch = annotation.chapterTitle.isEmpty ? "Chapter \(annotation.chapterIndex + 1)" : annotation.chapterTitle
        return annotation.progress > 0 ? "\(ch) · \(pct)" : ch
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 2).fill(annotation.color.color).frame(width: 4)
                VStack(alignment: .leading, spacing: 5) {
                    Text("\u{201C}\(annotation.text.trimmed)\u{201D}").font(.subheadline).lineLimit(4).multilineTextAlignment(.leading)
                    Text(location).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the book at this highlight")
    }
}

/// Start and finish dates of a book. Turning Finished on marks the book finished;
/// turning it off puts it back to Reading.
private struct ReadingDatesEditor: View {
    @Bindable var book: Book
    @Environment(\.dismiss) private var dismiss
    @State private var hasStart: Bool
    @State private var start: Date
    @State private var hasFinish: Bool
    @State private var finish: Date

    init(book: Book) {
        self.book = book
        _hasStart = State(initialValue: book.startedDate != nil)
        _start = State(initialValue: book.startedDate ?? Date())
        _hasFinish = State(initialValue: book.status == .finished)
        _finish = State(initialValue: book.finishedDate ?? Date())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Started", isOn: $hasStart.animation())
                    if hasStart {
                        DatePicker("Date", selection: $start, in: ...Date(), displayedComponents: .date)
                    }
                }
                Section {
                    Toggle("Finished", isOn: $hasFinish.animation())
                    if hasFinish {
                        DatePicker("Date", selection: $finish, in: (hasStart ? start : .distantPast)...Date(), displayedComponents: .date)
                    }
                } footer: {
                    Text(book.status == .finished ? "Turning this off puts the book back to Reading." : "Turning this on marks the book as finished.")
                }
            }
            .navigationTitle("Reading Dates")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save(); dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        if hasFinish {
            if book.status != .finished { LibraryActions.setStatus(.finished, for: book) }
            let date = hasStart ? max(finish, start) : finish
            book.finishedDate = date
            // Keep the finished history (stats) in step: its latest entry for this book.
            if let ctx = book.modelContext {
                let id: UUID? = book.id
                let d = FetchDescriptor<FinishedEntry>(predicate: #Predicate { $0.bookID == id }, sortBy: [SortDescriptor(\.date, order: .reverse)])
                if let e = try? ctx.fetch(d).first { e.date = date }
            }
        } else if book.status == .finished {
            LibraryActions.setStatus(.reading, for: book)
        }
        book.startedDate = hasStart ? start : nil
        try? book.modelContext?.save()
    }
}
