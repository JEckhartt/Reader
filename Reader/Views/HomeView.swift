import SwiftData
import SwiftUI

struct HomeView: View {
    @Query(sort: \Book.dateAdded, order: .reverse) private var books: [Book]
    @EnvironmentObject private var app: AppState
    @Environment(\.modelContext) private var context
    @AppStorage("libraryBrowse") private var browseRaw = LibraryBrowse.books.rawValue
    @State private var infoBook: Book?
    @State private var collectionsBook: Book?
    @State private var deleteBook: Book?
    @State private var selection: Set<UUID>?
    @State private var shownCard: UUID?

    /// Books being read, most recently opened first. The Continue card pages through these.
    private var reading: [Book] {
        books.filter { $0.status == .reading }
            .sorted { ($0.lastOpened ?? .distantPast) > ($1.lastOpened ?? .distantPast) }
    }

    /// For each series you've started, the first unread book after the furthest one you've read or are reading.
    private var nextInSeries: [Book] {
        let grouped = Dictionary(grouping: books.filter { !$0.series.isEmpty }, by: \.series)
        var out: [(book: Book, recent: Date)] = []
        for (_, list) in grouped {
            let started = list.filter { $0.status != .unread }
            guard let furthest = started.map(\.seriesIndex).max() else { continue }
            guard let next = list.filter({ $0.status == .unread && $0.seriesIndex > furthest })
                .min(by: { $0.seriesIndex < $1.seriesIndex }) else { continue }
            let recent = started.compactMap { $0.lastOpened ?? $0.finishedDate }.max() ?? .distantPast
            out.append((next, recent))
        }
        return out.sorted { $0.recent > $1.recent }.map(\.book)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    if books.isEmpty {
                        EmptyLibrary()
                    } else {
                        VStack(spacing: 12) {
                            if !reading.isEmpty { continueCarousel(reading) }
                            GoalStrip().padding(.horizontal)
                        }
                        shelf("Next in your series", nextInSeries, seeAll: {
                            browseRaw = LibraryBrowse.series.rawValue
                            app.tab = .library
                        })
                        shelf("Recently Added", Array(books.sorted { $0.addedDate > $1.addedDate }.prefix(12)))
                        shelf("Unread", books.filter { $0.status == .unread && !$0.isDNF })
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .navigationTitle("Reading Now")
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

    /// Swipe sideways through the books you're reading.
    private func continueCarousel(_ list: [Book]) -> some View {
        VStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(list) { book in
                        ContinueCard(book: book) {
                            if !selection.toggle(book.id) { app.open(book) }
                        }
                        .selectionBadge(selection, book.id)
                        .contextMenu { if selection == nil { menu(book) } }
                        .containerRelativeFrame(.horizontal)
                        .id(book.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $shownCard)
            .contentMargins(.horizontal, 16, for: .scrollContent)
            if list.count > 8 {
                let i = (list.firstIndex { $0.id == (shownCard ?? list.first?.id) } ?? 0) + 1
                Text("\(i) of \(list.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            } else if list.count > 1 {
                let current = shownCard ?? list.first?.id
                HStack(spacing: 7) {
                    ForEach(list) { b in
                        Circle()
                            .fill(b.id == current ? Color.accentColor : Color.secondary.opacity(0.35))
                            .frame(width: 7, height: 7)
                    }
                }
                .accessibilityHidden(true)
            }
        }
    }

    private func tap(_ book: Book) {
        if !selection.toggle(book.id) { infoBook = book }
    }

    @ViewBuilder private func shelf(_ title: String, _ items: [Book], seeAll: (() -> Void)? = nil) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.title3.weight(.bold))
                    Spacer()
                    if let seeAll { Button("See all", action: seeAll).font(.subheadline) }
                }
                .padding(.horizontal)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(items) { book in
                            Button { tap(book) } label: {
                                BookGridItem(book: book, caption: seeAll != nil ? book.seriesLabel : nil)
                                    .selectionBadge(selection, book.id)
                                    .frame(width: 108)
                            }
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
            VStack(spacing: 16) {
                HStack(alignment: .center, spacing: 16) {
                    BookCover(book: book).frame(width: 104)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("CONTINUE").font(.caption.weight(.bold)).tracking(1).foregroundStyle(Color.accentColor)
                        Text(book.title).font(.title3.weight(.bold)).lineLimit(3).multilineTextAlignment(.leading)
                        Text(book.displayAuthor).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        if !book.currentChapterTitle.isEmpty {
                            Text(book.currentChapterTitle).font(.footnote).foregroundStyle(.secondary).lineLimit(1).padding(.top, 8)
                        }
                        if book.chapterMinutesLeft >= 0 {
                            Text(book.chapterMinutesLeft <= 1 ? "Less than a minute left in chapter" : "\(book.chapterMinutesLeft) min left in chapter")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(Color.accentColor)
                }
                HStack(spacing: 12) {
                    ProgressView(value: book.progress).tint(.accentColor)
                    Text(book.percentText).font(.footnote.weight(.semibold)).monospacedDigit()
                }
            }
            .padding(18)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Continue reading \(book.title)")
    }
}

/// "7 of 12 in 2026 ─── 5-day streak"
struct GoalStrip: View {
    @Query private var finished: [FinishedEntry]
    @Query private var days: [ReadingDay]
    @AppStorage("yearlyGoal") private var goal = 12
    @EnvironmentObject private var app: AppState

    var body: some View {
        let year = Calendar.current.component(.year, from: Date())
        let done = finished.filter { Calendar.current.component(.year, from: $0.date) == year }.count
        let streak = StatsMath.streaks(days).current
        Button { app.tab = .stats } label: {
            HStack(spacing: 12) {
                Text("\(done) of \(goal) in \(String(year))").font(.subheadline.weight(.semibold)).lineLimit(1).fixedSize()
                ProgressView(value: Double(min(done, goal)), total: Double(max(goal, 1))).tint(.accentColor)
                if streak > 0 {
                    Text("\(streak)-day streak").font(.footnote).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Color(uiColor: .secondarySystemBackground).opacity(0.6), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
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

    var body: some ToolbarContent {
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
                MainMenu()
            }
        }
    }
}

/// The ⋯ menu: adding books and Settings.
struct MainMenu: View {
    @EnvironmentObject private var app: AppState
    var body: some View {
        Menu {
            AddBooksMenuItems()
            Divider()
            Button { app.showSettings = true } label: { Label("Settings", systemImage: "gearshape") }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("More")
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
