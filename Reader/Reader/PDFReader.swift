import PDFKit
import SwiftData
import SwiftUI
import UIKit

final class PDFContainerView: UIView {
    let pdfView: PDFView
    private let invertView = UIView()

    init(pdfView: PDFView) {
        self.pdfView = pdfView
        super.init(frame: .zero)
        addSubview(pdfView)
        invertView.backgroundColor = .white
        invertView.isUserInteractionEnabled = false
        invertView.layer.compositingFilter = "differenceBlendMode"
        invertView.isHidden = true
        addSubview(invertView)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        pdfView.frame = bounds
        invertView.frame = bounds
    }

    func setInverted(_ on: Bool) { invertView.isHidden = !on }
}

struct OutlineEntry: Identifiable {
    let id: Int
    let title: String
    let level: Int
    let page: Int
}

@MainActor
final class PDFReaderController: NSObject, ObservableObject, UIGestureRecognizerDelegate {
    let book: Book
    let document: PDFDocument
    let pdfView: PDFView
    let container: PDFContainerView
    let outline: [OutlineEntry]
    private let context: ModelContext
    private let fileURL: URL

    @Published private(set) var pageIndex = 0
    @Published private(set) var hasSelection = false
    var onToggleChrome: (() -> Void)?
    var chromeVisible: () -> Bool = { false }

    var pageCount: Int { document.pageCount }

    init?(book: Book, context: ModelContext) {
        let url = book.folderURL.appendingPathComponent("book.pdf")
        guard let doc = PDFDocument(url: url) else { return nil }
        self.book = book
        self.document = doc
        self.context = context
        self.fileURL = url
        let pv = PDFView()
        self.pdfView = pv
        self.container = PDFContainerView(pdfView: pv)
        var entries: [OutlineEntry] = []
        func walk(_ node: PDFOutline, level: Int) {
            for i in 0..<node.numberOfChildren {
                guard let c = node.child(at: i) else { continue }
                let page = c.destination?.page.map { doc.index(for: $0) } ?? 0
                entries.append(OutlineEntry(id: entries.count, title: c.label ?? "Untitled", level: min(level, 4), page: page))
                walk(c, level: level + 1)
            }
        }
        if let root = doc.outlineRoot { walk(root, level: 0) }
        self.outline = entries
        super.init()

        pdfView.document = doc
        pdfView.pageShadowsEnabled = false
        pdfView.pageBreakMargins = UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = self
        tap.cancelsTouchesInView = false
        pdfView.addGestureRecognizer(tap)
        NotificationCenter.default.addObserver(self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: pdfView)
        NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged), name: .PDFViewSelectionChanged, object: pdfView)
    }

    func configure(prefs: ReaderPrefs) {
        let current = pdfView.currentPage
        if prefs.paginated {
            pdfView.displayMode = .singlePage
            pdfView.displayDirection = .horizontal
            pdfView.usePageViewController(true, withViewOptions: [UIPageViewController.OptionsKey.interPageSpacing: 16])
        } else {
            pdfView.usePageViewController(false, withViewOptions: nil)
            pdfView.displayMode = .singlePageContinuous
            pdfView.displayDirection = .vertical
        }
        let dark = prefs.theme.isDark
        let invert = dark && prefs.invertPDFInDark
        pdfView.backgroundColor = invert ? .white : UIColor(hex: prefs.theme.bgHex)
        container.backgroundColor = pdfView.backgroundColor
        container.setInverted(invert)
        pdfView.autoScales = true
        if let p = current { pdfView.go(to: p) }
    }

    func start() {
        if let p = document.page(at: min(max(book.pdfPage, 0), max(0, pageCount - 1))) { pdfView.go(to: p) }
        pageChanged()
    }

    func go(to index: Int) {
        guard let p = document.page(at: min(max(index, 0), max(0, pageCount - 1))) else { return }
        pdfView.go(to: p)
    }

    @objc private func pageChanged() {
        guard let p = pdfView.currentPage else { return }
        pageIndex = document.index(for: p)
        book.pdfPage = pageIndex
        book.noteProgress(pageCount > 0 ? Double(pageIndex + 1) / Double(pageCount) : 0)
        book.finishIfNearEnd()
        book.lastOpened = Date()
        book.currentChapterTitle = "Page \(pageIndex + 1) of \(pageCount)"
        book.chapterMinutesLeft = -1
    }

    @objc private func selectionChanged() {
        hasSelection = !(pdfView.currentSelection?.string ?? "").trimmed.isEmpty
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        if hasSelection { pdfView.clearSelection(); return }
        if chromeVisible() { onToggleChrome?(); return }
        let x = g.location(in: pdfView).x / max(pdfView.bounds.width, 1)
        let isZoomed = pdfView.scaleFactor > pdfView.scaleFactorForSizeToFit * 1.05
        if x < 0.2 && !isZoomed {
            pdfView.goToPreviousPage(nil)
        } else if x > 0.8 && !isZoomed {
            pdfView.goToNextPage(nil)
        } else {
            onToggleChrome?()
        }
    }

    // MARK: Annotations

    func highlightSelection(_ color: HighlightColor) {
        guard let sel = pdfView.currentSelection, let text = sel.string?.trimmed, !text.isEmpty else { return }
        let a = Annotation(kind: .highlight)
        context.insert(a)
        var first = -1
        for line in sel.selectionsByLine() {
            for page in line.pages {
                let bounds = line.bounds(for: page)
                let ann = PDFAnnotation(bounds: bounds, forType: color == .underline ? .underline : .highlight, withProperties: nil)
                ann.color = color.uiColor.withAlphaComponent(color == .underline ? 1 : 0.45)
                ann.userName = "reader:" + a.id.uuidString
                page.addAnnotation(ann)
                if first < 0 { first = document.index(for: page) }
            }
        }
        a.text = text
        a.color = color
        a.pdfPage = max(0, first)
        a.progress = book.progress
        book.annotations.append(a)
        try? context.save()
        pdfView.clearSelection()
        hasSelection = false
        saveDocument()
    }

    func delete(_ a: Annotation) {
        if a.kind == .highlight {
            let tag = "reader:" + a.id.uuidString
            for i in 0..<pageCount {
                guard let p = document.page(at: i) else { continue }
                for ann in p.annotations where ann.userName == tag { p.removeAnnotation(ann) }
            }
            saveDocument()
        }
        book.annotations.removeAll { $0.id == a.id }
        context.delete(a)
        try? context.save()
    }

    var currentBookmark: Annotation? {
        book.annotations.first { $0.kind == .bookmark && $0.pdfPage == pageIndex }
    }

    func toggleBookmark() {
        if let b = currentBookmark { delete(b); objectWillChange.send(); return }
        let a = Annotation(kind: .bookmark)
        context.insert(a)
        a.pdfPage = pageIndex
        a.progress = book.progress
        a.text = String((document.page(at: pageIndex)?.string ?? "").trimmed.prefix(140))
        book.annotations.append(a)
        try? context.save()
        objectWillChange.send()
    }

    private func saveDocument() {
        let doc = document, url = fileURL
        DispatchQueue.main.async { _ = doc.write(to: url) }
    }

    func search(_ q: String) -> [PDFSelection] {
        Array(document.findString(q, withOptions: [.caseInsensitive, .diacriticInsensitive]).prefix(500))
    }
}

struct PDFHost: UIViewRepresentable {
    let view: PDFContainerView
    func makeUIView(context: Context) -> PDFContainerView { view }
    func updateUIView(_ uiView: PDFContainerView, context: Context) {}
}

struct PDFReaderScreen: View {
    let book: Book
    @Environment(\.modelContext) private var context
    @State private var controller: PDFReaderController?
    @State private var failed = false

    var body: some View {
        Group {
            if let c = controller {
                PDFReaderContent(controller: c, book: book)
            } else if failed {
                ReaderLoadError(message: "Couldn't open this PDF.")
            } else {
                ProgressView()
            }
        }
        .task {
            guard controller == nil else { return }
            if let c = PDFReaderController(book: book, context: context) { controller = c } else { failed = true }
        }
    }
}

private struct PDFReaderContent: View {
    @ObservedObject var controller: PDFReaderController
    let book: Book
    @EnvironmentObject private var settings: ReaderSettings
    @Environment(\.dismiss) private var dismiss
    @State private var chrome = true
    @State private var showContents = false
    @State private var showSettings = false
    @State private var showSearch = false
    @State private var scrub: Double?
    @State private var define: DefineTerm?
    @State private var translateText: String?
    @State private var tracker: ReadingTracker?
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var phase

    private var theme: ReaderTheme { settings.prefs.theme }

    var body: some View {
        ZStack {
            theme.background.ignoresSafeArea()
            PDFHost(view: controller.container).ignoresSafeArea()

            if chrome { chromeOverlay.transition(.opacity) }

            if controller.hasSelection {
                VStack {
                    Spacer()
                    SelectionBar(
                        onColor: { controller.highlightSelection($0) },
                        onCopy: {
                            UIPasteboard.general.string = controller.pdfView.currentSelection?.string
                            controller.pdfView.clearSelection()
                        },
                        onDefine: {
                            if let t = controller.pdfView.currentSelection?.string, !t.trimmed.isEmpty { define = DefineTerm(term: t.trimmed) }
                        },
                        onTranslate: Translator.available ? {
                            translateText = controller.pdfView.currentSelection?.string
                        } : nil
                    )
                    .padding(.bottom, chrome ? 110 : 30)
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: chrome)
        .preferredColorScheme(theme.colorScheme)
        .statusBarHidden(!chrome)
        .persistentSystemOverlays(chrome ? .automatic : .hidden)
        .onAppear {
            controller.configure(prefs: settings.prefs)
            controller.start()
            controller.onToggleChrome = { chrome.toggle() }
            controller.chromeVisible = { chrome }
            UIApplication.shared.isIdleTimerDisabled = settings.prefs.keepAwake
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { chrome = false }
            if tracker == nil { tracker = ReadingTracker(book: book, context: modelContext) }
            tracker?.start()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            tracker?.stop()
            try? book.modelContext?.save()
        }
        .onChange(of: phase) { _, p in
            if p == .active { tracker?.start() } else { tracker?.stop(); try? book.modelContext?.save() }
        }
        .onChange(of: controller.pageIndex) { _, _ in tracker?.activity() }
        .sheet(item: $define) { DictionaryView(term: $0.term).ignoresSafeArea() }
        .translateSheet($translateText)
        .onChange(of: chrome) { _, v in controller.chromeVisible = { v } }
        .onChange(of: settings.prefs) { _, p in controller.configure(prefs: p) }
        .sheet(isPresented: $showSettings) { ReaderSettingsSheet(isPDF: true).environmentObject(settings) }
        .sheet(isPresented: $showContents) {
            ContentsSheet(
                items: controller.outline.map { TOCItem(id: $0.id, title: $0.title, level: $0.level, spineIndex: $0.page, fragment: nil) },
                currentID: controller.outline.last { $0.page <= controller.pageIndex }?.id,
                book: book,
                onItem: { controller.go(to: $0.spineIndex); showContents = false },
                onAnnotation: { controller.go(to: $0.pdfPage); showContents = false },
                onDelete: { controller.delete($0) }
            )
        }
        .sheet(isPresented: $showSearch) {
            PDFSearchSheet(controller: controller) { sel in
                controller.pdfView.go(to: sel)
                controller.pdfView.setCurrentSelection(sel, animate: true)
                showSearch = false
            }
        }
    }

    private var chromeOverlay: some View {
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                Button { dismiss() } label: { Image(systemName: "xmark") }
                Button { showContents = true } label: { Image(systemName: "list.bullet") }
                Spacer()
                Text(book.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer()
                Button { showSearch = true } label: { Image(systemName: "magnifyingglass") }
                Button { showSettings = true } label: { Image(systemName: "textformat.size") }
                Button { controller.toggleBookmark() } label: {
                    Image(systemName: controller.currentBookmark != nil ? "bookmark.fill" : "bookmark")
                }
            }
            .font(.system(size: 19, weight: .medium))
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.bar)

            Spacer()

            VStack(spacing: 6) {
                let count = max(1, controller.pageCount)
                let shown = scrub.map { Int($0) } ?? controller.pageIndex
                if count > 1 {
                    Slider(value: Binding(get: { scrub ?? Double(controller.pageIndex) }, set: { scrub = $0 }),
                           in: 0...Double(count - 1), step: 1,
                           onEditingChanged: { editing in
                               if !editing, let s = scrub { controller.go(to: Int(s)); scrub = nil }
                           })
                }
                HStack {
                    Text("Page \(shown + 1) of \(count)")
                    Spacer()
                    Text("\(Int((Double(shown + 1) / Double(count) * 100).rounded()))%")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.bar)
        }
        .tint(.accentColor)
    }
}

private struct PDFSearchSheet: View {
    let controller: PDFReaderController
    var onSelect: (PDFSelection) -> Void
    @State private var query = ""
    @State private var results: [PDFSelection] = []
    @State private var searched = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if searched && results.isEmpty { Text("No results").foregroundStyle(.secondary) }
                ForEach(Array(results.enumerated()), id: \.offset) { _, sel in
                    Button { onSelect(sel) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Page \((sel.pages.first.map { controller.document.index(for: $0) } ?? 0) + 1)")
                                .font(.caption).foregroundStyle(.secondary)
                            Text(context(sel)).font(.subheadline).foregroundStyle(.primary).lineLimit(3)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search in PDF")
            .onSubmit(of: .search) {
                let q = query.trimmed
                guard q.count >= 2 else { return }
                results = controller.search(q)
                searched = true
            }
            .navigationTitle(results.isEmpty ? "Search" : "\(results.count) results")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func context(_ sel: PDFSelection) -> String {
        guard let s = sel.copy() as? PDFSelection else { return sel.string ?? "" }
        s.extendForLineBoundaries()
        return (s.string ?? "").replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }
}
