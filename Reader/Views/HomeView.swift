import SwiftData
import SwiftUI

struct HomeView: View {
    @Query(sort: \Book.dateAdded, order: .reverse) private var books: [Book]
    @EnvironmentObject private var app: AppState
    @Environment(\.modelContext) private var context
    @State private var infoBook: Book?
    @State private var collectionsBook: Book?
    @State private var deleteBook: Book?
    @State private var selection: Set<UUID>?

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
                            ContinueCard(book: book) { tap(book) }
                                .selectionBadge(selection, book.id)
                                .contextMenu { if selection == nil { menu(book) } }
                        }
                        shelf("Reading", reading)
                        shelf("Recently Added", Array(books.sorted { $0.addedDate > $1.addedDate }.prefix(12)))
                        shelf("Unread", books.filter { $0.status == .unread })
                    }
                }
                .padding(.vertical, 12)
            }
            .navigationTitle("Home")
            .toolbar { MainToolbar(selection: $selection, books: books) }
            .sheet(item: $infoBook) { BookInfoView(book: $0) }
            .sheet(item: $collectionsBook) { CollectionPicker(book: $0) }
            .confirmationDialog("Remove this book?", isPresented: Binding(get: { deleteBook != nil }, set: { if !$0 { deleteBook = nil } }), titleVisibility: .visible) {
                Button("Remove", role: .destructive) { if let b = deleteBook { LibraryActions.delete(b, context: context) } }
            } message: { Text("The book and its highlights are deleted from this device.") }
        }
    }

    @ViewBuilder private func menu(_ book: Book) -> some View {
        BookMenu(book: book, infoBook: $infoBook, collectionsBook: $collectionsBook, deleteBook: $deleteBook) {
            selection = [book.id]
        }
    }

    private func tap(_ book: Book) {
        if !selection.toggle(book.id) { infoBook = book }
    }

    @ViewBuilder private func shelf(_ title: String, _ items: [Book]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.title3.weight(.bold)).padding(.horizontal)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(items) { book in
                            Button { tap(book) } label: { BookGridItem(book: book).selectionBadge(selection, book.id).frame(width: 112) }
                                .buttonStyle(.plain)
                                .contextMenu { if selection == nil { menu(book) } }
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
    let action: () -> Void

    var body: some View {
        Button(action: action) {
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
            Text("Add EPUB, Kindle (MOBI/AZW3), PDF or TXT books from Files or a folder.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Menu { AddBooksMenuItems() } label: { Label("Add Books", systemImage: "plus").padding(.horizontal, 8) }
                .buttonStyle(.borderedProminent)
                .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 40)
        .padding(.top, 120)
    }
}

struct MainToolbar: ToolbarContent {
    /// nil when not selecting.
    @Binding var selection: Set<UUID>?
    /// The books "Select All" applies to.
    let books: [Book]
    @EnvironmentObject private var app: AppState

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button { app.showSettings = true } label: { Image(systemName: "gearshape") }
        }
        if let current = selection {
            ToolbarItem(placement: .topBarLeading) {
                let all = !books.isEmpty && books.allSatisfy { current.contains($0.id) }
                Button(all ? "Deselect All" : "Select All") {
                    selection = all ? [] : Set(books.map(\.id))
                }
            }
            ToolbarItem(placement: .topBarLeading) {
                DeleteSelectedButton(selection: $selection)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { selection = nil }.fontWeight(.semibold)
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                Menu { AddBooksMenuItems() } label: { Image(systemName: "plus") }
            }
        }
    }
}

private struct DeleteSelectedButton: View {
    @Binding var selection: Set<UUID>?
    @Environment(\.modelContext) private var context
    @Query private var allBooks: [Book]
    @State private var confirm = false

    private var count: Int { selection?.count ?? 0 }

    var body: some View {
        Button("Delete", role: .destructive) { confirm = true }
            .tint(.red)
            .disabled(count == 0)
            .confirmationDialog(count == 1 ? "Remove 1 book?" : "Remove \(count) books?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Remove", role: .destructive) {
                    let ids = selection ?? []
                    for book in allBooks where ids.contains(book.id) {
                        LibraryActions.delete(book, context: context)
                    }
                    selection = nil
                }
            } message: { Text("The books and their highlights are deleted from this device.") }
    }
}
