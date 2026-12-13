import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct StatsView: View {
    @Query private var days: [ReadingDay]
    @Query private var books: [Book]
    @Query(sort: \FinishedEntry.date, order: .reverse) private var finished: [FinishedEntry]
    @AppStorage("yearlyGoal") private var goal = 12
    @AppStorage("goodreadsImported") private var goodreadsImported = false
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var importer: BookImporter
    @Environment(\.modelContext) private var context
    @State private var confirmImport = false
    @State private var pickCSV = false

    private var calendar: Calendar { .current }
    private var thisYear: Int { calendar.component(.year, from: Date()) }

    private var secondsByDay: [String: Double] {
        Dictionary(days.map { ($0.day, $0.seconds) }, uniquingKeysWith: +)
    }

    private func seconds(since start: Date) -> Double {
        let key = ReadingDay.key(for: start)
        return days.filter { $0.day >= key }.reduce(0) { $0 + $1.seconds }
    }

    private var finishedThisYear: [FinishedEntry] {
        finished.filter { calendar.component(.year, from: $0.date) == thisYear }
    }

    private var finishedPerYear: [(year: Int, count: Int)] {
        var c: [Int: Int] = [:]
        for e in finished { c[calendar.component(.year, from: e.date), default: 0] += 1 }
        return c.map { (year: $0.key, count: $0.value) }.sorted { $0.year > $1.year }
    }

    /// Consecutive days with at least a minute of reading, ending today (or yesterday).
    private var streaks: (current: Int, longest: Int) {
        let read = Set(secondsByDay.filter { $0.value >= 60 }.keys)
        var current = 0
        var day = Date()
        if !read.contains(ReadingDay.key(for: day)) { day = calendar.date(byAdding: .day, value: -1, to: day)! }
        while read.contains(ReadingDay.key(for: day)) {
            current += 1
            day = calendar.date(byAdding: .day, value: -1, to: day)!
        }
        let dates = read.compactMap { k -> Date? in ReadingDay.date(from: k) }.sorted()
        var longest = 0, run = 0
        var prev: Date?
        for d in dates {
            if let p = prev, calendar.dateComponents([.day], from: p, to: d).day == 1 { run += 1 } else { run = 1 }
            longest = max(longest, run)
            prev = d
        }
        return (current, longest)
    }

    private var topBooks: [Book] {
        books.filter { $0.readingSeconds >= 60 }.sorted { $0.readingSeconds > $1.readingSeconds }.prefix(5).map { $0 }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    let done = finishedThisYear.count
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("\(done)").font(.system(size: 40, weight: .bold, design: .rounded))
                            Text("of \(goal) books").foregroundStyle(.secondary)
                            Spacer()
                            Text("\(Int((Double(done) / Double(max(goal, 1)) * 100).rounded()))%")
                                .font(.headline).foregroundStyle(Color.accentColor)
                        }
                        ProgressView(value: min(Double(done), Double(goal)), total: Double(max(goal, 1)))
                            .tint(.accentColor)
                    }
                    .padding(.vertical, 4)
                    Stepper("Goal: \(goal) books", value: $goal, in: 1...365)
                } header: {
                    Text("\(String(thisYear)) reading goal")
                }

                Section("Streak") {
                    let s = streaks
                    LabeledContent("Current", value: s.current == 1 ? "1 day" : "\(s.current) days")
                    LabeledContent("Longest", value: s.longest == 1 ? "1 day" : "\(s.longest) days")
                }

                Section("Time read") {
                    let now = Date()
                    LabeledContent("Today", value: Self.duration(seconds(since: calendar.startOfDay(for: now))))
                    LabeledContent("This week", value: Self.duration(seconds(since: calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? now)))
                    LabeledContent("This month", value: Self.duration(seconds(since: calendar.dateInterval(of: .month, for: now)?.start ?? now)))
                    LabeledContent("This year", value: Self.duration(seconds(since: calendar.dateInterval(of: .year, for: now)?.start ?? now)))
                    LabeledContent("All time", value: Self.duration(days.reduce(0) { $0 + $1.seconds }))
                }

                if !finishedPerYear.isEmpty {
                    Section("Books finished") {
                        ForEach(finishedPerYear, id: \.year) { y in
                            NavigationLink {
                                FinishedList(year: y.year)
                            } label: {
                                LabeledContent(String(y.year), value: "\(y.count)")
                            }
                        }
                    }
                }

                if !topBooks.isEmpty {
                    Section("Most time spent") {
                        ForEach(topBooks) { b in
                            HStack(spacing: 12) {
                                BookCover(book: b).frame(width: 32)
                                VStack(alignment: .leading) {
                                    Text(b.title).lineLimit(1)
                                    Text(b.displayAuthor).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Text(Self.duration(b.readingSeconds)).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Stats")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { app.showSettings = true } label: { Image(systemName: "gearshape") }
                }
                if !goodreadsImported {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button { confirmImport = true } label: { Label("Import Goodreads CSV", systemImage: "square.and.arrow.down") }
                        } label: { Image(systemName: "ellipsis.circle") }
                    }
                }
            }
            .confirmationDialog("Import Goodreads CSV?", isPresented: $confirmImport, titleVisibility: .visible) {
                Button("Choose File") { pickCSV = true }
            } message: {
                Text("Your finished-books history is replaced by the read dates in the file. Reading time isn't changed. This can only be done once.")
            }
            .fileImporter(isPresented: $pickCSV, allowedContentTypes: [.commaSeparatedText, .plainText, .data]) { result in
                guard case .success(let url) = result else { return }
                do {
                    let r = try GoodreadsImport.run(url, context: context)
                    goodreadsImported = true
                    var parts = ["Imported \(r.imported) finished book\(r.imported == 1 ? "" : "s")"]
                    if r.noDate > 0 { parts.append("\(r.noDate) without read date skipped") }
                    if !r.dnfTagged.isEmpty { parts.append("\(r.dnfTagged.count) tagged “\(FinishedLog.dnfTag)”") }
                    importer.show(parts.joined(separator: " · "), seconds: 10)
                } catch {
                    importer.show(error.localizedDescription)
                }
            }
        }
    }

    static func duration(_ s: Double) -> String {
        let m = Int(s / 60)
        if m < 60 { return "\(m) min" }
        return "\(m / 60) h \(m % 60) min"
    }
}

private struct FinishedList: View {
    let year: Int
    @Query(sort: \FinishedEntry.date, order: .reverse) private var entries: [FinishedEntry]
    @Query private var books: [Book]

    var body: some View {
        List {
            ForEach(entries.filter { Calendar.current.component(.year, from: $0.date) == year }) { e in
                let book = e.bookID.flatMap { id in books.first { $0.id == id } }
                HStack(spacing: 12) {
                    if let book {
                        BookCover(book: book).frame(width: 36)
                    } else {
                        GeneratedCover(title: e.title, author: e.author)
                            .aspectRatio(2.0 / 3.0, contentMode: .fit)
                            .frame(width: 36)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.title).lineLimit(2)
                        Text(e.author.isEmpty ? "Unknown author" : e.author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Text(e.date.formatted(.dateTime.day().month(.abbreviated))).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(String(year))
    }
}
