import SwiftData
import SwiftUI

struct StatsView: View {
    @Query private var days: [ReadingDay]
    @Query private var books: [Book]
    @AppStorage("yearlyGoal") private var goal = 12
    @EnvironmentObject private var app: AppState

    private var calendar: Calendar { .current }
    private var thisYear: Int { calendar.component(.year, from: Date()) }

    private var secondsByDay: [String: Double] {
        Dictionary(days.map { ($0.day, $0.seconds) }, uniquingKeysWith: +)
    }

    private func seconds(since start: Date) -> Double {
        let key = ReadingDay.key(for: start)
        return days.filter { $0.day >= key }.reduce(0) { $0 + $1.seconds }
    }

    private var finishedThisYear: [Book] {
        books.filter { $0.status == .finished && $0.finishedDate.map { calendar.component(.year, from: $0) } == thisYear }
            .sorted { ($0.finishedDate ?? .distantPast) > ($1.finishedDate ?? .distantPast) }
    }

    private var finishedPerYear: [(year: Int, count: Int)] {
        var c: [Int: Int] = [:]
        for b in books where b.status == .finished {
            if let d = b.finishedDate { c[calendar.component(.year, from: d), default: 0] += 1 }
        }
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
    @Query(sort: \Book.finishedDate, order: .reverse) private var books: [Book]

    var body: some View {
        List {
            ForEach(books.filter { $0.status == .finished && $0.finishedDate.map { Calendar.current.component(.year, from: $0) } == year }) { b in
                HStack(spacing: 12) {
                    BookCover(book: b).frame(width: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(b.title).lineLimit(2)
                        Text(b.displayAuthor).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if let d = b.finishedDate {
                        Text(d.formatted(.dateTime.day().month(.abbreviated))).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle(String(year))
    }
}
