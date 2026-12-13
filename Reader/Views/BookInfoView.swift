import SwiftData
import SwiftUI

struct BookInfoView: View {
    @Bindable var book: Book
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss

    private var meta: BookMetadata { book.extraMetadata }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(alignment: .top, spacing: 16) {
                        BookCover(book: book).frame(width: 96)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(book.title).font(.headline)
                            Text(book.displayAuthor).foregroundStyle(.secondary)
                            Text("\(book.format.label) · \(ByteCountFormatter.string(fromByteCount: book.fileSize, countStyle: .file))")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer(minLength: 4)
                            Button {
                                dismiss()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { app.open(book) }
                            } label: { Text(book.progress > 0 ? "Continue" : "Read").frame(minWidth: 90) }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(.vertical, 6)
                }
                Section("Details") {
                    TextField("Title", text: $book.title)
                    TextField("Author", text: $book.author)
                    if meta.authors.count > 3 {
                        LabeledContent("All authors") { Text(meta.authors.joined(separator: " & ")).multilineTextAlignment(.trailing) }
                    }
                    if !meta.series.isEmpty {
                        LabeledContent("Series", value: meta.seriesIndex.isEmpty ? meta.series : "\(meta.series) #\(meta.seriesIndex)")
                    }
                    if let r = meta.rating { LabeledContent("Rating", value: OPFMetadata.stars(r)) }
                    if let d = meta.published { LabeledContent("Published", value: d.formatted(date: .abbreviated, time: .omitted)) }
                    Picker("Status", selection: Binding(get: { book.status }, set: { LibraryActions.setStatus($0, for: book) })) {
                        ForEach(ReadingStatus.allCases) { Text($0.label).tag($0) }
                    }
                    LabeledContent("File") {
                        Text(book.sourceFileName.isEmpty ? book.format.label : "\(book.sourceFileName)")
                            .multilineTextAlignment(.trailing).textSelection(.enabled)
                    }
                    LabeledContent("Progress", value: book.percentText)
                    LabeledContent("Added", value: book.dateAdded.formatted(date: .abbreviated, time: .omitted))
                    if let d = book.lastOpened { LabeledContent("Last read", value: d.formatted(.relative(presentation: .named))) }
                    if !book.publisher.isEmpty { LabeledContent("Publisher", value: book.publisher) }
                    if !book.language.isEmpty { LabeledContent("Language", value: OPFMetadata.languageName(book.language)) }
                    LabeledContent("Highlights", value: "\(book.highlights.count)")
                    if !book.highlights.isEmpty {
                        ShareLink(item: book.highlightsMarkdown, subject: Text(book.title)) {
                            Label("Export Highlights", systemImage: "square.and.arrow.up")
                        }
                    }
                    if book.readingSeconds >= 60 {
                        LabeledContent("Time read", value: StatsView.duration(book.readingSeconds))
                    }
                    LabeledContent("Bookmarks", value: "\(book.bookmarks.count)")
                }
                if !book.summary.isEmpty {
                    Section("Description") { Text(book.summary).font(.callout) }
                }
                if !meta.tags.isEmpty {
                    Section("Tags") { Text(meta.tags.joined(separator: " · ")).font(.callout) }
                }
                fields("Contributors", meta.contributors)
                fields("Identifiers", meta.identifiers, copyable: true)
                if !meta.titleSort.isEmpty || !meta.authorSort.isEmpty || meta.calibreAdded != nil || !meta.custom.isEmpty {
                    Section("Calibre") {
                        if !meta.titleSort.isEmpty { LabeledContent("Title sort", value: meta.titleSort) }
                        if !meta.authorSort.isEmpty { LabeledContent("Author sort", value: meta.authorSort) }
                        if let d = meta.calibreAdded { LabeledContent("Added to Calibre", value: d.formatted(date: .abbreviated, time: .omitted)) }
                        ForEach(meta.custom, id: \.self) { field in row(field) }
                    }
                }
                fields("Other", meta.other)
                if !meta.rights.isEmpty {
                    Section("Rights") { Text(meta.rights).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Book Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    @ViewBuilder private func fields(_ title: String, _ items: [BookMetadata.Field], copyable: Bool = false) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items, id: \.self) { field in row(field, copyable: copyable) }
            }
        }
    }

    private func row(_ field: BookMetadata.Field, copyable: Bool = false) -> some View {
        LabeledContent(field.label) {
            Text(field.value).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .contextMenu {
            Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = field.value }
        }
    }
}
