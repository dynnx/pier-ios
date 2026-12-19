import SwiftUI
import UIKit
import Observation

/// A page on screen: which of the open chapters it belongs to, and where in it. -1 is what follows the last page.
struct MangaPageRef: Hashable {
    var section: Int
    var page: Int
}

/// One reading session: the title's chapters, the ones open one after another, and where the reader is.
@Observable
@MainActor
final class MangaReaderModel {
    struct Section: Identifiable {
        let id: Int
        let index: Int
        let chapter: MangaChapter
        var pages: [URL]
    }

    private(set) var manga: MangaSummary
    private(set) var chapters: [MangaChapter] = []
    /// Chapters read in one go: the one opened, then each next one as its turn comes.
    private(set) var sections: [Section] = []
    /// The section being read.
    private(set) var current = 0
    /// Zero-based page being read.
    private(set) var page = 0
    private(set) var isLoading = true
    private(set) var error: String?
    /// The next chapter is being fetched, or couldn't be.
    private(set) var isExtending = false
    private(set) var extendFailed = false
    /// Bumped whenever the reader starts over at a chapter, so the page views start fresh.
    private(set) var loadToken = 0
    /// Page the views should scroll to (slider, tap zones); `jumpTick` changes with each request.
    private(set) var jump = MangaPageRef(section: 0, page: 0)
    private(set) var jumpTick = 0
    /// Width ÷ height of pages that have loaded, so the strip keeps its layout while scrolling back.
    private(set) var aspects: [URL: CGFloat] = [:]
    var autoScroll = false
    /// Nothing read in this session is kept or sent anywhere.
    var isPrivate = false

    /// The open chapter lives on a publisher's site.
    private(set) var external: URL?

    /// The chapter asked for last, loaded or not.
    private var index = 0
    @ObservationIgnored private var nextSection = 0
    @ObservationIgnored private var renewing: Set<Int> = []
    @ObservationIgnored private var renewedAt = Date.distantPast
    @ObservationIgnored private var completed: Set<Int> = []
    @ObservationIgnored private var requestedChapterId: String?
    private let store = MangaStore.shared

    init(manga: MangaSummary) { self.manga = manga }

    var section: Section? { sections.first { $0.id == current } }
    var pages: [URL] { section?.pages ?? [] }
    var chapter: MangaChapter? { section?.chapter ?? (chapters.indices.contains(index) ? chapters[index] : nil) }
    var place: MangaPageRef { MangaPageRef(section: current, page: page) }
    private var readingIndex: Int { section?.index ?? index }
    var hasNext: Bool { readingIndex + 1 < chapters.count }
    var hasPrevious: Bool { readingIndex > 0 }
    func following(_ i: Int) -> MangaChapter? { chapters.indices.contains(i + 1) ? chapters[i + 1] : nil }

    // MARK: Layout

    var isComic: Bool { Comics.shared.isComic(manga) }
    /// Picked for this title, else what suits it: webtoons scroll, manga and comics turn pages.
    var mode: MangaReaderMode {
        if let picked = store.layout(for: manga.id) { return picked }
        if isComic { return .paged }
        guard store.prefs.autoLayout else { return store.prefs.mode }
        if let seen = store.seenLayouts[MangaTracking.shared.series(manga.id)] { return seen }
        switch MangaTracking.shared.country(manga.id) {
        case "KR", "CN", "TW": return .long
        case "JP": return .paged
        default: return store.prefs.mode
        }
    }
    /// Only page by page: the pages of a strip have to meet edge to edge.
    var crops: Bool { store.prefs.cropMargins && mode == .paged }
    /// Korean and Chinese titles and comics read left to right; a comic can be turned around on its own.
    var isRTL: Bool { isComic ? Comics.shared.readsRightToLeft(manga.id) : store.prefs.rtl && !["KR", "CN", "TW"].contains(MangaTracking.shared.country(manga.id) ?? "") }

    func learned(_ image: UIImage, of url: URL) {
        guard image.size.height > 0 else { return }
        let a = image.size.width / image.size.height
        guard aspects[url] != a else { return }
        aspects[url] = a
        // Pages several times taller than wide are a webtoon's strips, whatever AniList says or doesn't.
        guard mode == .paged, !isComic, store.prefs.autoLayout, store.layout(for: manga.id) == nil else { return }
        let seen = pages.compactMap { aspects[$0] }
        if seen.count >= 3, seen.filter({ $0 < 0.45 }).count * 2 > seen.count { store.noteLayout(.long, for: manga.id) }
    }

    /// Pages shown together: two facing ones on a wide screen, with the cover and double-page scans on their own.
    func spreads(_ s: Section, paired: Bool) -> [[Int]] {
        let cover = store.prefs.singleCover, smart = store.prefs.smartSpreads || isComic
        guard paired else { return s.pages.indices.map { [$0] } }
        var out: [[Int]] = [], i = 0
        func isWide(_ p: Int) -> Bool { smart && (aspects[s.pages[p]] ?? 0.7) > 1 }
        while i < s.pages.count {
            if (cover && i == 0) || isWide(i) || i + 1 >= s.pages.count || isWide(i + 1) { out.append([i]); i += 1 }
            else { out.append([i, i + 1]); i += 2 }
        }
        return out
    }

    // MARK: Opening

    func start(chapterId: String?, page: Int? = nil) async {
        requestedChapterId = chapterId
        isLoading = true
        Task { await MangaTracking.shared.fillCountries() }
        Comics.shared.remember(manga)
        error = nil
        do {
            chapters = try await store.chapters(for: manga)
        } catch {
            self.error = error.localizedDescription
            isLoading = false
            return
        }
        guard !chapters.isEmpty else {
            error = "The source lists no chapters for this title."
            isLoading = false
            return
        }
        var target = 0
        if let chapterId, let i = chapters.firstIndex(where: { $0.id == chapterId }) {
            target = i
        } else if let e = store.progressEntry(manga.id), let i = chapters.firstIndex(where: { $0.id == e.chapterId }) {
            // Resume: the chapter in progress, or the one after it when that was finished.
            target = e.completed == true ? min(i + 1, chapters.count - 1) : i
        } else if let i = chapters.firstIndex(where: { !store.isRead(manga.id, $0) }) {
            target = i
        }
        await open(target, at: chapterId == chapters[target].id ? page : nil)
    }

    func retry() async {
        if chapters.isEmpty { await start(chapterId: requestedChapterId) } else { await open(index) }
    }

    func open(_ i: Int, at page: Int? = nil) async {
        guard chapters.indices.contains(i) else { return }
        index = i
        let chapter = chapters[i]
        isLoading = true
        error = nil
        sections = []
        completed = []
        extendFailed = false
        external = chapter.externalURL.flatMap(URL.init(string:))
        if external != nil {
            error = "\(chapter.label) is on \(chapter.externalSite ?? "the publisher's site"), not here."
            isLoading = false
            return
        }
        do {
            let urls = try await fetchPages(chapter)
            guard index == i, chapters.indices.contains(i), chapters[i].id == chapter.id else { return }
            guard !urls.isEmpty else {
                error = "This chapter has no pages. The source may have removed it."
                isLoading = false
                return
            }
            // Where this device left off, else where the server says another device did.
            let resume = page ?? store.resumePage(mangaId: manga.id, chapterId: chapter.id)
                ?? ((!chapter.serverRead ? chapter.serverPage : nil) ?? 0)
            nextSection += 1
            sections = [Section(id: nextSection, index: i, chapter: chapter, pages: urls)]
            current = nextSection
            self.page = min(max(0, resume), urls.count - 1)
            loadToken += 1
            isLoading = false
            record()
        } catch {
            guard index == i, chapters.indices.contains(i), chapters[i].id == chapter.id else { return }
            self.error = error.localizedDescription
            isLoading = false
        }
    }

    /// Goes on in another source, at the same chapter.
    func move(to other: MangaSummary) async {
        // A place in shuffled pages means nothing elsewhere.
        let number = chapter?.chapter.flatMap(Double.init), at = isShuffled ? 0 : page
        isLoading = true
        error = nil
        do {
            let list = try await store.chapters(for: other)
            guard !list.isEmpty else { throw MangaDexError(message: "That source lists no chapters for this title.") }
            let same = number.flatMap { n in list.firstIndex { $0.chapter.flatMap(Double.init) == n } }
            let near = number.flatMap { n in list.firstIndex { ($0.chapter.flatMap(Double.init) ?? -1) > n } }
            manga = other
            chapters = list
            // The same chapter is cut into about as many pages everywhere.
            await open(same ?? near ?? 0, at: same == nil ? 0 : at)
        } catch {
            self.error = error.localizedDescription
            isLoading = false
            sections = []
        }
    }

    private func fetchPages(_ chapter: MangaChapter) async throws -> [URL] {
        if let saved = MangaDownloads.shared.pages(chapter.id) { return saved }
        guard let client = store.client(owning: manga) else { throw MangaDexError(message: "The source this title came from is turned off.") }
        let urls = try await client.pageUrls(chapter.id).compactMap(URL.init(string:))
        store.noteOrder(of: urls, from: manga.serverId)
        return urls
    }

    var isShuffled: Bool { store.shuffledServers.contains(manga.serverId) }

    /// Page addresses expire after a while. Asks for new ones without losing the place.
    func renew(_ url: URL) async {
        guard let s = sections.first(where: { $0.pages.contains(url) }), !renewing.contains(s.id), Date().timeIntervalSince(renewedAt) > 20 else { return }
        renewing.insert(s.id)
        defer { renewing.remove(s.id) }
        renewedAt = Date()
        guard let urls = try? await fetchPages(s.chapter), let i = sections.firstIndex(where: { $0.id == s.id }), urls.count == sections[i].pages.count else { return }
        for (old, new) in zip(sections[i].pages, urls) where aspects[new] == nil { aspects[new] = aspects[old] }
        sections[i].pages = urls
    }

    /// Loads a page, trying again on its own before giving up.
    func image(_ url: URL, widthPx: Int) async -> UIImage? {
        let crop = crops
        for wait in [0.0, 1.2, 3] {
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            if Task.isCancelled { return nil }
            if let image = await MangaImageLoader.shared.image(url, widthPx: widthPx, crop: crop) { return image }
        }
        return nil
    }

    // MARK: Going on

    /// Skipped chapters and publisher sites are the reader's decision, so those wait for a tap.
    func opensNextByItself(after s: Section) -> Bool {
        guard store.prefs.autoNextChapter, let next = following(s.index) else { return false }
        return next.externalURL == nil && next.gap(after: s.chapter.chapter.flatMap(Double.init)) == nil
    }

    /// Adds the next chapter below the last one, ahead of time.
    func extend() {
        guard let last = sections.last, !isExtending, opensNextByItself(after: last), let next = following(last.index) else { return }
        isExtending = true
        extendFailed = false
        let token = loadToken
        Task {
            defer { isExtending = false }
            do {
                let urls = try await fetchPages(next)
                guard token == loadToken, sections.last?.id == last.id else { return }
                guard !urls.isEmpty else { extendFailed = true; return }
                nextSection += 1
                sections.append(Section(id: nextSection, index: last.index + 1, chapter: next, pages: urls))
            } catch { if token == loadToken { extendFailed = true } }
        }
    }

    /// The pages after one, over the chapter's end if need be.
    func upcoming(after ref: MangaPageRef, _ n: Int) -> [URL] {
        guard let i = sections.firstIndex(where: { $0.id == ref.section }) else { return [] }
        let rest = ref.page < 0 ? [] : Array(sections[i].pages.dropFirst(ref.page + 1).prefix(n))
        guard rest.count < n, i + 1 < sections.count else { return rest }
        return rest + sections[i + 1].pages.prefix(n - rest.count)
    }

    /// The views report the page now in front. In paged mode showing the last page finishes the chapter
    /// (desktop's rule); the vertical strip finishes it when its end is reached.
    func show(_ ref: MangaPageRef, finishes: Bool = false) {
        guard let s = sections.first(where: { $0.id == ref.section }) else { return }
        if ref.page >= s.pages.count - 4 || ref.page < 0, s.id == sections.last?.id { extend() }
        if ref.page < 0 { finish(s.id); return }
        guard s.pages.indices.contains(ref.page) else { return }
        let ends = finishes && !completed.contains(s.id)
        guard ref != place || ends else { return }
        current = s.id
        page = ref.page
        if ends { completed.insert(s.id) } else if completed.contains(s.id) { return }   // looking back changes nothing
        record()
    }

    func finish(_ id: Int) {
        guard let s = sections.first(where: { $0.id == id }), completed.insert(id).inserted else { return }
        record(s)
    }

    private func record() { if let section { record(section) } }
    private func record(_ s: Section) {
        guard !isPrivate, !s.pages.isEmpty else { return }
        let done = completed.contains(s.id)
        store.record(manga: manga, chapter: s.chapter, page: done ? s.pages.count : page + 1, totalPages: s.pages.count, completed: done)
    }

    func jump(to p: Int) {
        guard !pages.isEmpty else { return }
        jump = MangaPageRef(section: current, page: min(max(0, p), pages.count - 1))
        jumpTick += 1
    }

    func next() {
        guard hasNext else { return }
        // Already below this one.
        if let i = sections.firstIndex(where: { $0.id == current }), i + 1 < sections.count {
            jump = MangaPageRef(section: sections[i + 1].id, page: 0)
            jumpTick += 1
            return
        }
        Task { await open(readingIndex + 1) }
    }
    func previous() { if hasPrevious { Task { await open(readingIndex - 1) } } }
}

/// Full-screen reader: a vertical strip or one page at a time, pinch to zoom, tap to show the controls.
struct MangaReaderView: View {
    let request: MangaReaderRequest

    @State private var model: MangaReaderModel
    @State private var chrome = true
    @State private var scrub: Double = 0
    @State private var isScrubbing = false
    @State private var sheet: Sheet?
    @State private var asksPage = false
    @State private var typedPage = ""
    /// Kept a minute fresh, for the hours night reading is on.
    @State private var now = Date()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale
    private let store = MangaStore.shared

    private enum Sheet: String, Identifiable { case settings, chapters, sources; var id: String { rawValue } }

    init(request: MangaReaderRequest) {
        self.request = request
        _model = State(initialValue: MangaReaderModel(manga: request.manga))
    }

    private var background: Color {
        let v = store.prefs.bg.hex
        return Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
    private var isComfortable: Bool { store.prefs.isComfortable(at: now) }
    private var showsChrome: Bool { chrome || model.isLoading || model.error != nil }

    var body: some View {
        ZStack {
            background.ignoresSafeArea()
            content
            comfort
            if showsChrome {
                VStack(spacing: 0) {
                    topBar
                    if model.isShuffled, model.error == nil, !model.isComic, store.servers.count > 1 { shuffledNote }
                    Spacer(minLength: 0)
                    if !model.pages.isEmpty { bottomBar }
                }
                .transition(.opacity)
            } else if !model.pages.isEmpty {
                pageCount
            }
        }
        .statusBarHidden(!showsChrome)
        .persistentSystemOverlays(showsChrome ? .automatic : .hidden)
        .preferredColorScheme(.dark)
        .task { await model.start(chapterId: request.chapterId, page: request.page) }
        .task { while !Task.isCancelled { try? await Task.sleep(for: .seconds(30)); now = Date() } }
        .alert("Go to page", isPresented: $asksPage) {
            TextField("1 to \(model.pages.count)", text: $typedPage).keyboardType(.numberPad)
            Button("Go") { if let n = Int(typedPage) { model.jump(to: n - 1) } }
            Button("Cancel", role: .cancel) {}
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = store.prefs.keepAwake
            PlayerOrientation.readerOpened(rotates: store.prefs.rotates)
        }
        .onChange(of: store.prefs.keepAwake) { UIApplication.shared.isIdleTimerDisabled = store.prefs.keepAwake }
        .onChange(of: store.prefs.rotates) { PlayerOrientation.readerOpened(rotates: store.prefs.rotates) }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            PlayerOrientation.readerClosed()
            store.flush()
            TVMangaLink.shared.sync()
            MangaDownloads.shared.sweep()
        }
        .onChange(of: model.place) { if !isScrubbing { scrub = Double(model.page) } }
        .onChange(of: model.loadToken) { scrub = Double(model.page) }
        .onChange(of: model.mode) { model.autoScroll = false }
        .sheet(item: $sheet) { which in
            switch which {
            case .settings: MangaReaderSettingsSheet(model: model)
            case .chapters: MangaReaderChaptersSheet(model: model) { sheet = .sources }
            case .sources: MangaReaderSourcesSheet(model: model)
            }
        }
    }

    private func toggleChrome() {
        withAnimation(.easeInOut(duration: 0.18)) {
            if model.autoScroll { model.autoScroll = false; chrome = true } else { chrome.toggle() }
        }
    }

    /// Darker and warmer than the screen's own setting, for reading at night.
    @ViewBuilder
    private var comfort: some View {
        Group {
            if isComfortable, store.prefs.warmth > 0 {
                Color(red: 1, green: 1 - 0.28 * store.prefs.warmth, blue: 1 - 0.62 * store.prefs.warmth).blendMode(.multiply)
            }
            if isComfortable, store.prefs.dim > 0 { Color.black.opacity(store.prefs.dim * 0.8) }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var shuffledNote: some View {
        HStack(spacing: 10) {
            Text("\(store.server(model.manga.serverId)?.name ?? "This source") sends pages out of order.").font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Switch source") { sheet = .sources }.font(.system(size: 14, weight: .semibold)).foregroundStyle(Studio.on ? .white : Color.accent).frame(minHeight: 44)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .background(Color.surface)
    }

    private var pageCount: some View {
        VStack {
            Spacer()
            Text("\(model.page + 1) / \(model.pages.count)")
                .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                .foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.black.opacity(0.4), in: Capsule())
                .padding(.bottom, 10)
        }
        .ignoresSafeArea(edges: .bottom)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var content: some View {
        if let error = model.error {
            VStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 30)).foregroundStyle(.white.opacity(0.7))
                Text(error).font(.system(size: 15)).foregroundStyle(.white.opacity(0.8)).multilineTextAlignment(.center)
                SiteCheckRows(message: error) { Task { await model.retry() } }.frame(maxWidth: 420)
                if let url = model.external {
                    Link("Open it there", destination: url).buttonStyle(GlassPillStyle())
                } else {
                    Button("Try again") { Task { await model.retry() } }.buttonStyle(GlassPillStyle())
                }
                if store.servers.count > 1, !model.isComic { Button("Try another source") { sheet = .sources }.buttonStyle(GlassPillStyle()) }
                if model.external != nil, model.hasNext { Button("Next chapter") { model.next() }.buttonStyle(GlassPillStyle()) }
            }
            .padding(32)
        } else if model.isLoading {
            ProgressView().tint(.white)
        } else {
            // Pages are drawn at up to 1.5× the screen width so a pinch stays readable without holding
            // full-size scans in memory.
            GeometryReader { geo in
                let px = Int(min(min(geo.size.width, geo.size.height) * displayScale * 1.5, 2000))
                Group {
                    switch model.mode {
                    case .long: MangaLongStrip(model: model, pixelWidth: px, onTap: toggleChrome)
                    case .paged: MangaPagedStrip(model: model, pixelWidth: px, paired: store.prefs.spreads && geo.size.width > geo.size.height, onTap: toggleChrome)
                    }
                }
                .id("\(model.loadToken)-\(model.mode.rawValue)-\(geo.size.width > geo.size.height)-\(store.prefs.spreads)-\(store.prefs.singleCover)-\(store.prefs.smartSpreads)-\(model.crops)")
                .environment(\.mangaPageLook, MangaPageLook(invert: store.prefs.invert && isComfortable, blackAndWhite: store.prefs.blackAndWhite))
            }
            .ignoresSafeArea()
        }
    }

    // MARK: Controls

    /// A flat dark strip in Studio, the system's blur in the classic look.
    private var barFill: AnyShapeStyle {
        Studio.on ? AnyShapeStyle(Color(white: 0.055).opacity(0.95)) : AnyShapeStyle(.ultraThinMaterial.opacity(0.96))
    }

    private var topBar: some View {
        HStack(spacing: 2) {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Close reader")
            Button { sheet = .chapters } label: {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.manga.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                        if let c = model.chapter {
                            Text(c.subtitle.map { "\(c.label) · \($0)" } ?? c.label)
                                .font(.system(size: 12)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                        }
                    }
                    if !model.chapters.isEmpty {
                        Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold)).foregroundStyle(.white.opacity(0.7))
                    }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .disabled(model.chapters.isEmpty)
            .accessibilityHint("Shows the chapters")
            Spacer(minLength: 8)
            if model.mode == .long, !model.pages.isEmpty {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { model.autoScroll.toggle(); chrome = !model.autoScroll }
                } label: {
                    Image(systemName: model.autoScroll ? "pause.fill" : "play.fill").font(.system(size: 15, weight: .semibold)).frame(width: 44, height: 44)
                }
                .accessibilityLabel(model.autoScroll ? "Stop scrolling" : "Scroll by itself")
            }
            if let chapter = model.chapter, !model.pages.isEmpty, !model.isPrivate, let tv = TVMangaLink.shared.tvName {
                Button {
                    Haptics.tap()
                    Task { if await TVMangaLink.shared.read(model.manga, chapter: chapter, page: model.page, pages: model.pages.count) { dismiss() } }
                } label: {
                    Group {
                        if TVMangaLink.shared.opening != nil { ProgressView().tint(.white) } else { Image(systemName: "appletv").font(.system(size: 16, weight: .semibold)) }
                    }
                    .frame(width: 44, height: 44)
                }
                .disabled(TVMangaLink.shared.opening != nil)
                .accessibilityLabel("Go on reading on \(tv)")
                .tvMangaFailure()
            }
            if let chapter = model.chapter, !model.pages.isEmpty {
                let marked = store.isBookmarked(chapter.id, page: model.page)
                Button {
                    Haptics.tap()
                    store.toggleBookmark(manga: model.manga, chapter: chapter, page: model.page, of: model.pages.count)
                } label: {
                    Image(systemName: marked ? "bookmark.fill" : "bookmark").font(.system(size: 16, weight: .semibold)).contentTransition(.symbolEffect(.replace)).frame(width: 44, height: 44)
                }
                .accessibilityLabel(marked ? "Remove the bookmark from this page" : "Bookmark this page")
            }
            Button { sheet = .settings } label: {
                Image(systemName: "textformat.size").font(.system(size: 16, weight: .semibold)).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Reader settings")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .padding(.bottom, Studio.on ? 2 : 6)
        .background(barFill, ignoresSafeAreaEdges: [.top, .horizontal])
        .environment(\.colorScheme, .dark)
    }

    private var bottomBar: some View {
        let last = max(model.pages.count - 1, 1)
        let flipped = model.mode == .paged && model.isRTL
        return HStack(spacing: 8) {
            Button { model.previous() } label: {
                Image(systemName: "backward.end.fill").font(.system(size: 14, weight: .semibold)).frame(width: 44, height: 44)
            }
            .disabled(!model.hasPrevious)
            .opacity(model.hasPrevious ? 1 : 0.35)
            .accessibilityLabel("Previous chapter")
            Slider(value: $scrub, in: 0...Double(last), step: 1) { editing in
                isScrubbing = editing
                if !editing { model.jump(to: Int(scrub)) }
            }
            .tint(Color.accent)
            .disabled(model.pages.count < 2)
            .environment(\.layoutDirection, flipped ? .rightToLeft : .leftToRight)
            .accessibilityLabel("Page")
            .accessibilityValue("\(Int(scrub) + 1) of \(model.pages.count)")
            Button { typedPage = ""; asksPage = true } label: {
                Text("\((isScrubbing ? Int(scrub) : model.page) + 1) / \(model.pages.count)")
                    .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    .frame(minWidth: 58, minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Page \(model.page + 1) of \(model.pages.count)")
            .accessibilityHint("Goes to a page you type")
            Button { model.next() } label: {
                Image(systemName: "forward.end.fill").font(.system(size: 14, weight: .semibold)).frame(width: 44, height: 44)
            }
            .disabled(!model.hasNext)
            .opacity(model.hasNext ? 1 : 0.35)
            .accessibilityLabel("Next chapter")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .padding(.top, Studio.on ? 2 : 6)
        .background(barFill, ignoresSafeAreaEdges: [.bottom, .horizontal])
        .environment(\.colorScheme, .dark)
    }
}

/// How the pages themselves are coloured. The controls around them stay as they are.
struct MangaPageLook: Hashable { var invert = false; var blackAndWhite = false }
extension EnvironmentValues { @Entry var mangaPageLook = MangaPageLook() }
private struct MangaPageLookModifier: ViewModifier {
    @Environment(\.mangaPageLook) private var look
    @ViewBuilder
    func body(content: Content) -> some View {
        if look.invert { content.saturation(look.blackAndWhite ? 0 : 1).colorInvert() } else { content.saturation(look.blackAndWhite ? 0 : 1) }
    }
}
extension View { func mangaPageLook() -> some View { modifier(MangaPageLookModifier()) } }

// MARK: - Vertical strip

/// Desktop's "long" mode: every page stacked in one scroll, chapter after chapter. Pinch (or double-tap) zooms in on
/// the spot under the fingers, and the strip then also moves sideways.
///
/// The pages keep their laid-out size while zoomed: the whole scroll view is drawn larger and made shorter to match, so
/// the strip never has to work out its thousands of points of height again and the place being read stays put.
struct MangaLongStrip: View {
    let model: MangaReaderModel
    let pixelWidth: Int
    var onTap: () -> Void

    /// Holds the strip to a page while the ones above it load and grow.
    @State private var position: MangaPageRef?
    /// False until the page to resume at was asked for; what shows before that isn't being read.
    @State private var settled = false
    @State private var front: MangaPageRef?
    @State private var zoom = MangaStripZoom()
    private let store = MangaStore.shared

    var body: some View {
        GeometryReader { geo in
            // Sideways, a strip as wide as the screen shows a sliver of each page.
            let base = min(geo.size.width, max(geo.size.height * 0.95, 500))
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(model.sections) { section in
                        ForEach(Array(section.pages.enumerated()), id: \.offset) { i, url in
                            MangaStripPage(model: model, url: url, width: base, pixelWidth: pixelWidth)
                                .padding(.bottom, store.prefs.pageGap ? 14 : 0)
                                .id(MangaPageRef(section: section.id, page: i))
                        }
                        MangaChapterEnd(model: model, section: section)
                            .frame(width: geo.size.width)
                            .padding(.top, 40)
                            .padding(.bottom, section.id == model.sections.last?.id ? 130 : 40)   // clear of the page bar
                            .id(MangaPageRef(section: section.id, page: -1))
                            .onAppear { model.show(MangaPageRef(section: section.id, page: -1)) }
                    }
                }
                .frame(width: geo.size.width)
                .scrollTargetLayout()
                .background(alignment: .top) {
                    MangaAutoScroller(isOn: model.autoScroll, speed: store.prefs.scrollSpeed / zoom.scale) { model.autoScroll = false }.frame(width: 1, height: 1)
                    MangaStripGestures(zoom: zoom).frame(width: 1, height: 1)
                }
            }
            .scrollPosition(id: $position, anchor: .top)
            .onScrollTargetVisibilityChange(idType: MangaPageRef.self, threshold: 0.001) { arrived($0) }
            .scrollIndicators(.hidden)
            .frame(width: geo.size.width, height: geo.size.height / zoom.scale)
            .scaleEffect(zoom.scale)
            .offset(x: zoom.x)
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .onTapGesture(count: 2, coordinateSpace: .local) { zoom.toggle(at: $0) }
            .onTapGesture { onTap() }
            .onAppear {
                zoom.fit(geo.size, pages: base)
                // A strip held to a page would be pulled back to it.
                zoom.letGo = { position = nil }
            }
            .onChange(of: geo.size) { zoom.fit(geo.size, pages: base) }
            .onChange(of: model.sections.count) { if let front { prefetch(front) } }
            .onChange(of: model.jumpTick) {
                position = model.jump
                if model.autoScroll { release(after: 0.6) }
            }
            .onChange(of: model.autoScroll) { if model.autoScroll { release(after: 0) } }
            .task {
                let start = model.place
                model.show(start)
                prefetch(start)
                guard start.page > 0 else { settled = true; return }
                // Let the first layout pass finish before asking for the resume page.
                try? await Task.sleep(for: .milliseconds(80))
                position = start
                try? await Task.sleep(for: .milliseconds(300))
                settled = true
            }
        }
    }

    /// A jump holds the strip to its page through every change of layout, until a finger moves it. Moving by itself needs letting go.
    private func release(after seconds: Double) {
        Task {
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            position = nil
        }
    }

    /// The page being read is the uppermost one in view; the last one once the chapter's end shows beneath it.
    private func arrived(_ visible: [MangaPageRef]) {
        let order = visible.sorted { ($0.section, $0.page < 0 ? Int.max : $0.page) < ($1.section, $1.page < 0 ? Int.max : $1.page) }
        guard var p = order.first(where: { $0.page >= 0 }) ?? order.first else { return }
        if p.page >= 0, order.contains(MangaPageRef(section: p.section, page: -1)), let s = model.sections.first(where: { $0.id == p.section }) {
            p.page = s.pages.count - 1
        }
        guard settled, p != front else { return }
        front = p
        if p.page >= 0 { model.show(p) }
        prefetch(p)
    }

    private func prefetch(_ p: MangaPageRef) {
        MangaImageLoader.shared.prefetch(model.upcoming(after: p, 4), widthPx: pixelWidth, crop: model.crops)
    }
}

/// How far the strip is zoomed in and moved sideways, and the sums that keep the spot under the fingers where it is.
@MainActor @Observable
final class MangaStripZoom {
    private(set) var scale: CGFloat = 1
    /// How far the middle of the strip is from the middle of the screen.
    private(set) var x: CGFloat = 0
    @ObservationIgnored weak var scroll: UIScrollView?
    @ObservationIgnored var letGo: () -> Void = {}
    @ObservationIgnored private var size = CGSize.zero
    @ObservationIgnored private var pages: CGFloat = 0
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var onFrame: ((Double) -> Bool)?
    static let most: CGFloat = 4

    func fit(_ size: CGSize, pages: CGFloat) {
        self.size = size
        self.pages = pages
        x = held(x, at: scale)
    }

    /// The furthest the strip may go sideways: no further than its own edge.
    private func held(_ x: CGFloat, at scale: CGFloat) -> CGFloat {
        let room = max(0, (pages * scale - size.width) / 2)
        return min(room, max(-room, x))
    }

    /// Zooms so that what was under `from` is now under `to`, both on the screen.
    func set(_ wanted: CGFloat, from: CGPoint, to: CGPoint) {
        guard size.width > 0 else { return }
        let old = scale, new = min(Self.most * 1.25, max(0.8, wanted))
        let middle = size.width / 2
        x = held(to.x - middle - (from.x - middle - x) / old * new, at: new)
        scale = new
        if let scroll { scroll.contentOffset.y += from.y / old - to.y / new }
    }

    func move(sideways by: CGFloat) { x = held(x + by, at: scale) }

    func toggle(at point: CGPoint) {
        letGo()
        ease(to: scale > 1.01 ? 1 : 2.2, at: point)
    }

    /// Back inside the limits after a pinch that went past them, and back inside the strip.
    func settle(at point: CGPoint) {
        let end = min(Self.most, scale < 1.06 ? 1 : scale)
        if abs(end - scale) > 0.001 { ease(to: end, at: point) } else { keepInside() }
    }

    private func keepInside() {
        guard let scroll else { return }
        let top = -scroll.adjustedContentInset.top
        let bottom = max(top, scroll.contentSize.height + scroll.adjustedContentInset.bottom - size.height / scale)
        let y = min(bottom, max(top, scroll.contentOffset.y))
        if abs(y - scroll.contentOffset.y) > 0.5 { scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: true) }
    }

    private func ease(to end: CGFloat, at point: CGPoint) {
        let start = scale, length = UIAccessibility.isReduceMotionEnabled ? 0.01 : 0.26
        run { [weak self] time in
            guard let self else { return false }
            let t = min(1, time / length), eased = 1 - pow(1 - t, 3)
            self.set(start + (end - start) * eased, from: point, to: point)
            if t >= 1 { self.keepInside() }
            return t < 1
        }
    }

    /// Goes on sideways after a flick, slowing down like a scroll view does.
    func fling(_ speed: CGFloat) {
        guard scale > 1.01, abs(speed) > 80 else { return }
        var last = 0.0, v = speed
        run { [weak self] time in
            guard let self else { return false }
            let dt = time - last
            last = time
            self.move(sideways: v * dt)
            v *= pow(0.998, dt * 1000)
            return abs(v) > 12
        }
    }

    func stop() { link?.invalidate(); link = nil; onFrame = nil }

    private func run(_ frame: @escaping (Double) -> Bool) {
        stop()
        onFrame = frame
        let ticker = Ticker { [weak self] time in if self?.onFrame?(time) != true { self?.stop() } }
        link = CADisplayLink(target: ticker, selector: #selector(Ticker.tick))
        link?.add(to: .main, forMode: .common)
    }

    private final class Ticker: NSObject {
        private var began: CFTimeInterval?
        private let frame: (Double) -> Void
        init(_ frame: @escaping (Double) -> Void) { self.frame = frame }
        @MainActor @objc func tick(_ link: CADisplayLink) {
            let start = began ?? link.timestamp
            began = start
            frame(link.targetTimestamp - start)
        }
    }
}

/// Puts the pinch and the sideways drag on the strip's own scroll view, so they work together with its scrolling.
private struct MangaStripGestures: UIViewRepresentable {
    let zoom: MangaStripZoom

    final class Hook: UIView, UIGestureRecognizerDelegate {
        var zoom: MangaStripZoom?
        private weak var host: UIScrollView?
        private lazy var pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        private lazy var drag = UIPanGestureRecognizer(target: self, action: #selector(dragged))
        private var last = CGPoint.zero
        private var lastScale: CGFloat = 1
        private var raw: CGFloat = 1
        private var fingers = 0

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { detach(); return }
            var v = superview
            while let here = v, !(here is UIScrollView) { v = here.superview }
            guard let s = v as? UIScrollView, s !== host else { return }
            detach()
            host = s
            zoom?.scroll = s
            for g in [pinch, drag] { g.delegate = self; s.addGestureRecognizer(g) }
            drag.maximumNumberOfTouches = 1
        }

        private func detach() {
            zoom?.stop()
            host?.removeGestureRecognizer(pinch)
            host?.removeGestureRecognizer(drag)
            host = nil
        }

        /// Where the fingers are on the screen, whatever the strip is zoomed to.
        private func place(_ g: UIGestureRecognizer) -> CGPoint { g.location(in: nil) }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            other === host?.panGestureRecognizer || other === pinch || other === drag
        }

        override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool { g !== drag || (zoom?.scale ?? 1) > 1.01 }

        @objc private func pinched(_ g: UIPinchGestureRecognizer) {
            guard let zoom, let host else { return }
            switch g.state {
            case .began:
                zoom.stop()
                zoom.letGo()
                // The pinch moves the strip by itself until the fingers lift.
                host.panGestureRecognizer.isEnabled = false
                last = place(g); lastScale = g.scale; raw = zoom.scale; fingers = g.numberOfTouches
            case .changed:
                let here = place(g)
                // A finger that comes or goes moves the middle between them; that is not a move of the strip.
                if g.numberOfTouches != fingers { fingers = g.numberOfTouches; last = here }
                guard fingers > 1 else { return }
                raw *= g.scale / lastScale
                lastScale = g.scale
                let most = MangaStripZoom.most
                zoom.set(raw > most ? most + (raw - most) * 0.3 : raw < 1 ? 1 - (1 - raw) * 0.4 : raw, from: last, to: here)
                last = here
            case .ended, .cancelled, .failed:
                host.panGestureRecognizer.isEnabled = true
                zoom.settle(at: last)
            default: break
            }
        }

        @objc private func dragged(_ g: UIPanGestureRecognizer) {
            guard let zoom, pinch.state != .began, pinch.state != .changed else { g.setTranslation(.zero, in: nil); return }
            switch g.state {
            case .began: zoom.stop()
            case .changed: zoom.move(sideways: g.translation(in: nil).x)
            case .ended:
                let v = g.velocity(in: nil)
                if abs(v.x) > abs(v.y) * 0.5 { zoom.fling(v.x) }
            default: break
            }
            g.setTranslation(.zero, in: nil)
        }
    }

    func makeUIView(context: Context) -> Hook { let v = Hook(); v.isUserInteractionEnabled = false; v.zoom = zoom; return v }
    func updateUIView(_ v: Hook, context: Context) { v.zoom = zoom }
}

/// Moves the strip up at a steady pace. SwiftUI has no continuous scroll, so it drives the scroll view it sits in.
struct MangaAutoScroller: UIViewRepresentable {
    var isOn: Bool
    /// Points per second.
    var speed: Double
    var reachedEnd: () -> Void

    final class Driver: UIView {
        var speed = 0.0
        var reachedEnd: () -> Void = {}
        private var link: CADisplayLink?
        private var rest = 0.0

        func set(on: Bool) {
            if on, link == nil {
                link = CADisplayLink(target: self, selector: #selector(step))
                link?.add(to: .main, forMode: .common)
            } else if !on {
                link?.invalidate()
                link = nil
            }
        }

        private var scrollView: UIScrollView? {
            var v = superview
            while let here = v { if let s = here as? UIScrollView { return s }; v = here.superview }
            return nil
        }

        @objc private func step(_ link: CADisplayLink) {
            guard let s = scrollView, !s.isTracking, !s.isDecelerating else { return }
            rest += speed * (link.targetTimestamp - link.timestamp)
            // Whole pixels only, carrying the remainder, or slow speeds would never move.
            let px = 1 / max(1, s.traitCollection.displayScale)
            let move = (rest / px).rounded(.down) * px
            guard move > 0 else { return }
            rest -= move
            let bottom = s.contentSize.height - s.bounds.height
            guard s.contentOffset.y < bottom else { reachedEnd(); return }
            s.contentOffset.y = min(bottom, s.contentOffset.y + move)
        }

        override func willMove(toWindow newWindow: UIWindow?) { if newWindow == nil { set(on: false) } }
    }

    func makeUIView(context: Context) -> Driver { let v = Driver(); v.isUserInteractionEnabled = false; return v }
    func updateUIView(_ v: Driver, context: Context) {
        v.speed = speed
        v.reachedEnd = reachedEnd
        v.set(on: isOn)
    }
    static func dismantleUIView(_ v: Driver, coordinator: ()) { v.set(on: false) }
}

struct MangaStripPage: View {
    let model: MangaReaderModel
    let url: URL
    let width: CGFloat
    let pixelWidth: Int

    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = 0
    /// Whether the picture held was cropped.
    @State private var isCropped = false

    var body: some View {
        // Until a page has loaded, assume a common manga page shape so the strip does not collapse.
        let aspect = model.aspects[url] ?? 0.7, crop = model.crops
        ZStack {
            if let image {
                Image(uiImage: image).resizable().interpolation(.high).mangaPageLook()
                    .contextMenu { MangaPageMenu(images: [image], title: model.manga.title) }
            } else if failed {
                MangaPageFailure { retry() }
            } else {
                ProgressView().tint(.white)
            }
        }
        .frame(width: width, height: width / aspect)
        .task(id: "\(attempt)|\(crop)|\(url.absoluteString)") {
            guard image == nil || isCropped != crop else { return }
            failed = false
            let loaded = await model.image(url, widthPx: pixelWidth)
            guard !Task.isCancelled else { return }
            if let loaded { image = loaded; isCropped = crop; model.learned(loaded, of: url) } else { failed = true }
        }
        // A long session would otherwise keep every page it passed; the loader's cache brings recent ones back.
        .onDisappear { image = nil }
    }

    private func retry() {
        Task { await model.renew(url); failed = false; attempt += 1 }
    }
}

/// What a long press on a page offers.
struct MangaPageMenu: View {
    let images: [UIImage]
    let title: String
    var body: some View {
        ForEach(Array(images.enumerated()), id: \.offset) { i, image in
            let picture = Image(uiImage: image)
            ShareLink(item: picture, preview: SharePreview(title, image: picture)) {
                Label(images.count > 1 ? (i == 0 ? "Share left page" : "Share right page") : "Share or save page", systemImage: "square.and.arrow.up")
            }
        }
    }
}

struct MangaPageFailure: View {
    var retry: () -> Void
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "photo.badge.exclamationmark").font(.system(size: 26)).foregroundStyle(.white.opacity(0.6))
            Text("This page didn't load").font(.system(size: 14)).foregroundStyle(.white.opacity(0.7))
            Button("Retry", action: retry).buttonStyle(GlassPillStyle())
        }
    }
}

/// What follows a chapter's last page: the way into the next one, or the end of what is out.
struct MangaChapterEnd: View {
    let model: MangaReaderModel
    let section: MangaReaderModel.Section

    var body: some View {
        let next = model.following(section.index)
        VStack(spacing: 12) {
            if let group = section.chapter.group {
                Text("Translated by \(group)").font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
            }
            if let next {
                Text("End of \(section.chapter.label)")
                    .font(.system(size: 14)).foregroundStyle(.white.opacity(0.65))
                if let gap = next.gap(after: section.chapter.chapter.flatMap(Double.init))
                    .map({ OfflineMode.shared.isOn ? "The chapters in between aren't saved on this device." : $0 }) {
                    Text(gap).font(.system(size: 14)).foregroundStyle(.white.opacity(0.65)).multilineTextAlignment(.center)
                }
                if section.id != model.sections.last?.id {
                    Text(next.label).font(.display(22, weight: .semibold)).foregroundStyle(.white)
                    if let name = next.subtitle { Text(name).font(.system(size: 14)).foregroundStyle(.white.opacity(0.65)).multilineTextAlignment(.center) }
                    Image(systemName: model.mode == .long ? "chevron.down" : model.isRTL ? "chevron.left" : "chevron.right")
                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(0.5))
                        .accessibilityHidden(true)
                } else if model.opensNextByItself(after: section), !model.extendFailed {
                    ProgressView().tint(.white)
                    Text("Opening \(next.label)…").font(.system(size: 15, weight: .medium)).foregroundStyle(.white)
                } else {
                    Button { model.next() } label: { Label("Next: \(next.label)", systemImage: "arrow.right") }
                        .buttonStyle(PrimaryPillStyle(tint: .white, foreground: .black))
                }
            } else {
                Image(systemName: "checkmark.circle").font(.system(size: 30)).foregroundStyle(.white.opacity(0.7))
                let offline = OfflineMode.shared.isOn
                Text(offline ? "That's all that's saved" : "You're caught up").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                Text(offline ? "Go online to read or download more." : "That was the latest chapter this source has.")
                    .font(.system(size: 14)).foregroundStyle(.white.opacity(0.65)).multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Paged

/// Desktop's "paged" mode: one page per screen (two side by side on a wide one), swiped sideways, each with its
/// own pinch and double-tap zoom.
struct MangaPagedStrip: View {
    let model: MangaReaderModel
    let pixelWidth: Int
    let paired: Bool
    var onTap: () -> Void

    /// The first page of the spread in front.
    @State private var position: MangaPageRef?
    private let store = MangaStore.shared

    /// Every stop of the pager, in reading order.
    private var stops: [MangaPageRef] {
        model.sections.flatMap { s in
            model.spreads(s, paired: paired).map { MangaPageRef(section: s.id, page: $0[0]) } + [MangaPageRef(section: s.id, page: -1)]
        }
    }
    private func spread(_ ref: MangaPageRef) -> [Int] {
        guard let s = model.sections.first(where: { $0.id == ref.section }) else { return [] }
        return model.spreads(s, paired: paired).first { $0.contains(ref.page) } ?? [ref.page]
    }

    var body: some View {
        let rtl = model.isRTL
        GeometryReader { geo in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(model.sections) { section in
                        ForEach(model.spreads(section, paired: paired), id: \.[0]) { spread in
                            MangaZoomPage(model: model, urls: (rtl ? spread.reversed() : spread).map { section.pages[$0] }, pixelWidth: pixelWidth) { tapped($0, rtl: rtl) }
                                .frame(width: geo.size.width, height: geo.size.height)
                                .environment(\.layoutDirection, .leftToRight)
                                .id(MangaPageRef(section: section.id, page: spread[0]))
                        }
                        MangaChapterEnd(model: model, section: section)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .contentShape(Rectangle())
                            .gesture(SpatialTapGesture().onEnded { tapped($0.location.x / max(1, geo.size.width), rtl: rtl) })
                            .environment(\.layoutDirection, .leftToRight)
                            .id(MangaPageRef(section: section.id, page: -1))
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $position)
            .scrollIndicators(.hidden)
            .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
            .onChange(of: position) { if let position { arrived(position) } }
            .onChange(of: model.sections.count) { if let position { prefetch(position) } }
            .onChange(of: model.jumpTick) { position = MangaPageRef(section: model.jump.section, page: spread(model.jump).first ?? model.jump.page) }
            .task {
                let start = MangaPageRef(section: model.current, page: spread(model.place).first ?? model.page)
                arrived(start)
                if start.page > 0 {
                    try? await Task.sleep(for: .milliseconds(80))
                    position = start
                }
            }
        }
    }

    private func arrived(_ ref: MangaPageRef) {
        prefetch(ref)
        if ref.page < 0 { model.show(ref); return }
        let last = spread(ref).last ?? ref.page
        let count = model.sections.first { $0.id == ref.section }?.pages.count ?? 0
        model.show(MangaPageRef(section: ref.section, page: last), finishes: last >= count - 1)
    }

    /// Tap the outer quarters to turn the page, the middle to show the controls.
    private func tapped(_ x: CGFloat, rtl: Bool) {
        guard x < 0.25 || x > 0.75 else { onTap(); return }
        let here = position ?? MangaPageRef(section: model.current, page: spread(model.place).first ?? 0)
        let all = stops
        guard let i = all.firstIndex(of: here) else { return }
        let target = i + ((x > 0.75) != rtl ? 1 : -1)
        guard all.indices.contains(target) else { return }
        withAnimation(.harbor(0.3)) { position = all[target] }
    }

    private func prefetch(_ p: MangaPageRef) {
        MangaImageLoader.shared.prefetch(model.upcoming(after: p, paired ? 5 : 3), widthPx: pixelWidth, crop: model.crops)
    }
}

struct MangaZoomPage: View {
    let model: MangaReaderModel
    /// One page, or two facing ones from left to right.
    let urls: [URL]
    let pixelWidth: Int
    /// Tap position across the page, 0 (left edge) to 1 (right edge).
    var onTap: (CGFloat) -> Void

    @State private var images: [UIImage] = []
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        ZStack {
            if !images.isEmpty {
                MangaZoomableImage(images: images, onTap: onTap).mangaPageLook()
                    .contextMenu { MangaPageMenu(images: images, title: model.manga.title) }
            } else {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { onTap(0.5) }
                if failed {
                    MangaPageFailure { Task { for u in urls { await model.renew(u) }; failed = false; attempt += 1 } }
                } else {
                    ProgressView().tint(.white)
                }
            }
        }
        .task(id: "\(attempt)|\(model.crops)|" + urls.map(\.absoluteString).joined(separator: "|")) {
            failed = false
            let px = pixelWidth
            async let first = model.image(urls[0], widthPx: px)
            async let second = urls.count > 1 ? model.image(urls[1], widthPx: px) : nil
            let loaded = await [first, second]
            guard !Task.isCancelled else { return }
            let found = loaded.prefix(urls.count).compactMap { $0 }
            guard found.count == urls.count else { failed = images.isEmpty; return }
            images = found
            for (u, i) in zip(urls, found) { model.learned(i, of: u) }
        }
        .onDisappear { images = [] }
    }
}

/// Pages inside a zooming scroll view: pinch up to 4× (further on a tall page, until it is well past the width of the screen),
/// double-tap to zoom in on a spot and back out.
/// At rest it does not scroll, so sideways swipes pass through to the pager around it.
struct MangaZoomableImage: UIViewRepresentable {
    let images: [UIImage]
    var onTap: (CGFloat) -> Void

    final class ZoomView: UIScrollView {
        let canvas = UIView()
        var images: [UIImage] = [] {
            didSet {
                guard oldValue != images else { return }
                canvas.subviews.forEach { $0.removeFromSuperview() }
                images.forEach { canvas.addSubview(UIImageView(image: $0)) }
                setNeedsLayout()
            }
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            guard zoomScale <= minimumZoomScale + 0.001 else { return }
            canvas.frame = CGRect(origin: .zero, size: bounds.size)
            contentSize = bounds.size
            // Facing pages share a height and touch in the middle.
            let shapes = images.map { $0.size.height > 0 ? $0.size.width / $0.size.height : 0.7 }
            let total = shapes.reduce(0, +)
            guard total > 0 else { return }
            let h = min(bounds.height, bounds.width / total)
            var x = (bounds.width - h * total) / 2
            for (view, shape) in zip(canvas.subviews, shapes) {
                view.frame = CGRect(x: x, y: (bounds.height - h) / 2, width: h * shape, height: h)
                x += h * shape
            }
            let across = h * total
            closeUp = max(2.5, min(8, bounds.width / max(1, across)))
            maximumZoomScale = max(4, closeUp * 2)
            page = CGRect(x: (bounds.width - across) / 2, y: (bounds.height - h) / 2, width: across, height: h)
            holdToPage()
        }

        /// What a double tap zooms to: a tall page at least fills the width.
        private(set) var closeUp: CGFloat = 2.5
        /// Where the pages are on the canvas, without the empty space around them.
        private var page = CGRect.zero

        /// Stops at the edges of the pages, and centres them while they are smaller than the screen.
        func holdToPage() {
            guard page.width > 0 else { return }
            let w = max(0, (bounds.width - page.width * zoomScale) / 2), h = max(0, (bounds.height - page.height * zoomScale) / 2)
            contentInset = UIEdgeInsets(top: h - page.minY * zoomScale, left: w - page.minX * zoomScale,
                                        bottom: h - (bounds.height - page.maxY) * zoomScale, right: w - (bounds.width - page.maxX) * zoomScale)
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var onTap: (CGFloat) -> Void
        init(onTap: @escaping (CGFloat) -> Void) { self.onTap = onTap }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { (scrollView as? ZoomView)?.canvas }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { (scrollView as? ZoomView)?.holdToPage() }

        @objc func singleTap(_ g: UITapGestureRecognizer) {
            guard let v = g.view, v.bounds.width > 0 else { return }
            onTap((g.location(in: v).x - v.bounds.minX) / v.bounds.width)
        }

        @objc func doubleTap(_ g: UITapGestureRecognizer) {
            guard let v = g.view as? ZoomView else { return }
            if v.zoomScale > v.minimumZoomScale + 0.01 {
                v.setZoomScale(v.minimumZoomScale, animated: true)
            } else {
                let scale = v.closeUp
                let p = g.location(in: v.canvas)
                let size = CGSize(width: v.bounds.width / scale, height: v.bounds.height / scale)
                v.zoom(to: CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height),
                       animated: true)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onTap: onTap) }

    func makeUIView(context: Context) -> ZoomView {
        let v = ZoomView()
        v.delegate = context.coordinator
        v.minimumZoomScale = 1
        v.maximumZoomScale = 4
        v.bouncesZoom = true
        v.showsVerticalScrollIndicator = false
        v.showsHorizontalScrollIndicator = false
        v.contentInsetAdjustmentBehavior = .never
        v.backgroundColor = .clear
        v.addSubview(v.canvas)
        v.images = images
        let double = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        double.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.singleTap(_:)))
        single.require(toFail: double)
        v.addGestureRecognizer(double)
        v.addGestureRecognizer(single)
        return v
    }

    func updateUIView(_ v: ZoomView, context: Context) {
        context.coordinator.onTap = onTap
        v.images = images
    }
}
