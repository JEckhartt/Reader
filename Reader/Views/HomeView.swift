import SwiftData
import SwiftUI

struct HomeView: View {
    @Query(sort: \Book.dateAdded, order: .reverse) private var books: [Book]
    @EnvironmentObject private var app: AppState
    @Environment(\.modelContext) private var context
    @State private var infoBook: Book?
    @State private var collectionsBook: Book?
    @State private var deleteBook: Book?

    private var current: Book? {
        books.filter { $0.status == .reading && $0.lastOpened != nil }
            .max { ($0.lastOpened ?? .distantPast) < ($1.lastOpened ?? .distantPast) }
    }

    private var reading: [Book] {
        books.filter { $0.status == .reading && $0.id != current?.id }
            .sorted { ($0.lastOpened ?? .distantPast) > ($1.lastOpened ?? .distantPast) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    if books.isEmpty {
                        EmptyLibrary()
                    } else {
                        if let book = current {
                            ContinueCard(book: book)
                                .contextMenu { menu(book) }
                        }
                        shelf("Reading", reading)
                        shelf("Recently Added", Array(books.prefix(12)))
                        shelf("Want to Read", books.filter { $0.status == .unread })
                    }
                }
                .padding(.vertical, 12)
            }
            .navigationTitle("Home")
            .toolbar { MainToolbar() }
            .sheet(item: $infoBook) { BookInfoView(book: $0) }
            .sheet(item: $collectionsBook) { CollectionPicker(book: $0) }
            .confirmationDialog("Remove this book?", isPresented: Binding(get: { deleteBook != nil }, set: { if !$0 { deleteBook = nil } }), titleVisibility: .visible) {
                Button("Remove", role: .destructive) { if let b = deleteBook { LibraryActions.delete(b, context: context) } }
            } message: { Text("The book and its highlights are deleted from this device.") }
        }
    }

    @ViewBuilder private func menu(_ book: Book) -> some View {
        BookMenu(book: book, infoBook: $infoBook, collectionsBook: $collectionsBook, deleteBook: $deleteBook)
    }

    @ViewBuilder private func shelf(_ title: String, _ items: [Book]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.title3.weight(.bold)).padding(.horizontal)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(items) { book in
                            Button { app.open(book) } label: { BookGridItem(book: book).frame(width: 112) }
                                .buttonStyle(.plain)
                                .contextMenu { menu(book) }
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }
}

struct ContinueCard: View {
    let book: Book
    @EnvironmentObject private var app: AppState

    var body: some View {
        Button { app.open(book) } label: {
            HStack(alignment: .bottom, spacing: 18) {
                BookCover(book: book).frame(width: 110)
                VStack(alignment: .leading, spacing: 6) {
                    Text("CONTINUE").font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
                    Text(book.title).font(.title3.weight(.semibold)).lineLimit(3).multilineTextAlignment(.leading)
                    Text(book.displayAuthor).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 8)
                    ProgressView(value: book.progress).tint(.accentColor)
                    Text("\(book.percentText) read").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(16)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal)
        }
        .buttonStyle(.plain)
    }
}

struct EmptyLibrary: View {
    @EnvironmentObject private var app: AppState
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "books.vertical").font(.system(size: 48)).foregroundStyle(.tertiary)
            Text("No books yet").font(.title3.weight(.semibold))
            Text("Add EPUB, Kindle (MOBI/AZW3), PDF or TXT books from Files, a folder or a .zip archive.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button { app.showImport = true } label: { Label("Add Books", systemImage: "plus").padding(.horizontal, 8) }
                .buttonStyle(.borderedProminent)
                .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 40)
        .padding(.top, 120)
    }
}

struct MainToolbar: ToolbarContent {
    @EnvironmentObject private var app: AppState
    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button { app.showSettings = true } label: { Image(systemName: "gearshape") }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { app.showImport = true } label: { Image(systemName: "plus") }
        }
    }
}
