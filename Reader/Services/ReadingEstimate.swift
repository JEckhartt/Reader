import Foundation

/// How long a book will take to finish, from how fast you actually read.
enum ReadingEstimate {
    struct Result {
        var seconds: Double
        /// True when based on this book's own pace; false when on your pace across books.
        var ownPace: Bool
        /// Estimated pages per minute, when the book has a page estimate.
        var pagesPerMinute: Double?
    }

    static func timeLeft(for book: Book, library: [Book]) -> Result? {
        guard book.status != .finished, book.progress < 0.995 else { return nil }
        let left = 1 - book.progress
        // This book's own pace: at least 10 minutes and 3% read in Reader.
        if book.readingSeconds >= 600, book.trackedProgress >= 0.03 {
            let perBook = book.readingSeconds / book.trackedProgress
            var ppm: Double?
            if book.estimatedPages > 0 { ppm = book.trackedProgress * Double(book.estimatedPages) / (book.readingSeconds / 60) }
            return Result(seconds: left * perBook, ownPace: true, pagesPerMinute: ppm)
        }
        // Otherwise your pace in pages across books, if the book has a page estimate.
        guard book.estimatedPages > 0 else { return nil }
        var secs = 0.0, pages = 0.0
        for b in library where b.estimatedPages > 0 && b.trackedProgress >= 0.03 {
            secs += b.readingSeconds
            pages += b.trackedProgress * Double(b.estimatedPages)
        }
        guard secs >= 1800, pages > 0 else { return nil }
        let perPage = secs / pages
        return Result(seconds: left * Double(book.estimatedPages) * perPage, ownPace: false, pagesPerMinute: 60 / perPage)
    }

    /// "4 h 20 min", "35 min".
    static func long(_ s: Double) -> String {
        let m = max(1, Int((s / 60).rounded()))
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min"
    }

    /// "4 h 20", "35 min".
    static func short(_ s: Double) -> String {
        let m = max(1, Int((s / 60).rounded()))
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60)"
    }
}
