import SwiftData
import SwiftUI

enum LibraryBrowse: String, CaseIterable, Identifiable {
    case books, authors, series, tags, want
    var id: String { rawValue }
    var label: String { self == .want ? "Want to Read" : rawValue.capitalized }
    var singular: String {
        switch self {
        case .books: return "book"
        case .authors: return "author"
        case .series: return "series"
        case .tags: return "tag"
        case .want: return "book"
        }
    }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case recent, added, title, author, series, progress
    var id: String { rawValue }
    var label: String {
        switch self {
        case .recent: return "Recently Read"
        case .added: return "Recently Added"
        case .title: return "Title"
        case .author: return "Author"
        case .series: return "Series"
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
    @AppStorage("libraryBrowse") private var browseRaw = LibraryBrowse.books.rawValue
    @Query private var wantList: [WantToRead]
    private var hasWant: Bool { !wantList.isEmpty }
    @EnvironmentObject private var importer: BookImporter

    private var browse: LibraryBrowse { LibraryBrowse(rawValue: browseRaw) ?? .books }

    private var sort: LibrarySort { LibrarySort(rawValue: sortRaw) ?? .recent }

    private var filtered: [Book] {
        switch filter {
        case .all: return books
        case .status(let s): return books.filter { $0.status == s }
        case .collection(let id): return books.filter { $0.collections.contains { $0.id == id } }
        }
    }

    struct BookGroup {
        let name: String
        let books: [Book]
    }

    /// Authors / series / tags with their books.
    private var groups: [BookGroup] {
        var map: [String: [Book]] = [:]
        for b in filtered {
            switch browse {
            case .authors: for a in b.authorList { map[a, default: []].append(b) }
            case .series: if !b.series.isEmpty { map[b.series, default: []].append(b) }
            case .tags: for t in b.tags { map[t, default: []].append(b) }
            case .books, .want: break
            }
        }
        let q = search.trimmed.lowercased()
        let list = map.filter { q.isEmpty || $0.key.lowercased().contains(q) }
            .map { BookGroup(name: $0.key, books: $0.value.sorted { $0.seriesIndex < $1.seriesIndex }) }
        func byName(_ a: BookGroup, _ b: BookGroup) -> Bool { a.name.localizedStandardCompare(b.name) == .orderedAscending }
        func latest(_ g: BookGroup, _ date: (Book) -> Date) -> Date { g.books.map(date).max() ?? .distantPast }
        func done(_ g: BookGroup) -> Double {
            g.books.reduce(0) { $0 + ($1.status == .finished ? 1 : $1.progress) } / Double(max(g.books.count, 1))
        }
        switch sort {
        case .recent:
            return list.sorted { latest($0, { $0.lastOpened ?? $0.addedDate }) > latest($1, { $0.lastOpened ?? $0.addedDate }) }
        case .added:
            return list.sorted { latest($0, \.addedDate) > latest($1, \.addedDate) }
        case .author:
            return list.sorted {
                let a = Self.mainAuthor($0.books), b = Self.mainAuthor($1.books)
                let c = a.localizedStandardCompare(b)
                return c == .orderedSame ? byName($0, $1) : c == .orderedAscending
            }
        case .progress:
            return list.sorted { done($0) == done($1) ? byName($0, $1) : done($0) > done($1) }
        case .title, .series:
            return list.sorted(by: byName)
        }
    }

    static func mainAuthor(_ books: [Book]) -> String {
        let counts = Dictionary(grouping: books.map(\.displayAuthor), by: { $0 })
        return counts.max { $0.value.count < $1.value.count }?.key ?? ""
    }

    private var groupSortLabel: String {
        switch sort {
        case .recent: return "recently read"
        case .added: return "recently added"
        case .author: return "author"
        case .progress: return "progress"
        case .title, .series: return "name"
        }
    }

    private var visible: [Book] {
        var list = filtered
        let q = search.trimmed.lowercased()
        if !q.isEmpty { list = list.filter { $0.title.lowercased().contains(q) || $0.author.lowercased().contains(q) } }
        switch sort {
        case .recent: list.sort { ($0.lastOpened ?? $0.dateAdded) > ($1.lastOpened ?? $1.dateAdded) }
        case .added: list.sort { $0.addedDate > $1.addedDate }
        case .title: list.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .author: list.sort { $0.author.localizedStandardCompare($1.author) == .orderedAscending }
        case .series: list.sort(by: LibraryView.seriesOrder)
        case .progress: list.sort { $0.progress > $1.progress }
        }
        return list
    }

    /// Books in a series first (by series, then number), the rest by title.
    static func seriesOrder(_ a: Book, _ b: Book) -> Bool {
        switch (a.series.isEmpty, b.series.isEmpty) {
        case (false, true): return true
        case (true, false): return false
        case (true, true): return a.title.localizedStandardCompare(b.title) == .orderedAscending
        case (false, false):
            let c = a.series.localizedStandardCompare(b.series)
            if c != .orderedSame { return c == .orderedAscending }
            return a.seriesIndex < b.seriesIndex
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if books.isEmpty {
                    ScrollView { EmptyLibrary() }
                } else {
                    ScrollView {
                        browseBar
                        if browse == .books { filterBar }
                        if browse == .want {
                            WantToReadList(search: search)
                        } else if browse != .books {
                            groupList
                        } else if visible.isEmpty {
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
                    .searchable(text: $search, prompt: browse == .books ? "Title or author" : "Search \(browse.label.lowercased())")
                }
            }
            .navigationTitle(title)
            .toolbar {
                MainToolbar(selection: $selection, books: browse == .books ? visible : [])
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
                        if importer.libraryFolderName != nil {
                            Button { importer.refreshMetadata(context: context) } label: {
                                Label("Refresh Metadata", systemImage: "arrow.triangle.2.circlepath")
                            }
                            .disabled(importer.busy)
                        }
                    } label: { Image(systemName: "line.3.horizontal.decrease.circle") }
                    .accessibilityLabel("Sort and view")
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

    private var browseBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(LibraryBrowse.allCases.filter { $0 != .want || hasWant || browse == .want }) { b in
                    let on = browse == b
                    Button { withAnimation(.snappy) { browseRaw = b.rawValue } } label: {
                        Text(b.label)
                            .font(.subheadline.weight(on ? .bold : .regular))
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .background(on ? Color.accentColor : Color(uiColor: .secondarySystemBackground), in: Capsule())
                            .foregroundStyle(on ? Color.black : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
            .padding(.top, 4)
            .padding(.bottom, browse == .books ? 0 : 8)
        }
    }

    @ViewBuilder private var groupList: some View {
        let items = groups
        if items.isEmpty {
            Text(search.isEmpty ? "No \(browse.label.lowercased()) yet." : "No matches.")
                .foregroundStyle(.secondary).padding(.top, 60)
        } else {
            Text("\(items.count) \(items.count == 1 ? browse.singular : browse.label.lowercased()) · sorted by \(groupSortLabel)")
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
                .padding(.bottom, 2)
            LazyVStack(spacing: 0) {
                ForEach(items, id: \.name) { g in
                    NavigationLink {
                        BookGroupView(kind: browse, name: g.name)
                    } label: {
                        HStack(spacing: 16) {
                            if browse == .series && grid {
                                StackedCovers(books: Array(g.books.prefix(3)))
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(g.name).font(.body.weight(browse == .series ? .semibold : .regular))
                                    .foregroundStyle(.primary).multilineTextAlignment(.leading)
                                if browse == .series {
                                    let top = Self.mainAuthor(g.books)
                                    if !top.isEmpty {
                                        Text(top).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    let read = g.books.filter { $0.status == .finished }.count
                                    HStack(spacing: 8) {
                                        ProgressView(value: Double(read), total: Double(max(g.books.count, 1)))
                                            .tint(.accentColor).frame(width: 90)
                                        Text("\(read) of \(g.books.count) read").font(.caption).foregroundStyle(.secondary)
                                    }
                                    .padding(.top, 5)
                                }
                            }
                            Spacer()
                            if browse != .series { Text("\(g.books.count)").foregroundStyle(.secondary) }
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Divider()
                }
            }
            .padding(.horizontal)
        }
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

/// All books by one author, in one series, or with one tag.
struct BookGroupView: View {
    let kind: LibraryBrowse
    let name: String
    @Query(sort: \Book.title) private var books: [Book]
    @Environment(\.modelContext) private var context
    @State private var infoBook: Book?
    @State private var collectionsBook: Book?
    @State private var deleteBook: Book?

    private var items: [Book] {
        switch kind {
        case .authors:
            return books.filter { $0.authorList.contains(name) }.sorted(by: LibraryView.seriesOrder)
        case .series:
            return books.filter { $0.series == name }.sorted { $0.seriesIndex < $1.seriesIndex }
        case .tags:
            return books.filter { $0.tags.contains(name) }
        case .books, .want:
            return books
        }
    }

    private func caption(_ b: Book) -> String? {
        switch kind {
        case .series:
            guard b.seriesIndex > 0 else { return nil }
            return "Book " + (b.seriesIndex == b.seriesIndex.rounded() ? String(Int(b.seriesIndex)) : String(b.seriesIndex))
        case .authors: return b.seriesLabel
        default: return nil
        }
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 150), spacing: 18, alignment: .top)], spacing: 24) {
                ForEach(items) { book in
                    Button { infoBook = book } label: { BookGridItem(book: book, caption: caption(book)) }
                        .buttonStyle(.plain)
                        .contextMenu {
                            BookMenu(book: book, infoBook: $infoBook, collectionsBook: $collectionsBook, deleteBook: $deleteBook)
                        }
                }
            }
            .padding()
        }
        .navigationTitle(name)
        .sheet(item: $infoBook) { BookInfoView(book: $0) }
        .sheet(item: $collectionsBook) { CollectionPicker(book: $0) }
        .confirmationDialog("Remove this book?", isPresented: Binding(get: { deleteBook != nil }, set: { if !$0 { deleteBook = nil } }), titleVisibility: .visible) {
            Button("Remove", role: .destructive) { if let b = deleteBook { LibraryActions.delete(b, context: context) } }
        } message: { Text("The book and its highlights are deleted from this device.") }
    }
}

/// Up to three covers fanned out, first book in front.
struct StackedCovers: View {
    let books: [Book]
    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(books.enumerated().reversed()), id: \.element.id) { i, b in
                BookCover(book: b)
                    .frame(width: 52)
                    .offset(x: CGFloat(i) * 12, y: CGFloat(2 - min(i, 2)) * 2)
            }
        }
        .frame(width: 76, height: 82, alignment: .topLeading)
    }
}

/// Goodreads "to-read" books that aren't in the library.
struct WantToReadList: View {
    let search: String
    @Query(sort: \WantToRead.added, order: .reverse) private var list: [WantToRead]
    @Environment(\.modelContext) private var context
    @State private var opened: WantToRead?

    private var shown: [WantToRead] {
        let q = search.trimmed.lowercased()
        guard !q.isEmpty else { return list }
        return list.filter { $0.title.lowercased().contains(q) || $0.author.lowercased().contains(q) || $0.series.lowercased().contains(q) }
    }

    var body: some View {
        if shown.isEmpty {
            Text(search.isEmpty ? "Nothing here yet. Import your Goodreads export from Stats." : "No matches.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).padding(40)
        } else {
            Text("\(shown.count) book\(shown.count == 1 ? "" : "s") · not in your library")
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
            LazyVStack(spacing: 0) {
                ForEach(shown) { w in
                    Button { opened = w } label: {
                    HStack(spacing: 14) {
                        WantCover(item: w).frame(width: 46)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(w.title).font(.body.weight(.medium)).lineLimit(2)
                            Text(w.author.isEmpty ? "Unknown author" : w.author).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                            let bits = [w.series, w.year > 0 ? String(w.year) : "", w.pages > 0 ? "\(w.pages) pages" : ""].filter { !$0.isEmpty }
                            if !bits.isEmpty {
                                Text(bits.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) {
                            w.deleteCover()
                            context.delete(w)
                            try? context.save()
                        } label: { Label("Remove from Want to Read", systemImage: "minus.circle") }
                    }
                    Divider().padding(.leading, 60)
                }
            }
            .padding(.horizontal)
            .sheet(item: $opened) { WantToReadDetail(item: $0) }
        }
    }
}

struct WantCover: View {
    let item: WantToRead
    var body: some View {
        Color.clear
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                if item.hasCover, let img = CoverCache.shared.image(at: item.coverURL) {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    GeneratedCover(title: item.title, author: item.author)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }
}

/// Overview of a Want to Read book. Looks the book up online the first time it's opened.
struct WantToReadDetail: View {
    @Bindable var item: WantToRead
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var loading = false
    @State private var failed: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(spacing: 0) {
                        WantCover(item: item).frame(width: 128).shadow(color: .black.opacity(0.35), radius: 16, y: 10)
                        Text(item.title).font(.title2.weight(.heavy)).multilineTextAlignment(.center).padding(.top, 18)
                        Text(item.author.isEmpty ? "Unknown author" : item.author).foregroundStyle(Color.accentColor).padding(.top, 4)
                        if !item.series.isEmpty {
                            Text(item.series).font(.subheadline).foregroundStyle(.secondary).padding(.top, 2)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 24)
                    .padding(.top, 8)

                    facts.padding(.horizontal).padding(.top, 20)

                    if loading {
                        HStack(spacing: 10) { ProgressView(); Text("Looking up this book…").foregroundStyle(.secondary) }
                            .frame(maxWidth: .infinity).padding(.top, 28)
                    } else if let failed {
                        VStack(spacing: 10) {
                            Text(failed).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            Button("Try Again") { Task { await load(force: true) } }
                        }
                        .frame(maxWidth: .infinity).padding(.top, 28).padding(.horizontal)
                    } else if item.fetched != nil && !item.foundOnline {
                        Text("No information found online for this book.")
                            .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 28)
                    }

                    if !item.summary.isEmpty {
                        block("About") { Text(item.summary).foregroundStyle(.secondary).lineSpacing(3).textSelection(.enabled) }
                    }
                    if !item.categories.isEmpty {
                        block("Categories") {
                            FlowLayout(spacing: 8) {
                                ForEach(item.categories, id: \.self) { c in
                                    Text(c).font(.subheadline).padding(.horizontal, 12).padding(.vertical, 6)
                                        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                                }
                            }
                        }
                    }
                    detailsCard
                    if item.fetched != nil && item.foundOnline {
                        Text(item.sources.isEmpty ? "Cover from Open Library." : "Information from \(item.sources).")
                            .font(.caption).foregroundStyle(.secondary).padding(.horizontal).padding(.top, 16)
                    }
                }
                .padding(.bottom, 32)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel("Close")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { Task { await load(force: true) } } label: { Label("Look Up Again", systemImage: "arrow.clockwise") }
                        Button(role: .destructive) {
                            item.deleteCover()
                            context.delete(item)
                            try? context.save()
                            dismiss()
                        } label: { Label("Remove from Want to Read", systemImage: "minus.circle") }
                    } label: { Image(systemName: "ellipsis") }
                    .accessibilityLabel("More")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .task { await load(force: false) }
        }
    }

    private func load(force: Bool) async {
        guard force || item.fetched == nil, !loading else { return }
        loading = true
        failed = nil
        do {
            try await BookInfoFetcher.fetch(item)
        } catch {
            failed = "Couldn't look up this book. Check your connection."
        }
        loading = false
    }

    private var facts: some View {
        let cells: [(String, String)] = [
            ("PAGES", item.pages > 0 ? "\(item.pages)" : "—"),
            ("YEAR", item.year > 0 ? String(item.year) : "—"),
            ("RATING", item.rating > 0 ? String(format: "%.1f", item.rating) : "—"),
            ("LANGUAGE", item.language.isEmpty ? "—" : OPFMetadata.languageName(item.language)),
        ]
        return HStack(spacing: 0) {
            ForEach(Array(cells.enumerated()), id: \.offset) { i, c in
                if i > 0 { Divider().frame(height: 30) }
                VStack(spacing: 3) {
                    Text(c.0).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                    Text(c.1).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, 12)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func block<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content()
        }
        .padding(.horizontal)
        .padding(.top, 22)
    }

    @ViewBuilder private var detailsCard: some View {
        let rows: [(String, String)] = [
            ("Publisher", item.publisher),
            ("Published", item.published),
            ("Ratings", item.ratingsCount > 0 ? "\(item.ratingsCount)" : ""),
            ("ISBN", item.isbn),
            ("Added on Goodreads", item.added.formatted(date: .abbreviated, time: .omitted)),
        ].filter { !$0.1.isEmpty }
        block("Details") {
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                    HStack(alignment: .firstTextBaseline) {
                        Text(r.0).foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Text(r.1).multilineTextAlignment(.trailing).textSelection(.enabled)
                    }
                    .font(.subheadline)
                    .padding(.vertical, 12)
                    if i < rows.count - 1 { Divider() }
                }
            }
            .padding(.horizontal, 16)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}
