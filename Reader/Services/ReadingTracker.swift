import Foundation
import SwiftData

/// Counts time spent reading. Time between two page turns counts for at most
/// `idleCap`, so leaving a book open on the table doesn't inflate the stats.
@MainActor
final class ReadingTracker {
    private let book: Book
    private let context: ModelContext
    private var last: Date?
    private var pending: Double = 0
    private let idleCap: TimeInterval = 5 * 60

    init(book: Book, context: ModelContext) {
        self.book = book
        self.context = context
    }

    func start() {
        last = Date()
    }

    /// Call on every page turn.
    func activity() {
        tick()
        if last == nil { last = Date() }
    }

    /// Call when the reader closes or the app leaves the foreground.
    func stop() {
        tick()
        last = nil
        flush()
    }

    private func tick() {
        guard let l = last else { return }
        let now = Date()
        pending += min(now.timeIntervalSince(l), idleCap)
        last = now
        if pending >= 60 { flush() }
    }

    private func flush() {
        guard pending >= 1 else { return }
        let key = ReadingDay.key(for: Date())
        let d = FetchDescriptor<ReadingDay>(predicate: #Predicate { $0.day == key })
        let day: ReadingDay
        if let existing = try? context.fetch(d).first {
            day = existing
        } else {
            day = ReadingDay(day: key)
            context.insert(day)
        }
        day.seconds += pending
        book.readingSeconds += pending
        pending = 0
        try? context.save()
    }
}
