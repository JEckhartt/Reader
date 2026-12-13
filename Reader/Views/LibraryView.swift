import SwiftData
import SwiftUI

enum LibrarySort: String, CaseIterable, Identifiable {
    case recent, added, title, author, progress
    var id: String { rawValue }
    var label: String {
        switch self {
        case .recent: return "Recently Read"
        case .added: return "Recently Added"
        case .title: return "Title"
        case .author: return "Author"
        case .progress: return "Progress"
        }
    }
}

enum LibraryFilter: Hashable {
    case all
    case status(ReadingStatus)
    case collection(UUID)
}

struct LibraryView: View {
    @Query(sort: \Book.dateAdded, order: .reverse) private var books: [Book]
    @Query(sort: \BookCollection.name) private var collections: [BookCollection]
    @EnvironmentObject private var app: AppState
    @Environment(\.modelContext) private var context
    @AppStorage("libraryGrid") private var grid = true
    @AppStorage("librarySort") private var sortRaw = LibrarySort.recent.rawValue
    @State private var filter: LibraryFilter = .all
    @State private var search = ""
    @State private var infoBook: Book?
    @State private var collectionsBook: Book?
    @State private var deleteBook: Book?
    @State private var manageCollections = false
    @State private var selection: Set<UUID>?

    private var sort: LibrarySort { LibrarySort(rawValue: sortRaw) ?? .recent }

    private var visible: [Book] {
        var list = books
        switch filter {
        case .all: break
        case .status(let s): list = list.filter { $0.status == s }
        case .collection(let id): list = list.filter { $0.collections.contains { $0.id == id } }
        }
        let q = search.trimmed.lowercased()
        if !q.isEmpty { list = list.filter { $0.title.lowercased().contains(q) || $0.author.lowercased().contains(q) } }
        switch sort {
        case .recent: list.sort { ($0.lastOpened ?? $0.dateAdded) > ($1.lastOpened ?? $1.dateAdded) }
        case .added: list.sort { $0.dateAdded > $1.dateAdded }
        case .title: list.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .author: list.sort { $0.author.localizedStandardCompare($1.author) == .orderedAscending }
        case .progress: list.sort { $0.progress > $1.progress }
        }
        return list
    }

    var body: some View {
        NavigationStack {
            Group {
                if books.isEmpty {
                    ScrollView { EmptyLibrary() }
                } else {
                    ScrollView {
                        filterBar
                        if visible.isEmpty {
                            Text(search.isEmpty ? "Nothing here yet." : "No matches.")
                                .foregroundStyle(.secondary).padding(.top, 60)
                        } else if grid {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 150), spacing: 18, alignment: .top)], spacing: 24) {
                                ForEach(visible) { book in
                                    Button { tap(book) } label: { BookGridItem(book: book).selectionBadge(selection, book.id) }
                                        .buttonStyle(.plain)
                                        .contextMenu { if selection == nil { menu(book) } }
                                }
                            }
                            .padding(.horizontal)
                            .padding(.bottom, 24)
                        } else {
                            LazyVStack(spacing: 0) {
                                ForEach(visible) { book in
                                    Button { tap(book) } label: { BookListRow(book: book).selectionBadge(selection, book.id).frame(maxWidth: .infinity, alignment: .leading) }
                                        .buttonStyle(.plain)
                                        .contextMenu { if selection == nil { menu(book) } }
                                    Divider().padding(.leading, 76)
                                }
                            }
                            .padding(.horizontal)
                        }
                    }
                    .searchable(text: $search, prompt: "Title or author")
                }
            }
            .navigationTitle(title)
            .toolbar {
                MainToolbar(selection: $selection, books: visible)
                if selection == nil { ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Sort", selection: $sortRaw) {
                            ForEach(LibrarySort.allCases) { Text($0.label).tag($0.rawValue) }
                        }
                        Divider()
                        Button { grid.toggle() } label: {
                            Label(grid ? "Show as List" : "Show as Grid", systemImage: grid ? "list.bullet" : "square.grid.2x2")
                        }
                        Button { manageCollections = true } label: { Label("Edit Collections", systemImage: "rectangle.stack") }
                    } label: { Image(systemName: "ellipsis.circle") }
                } }
            }
            .sheet(item: $infoBook) { BookInfoView(book: $0) }
            .sheet(item: $collectionsBook) { CollectionPicker(book: $0) }
            .sheet(isPresented: $manageCollections) { CollectionsManager() }
            .confirmationDialog("Remove this book?", isPresented: Binding(get: { deleteBook != nil }, set: { if !$0 { deleteBook = nil } }), titleVisibility: .visible) {
                Button("Remove", role: .destructive) { if let b = deleteBook { LibraryActions.delete(b, context: context) } }
            } message: { Text("The book and its highlights are deleted from this device.") }
        }
    }

    private var title: String {
        switch filter {
        case .all: return "Library"
        case .status(let s): return s.label
        case .collection(let id): return collections.first { $0.id == id }?.name ?? "Library"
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

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("All", .all)
                ForEach(ReadingStatus.allCases) { chip($0.label, .status($0)) }
                ForEach(collections) { c in chip(c.name, .collection(c.id)) }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
    }

    private func chip(_ label: String, _ f: LibraryFilter) -> some View {
        let on = filter == f
        return Button { withAnimation(.snappy) { filter = f } } label: {
            Text(label)
                .font(.subheadline.weight(on ? .semibold : .regular))
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(on ? Color.accentColor : Color(uiColor: .secondarySystemBackground), in: Capsule())
                .foregroundStyle(on ? Color.black : Color.primary)
        }
        .buttonStyle(.plain)
    }
}

struct CollectionPicker: View {
    let book: Book
    @Query(sort: \BookCollection.name) private var collections: [BookCollection]
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(collections) { c in
                        let member = book.collections.contains { $0.id == c.id }
                        Button {
                            if member { book.collections.removeAll { $0.id == c.id } } else { book.collections.append(c) }
                            try? context.save()
                        } label: {
                            HStack {
                                Text(c.name).foregroundStyle(.primary)
                                Spacer()
                                if member { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                            }
                        }
                    }
                }
                Section {
                    HStack {
                        TextField("New collection", text: $newName).onSubmit(add)
                        Button("Add", action: add).disabled(newName.trimmed.isEmpty)
                    }
                }
            }
            .navigationTitle("Collections")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func add() {
        let name = newName.trimmed
        guard !name.isEmpty else { return }
        let c = BookCollection(name: name)
        context.insert(c)
        book.collections.append(c)
        try? context.save()
        newName = ""
    }
}

struct CollectionsManager: View {
    @Query(sort: \BookCollection.name) private var collections: [BookCollection]
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(collections) { c in
                        CollectionRow(collection: c)
                    }
                    .onDelete { idx in
                        for i in idx { context.delete(collections[i]) }
                        try? context.save()
                    }
                } footer: { Text("Deleting a collection keeps its books.") }
                Section {
                    HStack {
                        TextField("New collection", text: $newName)
                        Button("Add") {
                            context.insert(BookCollection(name: newName.trimmed))
                            try? context.save()
                            newName = ""
                        }
                        .disabled(newName.trimmed.isEmpty)
                    }
                }
            }
            .navigationTitle("Collections")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

private struct CollectionRow: View {
    @Bindable var collection: BookCollection
    var body: some View {
        HStack {
            TextField("Name", text: $collection.name)
            Text("\(collection.books.count)").foregroundStyle(.secondary)
        }
    }
}
