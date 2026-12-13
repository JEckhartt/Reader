import SwiftData
import SwiftUI
import UIKit

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

extension Color {
    init(hex: UInt32) { self.init(uiColor: UIColor(hex: hex)) }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

struct BookCover: View {
    let book: Book
    @ObservedObject private var covers = CoverVersion.shared
    var body: some View {
        let _ = covers.value
        Color.clear
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                if book.hasCover, let img = CoverCache.shared.image(at: book.coverURL) {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    GeneratedCover(title: book.title, author: book.author)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.18), radius: 4, x: 0, y: 2)
    }
}

struct GeneratedCover: View {
    let title: String
    let author: String

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(uiColor: .secondarySystemBackground)
                VStack(spacing: geo.size.width * 0.06) {
                    Text(title)
                        .font(.system(size: max(9, geo.size.width * 0.12), weight: .semibold, design: .serif))
                        .multilineTextAlignment(.center)
                        .lineLimit(5)
                        .minimumScaleFactor(0.6)
                    if !author.isEmpty {
                        Text(author)
                            .font(.system(size: max(7, geo.size.width * 0.075)))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                    }
                }
                .foregroundStyle(.primary)
                .padding(geo.size.width * 0.1)
            }
        }
    }
}

struct BookProgressLine: View {
    let book: Book
    var body: some View {
        HStack(spacing: 6) {
            if book.status == .finished {
                Label("Finished", systemImage: "checkmark.circle.fill").labelStyle(.titleAndIcon)
            } else if book.progress <= 0.001 {
                Text("New").fontWeight(.semibold).foregroundStyle(Color.accentColor)
            } else {
                Text(book.percentText)
            }
            Spacer(minLength: 0)
            Text(book.format.label).foregroundStyle(.tertiary)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
}

struct BookGridItem: View {
    let book: Book
    var caption: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            BookCover(book: book)
            if let caption {
                Text(caption).font(.caption.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
            }
            BookProgressLine(book: book)
        }
    }
}

struct BookListRow: View {
    let book: Book
    var body: some View {
        HStack(spacing: 14) {
            BookCover(book: book).frame(width: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(book.title).font(.body.weight(.medium)).lineLimit(2)
                Text(book.displayAuthor).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                BookProgressLine(book: book).padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

@MainActor
enum LibraryActions {
    static func delete(_ book: Book, context: ModelContext) {
        CoverCache.shared.remove(book.coverURL)
        LibraryFolder.markRemoved(book.sourcePath)
        try? FileManager.default.removeItem(at: book.folderURL)
        context.delete(book)
        try? context.save()
    }

    static func setStatus(_ status: ReadingStatus, for book: Book) {
        let wasFinished = book.status == .finished
        book.status = status
        if status == .finished && !wasFinished {
            book.finishedDate = Date()
            FinishedLog.bookFinished(book)
        } else if status != .finished && wasFinished {
            FinishedLog.bookUnfinished(book)
        }
        switch status {
        case .finished: if book.finishedDate == nil { book.finishedDate = Date() }
        case .unread:
            book.finishedDate = nil
            book.progress = 0
            book.chapterIndex = 0
            book.chapterOffset = 0
            book.chapterProgress = 0
            book.pdfPage = 0
        case .reading: book.finishedDate = nil
        }
    }
}

/// Context menu shared by the home screen and the library.
struct BookMenu: View {
    let book: Book
    @Binding var infoBook: Book?
    @Binding var collectionsBook: Book?
    @Binding var deleteBook: Book?
    var onSelect: (() -> Void)? = nil
    @EnvironmentObject private var app: AppState

    var body: some View {
        Button { app.open(book) } label: { Label(book.progress > 0 ? "Continue Reading" : "Read", systemImage: "book") }
        Button { infoBook = book } label: { Label("Book Details", systemImage: "info.circle") }
        Menu {
            ForEach(ReadingStatus.allCases) { s in
                Button { LibraryActions.setStatus(s, for: book) } label: {
                    Label(s.label, systemImage: book.status == s ? "checkmark" : s.icon)
                }
            }
        } label: { Label("Mark as…", systemImage: "flag") }
        Button { collectionsBook = book } label: { Label("Add to Collection", systemImage: "rectangle.stack.badge.plus") }
        if let onSelect {
            Button { onSelect() } label: { Label("Select", systemImage: "checkmark.circle") }
        }
        Divider()
        Button(role: .destructive) { deleteBook = book } label: { Label("Remove", systemImage: "trash") }
    }
}

/// Checkmark shown on a book while the screen is in selection mode.
struct SelectionBadge: ViewModifier {
    let selection: Set<UUID>?
    let id: UUID

    func body(content: Content) -> some View {
        if let selection {
            let on = selection.contains(id)
            content
                .opacity(on ? 1 : 0.55)
                .overlay(alignment: .topTrailing) {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(on ? Color.white : Color.white, on ? Color.accentColor : Color.black.opacity(0.35))
                        .shadow(radius: 2)
                        .padding(6)
                }
        } else {
            content
        }
    }
}

extension View {
    func selectionBadge(_ selection: Set<UUID>?, _ id: UUID) -> some View {
        modifier(SelectionBadge(selection: selection, id: id))
    }
}

extension Optional where Wrapped == Set<UUID> {
    /// Toggles a book in selection mode. Returns false when not selecting.
    mutating func toggle(_ id: UUID) -> Bool {
        guard var set = self else { return false }
        if set.contains(id) { set.remove(id) } else { set.insert(id) }
        self = set
        return true
    }
}
