import SwiftUI
import WebKit

/// Drives the book reader: opens the book, shows one part at a time, and keeps the place here and on the server.
@Observable @MainActor
final class BookReaderModel {
    let book: BookToRead
    private(set) var text: (any BookText)?
    private(set) var part = 0
    /// How far into the part, 0 to 1.
    private(set) var fraction = 0.0
    private(set) var isLoading = true
    private(set) var error: String?
    /// Reads the book aloud, also when the phone is locked.
    let narrator = BookNarrator()
    /// The page moves along with the voice until somebody scrolls away from it.
    private(set) var isFollowing = true
    @ObservationIgnored let web: WKWebView
    @ObservationIgnored var tappedPage: () -> Void = {}

    @ObservationIgnored private let source = BookPaperSource()
    @ObservationIgnored private let gate = BookPaperGate()
    @ObservationIgnored private var watching: [NSKeyValueObservation] = []
    /// Set while a page is put back to where it was; pictures that arrive late move the text under it.
    @ObservationIgnored private var restoring: Double?
    @ObservationIgnored private var settled: Task<Void, Never>?
    @ObservationIgnored private var reporting: Task<Void, Never>?
    @ObservationIgnored private var turning: Task<Void, Never>?
    @ObservationIgnored private var reported: BookPlace?
    @ObservationIgnored private var lastLink = Date.distantPast
    @ObservationIgnored private var startKey: String?
    /// The part the web view has, which stays behind while the app is in the background.
    @ObservationIgnored private var loaded: Int?
    /// The reader went somewhere else in the book: the voice goes on from what is shown there.
    @ObservationIgnored private var voiceFollows = false
    private let store = BookStore.shared

    /// `chapter` opens a novel at that chapter instead of where the reader was.
    init(book: BookToRead, chapter: String? = nil) {
        self.book = book
        startKey = chapter
        web = WKWebView(frame: .zero, configuration: BookPaper.configuration(source))
        web.navigationDelegate = gate
        web.allowsLinkPreview = false
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.showsHorizontalScrollIndicator = false
        source.page = { [weak self] in await self?.document($0) }
        gate.tapped = { [weak self] in self?.follow($0) }
        gate.loaded = { [weak self] in self?.pageLoaded() }
        narrator.load = { [weak self] in try await self?.spoken($0) }
        narrator.said = { [weak self] in self?.voiceMoved($0, $1, $2) }
        watching = [
            web.scrollView.observe(\.contentOffset) { [weak self] _, _ in MainActor.assumeIsolated { self?.scrolled() } },
            web.scrollView.observe(\.contentSize) { [weak self] _, _ in MainActor.assumeIsolated { self?.putBack() } },
        ]
    }

    var parts: Int { text?.parts ?? 0 }
    var overall: Double { parts == 0 ? 0 : min(1, (Double(part) + fraction) / Double(parts)) }
    var entry: BookEntry? { text?.entry(at: part) }
    var isFinished: Bool { parts > 0 && part == parts - 1 && fraction > 0.97 }

    // MARK: Opening

    func start() async {
        guard text == nil else { return }
        isLoading = true; error = nil
        do {
            let opened = try await open()
            guard opened.parts > 0 else { throw OwnServerError(kind: .odd, message: "There is nothing to read in this book.") }
            source.picture = { await opened.picture($0) }
            var place = store.saved(book.id)?.place
            if case .book(let item) = book, !OfflineMode.shared.isOn, let client = OwnServerStore.shared.books(item.serverId),
               let kept = await client.place(of: item), place == nil || kept.updatedAt > place!.updatedAt.addingTimeInterval(5) { place = kept }
            guard !Task.isCancelled else { return }
            text = opened
            if let startKey, case .novel = book, let saved = place, saved.href != startKey { place = BookPlace(part: 0, href: startKey, fraction: 0) }
            else if let startKey, place == nil { place = BookPlace(part: 0, href: startKey, fraction: 0) }
            let at = place.map(opened.part) ?? 0
            show(min(at, opened.parts - 1), fraction: place?.fraction ?? 0)
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
            isLoading = false
        }
    }

    private func open() async throws -> any BookText {
        switch book {
        case .book(let item):
            let file = try await store.epub(item)
            do { return EpubText(try await Task.detached { try EpubBook(file: file) }.value) } catch {
                // A broken file would fail the same way for ever.
                store.removeFile(item.id)
                throw error
            }
        case .novel(let novel):
            guard !OfflineMode.shared.isOn else { throw OwnServerError(kind: .missing, message: "Novels are read from the web, and Pier is in offline mode.") }
            ForeignAddons.shared.syncNovels()
            guard let source = NovelSources.shared.source(novel.sourceId) else { throw OwnServerError(kind: .missing, message: "The source this novel came from is no longer added.") }
            return NovelText(source: source, novel: novel, chapters: try await source.chapters(novel))
        }
    }

    // MARK: Pages

    /// Built when the web view asks for it.
    private func document(_ n: Int) async -> String? {
        guard let text else { return nil }
        let look = store.look
        do {
            let body = try await Task.detached { try await text.body(n) }.value
            return BookPaper.document(body.html, title: body.title, look: look, next: n + 1 < text.parts)
        } catch {
            if n == part { self.error = error.localizedDescription; isLoading = false }
            return nil
        }
    }

    func show(_ n: Int, anchor: String? = nil, fraction: Double = 0) {
        if narrator.isActive, n != part || anchor != nil { voiceFollows = true }
        open(n, anchor: anchor, fraction: fraction)
    }

    private func open(_ n: Int, anchor: String? = nil, fraction: Double = 0) {
        guard n >= 0, n < parts else { return }
        part = n
        self.fraction = fraction
        restoring = anchor == nil ? fraction : nil
        isLoading = true; error = nil
        loaded = n
        web.load(URLRequest(url: BookPaper.part(n, anchor: anchor)))
        save()
    }

    func next() { if part + 1 < parts { Haptics.tap(); show(part + 1) } }
    func previous() { if part > 0 { Haptics.tap(); show(part - 1) } }
    func retry() { if text == nil { Task { await start() } } else { show(part, fraction: fraction) } }

    /// The look changed: the same words at the same place.
    func redraw() { if text != nil { show(part, fraction: fraction) } }

    private func follow(_ url: URL) {
        lastLink = Date()
        if url.host == "go" { next(); return }
        guard let target = BookPaper.target(url) else { return }
        show(target.part, anchor: target.anchor)
    }

    /// A tap on a link also reaches the page, so the page waits a moment before it reacts.
    func pageTapped() {
        turning?.cancel()
        turning = Task {
            try? await Task.sleep(for: .milliseconds(220))
            if !Task.isCancelled, Date().timeIntervalSince(lastLink) > 0.5 { tappedPage() }
        }
    }

    private func pageLoaded() {
        isLoading = false
        putBack()
        if voiceFollows {
            voiceFollows = false
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                let playing = narrator.isPlaying
                if narrator.isActive { narrator.start(book, part: part, offset: await firstShown() ?? 0, playing: playing) }
            }
        } else if narrator.isActive, narrator.part == part, let line = narrator.line { Task { await mark(line) } }
        settled?.cancel()
        settled = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { restoring = nil }
        }
    }

    private var range: (top: CGFloat, length: CGFloat) {
        let s = web.scrollView, top = -s.adjustedContentInset.top
        return (top, s.contentSize.height + s.adjustedContentInset.bottom - s.bounds.height - top)
    }

    private func putBack() {
        guard let restoring, !isLoading, !web.scrollView.isDragging else { return }
        let r = range
        guard r.length > 0, restoring > 0 else { return }
        web.scrollView.contentOffset.y = r.top + r.length * restoring
    }

    private func scrolled() {
        guard !isLoading, web.scrollView.bounds.height > 0 else { return }
        if web.scrollView.isDragging { restoring = nil; if narrator.isActive { isFollowing = false } }
        guard restoring == nil else { return }
        let r = range
        let now = r.length <= 1 ? 1 : min(1, max(0, Double((web.scrollView.contentOffset.y - r.top) / r.length)))
        guard abs(now - fraction) > 0.002 else { return }
        fraction = now
        save()
    }

    // MARK: Reading aloud

    /// Starts with the first sentence on the screen.
    func readAloud() {
        guard !narrator.isActive else { narrator.toggle(); return }
        Haptics.tap()
        isFollowing = true
        let part = part
        Task { narrator.start(book, part: part, offset: await firstShown() ?? 0) }
    }

    func stopReading() {
        narrator.stop()
        voiceFollows = false
        Task { _ = try? await web.callAsyncJavaScript(ReadAloudPage.clear, contentWorld: .defaultClient) }
    }

    private func spoken(_ n: Int) async throws -> SpokenPage? {
        guard let text, n < text.parts else { return nil }
        return try await Task.detached {
            let body = try await text.body(n)
            return ReadAloudText.page(BookPaper.heading(body.title) + body.html)
        }.value
    }

    private func voiceMoved(_ n: Int, _ line: SpokenLine, _ page: SpokenPage) {
        narrator.setChapter(text?.entry(at: n)?.title)
        guard UIApplication.shared.applicationState != .background else {
            // The web view sleeps with the screen; only the place is kept, and the page follows when the app is back.
            part = n
            fraction = Double(line.start) / Double(max(1, page.length))
            isFollowing = true
            save()
            return
        }
        guard !voiceFollows else { return }
        if n != part || loaded != n { open(n, fraction: Double(line.start) / Double(max(1, page.length))) } else if !isLoading { Task { await mark(line) } }
    }

    /// Colours the sentence, and brings it into view when the page follows the voice.
    private func mark(_ line: SpokenLine) async {
        guard let spot = (try? await web.callAsyncJavaScript(ReadAloudPage.show, arguments: ["start": line.start, "end": line.end], contentWorld: .defaultClient)) as? [Double],
              spot.count == 2, narrator.isActive, loaded == narrator.part else { return }
        let s = web.scrollView, height = s.bounds.height
        guard height > 0, !s.isDragging, !s.isDecelerating else { return }
        let shown = (s.contentOffset.y + web.safeAreaInsets.top + 56)...(s.contentOffset.y + height - web.safeAreaInsets.bottom - 150)
        let isShown = shown.contains(spot[0]) && (shown.contains(spot[1]) || spot[1] - spot[0] > height / 2)
        if isShown { isFollowing = true }
        guard isFollowing, !isShown else { return }
        restoring = nil
        let r = range
        s.setContentOffset(CGPoint(x: s.contentOffset.x, y: min(max(r.top, spot[0] - height * 0.28), r.top + max(0, r.length))), animated: !UIAccessibility.isReduceMotionEnabled)
    }

    func backToVoice() {
        isFollowing = true
        if narrator.part != part || loaded != narrator.part { open(narrator.part, fraction: 0) } else if let line = narrator.line { Task { await mark(line) } }
    }

    /// The app is on the screen again after the voice went on without it.
    func cameBack() {
        guard narrator.isActive, let line = narrator.line else { return }
        if loaded != narrator.part { open(narrator.part, fraction: fraction) } else { Task { await mark(line) } }
    }

    private func firstShown() async -> Int? {
        let from = web.scrollView.contentOffset.y + (fraction > 0.001 ? web.safeAreaInsets.top + 52 : 0)
        return (try? await web.callAsyncJavaScript(ReadAloudPage.first, arguments: ["from": from], contentWorld: .defaultClient)) as? Int
    }

    // MARK: The place

    private var place: BookPlace { BookPlace(part: part, href: text?.href(part), fraction: fraction) }

    private func save() {
        guard text != nil else { return }
        store.move(book, to: place, chapter: entry?.title, fraction: overall, finished: isFinished)
        reporting?.cancel()
        reporting = Task {
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { await report() }
        }
    }

    private func report() async {
        guard case .book(let item) = book, let client = OwnServerStore.shared.books(item.serverId), !OfflineMode.shared.isOn else { return }
        let now = place
        if let reported, reported.part == now.part, abs(reported.fraction - now.fraction) < 0.005 { return }
        reported = now
        await client.report(item, at: now, parts: parts, finished: isFinished)
    }

    func close() {
        reporting?.cancel()
        store.flush()
        guard text != nil, error == nil else { return }
        // Sent even when the app is being put away at the same moment.
        let task = UIApplication.shared.beginBackgroundTask()
        Task { await report(); UIApplication.shared.endBackgroundTask(task) }
    }
}
