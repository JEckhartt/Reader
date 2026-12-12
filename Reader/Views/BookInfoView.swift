import SwiftData
import SwiftUI

struct BookInfoView: View {
    @Bindable var book: Book
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss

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
                    Picker("Status", selection: Binding(get: { book.status }, set: { LibraryActions.setStatus($0, for: book) })) {
                        ForEach(ReadingStatus.allCases) { Text($0.label).tag($0) }
                    }
                    LabeledContent("Progress", value: book.percentText)
                    LabeledContent("Added", value: book.dateAdded.formatted(date: .abbreviated, time: .omitted))
                    if let d = book.lastOpened { LabeledContent("Last read", value: d.formatted(.relative(presentation: .named))) }
                    if !book.publisher.isEmpty { LabeledContent("Publisher", value: book.publisher) }
                    if !book.language.isEmpty { LabeledContent("Language", value: book.language) }
                    LabeledContent("Highlights", value: "\(book.highlights.count)")
                    LabeledContent("Bookmarks", value: "\(book.bookmarks.count)")
                }
                if !book.summary.isEmpty {
                    Section("Description") { Text(book.summary).font(.callout) }
                }
            }
            .navigationTitle("Book Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
