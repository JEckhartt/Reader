import SwiftData
import SwiftUI
import UIKit
import WebKit

struct TextSelection: Equatable {
    let text: String
    let start: Int
    let end: Int
}

struct Footnote: Identifiable {
    let id = UUID()
    let text: String
}

enum ReaderTarget {
    case fraction(Double), end, offset(Int), anchor(String), search(String, Int)

    var json: String {
        let obj: [String: Any]
        switch self {
        case .fraction(let f): obj = ["fraction": f.isFinite ? f : 0]
        case .end: obj = ["end": true]
        case .offset(let o): obj = ["offset": o]
        case .anchor(let a): obj = ["anchor": a]
        case .search(let q, let n): obj = ["search": ["q": q, "n": n]]
        }
        guard let d = try? JSONSerialization.data(withJSONObject: obj), let s = String(data: d, encoding: .utf8) else { return "null" }
        return s
    }
}

@MainActor
private final class ScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: EPUBReaderController?
    init(_ t: EPUBReaderController) { target = t }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.handle(message.body)
    }
}

@MainActor
final class EPUBReaderController: NSObject, ObservableObject, WKNavigationDelegate, UIGestureRecognizerDelegate {
    let book: Book
    let manifest: BookManifest
    let spineURLs: [URL]
    let webView: WKWebView
    private let weights: [Double]
    private let starts: [Double]
    private let context: ModelContext
    private let settings: ReaderSettings

    @Published private(set) var chapterIndex = 0
    @Published private(set) var page = 0
    @Published private(set) var pageCount = 1
    /// The page stays hidden while a chapter loads, so its unstyled first paint
    /// (the book's own blue headings) never shows.
    @Published private(set) var ready = false {
        didSet { webView.alpha = ready ? 1 : 0 }
    }
    @Published private(set) var pageStart = 0
    @Published private(set) var pageEnd = 0
    @Published var selection: TextSelection?
    @Published var footnote: Footnote?
    @Published var reachedEnd = false

    var onToggleChrome: (() -> Void)?
    var onHighlightTapped: ((Annotation) -> Void)?
    var chromeVisible: () -> Bool = { false }

    private var pendingTarget: ReaderTarget = .fraction(0)
    private var snippet = ""
    private var lastTurn = Date()
    private var applyTask: Task<Void, Never>?
    private var swipeLeft: UISwipeGestureRecognizer!
    private var swipeRight: UISwipeGestureRecognizer!

    init(book: Book, manifest: BookManifest, context: ModelContext, settings: ReaderSettings) {
        self.book = book
        self.manifest = manifest
        self.context = context
        self.settings = settings
        let folder = book.folderURL
        let urls = manifest.spine.map { folder.appendingPathComponent($0) }
        self.spineURLs = urls
        let sizes = urls.map { Double(max(1, (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 1)) }
        let total = max(1, sizes.reduce(0, +))
        let w = sizes.map { $0 / total }
        self.weights = w
        var acc = 0.0
        var s: [Double] = []
        for x in w { s.append(acc); acc += x }
        self.starts = s

        let config = WKWebViewConfiguration()
        config.dataDetectorTypes = []
        config.allowsInlineMediaPlayback = true
        let wv = WKWebView(frame: .zero, configuration: config)
        self.webView = wv
        super.init()

        config.userContentController.add(ScriptHandler(self), name: "reader")
        wv.navigationDelegate = self
        wv.isOpaque = false
        wv.alpha = 0
        wv.backgroundColor = .clear
        wv.scrollView.backgroundColor = .clear
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        wv.scrollView.showsHorizontalScrollIndicator = false
        wv.allowsLinkPreview = false
        if #available(iOS 16.4, *) { wv.isInspectable = true }

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = self
        tap.cancelsTouchesInView = false
        wv.addGestureRecognizer(tap)
        swipeLeft = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
        swipeLeft.direction = .left
        swipeLeft.delegate = self
        wv.addGestureRecognizer(swipeLeft)
        swipeRight = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
        swipeRight.direction = .right
        swipeRight.delegate = self
        wv.addGestureRecognizer(swipeRight)
        configureScrolling()
    }

    // MARK: Navigation

    func start() {
        let idx = min(max(book.chapterIndex, 0), max(0, spineURLs.count - 1))
        let target: ReaderTarget = book.chapterOffset > 0 ? .offset(book.chapterOffset) : .fraction(book.chapterProgress)
        load(chapter: idx, target: target)
    }

    func load(chapter: Int, target: ReaderTarget) {
        guard spineURLs.indices.contains(chapter) else { return }
        pendingTarget = target
        chapterIndex = chapter
        ready = false
        selection = nil
        // Reader's styles go in before the chapter's first paint, with the current settings.
        let ucc = webView.configuration.userContentController
        ucc.removeAllUserScripts()
        ucc.addUserScript(WKUserScript(source: ReaderJS.early(css: cssJSON, cfg: cfgJSON), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        ucc.addUserScript(WKUserScript(source: ReaderJS.source, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        webView.loadFileURL(spineURLs[chapter], allowingReadAccessTo: book.folderURL)
    }

    func go(chapter: Int, target: ReaderTarget) {
        if chapter == chapterIndex && ready {
            eval("window.__reader && __reader.go(\(target.json))")
        } else {
            load(chapter: chapter, target: target)
        }
    }

    func next() { if ready { eval("__reader.next()") } }
    func prev() { if ready { eval("__reader.prev()") } }

    func jump(toBookFraction f: Double) {
        let v = min(max(f, 0), 0.9999)
        var idx = 0
        for (i, s) in starts.enumerated() where s <= v { idx = i }
        let within = weights[idx] > 0 ? (v - starts[idx]) / weights[idx] : 0
        go(chapter: idx, target: .fraction(min(max(within, 0), 1)))
    }

    func chapterIndex(forBookFraction f: Double) -> Int {
        var idx = 0
        for (i, s) in starts.enumerated() where s <= f { idx = i }
        return idx
    }

    func chapterTitle(for index: Int) -> String {
        manifest.toc.last { $0.spineIndex <= index }?.title ?? ""
    }

    var currentTOCID: Int? {
        manifest.toc.last { $0.spineIndex <= chapterIndex }?.id
    }

    var pagesLeftInChapter: Int { max(0, pageCount - page - 1) }

    var minutesLeftInChapter: Int {
        Int((Double(pagesLeftInChapter) * ReaderSettings.secondsPerPage / 60).rounded(.up))
    }

    // MARK: Settings

    private var cssJSON: String { Self.jsString(settings.prefs.css()) }

    private var cfgJSON: String {
        let p = settings.prefs
        return "{\"paginated\":\(p.paginated),\"margin\":\(Int(p.margin)),\"top\":34,\"bottom\":34,\"animate\":\(p.pageAnimation)}"
    }

    private func configureScrolling() {
        let paged = settings.prefs.paginated
        webView.scrollView.isScrollEnabled = !paged
        webView.scrollView.bounces = !paged
        swipeLeft?.isEnabled = paged
        swipeRight?.isEnabled = paged
    }

    func applySettings() {
        configureScrolling()
        applyTask?.cancel()
        applyTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard let self, !Task.isCancelled, self.ready else { return }
            self.eval("__reader.apply(\(self.cssJSON), \(self.cfgJSON), null)")
        }
    }

    static func jsString(_ s: String) -> String {
        (try? JSONEncoder().encode(s)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
    }

    private func eval(_ js: String) {
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    private func highlightsJSON() -> String {
        let list = book.annotations.filter { $0.kind == .highlight && $0.chapterIndex == chapterIndex }
            .map { "{\"id\":\"\($0.id.uuidString)\",\"s\":\($0.startOffset),\"e\":\($0.endOffset),\"c\":\"\($0.colorRaw)\"}" }
        return "[" + list.joined(separator: ",") + "]"
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let js = "(function(){ if(!window.__reader) return 'missing'; __reader.setHighlights(\(highlightsJSON())); __reader.apply(\(cssJSON), \(cfgJSON), \(pendingTarget.json)); return 'ok'; })()"
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            if (result as? String) != "ok" { self?.ready = true }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { ready = true }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { ready = true }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        load(chapter: chapterIndex, target: .offset(pageStart))
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        if url.isFileURL {
            let path = url.standardizedFileURL.path
            if let idx = spineURLs.firstIndex(where: { $0.standardizedFileURL.path == path }) {
                if let frag = url.fragment, !frag.isEmpty {
                    go(chapter: idx, target: .anchor(frag.removingPercentEncoding ?? frag))
                } else {
                    go(chapter: idx, target: .fraction(0))
                }
            }
        } else if let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
            UIApplication.shared.open(url)
        }
        decisionHandler(.cancel)
    }

    // MARK: Messages

    private static func int(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }

    func handle(_ body: Any) {
        guard let m = body as? [String: Any], let type = m["type"] as? String else { return }
        switch type {
        case "ready":
            page = Self.int(m["page"])
            pageCount = max(1, Self.int(m["pages"]))
            ready = true
        case "page":
            page = Self.int(m["page"])
            pageCount = max(1, Self.int(m["pages"]))
            turned()
        case "pos":
            page = Self.int(m["page"])
            pageCount = max(1, Self.int(m["pages"]))
            let s = Self.int(m["start"])
            if s >= 0 { pageStart = s }
            pageEnd = max(pageStart, Self.int(m["end"]))
            snippet = m["snippet"] as? String ?? ""
            save(fraction: (m["fraction"] as? NSNumber)?.doubleValue ?? 0)
        case "edge":
            if Self.int(m["dir"]) > 0 {
                if chapterIndex < spineURLs.count - 1 { load(chapter: chapterIndex + 1, target: .fraction(0)); turned() } else { reachedEnd = true }
            } else if chapterIndex > 0 {
                load(chapter: chapterIndex - 1, target: .end)
                turned()
            }
        case "selection":
            let text = (m["text"] as? String ?? "").trimmed
            selection = text.isEmpty ? nil : TextSelection(text: text, start: Self.int(m["start"]), end: Self.int(m["end"]))
        case "note":
            if let t = m["text"] as? String, !t.isEmpty { footnote = Footnote(text: t) }
        default:
            break
        }
    }

    private func turned() {
        let now = Date()
        let delta = now.timeIntervalSince(lastTurn)
        lastTurn = now
        if delta > 2 && delta < 180 {
            ReaderSettings.secondsPerPage = ReaderSettings.secondsPerPage * 0.85 + delta * 0.15
        }
    }

    private func save(fraction: Double) {
        guard spineURLs.indices.contains(chapterIndex) else { return }
        book.chapterIndex = chapterIndex
        book.chapterOffset = pageStart
        book.chapterProgress = fraction
        let within = settings.prefs.paginated ? Double(page + 1) / Double(max(1, pageCount)) : fraction
        book.noteProgress(min(1, max(0, starts[chapterIndex] + weights[chapterIndex] * within)))
        book.finishIfNearEnd()
        book.lastOpened = Date()
        book.currentChapterTitle = chapterTitle(for: chapterIndex)
        book.chapterMinutesLeft = settings.prefs.paginated ? minutesLeftInChapter : -1
    }

    // MARK: Highlights & bookmarks

    @discardableResult
    func addHighlight(_ color: HighlightColor) -> Annotation? {
        guard let sel = selection else { return nil }
        let a = Annotation(kind: .highlight)
        context.insert(a)
        a.chapterIndex = chapterIndex
        a.startOffset = sel.start
        a.endOffset = sel.end
        a.text = sel.text
        a.color = color
        a.chapterTitle = chapterTitle(for: chapterIndex)
        a.progress = book.progress
        book.annotations.append(a)
        try? context.save()
        eval("__reader.addHighlight('\(a.id.uuidString)', \(sel.start), \(sel.end), '\(color.rawValue)'); __reader.clearSelection();")
        selection = nil
        return a
    }

    func clearSelection() {
        eval("__reader.clearSelection()")
        selection = nil
    }

    func updateHighlight(_ a: Annotation) {
        if a.chapterIndex == chapterIndex { eval("__reader.updateHighlight('\(a.id.uuidString)', '\(a.colorRaw)')") }
        try? context.save()
    }

    func delete(_ a: Annotation) {
        if a.kind == .highlight && a.chapterIndex == chapterIndex { eval("__reader.removeHighlight('\(a.id.uuidString)')") }
        book.annotations.removeAll { $0.id == a.id }
        context.delete(a)
        try? context.save()
    }

    var currentBookmark: Annotation? {
        book.annotations.first {
            $0.kind == .bookmark && $0.chapterIndex == chapterIndex && $0.startOffset >= pageStart && $0.startOffset <= max(pageEnd, pageStart)
        }
    }

    func toggleBookmark() {
        if let b = currentBookmark {
            delete(b)
            return
        }
        let a = Annotation(kind: .bookmark)
        context.insert(a)
        a.chapterIndex = chapterIndex
        a.startOffset = pageStart
        a.text = snippet
        a.chapterTitle = chapterTitle(for: chapterIndex)
        a.progress = book.progress
        book.annotations.append(a)
        try? context.save()
        objectWillChange.send()
    }

    func open(_ a: Annotation) {
        go(chapter: a.chapterIndex, target: .offset(a.startOffset))
    }

    // MARK: Gestures

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    @objc private func handleSwipe(_ g: UISwipeGestureRecognizer) {
        guard selection == nil else { return }
        if g.direction == .left { next() } else { prev() }
    }

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        if selection != nil {
            clearSelection()
            return
        }
        let p = g.location(in: webView)
        let width = max(webView.bounds.width, 1)
        webView.evaluateJavaScript("window.__reader ? __reader.hit(\(Int(p.x)), \(Int(p.y))) : 'none'") { [weak self] result, _ in
            guard let self else { return }
            let r = (result as? String) ?? "none"
            if r.hasPrefix("hl:") {
                let id = String(r.dropFirst(3))
                if let a = self.book.annotations.first(where: { $0.id.uuidString == id }) { self.onHighlightTapped?(a) }
                return
            }
            guard r == "none" else { return }
            if self.chromeVisible() { self.onToggleChrome?(); return }
            let x = p.x / width
            if x < 0.25 {
                if self.settings.prefs.tapLeftGoesBack { self.prev() } else { self.next() }
            } else if x > 0.75 {
                self.next()
            } else {
                self.onToggleChrome?()
            }
        }
    }
}
