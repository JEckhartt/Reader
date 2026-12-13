import SwiftData
import SwiftUI
import Translation
import WebKit

struct ReaderView: View {
    let book: Book
    var body: some View {
        if book.format == .pdf {
            PDFReaderScreen(book: book)
        } else {
            EPUBReaderScreen(book: book)
        }
    }
}

struct WebViewHost: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct ReaderLoadError: View {
    let message: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.secondary)
            Text(message).multilineTextAlignment(.center)
            Button("Close") { dismiss() }.buttonStyle(.bordered)
        }
        .padding(40)
    }
}

struct EPUBReaderScreen: View {
    let book: Book
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var settings: ReaderSettings
    @State private var controller: EPUBReaderController?
    @State private var error: String?

    var body: some View {
        Group {
            if let c = controller {
                EPUBReaderContent(controller: c, book: book)
            } else if let e = error {
                ReaderLoadError(message: e)
            } else {
                ProgressView()
            }
        }
        .task {
            guard controller == nil else { return }
            do {
                let manifest = try BookProcessor.loadManifest(for: book.folderURL)
                guard !manifest.spine.isEmpty else { throw ReaderError("This book has no chapters.") }
                let c = EPUBReaderController(book: book, manifest: manifest, context: context, settings: settings)
                controller = c
                c.start()
            } catch {
                self.error = "Couldn't open this book.\n\(error.localizedDescription)"
            }
        }
    }
}

private struct EPUBReaderContent: View {
    @ObservedObject var controller: EPUBReaderController
    let book: Book
    @EnvironmentObject private var settings: ReaderSettings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var chrome = false
    @State private var showContents = false
    @State private var showSettings = false
    @State private var showSearch = false
    @State private var editing: Annotation?
    @State private var define: DefineTerm?
    @State private var translateText: String?
    @State private var scrub: Double?
    @State private var tracker: ReadingTracker?
    @Environment(\.modelContext) private var modelContext

    private var theme: ReaderTheme { settings.prefs.theme }

    var body: some View {
        ZStack {
            theme.background.ignoresSafeArea()

            WebViewHost(webView: controller.webView)
                .opacity(controller.ready ? 1 : 0)
                .animation(.easeOut(duration: 0.15), value: controller.ready)

            statusOverlay
                .opacity(chrome ? 0 : 1)
                .allowsHitTesting(false)

            if chrome { chromeOverlay.transition(.opacity) }

            if controller.selection != nil {
                VStack {
                    Spacer()
                    SelectionBar(
                        onColor: { controller.addHighlight($0) },
                        onCopy: {
                            UIPasteboard.general.string = controller.selection?.text
                            controller.clearSelection()
                        },
                        onDefine: {
                            if let t = controller.selection?.text { define = DefineTerm(term: t) }
                        },
                        onTranslate: Translator.available ? {
                            translateText = controller.selection?.text
                        } : nil
                    )
                    .padding(.bottom, 26)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: chrome)
        .animation(.spring(duration: 0.25), value: controller.selection)
        .preferredColorScheme(theme.colorScheme)
        .statusBarHidden(!chrome)
        .persistentSystemOverlays(chrome ? .automatic : .hidden)
        .onAppear {
            controller.onToggleChrome = { chrome.toggle() }
            controller.chromeVisible = { chrome }
            controller.onHighlightTapped = { editing = $0 }
            UIApplication.shared.isIdleTimerDisabled = settings.prefs.keepAwake
            if tracker == nil { tracker = ReadingTracker(book: book, context: modelContext) }
            tracker?.start()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            tracker?.stop()
            try? book.modelContext?.save()
        }
        .onChange(of: chrome) { _, v in controller.chromeVisible = { v } }
        .onChange(of: settings.prefs) { _, _ in controller.applySettings() }
        .onChange(of: phase) { _, p in
            if p == .active { tracker?.start() } else { tracker?.stop(); try? book.modelContext?.save() }
        }
        .onChange(of: controller.pageStart) { _, _ in tracker?.activity() }
        .onChange(of: controller.chapterIndex) { _, _ in tracker?.activity() }
        .onChange(of: book.progress) { _, _ in tracker?.activity() }
        .translateSheet($translateText)
        .sheet(isPresented: $showSettings) {
            ReaderSettingsSheet(isPDF: false).environmentObject(settings)
        }
        .sheet(isPresented: $showContents) {
            ContentsSheet(
                items: controller.manifest.toc,
                currentID: controller.currentTOCID,
                book: book,
                onItem: { item in
                    controller.go(chapter: item.spineIndex, target: item.fragment.map { .anchor($0) } ?? .fraction(0))
                    showContents = false
                    chrome = false
                },
                onAnnotation: { a in
                    controller.open(a)
                    showContents = false
                    chrome = false
                },
                onDelete: { controller.delete($0) }
            )
        }
        .sheet(isPresented: $showSearch) {
            BookSearchSheet(spine: controller.spineURLs, titleFor: { controller.chapterTitle(for: $0) }) { hit in
                controller.go(chapter: hit.chapter, target: .search(hit.query, hit.occurrence))
                showSearch = false
                chrome = false
            }
        }
        .sheet(item: $editing) { a in
            HighlightEditor(annotation: a, onChange: { controller.updateHighlight(a) }, onDelete: {
                controller.delete(a)
                editing = nil
            })
        }
        .sheet(item: $controller.footnote) { note in
            ScrollView {
                Text(note.text).font(.body).padding(24).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
            .presentationDetents([.fraction(0.3), .medium])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $define) { DictionaryView(term: $0.term).ignoresSafeArea() }
        .alert("End of book", isPresented: $controller.reachedEnd) {
            Button("Mark as Finished") {
                LibraryActions.setStatus(.finished, for: book)
                book.progress = 1
                dismiss()
            }
            Button("Not Now", role: .cancel) {}
        } message: { Text("You've reached the end of “\(book.title)”.") }
    }

    private var statusOverlay: some View {
        VStack {
            Text(controller.chapterTitle(for: controller.chapterIndex))
                .lineLimit(1)
                .padding(.horizontal, 40)
                .padding(.top, 8)
            Spacer()
            HStack {
                if settings.prefs.paginated {
                    Text(controller.pagesLeftInChapter == 0 ? "Last page in chapter" :
                            controller.minutesLeftInChapter <= 1 && controller.pagesLeftInChapter > 1 ? "\(controller.pagesLeftInChapter) pages left in chapter" :
                            "\(controller.minutesLeftInChapter) min left in chapter")
                }
                Spacer()
                Text(book.percentText)
            }
            .padding(.horizontal, max(16, settings.prefs.margin))
            .padding(.bottom, 8)
        }
        .font(.caption2)
        .foregroundStyle(theme.secondary)
    }

    private var chromeOverlay: some View {
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                Button { dismiss() } label: { Image(systemName: "xmark") }
                Button { showContents = true } label: { Image(systemName: "list.bullet") }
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
            .background(theme.background.opacity(0.97).ignoresSafeArea(edges: .top))
            .overlay(alignment: .bottom) { Divider() }

            Spacer()

            VStack(spacing: 8) {
                let shown = scrub ?? book.progress
                Text(scrub != nil ? controller.chapterTitle(for: controller.chapterIndex(forBookFraction: shown)) : controller.chapterTitle(for: controller.chapterIndex))
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
                Slider(value: Binding(get: { scrub ?? book.progress }, set: { scrub = $0 }), in: 0...1, onEditingChanged: { editing in
                    if !editing, let s = scrub {
                        controller.jump(toBookFraction: s)
                        scrub = nil
                    }
                })
                HStack {
                    Text(settings.prefs.paginated ? "Page \(controller.page + 1) of \(controller.pageCount) in chapter" : " ")
                    Spacer()
                    Text("\(Int((shown * 100).rounded()))%")
                }
                .font(.caption)
                .foregroundStyle(theme.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .background(theme.background.opacity(0.97).ignoresSafeArea(edges: .bottom))
            .overlay(alignment: .top) { Divider() }
        }
        .foregroundStyle(theme.foreground)
        .tint(theme.accent)
    }
}

enum Translator {
    static var available: Bool {
        if #available(iOS 17.4, *) { return true }
        return false
    }
}

extension View {
    /// Apple's translation sheet for the given text (iOS 17.4+).
    @ViewBuilder func translateSheet(_ text: Binding<String?>) -> some View {
        if #available(iOS 17.4, *) {
            self.translationPresentation(
                isPresented: Binding(get: { text.wrappedValue != nil }, set: { if !$0 { text.wrappedValue = nil } }),
                text: text.wrappedValue ?? ""
            )
        } else {
            self
        }
    }
}

struct DefineTerm: Identifiable {
    let id = UUID()
    let term: String
}

struct DictionaryView: UIViewControllerRepresentable {
    let term: String
    func makeUIViewController(context: Context) -> UIReferenceLibraryViewController { UIReferenceLibraryViewController(term: term) }
    func updateUIViewController(_ vc: UIReferenceLibraryViewController, context: Context) {}
}

struct SelectionBar: View {
    var onColor: (HighlightColor) -> Void
    var onCopy: () -> Void
    var onDefine: () -> Void
    var onTranslate: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 14) {
            ForEach(HighlightColor.allCases) { c in
                Button { onColor(c) } label: { ColorDot(color: c, size: 26) }
            }
            Divider().frame(height: 24)
            Button(action: onCopy) { Image(systemName: "doc.on.doc") }
            Button(action: onDefine) { Image(systemName: "character.book.closed") }
            if let onTranslate {
                Button(action: onTranslate) { Image(systemName: "translate") }
            }
        }
        .font(.system(size: 17, weight: .medium))
        .foregroundStyle(.primary)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }
}

struct ColorDot: View {
    let color: HighlightColor
    var size: CGFloat = 24
    var selected = false
    var body: some View {
        ZStack {
            if color == .underline {
                Circle().strokeBorder(Color.secondary.opacity(0.5), lineWidth: 1)
                Image(systemName: "underline").font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(color.color)
            } else {
                Circle().fill(color.color)
            }
            if selected { Circle().strokeBorder(Color.primary, lineWidth: 2).padding(-4) }
        }
        .frame(width: size, height: size)
    }
}

struct HighlightEditor: View {
    @Bindable var annotation: Annotation
    var onChange: () -> Void
    var onDelete: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                Text(annotation.text)
                    .font(.system(.body, design: .serif))
                    .lineLimit(8)
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) { Rectangle().fill(annotation.color.color).frame(width: 3) }
                HStack(spacing: 18) {
                    ForEach(HighlightColor.allCases) { c in
                        Button {
                            annotation.color = c
                            onChange()
                        } label: { ColorDot(color: c, size: 30, selected: annotation.color == c) }
                    }
                }
                HStack {
                    Button { UIPasteboard.general.string = annotation.text; dismiss() } label: { Label("Copy", systemImage: "doc.on.doc") }
                    Spacer()
                    ShareLink(item: annotation.text) { Label("Share", systemImage: "square.and.arrow.up") }
                    Spacer()
                    Button(role: .destructive) { onDelete(); dismiss() } label: { Label("Delete", systemImage: "trash") }
                }
                Spacer()
            }
            .padding(24)
            .navigationTitle("Highlight")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium])
    }
}
