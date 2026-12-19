import SwiftUI

/// One card of Home's Continue Watching: something started in Harbor, or the next episode from AniList.
enum ContinueItem: Identifiable {
    case library(LibraryEntry)
    case anilist(AniListEntry)

    var id: String {
        switch self {
        case .library(let e): "l:" + e.id
        case .anilist(let e): "a:\(e.id)"
        }
    }
    var date: Date {
        switch self {
        case .library(let e): e.progress?.updatedAt ?? .distantPast
        case .anilist(let e): e.updatedAt ?? .distantPast
        }
    }

    /// The same show under both: the card that is further along wins, so a title never appears twice.
    /// `finished` says whether an episode was already watched in Harbor (AniList may not have heard yet).
    @MainActor
    static func merge(_ library: [LibraryEntry], _ anilist: [AniListEntry], finished: (AniListEntry) -> Bool = { _ in false }) -> [ContinueItem] {
        var local = library
        var out: [ContinueItem] = []
        for a in anilist where !finished(a) {
            let ids = ["kitsu:\(a.kitsuId ?? -1)", "anilist:\(a.id)", "mal:\(a.malId ?? -1)"]
            if let i = local.firstIndex(where: { ids.contains($0.id) }) {
                guard a.nextNumber > (local[i].progress?.episode ?? 0), local[i].type != "movie" else { continue }
                local.remove(at: i)
            } else if local.contains(where: { !AddonStore.isAnimeId($0.id) && AnimeText.franchiseKey($0.name) == AnimeText.franchiseKey(a.title) }) {
                // Started from a TV catalog, whose season numbers AniList doesn't use: keep the one with a real position.
                continue
            }
            out.append(.anilist(a))
        }
        return (local.map(ContinueItem.library) + out).sorted { $0.date > $1.date }
    }

    @MainActor
    static func current() -> [ContinueItem] {
        let library = LibraryStore.shared, lists = AniListLibrary.shared
        let anilist = lists.isActive && AniListStore.shared.showOnHome && !ParentalStore.shared.hidesAnime ? lists.continueWatching : []
        return merge(library.continueWatching, anilist) { a in
            a.nextVideoId.map { library.isWatched(metaId: a.meta.id, videoId: $0) } ?? library.isWatched(metaId: a.meta.id, videoId: a.meta.id)
        }
    }
}

extension AniListEntry {
    var nextLabel: String {
        if kind == .anime, format == "MOVIE" { return "Film" }
        var s = "\(kind == .anime ? "Episode" : "Chapter") \(nextNumber)"
        if let behind, behind > 1 { s += "\(Studio.on ? ", " : " · ")\(behind) to watch" }
        return s
    }
    /// "in 3 days", "in 5 hr."
    var airsText: String? {
        nextAirsAt.map { $0.formatted(.relative(presentation: .numeric, unitsStyle: .wide)) }
    }
}

struct AniListContinueCard: View {
    let entry: AniListEntry

    var body: some View {
        if Studio.on {
            HomeArtCard(meta: entry.meta, picture: (entry.banner ?? entry.cover).flatMap(URL.init(string:)), line: HomeWords.line(entry.nextLabel, "Up next"), title: entry.title)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel([entry.title, entry.nextLabel, "Up next", "AniList"].compactMap { $0 }.joined(separator: ", "))
                .accessibilityAddTraits(.isButton)
        } else { classic }
    }

    private var classic: some View {
        ContinueCardFrame(title: entry.title, subtitle: entry.nextLabel, status: "Up next",
                          backdrop: (entry.banner ?? entry.cover).flatMap(URL.init(string:)), fraction: nil, source: "AniList")
    }
}

/// Menu shared by every AniList card.
struct AniListMenu: View {
    let entry: AniListEntry
    var onEdit: () -> Void

    var body: some View {
        if entry.isReady, entry.status != nil {
            Button {
                Task { if await AniListLibrary.shared.advance(entry) != nil { Haptics.success() } else { Haptics.warn() } }
            } label: {
                Label("Mark \(entry.unit) \(entry.nextNumber) \(entry.kind == .anime ? "watched" : "read")", systemImage: "checkmark.circle")
            }
        }
        Button(action: onEdit) { Label(entry.status == nil ? "Add to AniList" : "Edit on AniList", systemImage: "slider.horizontal.3") }
        Link(destination: entry.siteURL) { Label("Open AniList page", systemImage: "arrow.up.right.square") }
    }
}

/// Poster with title and one line under it, for both kinds of list entry.
struct AniListCard: View {
    let entry: AniListEntry
    var width: CGFloat? = 118
    var caption: String?

    var body: some View {
        MangaCard(manga: MangaSummary(id: "anilist-\(entry.id)", title: entry.title, cover: entry.cover), width: width,
                  caption: caption, fraction: entry.status == nil ? nil : entry.fraction)
    }
}

/// Opens a manga list entry: `MangaEntryView` finds it in a source.
struct AniListMangaRoute: Hashable { var entry: AniListEntry }

/// Horizontal shelf of AniList titles.
struct AniListRail: View {
    /// Nil where something above the shelf already names it.
    var title: String? = nil
    var subtitle: String? = nil
    let entries: [AniListEntry]
    var caption: (AniListEntry) -> String? = { _ in nil }
    @State private var editing: AniListEntry?

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.on ? Studio.headerGap : 10) {
            if let title { SectionHeader(title: title, subtitle: subtitle) }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: Spacing.rail) {
                    ForEach(entries) { e in
                        AniListLink(entry: e) { AniListCard(entry: e, caption: caption(e)) }
                            .contextMenu { AniListMenu(entry: e) { editing = e } }
                    }
                }
                .padding(.horizontal, Spacing.page)
            }
            .scrollClipDisabled()
        }
        .sheet(item: $editing) { AniListEditor(entry: $0) }
    }
}

struct AniListLink<Label: View>: View {
    let entry: AniListEntry
    @ViewBuilder var label: Label

    var body: some View {
        Group {
            if entry.kind == .anime {
                NavigationLink(value: entry.meta) { label }
            } else {
                NavigationLink(value: AniListMangaRoute(entry: entry)) { label }
            }
        }
        .buttonStyle(.pressScale)
    }
}

/// The Anime room's shelves from the user's lists.
struct AniListAnimeShelves: View {
    private let lists = AniListLibrary.shared

    var body: some View {
        if lists.isActive, AniListStore.shared.showOnHome {
            let next = lists.continueWatching
            if !next.isEmpty { ContinueWatchingRail(items: next.prefix(20).map(ContinueItem.anilist)) }
            let soon = lists.upcoming
            if !soon.isEmpty {
                AniListRail(title: "Airing next", subtitle: "From your AniList", entries: Array(soon.prefix(20))) { e in
                    [e.nextEpisode.map { "Ep \($0)" }, e.airsText].compactMap { $0 }.joined(separator: " ")
                }
            }
            let plan = lists.entries(.anime, .planning).filter { $0.mediaStatus != "NOT_YET_RELEASED" }
            if !plan.isEmpty { AniListRail(title: "Plan to watch", entries: Array(plan.prefix(30))) }
        }
    }
}

// MARK: - Continue reading

/// One card of Continue Reading: a chapter open in Harbor, or the next one from AniList.
enum ReadingItem: Identifiable {
    case local(MangaProgressEntry)
    case anilist(AniListEntry)

    var id: String {
        switch self {
        case .local(let e): "l:" + e.id
        case .anilist(let e): "a:\(e.id)"
        }
    }

    static func merge(_ local: [MangaProgressEntry], _ anilist: [AniListEntry], linked: (String) -> Int?) -> [ReadingItem] {
        var local = local
        var out: [(Date, ReadingItem)] = []
        for a in anilist {
            if let i = local.firstIndex(where: { linked($0.id) == a.id || (linked($0.id) == nil && a.matches(title: $0.title)) }) {
                // Read further elsewhere: AniList's place is the useful one.
                let here = local[i].chapterNumber.flatMap(Double.init) ?? 0
                guard Double(a.progress) > here else { continue }
                local.remove(at: i)
            }
            out.append((a.updatedAt ?? .distantPast, .anilist(a)))
        }
        out += local.map { (Date(timeIntervalSince1970: $0.updatedAt / 1000), .local($0)) }
        return out.sorted { $0.0 > $1.0 }.map(\.1)
    }

    @MainActor
    static func current(_ side: ReadingSide? = nil) -> [ReadingItem] {
        let lists = AniListLibrary.shared, progress = MangaStore.shared.progress
        let mine = side.map { s in let fits = Comics.shared.sorter(s); return progress.filter { fits($0.summary) } } ?? progress
        return merge(mine, side != .comics && lists.isActive && AniListStore.shared.showOnHome ? lists.continueReading : []) {
            MangaTracking.shared.anilistId($0)
        }
    }
}

struct ContinueReadingRail: View {
    /// Off where something above the shelf already names it.
    var showsTitle = true
    /// Only manga or only comics; both without it.
    var side: ReadingSide?
    @Environment(AppRouter.self) private var router
    @Environment(\.homeRowName) private var rowName
    @Environment(\.posterWidth) private var posterWidth
    @State private var editing: AniListEntry?
    private let store = MangaStore.shared

    var body: some View {
        let items = Array(ReadingItem.current(side).prefix(MangaStore.continueLimit))
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: Studio.on ? Studio.headerGap : 10) {
                if showsTitle {
                    SectionHeader(title: rowName ?? HomeRailsStore.shared.title(.reading))
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: Spacing.rail) {
                        ForEach(items) { item in
                            switch item {
                            case .local(let e): local(e)
                            case .anilist(let e):
                                AniListLink(entry: e) { AniListCard(entry: e, width: posterWidth, caption: "Chapter \(e.nextNumber)") }
                                    .contextMenu {
                                        AniListMenu(entry: e) { editing = e }
                                        Button(role: .destructive) { AniListLibrary.shared.hide(e) } label: {
                                            Label("Remove from Continue Reading", systemImage: "xmark")
                                        }
                                    }
                            }
                        }
                    }
                    .padding(.horizontal, Spacing.page)
                }
                .scrollClipDisabled()
                // A lazy row can measure as nothing while Home is still filling up, and then stays empty.
                .frame(minHeight: Studio.on ? posterWidth * 1.5 : nil)
            }
            .sheet(item: $editing) { AniListEditor(entry: $0) }
        }
    }

    private func caption(_ e: MangaProgressEntry) -> String {
        let pages = max(e.totalPages, e.page)
        if Studio.on { return e.completed == true ? "\(e.chapterLabel), read" : "\(e.chapterLabel), page \(e.page) of \(pages)" }
        return e.completed == true ? "\(e.chapterLabel) · read" : "\(e.chapterLabel) · p. \(e.page)/\(pages)"
    }

    private func local(_ e: MangaProgressEntry) -> some View {
        let card = MangaCard(manga: e.summary, width: posterWidth,
                             caption: caption(e),
                             fraction: e.fraction)
        return Group {
            if TVMangaLink.needsSource(e.id) {
                NavigationLink(value: e.summary) { card }
            } else {
                Button {
                    Haptics.tap()
                    router.reading = MangaReaderRequest(manga: e.summary, chapterId: nil)
                } label: { card }
            }
        }
        .buttonStyle(.pressScale)
        .contextMenu {
            NavigationLink(value: e.summary) { Label("Open title", systemImage: "book") }
            Button(role: .destructive) {
                store.removeProgress(e.id)
                if let a = MangaTracking.shared.entry(for: e.id) { AniListLibrary.shared.hide(a) }
            } label: { Label("Remove from Continue Reading", systemImage: "xmark") }
        }
    }
}
