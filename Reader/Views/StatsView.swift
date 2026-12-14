import SwiftData
import SwiftUI
import UniformTypeIdentifiers

enum StatsMath {
    /// Consecutive days with at least a minute of reading, ending today (or yesterday), and the longest run.
    static func streaks(_ days: [ReadingDay]) -> (current: Int, longest: Int) {
        let cal = Calendar.current
        var byDay: [String: Double] = [:]
        for d in days { byDay[d.day, default: 0] += d.seconds }
        let read = Set(byDay.filter { $0.value >= 60 }.keys)
        var current = 0
        var day = Date()
        if !read.contains(ReadingDay.key(for: day)) { day = cal.date(byAdding: .day, value: -1, to: day)! }
        while read.contains(ReadingDay.key(for: day)) {
            current += 1
            day = cal.date(byAdding: .day, value: -1, to: day)!
        }
        let dates = read.compactMap { ReadingDay.date(from: $0) }.sorted()
        var longest = 0, run = 0
        var prev: Date?
        for d in dates {
            if let p = prev, cal.dateComponents([.day], from: p, to: d).day == 1 { run += 1 } else { run = 1 }
            longest = max(longest, run)
            prev = d
        }
        return (current, longest)
    }

    static func seconds(_ days: [ReadingDay], since start: Date) -> Double {
        let key = ReadingDay.key(for: start)
        return days.filter { $0.day >= key }.reduce(0) { $0 + $1.seconds }
    }
}

struct StatsView: View {
    @Query private var days: [ReadingDay]
    @Query private var books: [Book]
    @Query(sort: \FinishedEntry.date, order: .reverse) private var finished: [FinishedEntry]
    @AppStorage("yearlyGoal") private var goal = 12
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var importer: BookImporter
    @Environment(\.modelContext) private var context
    @State private var confirmImport = false
    @State private var pickCSV = false
    @State private var editGoal = false

    private var calendar: Calendar { .current }
    private var thisYear: Int { calendar.component(.year, from: Date()) }

    private var finishedPerYear: [(year: Int, count: Int)] {
        var c: [Int: Int] = [:]
        for e in finished { c[calendar.component(.year, from: e.date), default: 0] += 1 }
        return c.map { (year: $0.key, count: $0.value) }.sorted { $0.year > $1.year }
    }

    private var topBooks: [Book] {
        books.filter { $0.readingSeconds >= 60 }.sorted { $0.readingSeconds > $1.readingSeconds }.prefix(5).map { $0 }
    }

    private var weeksLeft: Int {
        let now = Date()
        guard let end = calendar.dateInterval(of: .year, for: now)?.end else { return 0 }
        return max(0, (calendar.dateComponents([.day], from: now, to: end).day ?? 0) / 7)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    goalCard
                    tiles
                    if !finishedPerYear.isEmpty { perYear.padding(.top, 10) }
                    timeCard.padding(.top, 10)
                    if !topBooks.isEmpty { topCard.padding(.top, 10) }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .navigationTitle("Stats")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { editGoal = true } label: { Label("Change Goal", systemImage: "target") }
                        Button { confirmImport = true } label: { Label("Import Goodreads CSV", systemImage: "square.and.arrow.down") }
                        Divider()
                        Button { app.showSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel("More")
                }
            }
            .sheet(isPresented: $editGoal) {
                NavigationStack {
                    Form {
                        Stepper("\(goal) books in \(String(thisYear))", value: $goal, in: 1...365)
                    }
                    .navigationTitle("Reading Goal")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { editGoal = false } } }
                }
                .presentationDetents([.height(200)])
            }
            .confirmationDialog("Import Goodreads CSV?", isPresented: $confirmImport, titleVisibility: .visible) {
                Button("Choose File") { pickCSV = true }
            } message: {
                Text("Your finished-books history is replaced by the file. Reading time isn't changed.")
            }
            .fileImporter(isPresented: $pickCSV, allowedContentTypes: [.commaSeparatedText, .plainText, .data]) { result in
                guard case .success(let url) = result else { return }
                do {
                    let r = try GoodreadsImport.run(url, context: context)
                    var parts = ["Imported \(r.imported) finished book\(r.imported == 1 ? "" : "s")"]
                    if r.noDate > 0 { parts.append("\(r.noDate) read without a date: finished, no date") }
                    if !r.dnfTagged.isEmpty { parts.append("\(r.dnfTagged.count) tagged “\(FinishedLog.dnfTag)”") }
                    if r.unfinished > 0 { parts.append("\(r.unfinished) wrongly finished book\(r.unfinished == 1 ? "" : "s") put back") }
                    importer.show(parts.joined(separator: " · "), seconds: 10)
                } catch {
                    importer.show(error.localizedDescription)
                }
            }
        }
    }

    private var card: some ShapeStyle { Color(uiColor: .secondarySystemBackground) }

    private var goalCard: some View {
        let done = finished.filter { calendar.component(.year, from: $0.date) == thisYear }.count
        let left = max(0, goal - done)
        return Button { editGoal = true } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text("\(String(thisYear)) reading goal").font(.footnote).foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(done)").font(.system(size: 52, weight: .heavy)).tracking(-1.5)
                    Text("of \(goal) books").font(.headline.weight(.regular)).foregroundStyle(.secondary)
                }
                .padding(.top, 2)
                ProgressView(value: Double(min(done, goal)), total: Double(max(goal, 1)))
                    .tint(.accentColor)
                    .scaleEffect(x: 1, y: 2, anchor: .center)
                    .padding(.top, 12)
                Text(left == 0 ? "Goal reached" : "\(left) to go · \(weeksLeft) week\(weeksLeft == 1 ? "" : "s") left in the year")
                    .font(.footnote).foregroundStyle(.secondary).padding(.top, 10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .background(card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var tiles: some View {
        let s = StatsMath.streaks(days)
        let week = StatsMath.seconds(days, since: calendar.dateInterval(of: .weekOfYear, for: Date())?.start ?? Date())
        return HStack(spacing: 10) {
            tile("Streak", s.current == 1 ? "1 day" : "\(s.current) days")
            tile("Longest", s.longest == 1 ? "1 day" : "\(s.longest) days")
            tile("This week", Self.short(week))
        }
    }

    private func tile(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.bold)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var perYear: some View {
        let rows = finishedPerYear
        let maxCount = max(rows.map(\.count).max() ?? 1, 1)
        return VStack(alignment: .leading, spacing: 12) {
            Text("Books finished per year").font(.headline)
            ForEach(rows, id: \.year) { y in
                NavigationLink {
                    FinishedList(year: y.year)
                } label: {
                    HStack(spacing: 12) {
                        Text(String(y.year)).font(.subheadline).foregroundStyle(.secondary).frame(width: 42, alignment: .leading)
                        GeometryReader { geo in
                            HStack(spacing: 8) {
                                UnevenRoundedRectangle(cornerRadii: .init(bottomTrailing: 4, topTrailing: 4))
                                    .fill(y.year == thisYear ? Color.accentColor : Color.accentColor.opacity(0.5))
                                    .frame(width: max(4, (geo.size.width - 40) * CGFloat(y.count) / CGFloat(maxCount)), height: 10)
                                Text("\(y.count)").font(.subheadline.weight(.semibold)).monospacedDigit()
                            }
                            .frame(maxHeight: .infinity)
                        }
                        .frame(height: 24)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(String(y.year)): \(y.count) books")
            }
        }
    }

    private var timeCard: some View {
        let now = Date()
        return VStack(alignment: .leading, spacing: 0) {
            Text("Time read").font(.headline).padding(.bottom, 8)
            VStack(spacing: 0) {
                row("Today", Self.duration(StatsMath.seconds(days, since: calendar.startOfDay(for: now))), divider: true)
                row("This month", Self.duration(StatsMath.seconds(days, since: calendar.dateInterval(of: .month, for: now)?.start ?? now)), divider: true)
                row("This year", Self.duration(StatsMath.seconds(days, since: calendar.dateInterval(of: .year, for: now)?.start ?? now)), divider: true)
                row("All time", Self.duration(days.reduce(0) { $0 + $1.seconds }), divider: false)
            }
            .padding(.horizontal, 16)
            .background(card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private func row(_ label: String, _ value: String, divider: Bool) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(label).foregroundStyle(.secondary)
                Spacer()
                Text(value)
            }
            .padding(.vertical, 13)
            if divider { Divider() }
        }
    }

    private var topCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Most time spent").font(.headline).padding(.bottom, 8)
            VStack(spacing: 0) {
                ForEach(Array(topBooks.enumerated()), id: \.element.id) { i, b in
                    HStack(spacing: 12) {
                        BookCover(book: b).frame(width: 32)
                        VStack(alignment: .leading) {
                            Text(b.title).lineLimit(1)
                            Text(b.displayAuthor).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Text(Self.duration(b.readingSeconds)).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 10)
                    if i < topBooks.count - 1 { Divider() }
                }
            }
            .padding(.horizontal, 16)
            .background(card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    static func duration(_ s: Double) -> String {
        let m = Int(s / 60)
        if m < 60 { return "\(m) min" }
        return "\(m / 60) h \(m % 60) min"
    }

    /// "4 h 20" for tiles.
    static func short(_ s: Double) -> String {
        let m = Int(s / 60)
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60)"
    }
}

private struct FinishedList: View {
    let year: Int
    @Query(sort: \FinishedEntry.date, order: .reverse) private var entries: [FinishedEntry]
    @Query private var books: [Book]
    @Query private var days: [ReadingDay]
    @AppStorage("yearlyGoal") private var goal = 12
    @Environment(\.modelContext) private var context
    @State private var infoBook: Book?

    private struct Item {
        let entry: FinishedEntry
        let book: Book?
        let pages: Int
        var title: String { book?.title ?? GoodreadsImport.splitSeries(entry.title).0 }
    }

    private static let monthNames: [String] = DateFormatter().monthSymbols

    var body: some View {
        let cal = Calendar.current
        let index = BookMatch.Index(books)
        let items: [Item] = entries.filter { cal.component(.year, from: $0.date) == year }.map { e in
            let book = e.bookID.flatMap { id in books.first { $0.id == id } } ?? index.find(title: e.title, author: e.author, isbns: [])
            let pages = e.pages > 0 ? e.pages : (book?.estimatedPages ?? 0)
            return Item(entry: e, book: book, pages: max(0, pages))
        }
        List {
            if !items.isEmpty {
                summary(items).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            }
            Section {
                ForEach(items, id: \.entry.id) { item in
                    row(item)
                }
            } header: {
                HStack {
                    Text("All \(items.count) book\(items.count == 1 ? "" : "s")").font(.headline).foregroundStyle(.primary)
                    Spacer()
                    Text("Swipe left to remove").font(.caption).foregroundStyle(.secondary)
                }
                .textCase(nil)
            }
        }
        .listStyle(.plain)
        .navigationTitle(String(year))
        .sheet(item: $infoBook) { BookInfoView(book: $0) }
    }

    // MARK: Summary

    private func summary(_ items: [Item]) -> some View {
        let cal = Calendar.current
        let withPages = items.filter { $0.pages > 0 }
        let totalPages = withPages.reduce(0) { $0 + $1.pages }
        var perMonth = [Int](repeating: 0, count: 12)
        for i in items { perMonth[cal.component(.month, from: i.entry.date) - 1] += 1 }
        let isThisYear = year == cal.component(.year, from: Date())
        let monthsSoFar = isThisYear ? cal.component(.month, from: Date()) : 12
        let perMonthAvg = Double(items.count) / Double(max(1, monthsSoFar))
        let best = perMonth.enumerated().max { $0.element < $1.element }
        let seconds = days.filter { $0.day.hasPrefix("\(year)-") }.reduce(0) { $0 + $1.seconds }
        let top = max(1, perMonth.max() ?? 1)
        let tiles = tileList(withPages: withPages, best: best, seconds: seconds)
        let authors = topAuthors(items)

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(items.count)").font(.system(size: 56, weight: .heavy)).foregroundStyle(Color.accentColor)
                    Text(items.count == 1 ? "book read" : "books read").font(.title3.weight(.semibold))
                }
                Text(subtitle(items: items, totalPages: totalPages, withPages: withPages.count, perMonthAvg: perMonthAvg, isThisYear: isThisYear))
                    .font(.subheadline).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Books per month").font(.footnote).foregroundStyle(.secondary)
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(0..<12, id: \.self) { m in
                        VStack(spacing: 6) {
                            ZStack(alignment: .bottom) {
                                Color.clear.frame(height: 80)
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(perMonth[m] == top && perMonth[m] > 0 ? Color.accentColor : Color.accentColor.opacity(0.45))
                                    .frame(width: 16, height: perMonth[m] == 0 ? 2 : CGFloat(80 * perMonth[m] / top))
                            }
                            Text(String(Self.monthNames.indices.contains(m) ? Self.monthNames[m].prefix(1) : ""))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(Self.monthNames.indices.contains(m) ? Self.monthNames[m] : ""): \(perMonth[m])")
                    }
                }
            }
            .padding(14)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            if !tiles.isEmpty {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(Array(tiles.enumerated()), id: \.offset) { _, t in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(t.0).font(.caption).foregroundStyle(.secondary)
                            Text(t.1).font(.headline).lineLimit(2).multilineTextAlignment(.leading)
                            Text(t.2).font(.footnote).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 86, alignment: .topLeading)
                        .padding(14)
                        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }
            }

            if !authors.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Top authors").font(.headline).padding(.bottom, 2)
                    ForEach(Array(authors.enumerated()), id: \.offset) { i, a in
                        HStack(spacing: 12) {
                            Text("\(i + 1)").font(.subheadline.weight(.bold)).foregroundStyle(Color.accentColor).frame(width: 22, alignment: .leading)
                            Text(a.name).font(.subheadline)
                            Spacer()
                            Text("\(a.count) book\(a.count == 1 ? "" : "s")").font(.subheadline).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 11)
                        if i < authors.count - 1 { Divider() }
                    }
                }
                .padding(.top, 6)
            }
        }
    }

    private func subtitle(items: [Item], totalPages: Int, withPages: Int, perMonthAvg: Double, isThisYear: Bool) -> String {
        var parts: [String] = []
        if totalPages > 0 {
            var p = "About \(totalPages.formatted()) pages"
            if withPages < items.count { p += " (\(items.count - withPages) without a page count)" }
            parts.append(p)
        }
        parts.append(String(format: "%.1f books a month", perMonthAvg))
        if isThisYear {
            let sorted = items.map(\.entry.date).sorted()
            if sorted.count >= goal {
                let month = Calendar.current.component(.month, from: sorted[goal - 1])
                parts.append("goal of \(goal) reached in \(Self.monthNames.indices.contains(month - 1) ? Self.monthNames[month - 1] : "")")
            } else {
                parts.append("\(goal - sorted.count) to go for your goal of \(goal)")
            }
        }
        return parts.joined(separator: " · ")
    }

    private func tileList(withPages: [Item], best: (offset: Int, element: Int)?, seconds: Double) -> [(String, String, String)] {
        var t: [(String, String, String)] = []
        if let longest = withPages.max(by: { $0.pages < $1.pages }) {
            t.append(("LONGEST", longest.title, "~\(longest.pages.formatted()) pages"))
        }
        if withPages.count > 1, let shortest = withPages.min(by: { $0.pages < $1.pages }) {
            t.append(("SHORTEST", shortest.title, "~\(shortest.pages.formatted()) pages"))
        }
        if let best, best.element > 0 {
            t.append(("BEST MONTH", Self.monthNames.indices.contains(best.offset) ? Self.monthNames[best.offset] : "", "\(best.element) book\(best.element == 1 ? "" : "s")"))
        }
        if seconds >= 60 {
            t.append(("READING TIME", StatsView.duration(seconds), "in Reader"))
        }
        return t
    }

    private func topAuthors(_ items: [Item]) -> [(name: String, count: Int)] {
        var c: [String: Int] = [:]
        for i in items {
            let a = (i.book?.author ?? i.entry.author).trimmed
            if !a.isEmpty { c[a, default: 0] += 1 }
        }
        let pairs: [(name: String, count: Int)] = c.map { (name: $0.key, count: $0.value) }
        let sorted = pairs.sorted { (x: (name: String, count: Int), y: (name: String, count: Int)) -> Bool in
            if x.count != y.count { return x.count > y.count }
            return x.name < y.name
        }
        return Array(sorted.prefix(3))
    }

    // MARK: List

    private func row(_ item: Item) -> some View {
        let e = item.entry, book = item.book
        return Button {
            infoBook = book
        } label: {
            HStack(spacing: 12) {
                CoverImage(url: book.flatMap { $0.hasCover ? $0.coverURL : nil }, title: e.title, author: e.author)
                    .frame(width: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).lineLimit(2)
                    Text(e.author.isEmpty ? "Unknown author" : e.author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text(e.date.formatted(.dateTime.day().month(.abbreviated))).font(.caption).foregroundStyle(.secondary)
                if book != nil {
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing) {
            // Only removes the entry from this year's list; the book keeps its status.
            Button(role: .destructive) {
                context.delete(e)
                try? context.save()
            } label: { Label("Delete", systemImage: "trash") }
        }
    }
}
