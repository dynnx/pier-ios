import SwiftUI

/// Title page: cover and synopsis, the sources that have it, resume, and the chosen source's chapters.
/// Opens from a catalogue entry (and finds it in the sources) or from a title already in one.
struct MangaDetailView: View {
    private let start: MangaSummary?
    @State private var listing: AniListEntry?
    /// The title in the source being read from.
    @State private var picked: MangaSummary?
    @State private var sources = MangaSourcesModel()
    @State private var showExtensions = false
    private enum Tab: Hashable { case chapters, about }
    @State private var tab = Tab.chapters
    @State private var extras: MangaExtras?
    @State private var extrasFailed = false

    init(manga: MangaSummary) {
        start = manga
        _picked = State(initialValue: MangaStore.shared.shuffledServers.contains(manga.serverId) || TVMangaLink.needsSource(manga.id) ? nil : manga)
    }
    init(entry: AniListEntry) {
        start = nil
        _listing = State(initialValue: entry)
        _picked = State(initialValue: MangaTracking.shared.known(entry.id).first { !MangaStore.shared.shuffledServers.contains($0.serverId) })
    }

    /// Until a source is found, what AniList says stands in.
    private var manga: MangaSummary { picked ?? start ?? MangaSummary(id: "anilist-\(listing?.id ?? 0)", title: listing?.title ?? "", cover: listing?.cover) }

    @State private var detail: MangaSummary?
    @State private var chapters: [MangaChapter] = []
    @State private var isLoading = true
    @State private var error: String?
    @State private var showFullSynopsis = false
    @State private var reading: MangaReaderRequest?
    @State private var editing: AniListEntry?
    @State private var lookingUp = false
    @State private var matching = false
    @Environment(\.openURL) private var openURL
    private let store = MangaStore.shared
    private let tracking = MangaTracking.shared
    private let downloads = MangaDownloads.shared

    private var isComic: Bool { Comics.shared.isComic(manga) }
    private var currentLabel: String { isComic ? "Comic" : "Manga" }

    private var current: MangaSummary {
        // Offline, a saved title still has the details it was saved with.
        var d = detail.flatMap { $0.id == manga.id ? $0 : nil } ?? downloads.titles.first(where: { $0.manga.id == manga.id })?.manga ?? manga
        // Keep what the listing already knew when the server's detail leaves it out.
        if d.cover == nil { d.cover = manga.cover }
        if d.title.isEmpty || d.title == "Untitled" { d.title = manga.title }
        if d.anilistId == nil { d.anilistId = manga.anilistId }
        // The page stays the same whichever source is picked.
        if let listing {
            d.title = listing.title
            d.cover = listing.cover ?? d.cover
            d.description = listing.synopsis ?? d.description
            if !listing.genres.isEmpty { d.genres = listing.genres }
            d.status = listing.mediaStatus?.lowercased() ?? d.status
            d.year = listing.year ?? d.year
            d.anilistId = listing.id
            d.malId = listing.malId ?? d.malId
        }
        return d
    }
    private var entry: MangaProgressEntry? { store.progressEntry(manga.id) }

    /// The chapter the main button opens: the one in progress, the one after a finished chapter, else the first.
    private var resumeTarget: (chapter: MangaChapter, title: String, gap: String?)? {
        guard !chapters.isEmpty else { return nil }
        // AniList is ahead of this device: pick up after the last chapter read anywhere.
        if let done = tracking.listProgress(manga.id), Double(done) > (entry?.chapterNumber.flatMap(Double.init) ?? 0) {
            if let next = chapters.first(where: { ($0.chapter.flatMap(Double.init) ?? 0) > Double(done) }) {
                let gap = next.gap(after: Double(done))
                return (next, (gap == nil ? "Continue · " : "Skip to ") + next.label, gap)
            }
            if let last = chapters.last { return (last, "Read \(last.label) again", nil) }
        }
        if let entry, let i = chapters.firstIndex(where: { $0.id == entry.chapterId }) {
            if entry.completed == true {
                guard i + 1 < chapters.count else { return (chapters[i], "Read again", nil) }
                let gap = chapters[i + 1].gap(after: chapters[i].chapter.flatMap(Double.init))
                return (chapters[i + 1], (gap == nil ? "Continue · " : "Skip to ") + chapters[i + 1].label, gap)
            }
            return (chapters[i], "Continue · \(chapters[i].label)", nil)
        }
        if let firstUnread = chapters.first(where: { !store.isRead(manga.id, $0) }), firstUnread.id != chapters.first?.id {
            return (firstUnread, "Continue · \(firstUnread.label)", nil)
        }
        return (chapters[0], entry == nil && tracking.listProgress(manga.id) == nil ? "Start reading" : "Continue · \(chapters[0].label)", nil)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if Studio.on {
                    studioTop
                } else {
                    header
                    actions
                    synopsis
                    if !isComic {
                        HarborSegments("Show", selection: $tab, options: [(Tab.chapters, "Chapters"), (Tab.about, "About")])
                            .padding(.horizontal, Spacing.page)
                    }
                }
                switch tab {
                case .chapters:
                    if isComic { comicSource }
                    else { MangaSourcesSection(model: sources, picked: picked?.serverId, pick: pick, addSources: { showExtensions = true }, title: current.title) }
                    if picked != nil { chapterList }
                case .about:
                    MangaAboutSection(listing: listing, extras: extras, failed: extrasFailed)
                }
            }
            .padding(.top, 12)
            .padding(.bottom, 40)
        }
        .modifier(MangaDetailBar(title: current.title))
        .harborBackground()
        .toolbar {
            // Studio has the heart beside the button that starts reading.
            if !Studio.on {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Haptics.tap()
                        store.toggleFavorite(current)
                    } label: {
                        Image(systemName: store.isFavorite(manga.id) ? "heart.fill" : "heart")
                    }
                    .accessibilityLabel(store.isFavorite(manga.id) ? "Remove from favourites" : "Add to favourites")
                    .disabled(picked == nil)
                }
            }
        }
        .refreshable {
            extrasFailed = false
            async let more: Void = loadExtras()
            await load(refresh: true)
            await findSources(refresh: true)
            await more
        }
        .task(id: picked?.id) { await load(refresh: false) }
        .task(id: store.servers.map(\.id)) { await findSources() }
        .task(id: listing?.id) { await loadExtras() }
        .sheet(isPresented: $showExtensions) { MangaExtensionsSheet(kinds: [.manga, .comics]).presentationBackground(Color.canvas) }
        .fullScreenCover(item: $reading) { MangaReaderView(request: $0) }
        .sheet(item: $editing) { e in AniListEditor(entry: e) { matching = true } }
        .sheet(isPresented: $matching) { AniListMatchSheet(manga: current) }
        .sheet(isPresented: $lookingUp) {
            AniListLookupSheet {
                guard let id = await tracking.link(current)?.anilistId else { return nil }
                return try? await AniListStore.shared.media(id, .manga)
            }
        }
    }

    /// Opens a chapter in the reader, or on its publisher's site when it is only there.
    private func open(_ chapter: MangaChapter) {
        if let url = chapter.externalURL.flatMap(URL.init(string:)) { openURL(url); return }
        reading = MangaReaderRequest(manga: current, chapterId: chapter.id)
    }

    /// Extensions know little about a title beyond its name, so theirs is filled in from AniList.
    private static func detail(of manga: MangaSummary, from client: any MangaSourceClient) async throws -> MangaSummary? {
        if let e = client as? SeanimeMangaClient { return try await e.detail(for: manga) }
        return try await client.detail(manga.id)
    }

    /// Asks every source for this title and, unless one is open already, opens the best of them.
    private func findSources(refresh: Bool = false) async {
        // AniList has no comics, and no two libraries name one alike: it is read where it was found.
        if isComic, start != nil { return }
        if listing == nil, let start { listing = await tracking.listing(for: start) }
        guard !Task.isCancelled else { return }
        let subject = listing ?? AniListEntry(id: 0, kind: .manga, title: current.title, altTitles: current.altTitles ?? [])
        guard !subject.title.isEmpty else { return }
        var known = listing.map { tracking.known($0.id) } ?? []
        if let held = picked ?? start { known.insert(held, at: 0) }
        let matched = known
        async let asking: Void = sources.load(subject, known: matched, refresh: refresh)
        // Slow sources shouldn't hold up reading: a moment after the first answer is enough to compare.
        while picked == nil, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(150))
            let settled = !sources.rows.isEmpty && sources.isSettled
            if settled || sources.firstHit.map({ Date().timeIntervalSince($0) > (sources.hasOwnLanguage ? 2 : 12) }) == true, picked == nil, let best = sources.best { show(best) }
            if settled || store.servers.isEmpty { break }
        }
        await asking
    }

    private func loadExtras() async {
        guard let id = listing?.id, id > 0 else { return }
        // A card carries only the basics of a title.
        if listing?.synopsis == nil, let full = await MangaTracking.full(id), listing?.id == id { listing = full }
        guard extras == nil else { return }
        do { extras = try await AniListStore.shared.extras(id) } catch { if !Task.isCancelled { extrasFailed = true } }
    }

    private func show(_ m: MangaSummary) {
        if let listing { tracking.attach(listing, to: m.id) }
        chapters = store.cachedChapters(m.id) ?? []
        isLoading = chapters.isEmpty
        error = nil
        detail = nil
        picked = m
    }

    /// A source chosen by hand is also the first choice for the next title.
    private func pick(_ m: MangaSummary) {
        guard m.id != picked?.id else { return }
        Haptics.select()
        if store.mangaSources.contains(where: { $0.id == m.serverId }) { store.activeServerId = m.serverId }
        show(m)
    }

    private func load(refresh: Bool) async {
        guard let manga = picked else { return }
        if let hit = store.cachedChapters(manga.id), !refresh {
            chapters = hit
            isLoading = false
        }
        error = nil
        guard let client = store.client(owning: manga) else {
            isLoading = false
            error = "The source this title came from is no longer added."
            return
        }
        // AniList already described an extension's title.
        let skip = listing != nil && client is SeanimeMangaClient
        async let info = skip ? nil : try? Self.detail(of: manga, from: client)
        do {
            let list = try await store.chapters(for: manga, refresh: refresh)
            guard picked?.id == manga.id else { return }
            chapters = list
        } catch {
            guard picked?.id == manga.id, !Task.isCancelled else { return }
            if chapters.isEmpty { self.error = error.localizedDescription }
        }
        if let d = await info ?? nil, picked?.id == manga.id { detail = d }
        guard picked?.id == manga.id else { return }
        isLoading = false
        if AniListStore.shared.isConnected || MALStore.shared.isConnected { await tracking.link(current) }
    }

    /// Where a comic is read from, and the way to look for it elsewhere.
    private var comicSource: some View {
        HStack(spacing: 10) {
            Text("From \(store.server(manga.serverId)?.name ?? "a source that isn't added any more")")
                .font(Studio.on ? .studio(Studio.metaSize) : .footnote).foregroundStyle(Color.inkMuted)
            Spacer(minLength: 0)
            if store.comicSources.count > 1 {
                NavigationLink(value: MangaNameRoute(title: current.title, isComic: true)) { Text("Other sources") }.readingSmallButton()
            }
        }
        .padding(.horizontal, Spacing.page)
    }

    // MARK: Studio

    @ViewBuilder private var studioTop: some View {
        ReadingPanel(cover: current.cover, title: current.title, lines: panelLines)
        VStack(alignment: .leading, spacing: 10) {
            mainRow
            if let target = resumeTarget { underButton(target.chapter, gap: target.gap) }
            pills
        }
        .tvMangaFailure()
        if let text = current.description { ReadingSynopsis(text: text) }
        if !isComic { StudioTabs(options: [(Tab.chapters, "Chapters"), (Tab.about, "Details")], selection: $tab) }
    }

    private var panelLines: [String] {
        var facts = [current.year.map(String.init) ?? "", currentLabel].filter { !$0.isEmpty }
        if let s = current.status, !s.isEmpty, s != "unknown" { facts.append(s.replacingOccurrences(of: "_", with: " ").localizedCapitalized) }
        if !chapters.isEmpty { facts.append("\(chapters.count) \(chapters.count == 1 ? "chapter" : "chapters")") }
        return [current.author, facts.joined(separator: ", "), current.genres.flatMap { $0.isEmpty ? nil : $0.prefix(4).joined(separator: ", ") }]
            .compactMap { $0?.nilIfEmpty }
    }

    /// The white button, then the heart and the download menu.
    private var mainRow: some View {
        HStack(spacing: 8) {
            if let target = resumeTarget {
                StudioSplitButton(title: target.title, symbol: target.chapter.externalURL == nil ? "book.fill" : "arrow.up.right", fill: true) {
                    open(target.chapter)
                } menu: { readMenu(target.chapter) }
            } else if isLoading, picked != nil || !sources.isSettled || sources.rows.isEmpty, !store.servers.isEmpty {
                // Holds the button's place, so the page doesn't move when the chapters arrive.
                Button {} label: {
                    HStack(spacing: 8) { ProgressView().controlSize(.small).tint(Color.canvasBase); Text(picked == nil ? "Finding sources" : "Loading chapters") }
                }
                .buttonStyle(.studio(.primary, fill: true)).disabled(true)
            }
            StudioIconButton(symbol: store.isFavorite(manga.id) ? "heart.fill" : "heart",
                             label: store.isFavorite(manga.id) ? "Remove from favourites" : "Add to favourites") { store.toggleFavorite(current) }
                .disabled(picked == nil).opacity(picked == nil ? 0.4 : 1)
            downloadMenu { busy, saved in
                StudioIcon(symbol: saved > 0 ? "arrow.down.circle.fill" : "arrow.down.to.line").symbolEffect(.pulse, isActive: busy > 0)
                    .opacity(chapters.isEmpty ? 0.4 : 1)
            }
        }
        .padding(.horizontal, Spacing.page)
    }

    /// Where else to start from.
    @ViewBuilder private func readMenu(_ target: MangaChapter) -> some View {
        if let first = chapters.first, first.id != target.id {
            Button { open(first) } label: { Label("From the beginning", systemImage: "backward.end") }
        }
        if let last = chapters.last, last.id != target.id {
            Button { open(last) } label: { Label("Latest, \(last.label)", systemImage: "forward.end") }
        }
        if target.externalURL == nil, let tv = TVMangaLink.shared.tvName {
            Button { readOnTV(target) } label: { Label("Read on \(tv)", systemImage: "appletv") }.disabled(TVMangaLink.shared.opening != nil)
        }
        if !store.isRead(manga.id, target) {
            Button { store.markRead(manga: current, chapter: target, read: true) } label: { Label("Mark \(target.label) as read", systemImage: "checkmark.circle") }
        } else {
            Button { store.markRead(manga: current, chapter: target, read: false) } label: { Label("Mark \(target.label) as unread", systemImage: "circle") }
        }
    }

    @ViewBuilder private func underButton(_ chapter: MangaChapter, gap: String?) -> some View {
        Group {
            if gap != nil || chapter.externalURL != nil {
                Text([gap, chapter.externalSite.map { "Opens on \($0)." }].compactMap { $0 }.joined(separator: " "))
                    .font(.studio(Studio.metaSize)).foregroundStyle(Color.inkMuted)
            }
            if let entry, entry.chapterId == chapter.id, entry.completed != true, entry.totalPages > 0 {
                HStack(spacing: 12) {
                    ProgressBar(fraction: entry.fraction, height: 3, track: Color.raised)
                    Text("Page \(entry.page) of \(entry.totalPages)").font(.studio(Studio.metaSize)).monospacedDigit().foregroundStyle(Color.inkSubtle)
                }
            }
        }
        .padding(.horizontal, Spacing.page)
    }

    private var adaptation: AniListEntry? {
        (extras?.anime.first { $0.how == "ADAPTATION" && $0.entry.format != "MOVIE" } ?? extras?.anime.first { $0.how == "ADAPTATION" })?.entry
    }

    /// Dark pills: the place on AniList, the anime, the TV.
    @ViewBuilder private var pills: some View {
        let tv = resumeTarget.flatMap { $0.chapter.externalURL == nil && TVMangaLink.shared.tvName != nil ? $0.chapter : nil }
        let onList = AniListStore.shared.isConnected && !isComic
        if onList || adaptation != nil || tv != nil {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if onList {
                        let mine = tracking.entry(for: manga.id) ?? listing.flatMap { AniListLibrary.shared.entry($0.id, .manga) }
                        Button { Haptics.tap(); openList(mine) } label: {
                            ReadingPillLabel(symbol: mine?.status?.symbol ?? "plus", title: mine.map { "AniList, " + $0.progressText } ?? "Add to AniList")
                        }
                        .buttonStyle(.pressScale)
                        .contextMenu { Button { matching = true } label: { Label("Match to another title", systemImage: "arrow.left.arrow.right") } }
                    }
                    if let adaptation { AniListLink(entry: adaptation) { ReadingPillLabel(symbol: "play.tv", title: "Watch anime") } }
                    if let tv {
                        let busy = TVMangaLink.shared.opening != nil
                        Button { readOnTV(tv) } label: {
                            ReadingPillLabel(symbol: TVRemoteStore.shared.target?.symbol ?? "appletv", title: busy ? "Opening…" : TVRemoteStore.shared.target?.brand ?? "TV", working: busy)
                        }
                        .buttonStyle(.pressScale).disabled(busy).accessibilityLabel("Read on the TV")
                    }
                }
                .padding(.horizontal, Spacing.page)
            }
            .scrollClipDisabled()
        }
    }

    /// The AniList button: edit the entry, or find the title there first.
    private func openList(_ mine: AniListEntry?) {
        if let mine { editing = mine }
        else if picked == nil, let listing { editing = listing }
        else if tracking.links[manga.id]?.anilistId == nil, tracking.links[manga.id]?.chosen == true { matching = true }
        else { lookingUp = true }
    }

    // MARK: Sections

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            MangaCover(url: current.cover, title: current.title)
                .frame(width: 118, height: 177)
            VStack(alignment: .leading, spacing: 6) {
                Text(current.title)
                    .font(.display(22, weight: .semibold))
                    .foregroundStyle(Color.ink)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                if let author = current.author {
                    Text(author).font(.system(size: 14)).foregroundStyle(Color.inkMuted).lineLimit(2)
                }
                HStack(spacing: 6) {
                    if let status = current.status, !status.isEmpty, status != "unknown" {
                        Badge(text: status.replacingOccurrences(of: "_", with: " ").localizedCapitalized)
                    }
                    if !chapters.isEmpty {
                        Badge(text: "\(chapters.count) \(chapters.count == 1 ? "chapter" : "chapters")")
                    }
                }
                if let genres = current.genres, !genres.isEmpty {
                    Text(genres.prefix(4).joined(separator: " · ")).font(.system(size: 12)).foregroundStyle(Color.inkMuted).lineLimit(2)
                }
                if let year = current.year { Text(String(year)).font(.system(size: 12)).foregroundStyle(Color.inkSubtle) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Spacing.page)
    }

    @ViewBuilder
    private var actions: some View {
        readButton
        HStack(spacing: 10) {
            if AniListStore.shared.isConnected, !isComic {
                let mine = tracking.entry(for: manga.id) ?? listing.flatMap { AniListLibrary.shared.entry($0.id, .manga) }
                ActionTile(symbol: mine?.status?.symbol ?? "plus.circle", title: mine.map { "AniList · " + $0.progressText } ?? "Add to AniList", active: mine?.status != nil) {
                    if let mine { editing = mine }
                    else if picked == nil, let listing { editing = listing }
                    else if tracking.links[manga.id]?.anilistId == nil, tracking.links[manga.id]?.chosen == true { matching = true }
                    else { lookingUp = true }
                }
                .contextMenu { Button { matching = true } label: { Label("Match to another title", systemImage: "arrow.left.arrow.right") } }
            }
            if let anime = extras?.anime.first(where: { $0.how == "ADAPTATION" && $0.entry.format != "MOVIE" }) ?? extras?.anime.first(where: { $0.how == "ADAPTATION" }) {
                AniListLink(entry: anime.entry) { ActionTileLabel(symbol: "play.tv", title: "Watch anime", active: false) }
            }
            downloadTile
            if let target = resumeTarget, target.chapter.externalURL == nil, TVMangaLink.shared.tvName != nil {
                let busy = TVMangaLink.shared.opening != nil
                Button { readOnTV(target.chapter) } label: { ActionTileLabel(symbol: TVRemoteStore.shared.target?.symbol ?? "appletv", title: busy ? "Opening…" : TVRemoteStore.shared.target?.brand ?? "TV", active: busy, working: busy) }
                    .buttonStyle(.pressScale)
                    .disabled(busy)
                    .accessibilityLabel("Read on the TV")
            }
        }
        .tvMangaFailure()
        .padding(.horizontal, Spacing.page)
    }

    private func readOnTV(_ chapter: MangaChapter) {
        Haptics.tap()
        let at = entry.flatMap { $0.chapterId == chapter.id && $0.completed != true ? $0 : nil }
        Task { await TVMangaLink.shared.read(current, chapter: chapter, page: at.map { max(0, $0.page - 1) }, pages: at?.totalPages) }
    }

    /// Chapters to save next: from where reading stands, skipping what is read, saved or hosted elsewhere.
    private func unsaved(_ limit: Int) -> [MangaChapter] {
        Array(chapters.filter { !store.isRead(manga.id, $0) && !downloads.isSaved($0.id) && !downloads.isBusy($0.id) && $0.externalURL == nil }.prefix(limit))
    }

    private var downloadTile: some View {
        downloadMenu { busy, saved in
            ActionTileLabel(symbol: saved > 0 ? "arrow.down.circle.fill" : "arrow.down.circle", title: busy > 0 ? "\(busy) left" : saved > 0 ? "\(saved) saved" : "Download",
                            active: saved > 0 || busy > 0, working: busy > 0)
        }
    }

    /// The label is given how many chapters are being saved and how many are.
    private func downloadMenu(@ViewBuilder label: (Int, Int) -> some View) -> some View {
        let busy = chapters.filter { downloads.isBusy($0.id) }.count
        let saved = chapters.filter { downloads.isSaved($0.id) }.count
        return Menu {
            let next = unsaved(Int.max)
            if next.isEmpty { Text("Nothing left to download") }
            ForEach([1, 5, 10].filter { $0 == 1 || next.count >= $0 }, id: \.self) { n in
                if !next.isEmpty {
                    Button(n == 1 ? "Next chapter" : "Next \(n) chapters") { downloads.download(Array(next.prefix(n)), of: current) }
                }
            }
            if next.count > 1 { Button("All \(next.count) unread") { downloads.download(next, of: current) } }
            if busy > 0 { Button("Stop downloading", role: .destructive) { chapters.forEach { downloads.cancel($0.id) } } }
            if saved > 0 { Button("Delete saved chapters", role: .destructive) { downloads.removeAll(of: manga.id) } }
        } label: {
            label(busy, saved)
        }
        .disabled(chapters.isEmpty)
        .accessibilityLabel("Download chapters")
        .accessibilityValue(busy > 0 ? "\(busy) left" : saved > 0 ? "\(saved) saved" : "")
    }

    @ViewBuilder
    private var readButton: some View {
        if let target = resumeTarget {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    Haptics.tap()
                    open(target.chapter)
                } label: {
                    Label(target.title, systemImage: target.chapter.externalURL == nil ? "book.fill" : "arrow.up.right").frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryPillStyle())
                if target.gap != nil || target.chapter.externalURL != nil {
                    Text([target.gap, target.chapter.externalSite.map { "Opens on \($0)." }].compactMap { $0 }.joined(separator: " "))
                        .font(.system(size: 13)).foregroundStyle(Color.inkMuted)
                }
                if let entry, entry.chapterId == target.chapter.id, entry.completed != true, entry.totalPages > 0 {
                    HStack(spacing: 8) {
                        ProgressBar(fraction: entry.fraction, track: Color.edge)
                        Text("Page \(entry.page) of \(entry.totalPages)")
                            .font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.inkSubtle)
                    }
                }
            }
            .padding(.horizontal, Spacing.page)
        } else if isLoading, picked != nil || !sources.isSettled || sources.rows.isEmpty, !store.servers.isEmpty {
            // Holds the button's place, so the page doesn't move when the chapters arrive.
            Button {} label: {
                HStack(spacing: 8) { ProgressView(); Text(picked == nil ? "Finding sources" : "Loading chapters") }.frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryPillStyle()).disabled(true).opacity(0.45)
            .padding(.horizontal, Spacing.page)
        }
    }

    @ViewBuilder
    private var synopsis: some View {
        if let text = current.description {
            Text(text)
                .font(.system(size: 15))
                .foregroundStyle(Color.inkMuted)
                .lineLimit(showFullSynopsis ? nil : 4)
                .padding(.horizontal, Spacing.page)
                .contentShape(Rectangle())
                .onTapGesture { withAnimation(.harbor()) { showFullSynopsis.toggle() } }
                .accessibilityHint(showFullSynopsis ? "Collapses the synopsis" : "Shows the full synopsis")
        }
    }

    @ViewBuilder
    private var chapterList: some View {
        if chapters.isEmpty {
            if isLoading {
                if Studio.on { ReadingRowsSkeleton(count: 5, pictures: true) } else { ProgressView().frame(maxWidth: .infinity).padding(.top, 30) }
            } else {
                let here = MangaFormat.languageName(store.language(for: manga.id))
                EmptyStateView(symbol: "list.bullet", title: error == nil ? "No chapters" : "Couldn't load chapters",
                               message: error ?? (languages.isEmpty ? "The source lists no chapters for this title."
                                                  : "Nothing here in \(here). Other languages are in the menu below."),
                               actionTitle: "Try again") { Task { isLoading = true; await load(refresh: true) } }
                    .padding(.top, 10)
                if let error { SiteCheckRows(message: error) { Task { isLoading = true; await load(refresh: true) } } }
                if !languages.isEmpty { languageMenu.frame(maxWidth: .infinity) }
            }
        } else {
            MangaChapterList(manga: current, chapters: chapters, inProgress: entry, resumeId: resumeTarget?.chapter.id, open: open) {
                if languages.count > 1 { languageMenu }
            }
            .id(manga.id)
        }
    }

    private var languages: [String] { current.languages ?? [] }

    private var languageMenu: some View {
        Menu {
            Picker("Language", selection: Binding(get: { store.language(for: manga.id) }, set: { code in
                store.setLanguage(code, for: manga.id)
                chapters = []
                isLoading = true
                Task { await load(refresh: false) }
            })) {
                ForEach(languages.sorted { MangaFormat.languageName($0) < MangaFormat.languageName($1) }, id: \.self) {
                    Text(MangaFormat.languageName($0)).tag($0)
                }
            }
        } label: {
            if Studio.on { StudioMenuLabel(title: store.language(for: manga.id).uppercased()) } else {
                Label(store.language(for: manga.id).uppercased(), systemImage: "globe")
                    .font(.system(size: 14, weight: .medium)).foregroundStyle(Color.inkMuted).frame(minHeight: 44)
            }
        }
        .accessibilityLabel("Chapter language")
    }
}

/// The title in the bar: always there in the classic look, once the page's own has scrolled away in Studio.
private struct MangaDetailBar: ViewModifier {
    let title: String
    @ViewBuilder func body(content: Content) -> some View {
        if Studio.on { content.studioBarTitle(title, after: 130) } else { content.navigationTitle(title).navigationBarTitleDisplayMode(.inline) }
    }
}

struct MangaChapterRow: View {
    let manga: MangaSummary
    let chapter: MangaChapter
    var inProgress: MangaProgressEntry?
    var isNew = false
    /// The whole list, for marking what comes before.
    var all: [MangaChapter] = []
    var isGrid = false
    var open: () -> Void
    private let store = MangaStore.shared
    private let downloads = MangaDownloads.shared

    private static let dateFormat: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .none; return f
    }()

    var body: some View {
        let read = store.isRead(manga.id, chapter)
        Button {
            Haptics.tap()
            open()
        } label: {
            if !Studio.on { classicLabel(read) } else if isGrid { studioTile(read) } else { studioRow(read) }
        }
        .buttonStyle(.plain)
        .contextMenu {
            if Studio.on, let group = chapter.group?.nilIfEmpty { Section("By \(group)") { menu(read) } } else { menu(read) }
        }
        .overlay(alignment: .bottom) {
            if !Studio.on { Rectangle().fill(Color.edgeSoft).frame(height: 1).padding(.leading, Spacing.page) }
        }
    }

    /// The chapter reading stopped in the middle of.
    private var reading: MangaProgressEntry? { inProgress.flatMap { $0.completed != true ? $0 : nil } }

    private func picture(_ read: Bool, _ shape: MangaChapterPictures.Shape) -> some View {
        MangaChapterPicture(manga: manga, chapter: chapter, page: reading.map { max(0, $0.page - 1) }, shape: shape)
            .opacity(read && reading == nil ? 0.5 : 1)
            .overlay(alignment: .bottom) {
                if let reading {
                    // Pages are mostly white, so the bar needs something dark behind it.
                    ProgressBar(fraction: reading.fraction, height: 4, track: .white.opacity(0.35)).padding(.horizontal, 8).padding(.bottom, 8).padding(.top, 26)
                        .background(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom))
                        .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: Radius.md, bottomTrailingRadius: Radius.md, style: .continuous))
                }
            }
    }

    /// The picture, the name beside it, and where it stands on the right.
    private func studioRow(_ read: Bool) -> some View {
        HStack(spacing: 14) {
            picture(read, .wide).frame(width: 132, height: 84)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.studio(15.5, .semibold)).foregroundStyle(read && reading == nil ? Color.inkSubtle : Color.ink).lineLimit(2)
                    .accessibilityLabel(spokenName)
                if let line = studioLine { Text(line).font(.studio(Studio.metaSize)).foregroundStyle(reading == nil ? Color.inkSubtle : Color.ink).lineLimit(1) }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 4)
            downloadMark
            if isNew { newMark } else if chapter.externalURL != nil {
                Image(systemName: "arrow.up.right").font(.system(size: 13, weight: .medium)).foregroundStyle(Color.inkSubtle).accessibilityHidden(true)
            } else if read, reading == nil {
                Image(systemName: "checkmark").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.inkSubtle).accessibilityLabel("Read")
            }
        }
        .padding(.horizontal, Spacing.page).padding(.vertical, 7)
        .contentShape(Rectangle())
    }

    /// The whole page, with the name under it.
    private func studioTile(_ read: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            picture(read, .tall).aspectRatio(MangaChapterPictures.Shape.tall.aspect, contentMode: .fit)
                .overlay(alignment: .topLeading) { if isNew { newMark.padding(7) } }
                .padding(.bottom, 6)
            Text(name).font(.studio(Studio.labelSize, .semibold)).foregroundStyle(read && reading == nil ? Color.inkSubtle : Color.ink).lineLimit(1)
                .accessibilityLabel(spokenName)
            HStack(spacing: 5) {
                downloadMark
                if let line = tileLine { Text(line).font(.studio(Studio.metaSize)).foregroundStyle(reading == nil ? Color.inkSubtle : Color.ink).lineLimit(1) }
            }
            .accessibilityValue(read && reading == nil ? "Read" : "")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var newMark: some View {
        Text("New").font(.studio(Studio.microSize, .semibold)).foregroundStyle(Color.ink)
            .padding(.horizontal, 7).frame(height: 20).background(Color.elevated, in: Capsule()).fixedSize()
    }

    @ViewBuilder private var downloadMark: some View {
        if let share = downloads.active[chapter.id] {
            ProgressView(value: share).progressViewStyle(.circular).controlSize(.small).accessibilityLabel("Downloading")
        } else if downloads.failed.contains(chapter.id) {
            Image(systemName: "exclamationmark.circle").font(.system(size: 13)).foregroundStyle(Color.danger).accessibilityLabel("Download failed")
        } else if downloads.isSaved(chapter.id) {
            Image(systemName: "arrow.down.circle.fill").font(.system(size: 13)).foregroundStyle(Color.inkMuted).accessibilityLabel("Saved on this device")
        }
    }

    /// "24. The Last Stop", or "Chapter 24" when it has no name.
    private var name: String {
        guard let n = chapter.chapter, let title = chapter.subtitle else { return chapter.label }
        return "\(MangaFormat.number(n)). \(title)"
    }
    private var spokenName: String { [chapter.label, chapter.subtitle].compactMap { $0 }.joined(separator: ", ") }
    private var pagesRead: String? { reading.map { "Page \($0.page) of \(max($0.totalPages, $0.page))" } }
    private var pageCount: String? { chapter.pages > 0 ? "\(chapter.pages) \(chapter.pages == 1 ? "page" : "pages")" : nil }
    private var otherLanguage: String? {
        chapter.language == "en" || chapter.language.isEmpty || chapter.language.lowercased() == "localsourcelang" ? nil : MangaFormat.languageName(chapter.language)
    }
    private var studioLine: String? {
        if let pagesRead { return pagesRead }
        // The year only when it isn't this one.
        let date = chapter.publishAt.map { d in
            Calendar.current.isDate(d, equalTo: .now, toGranularity: .year) ? d.formatted(.dateTime.month(.abbreviated).day()) : Self.dateFormat.string(from: d)
        }
        return [date, pageCount, chapter.externalSite.map { "on " + $0 }, otherLanguage].compactMap { $0 }.joined(separator: ", ").nilIfEmpty
    }
    private var tileLine: String? { pagesRead ?? chapter.externalSite ?? pageCount ?? chapter.publishAt.map { $0.formatted(.dateTime.month(.abbreviated).day().year()) } }

    private func classicLabel(_ read: Bool) -> some View {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(chapter.label)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(read ? Color.inkSubtle : Color.ink)
                            .lineLimit(1)
                        if isNew {
                            Text("NEW").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.onAccent)
                                .padding(.horizontal, 6).padding(.vertical, 2).background(Color.accent, in: Capsule())
                        }
                    }
                    if let sub = chapter.subtitle {
                        Text(sub).font(.system(size: 13)).foregroundStyle(Color.inkMuted).lineLimit(1)
                    }
                    if let meta = metaLine {
                        Text(meta).font(.system(size: 12)).foregroundStyle(Color.inkSubtle).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if let share = downloads.active[chapter.id] {
                    ProgressView(value: share).progressViewStyle(.circular).controlSize(.small).accessibilityLabel("Downloading")
                } else if downloads.failed.contains(chapter.id) {
                    Image(systemName: "exclamationmark.circle").font(.system(size: 15)).foregroundStyle(Color.danger).accessibilityLabel("Download failed")
                } else if downloads.isSaved(chapter.id) {
                    Image(systemName: "arrow.down.circle.fill").font(.system(size: 15)).foregroundStyle(Color.accent).accessibilityLabel("Saved on this device")
                }
                if chapter.externalURL != nil {
                    Image(systemName: "arrow.up.right.square").font(.system(size: 15)).foregroundStyle(Color.inkSubtle)
                        .accessibilityLabel("Opens \(chapter.externalSite ?? "the publisher's site")")
                } else if let p = inProgress, p.completed != true {
                    Text("p. \(p.page)/\(max(p.totalPages, p.page))")
                        .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(Color.accent)
                } else if read {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 16)).foregroundStyle(Color.inkSubtle)
                        .accessibilityLabel("Read")
                }
            }
            .padding(.horizontal, Spacing.page)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
    }

    @ViewBuilder private func menu(_ read: Bool) -> some View {
            if downloads.isSaved(chapter.id) {
                Button(role: .destructive) { downloads.remove(chapter.id) } label: { Label("Delete download", systemImage: "trash") }
            } else if downloads.isBusy(chapter.id) {
                Button { downloads.cancel(chapter.id) } label: { Label("Stop download", systemImage: "stop.circle") }
            } else if chapter.externalURL == nil {
                Button { downloads.download([chapter], of: manga) } label: { Label("Download", systemImage: "arrow.down.circle") }
            }
            if chapter.externalURL == nil, let tv = TVMangaLink.shared.tvName {
                Button {
                    let at = inProgress.flatMap { $0.completed != true ? $0 : nil }
                    Task { await TVMangaLink.shared.read(manga, chapter: chapter, page: at.map { max(0, $0.page - 1) } ?? 0, pages: at?.totalPages) }
                } label: { Label("Read on \(tv)", systemImage: "appletv") }
            }
            if read {
                // The server keeps its own read flag; only this device's mark can be cleared.
                if !chapter.serverRead {
                    Button { store.markRead(manga: manga, chapter: chapter, read: false) } label: {
                        Label("Mark as unread", systemImage: "circle")
                    }
                }
            } else {
                Button { store.markRead(manga: manga, chapter: chapter, read: true) } label: {
                    Label("Mark as read", systemImage: "checkmark.circle")
                }
            }
            if let i = all.firstIndex(where: { $0.id == chapter.id }) {
                if i > 0, all[..<i].contains(where: { !store.isRead(manga.id, $0) }) {
                    Button { store.markRead(upTo: chapter, in: all, of: manga) } label: {
                        Label("Mark this and earlier as read", systemImage: "text.badge.checkmark")
                    }
                }
                let next = all[i...].filter { !downloads.isSaved($0.id) && !downloads.isBusy($0.id) && $0.externalURL == nil }.prefix(10)
                if next.count > 1 {
                    Button { downloads.download(Array(next), of: manga) } label: {
                        Label("Download \(next.count) from here", systemImage: "square.and.arrow.down.on.square")
                    }
                }
            }
    }

    private var metaLine: String? {
        var parts: [String] = []
        if let g = chapter.group { parts.append(g) }
        if let site = chapter.externalSite { parts.append("on " + site) }
        if let d = chapter.publishAt { parts.append(Self.dateFormat.string(from: d)) }
        if chapter.pages > 0 { parts.append("\(chapter.pages) \(chapter.pages == 1 ? "page" : "pages")") }
        if chapter.language != "en", !chapter.language.isEmpty, chapter.language.lowercased() != "localsourcelang" {
            parts.append(MangaFormat.languageName(chapter.language))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
