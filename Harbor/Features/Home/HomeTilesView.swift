import SwiftUI

// A Home made of tiles: what stands where, and how each tile is drawn. `HomeTiles.swift` keeps the list, `HomeTilesEditor.swift`
// changes it.

extension EnvironmentValues {
    /// The name a tile gives the row in it, for the rows that write their own heading.
    @Entry var homeRowName: String?
}

// MARK: - One row of Home

/// A row in the look in use, on the normal Home and in a tile.
struct HomeSlotRow: View {
    let slot: HomeRailsStore.Slot
    /// The services that share Studio's Streaming row, when this is their place.
    var services: [HomeRow] = []
    let model: HomeModel
    @Environment(\.homeRowName) private var rowName
    private var rails: HomeRailsStore { .shared }

    var body: some View {
        if case .row(let row) = slot, let source = rails.source(row.id) {
            HomeSourceRail(source: source, title: row.title)
        } else if Studio.on { studio } else { classic }
    }

    @ViewBuilder private var studio: some View {
        switch slot {
        case .own(.christmas): HomeChristmasRow()
        case .own(.reading): ContinueReadingRail()
        case .own(.newEpisodes): NewEpisodesRail()
        case .own(.comingUp): NewEpisodesRail(isComing: true)
        case .own(.teams): SportsHomeRail()
        case .own(.trakt): HomeMixedRail(row: HomeRow(id: slot.id, title: rowName ?? rails.title(.trakt), metas: Array(TraktStore.shared.recommendations.prefix(20))))
        case .row(let row):
            if HomeStreamingRow.isService(row) {
                HomeStreamingRow(services: services, request: model.request)
            } else if row.isLoaded {
                HomeMixedRail(row: row)
            } else {
                HomeRowSkeleton(style: row.style).onAppear { model.request(row.id) }
            }
        }
    }

    @ViewBuilder private var classic: some View {
        switch slot {
        case .own(.christmas):
            ChristmasBanner()
            PosterRail<Int>(title: rowName ?? rails.layout.names[slot.id] ?? "Christmas films", metas: ChristmasMovies.metas, destination: nil)
        case .own(.reading): ContinueReadingRail()
        case .own(.newEpisodes): NewEpisodesRail()
        case .own(.comingUp): EmptyView()
        case .own(.teams): SportsHomeRail()
        case .own(.trakt): PosterRail<Int>(title: rowName ?? rails.title(.trakt), metas: Array(TraktStore.shared.recommendations.prefix(20)), destination: nil)
        case .row(let row):
            if !row.isLoaded {
                RailSkeleton().onAppear { model.request(row.id) }
            } else if row.style == .rank {
                RankRail(title: row.title, metas: row.metas)
            } else if row.style == .wide {
                HomeMixedRail(row: row)
            } else if let grid = row.tmdbRoute {
                PosterRail(title: row.title, metas: row.metas, destination: grid)
            } else if let grid = row.animeRoute {
                PosterRail(title: row.title, metas: row.metas, destination: grid)
            } else {
                PosterRail(title: row.title, metas: row.metas, destination: row.route)
            }
        }
    }
}

// MARK: - What the tiles hold now

/// The tiles beside the rows Home has at this moment.
@MainActor
struct HomeTileBoard {
    let model: HomeModel
    let names: CloudLayout.Names
    let rows: [String: HomeRow]
    let services: [HomeRow]

    init(_ model: HomeModel) {
        self.model = model
        names = HomeRailsStore.names()
        let all = HomeRailsStore.shared.arranged(model.visibleRows, includingHidden: true)
        rows = Dictionary(all.map { ($0.id, $0) }) { a, _ in a }
        services = all.filter(HomeStreamingRow.isService)
    }

    /// Side by side from here on; below it every row takes the whole width.
    static let wide: CGFloat = 680
    /// How the tiles stand at this width. On a phone only pages share a line.
    static func fitted(_ tiles: [HomeTile], wide: Bool) -> [HomeTile] {
        wide ? tiles : tiles.map { tile in
            var tile = tile
            if tile.kind != .page { tile.size = .full }
            return tile
        }
    }

    func own(_ source: String?) -> HomeRailsStore.OwnRow? { source.flatMap(HomeRailsStore.OwnRow.init) }
    /// The row a tile asks for, in the tile's look and under its name.
    func row(_ tile: HomeTile) -> HomeRow? {
        guard var row = tile.source.flatMap(names.own).flatMap({ rows[$0] }) else { return nil }
        if let name = tile.name { row.title = name }
        switch tile.look {
        case .top10: row.style = .rank
        case .posters: row.style = .posters
        case .wide: row.style = .wide
        default: break
        }
        return row
    }

    /// A banner's titles; nil while they are on their way.
    func metas(_ tile: HomeTile) -> [MetaItem]? {
        switch tile.source {
        case HomeTiles.picks?, HomeTiles.mix?:
            if model.hero.isEmpty, model.isLoading { return nil }
            guard tile.source == HomeTiles.mix else { return model.hero }
            let watched = ContinueItem.current().prefix(3).map(\.meta).filter { $0.heroBackgroundURL != nil }
            let seen = Set(watched.map(\.id))
            return Array((watched + model.hero.filter { !seen.contains($0.id) }).prefix(6))
        default:
            guard let row = row(tile) else { return [] }
            return row.isLoaded ? Array(row.metas.filter { $0.heroBackgroundURL != nil }.prefix(8)) : nil
        }
    }

    /// Whether there is something to draw. What isn't on this device, or has nothing in it now, takes no room but stays in the list.
    func shows(_ tile: HomeTile) -> Bool {
        switch tile.kind {
        case .banner: metas(tile)?.isEmpty != true
        case .continue: !ContinueItem.current().isEmpty
        case .row:
            switch own(tile.source) {
            case .reading?: !ReadingItem.current().isEmpty
            case let own?: own.isPossible
            case nil: row(tile) != nil
            }
        case .streaming: !services.isEmpty
        case .collections: AppSettings.shared.hasTMDB
        case .page: tile.source.flatMap(HomeTilePage.init)?.isAvailable ?? false
        }
    }
}

extension ContinueItem {
    var meta: MetaItem {
        switch self {
        case .library(let entry): entry.meta
        case .anilist(let entry): entry.meta
        }
    }
}

// MARK: - The tiles

/// The tiles under the banner at the top.
struct HomeTilesView: View {
    let board: HomeTileBoard
    let tiles: [HomeTile]
    let width: CGFloat
    @Binding var filter: HomeFilter

    var body: some View {
        let isWide = width >= HomeTileBoard.wide
        ForEach(HomeTiles.lines(tiles, shows: board.shows), id: \.first?.id) { line in
            if line.count == 1, let tile = line.first, tile.size == .full {
                view(tile, isWide: isWide)
            } else if line.allSatisfy({ $0.kind == .page }) {
                HStack(spacing: 10) {
                    ForEach(line) { HomePageTile(tile: $0, filter: $filter) }
                    // A line that isn't full keeps its tiles at their size.
                    ForEach(0..<(12 - line.reduce(0) { $0 + $1.size.columns }) / (line.last?.size.columns ?? 12), id: \.self) { _ in Color.clear.frame(height: 1) }
                }
                .padding(.horizontal, Spacing.page)
            } else {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(line) { tile in
                        view(tile, isWide: isWide)
                            .frame(width: width * CGFloat(tile.size.columns) / 12, alignment: .topLeading)
                            // Rows run off the edge of the screen, but not into the tile beside them.
                            .clipped()
                    }
                }
            }
        }
    }

    @ViewBuilder private func view(_ tile: HomeTile, isWide: Bool) -> some View {
        Group {
            switch tile.kind {
            case .banner: HomeBannerTile(metas: board.metas(tile), height: tile.look == .slim ? 150 : isWide && tile.size == .full ? 320 : 220) {
                if let row = board.row(tile) { board.model.request(row.id) }
            }
            case .continue: ContinueWatchingRail(items: Array(ContinueItem.current().prefix(20)))
            case .row:
                if let own = board.own(tile.source) { HomeSlotRow(slot: .own(own), model: board.model) }
                else if let row = board.row(tile) { HomeSlotRow(slot: .row(row), model: board.model) }
            case .streaming:
                if Studio.on, let first = board.services.first { HomeSlotRow(slot: .row(first), services: board.services, model: board.model) }
                else { ForEach(board.services) { HomeSlotRow(slot: .row($0), model: board.model) } }
            case .collections: HomeCollectionsRail()
            case .page: HomePageTile(tile: tile, filter: $filter).padding(.horizontal, Spacing.page)
            }
        }
        .environment(\.homeRowName, tile.name)
    }
}

/// A banner among the rows: one title at a time.
struct HomeBannerTile: View {
    let metas: [MetaItem]?
    let height: CGFloat
    /// Asks for the titles while there are none, also after Home was refreshed.
    var request: () -> Void = {}
    @State private var shown: String?
    @State private var isHeld = false
    @ReducedMotion private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if let metas {
                let current = metas.contains { $0.id == shown } ? shown : metas.first?.id
                TabView(selection: Binding(get: { current }, set: { shown = $0; isHeld = true })) {
                    ForEach(metas) { meta in slide(meta).tag(meta.id as String?) }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .overlay(alignment: .bottomTrailing) {
                    if metas.count > 1 {
                        HStack(spacing: 5) {
                            ForEach(metas) { Circle().fill(.white.opacity($0.id == current ? 0.95 : 0.35)).frame(width: 5, height: 5) }
                        }
                        .padding(14).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .task(id: metas.map(\.id)) {
                    guard !reduceMotion, metas.count > 1 else { return }
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(10))
                        guard !Task.isCancelled, !isHeld, scenePhase == .active else { continue }
                        let at = metas.firstIndex { $0.id == shown } ?? 0
                        withAnimation(.harbor(0.6)) { shown = metas[(at + 1) % metas.count].id }
                    }
                }
            } else {
                Skeleton(radius: Studio.homeRadius).onAppear(perform: request)
            }
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: Studio.homeRadius, style: .continuous))
        .padding(.horizontal, Spacing.page)
    }

    private func slide(_ meta: MetaItem) -> some View {
        NavigationLink(value: meta) {
            Color.surface
                .overlay { RemoteImage(url: meta.heroBackgroundURL, maxPoints: 900) { Color.surface } }
                .overlay { LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: .black.opacity(0.8), location: 1)], startPoint: .top, endPoint: .bottom) }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 8) {
                        RemoteImage(url: meta.heroLogoURL, contentMode: .fit, maxPoints: 260) {
                            Text(meta.name).font(.studio(22, .semibold)).foregroundStyle(.white).lineLimit(2)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        }
                        .frame(maxWidth: 200, maxHeight: height > 160 ? 62 : 46, alignment: .bottomLeading)
                        HeroMetaLine(meta: meta)
                    }
                    .padding(16).padding(.trailing, 60)
                }
                .clipped()
        }
        .buttonStyle(.plain)
        .metaContextMenu(meta)
        .accessibilityLabel(meta.name)
    }
}

// MARK: - Pages

/// The pages a tile can open, under the desktop's names for them.
enum HomeTilePage: String, CaseIterable, Identifiable {
    case movies, shows, anime, manga, ebook, live, sports, videoSites = "video-sites", library, collections, calendar, downloads, discover, subling, addons, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .movies: "Movies"
        case .shows: "Shows"
        case .anime: "Anime"
        case .manga: "Manga"
        case .ebook: "Books"
        case .live: "Live TV"
        case .sports: "Sports"
        case .videoSites: "Video sites"
        case .library: "Library"
        case .collections: "Collections"
        case .calendar: "Calendar"
        case .downloads: "Downloads"
        case .discover: "Discover"
        case .subling: "Subling"
        case .addons: "Addons"
        case .settings: "Settings"
        }
    }
    var symbol: String {
        switch self {
        case .movies: "film"
        case .shows: "play.tv"
        case .anime: "sparkles.tv"
        case .manga: AppTab.manga.symbol
        case .ebook: AppTab.books.symbol
        case .live: AppTab.live.symbol
        case .sports: AppTab.sports.symbol
        case .videoSites: "play.rectangle"
        case .library: AppTab.library.symbol
        case .collections: "rectangle.stack"
        case .calendar: "calendar"
        case .downloads: "arrow.down.to.line"
        case .discover: AppTab.discover.symbol
        case .subling: "captions.bubble"
        case .addons: "puzzlepiece.extension"
        case .settings: "gearshape"
        }
    }
    @MainActor var isAvailable: Bool {
        switch self {
        case .anime: !ParentalStore.shared.hidesAnime
        case .manga: AppTab.manga.isAllowed
        case .live: AppTab.live.isAllowed
        case .videoSites: !VideoSites.shared.usable.isEmpty
        case .collections: AppSettings.shared.hasTMDB
        case .subling: AppSettings.shared.sublingEnabled
        default: true
        }
    }
    /// The part of Home it is, for the ones that are.
    var filter: HomeFilter? {
        switch self {
        case .movies: .movies
        case .shows: .series
        case .anime: .anime
        default: nil
        }
    }
    var tab: AppTab? {
        switch self {
        case .manga: .manga
        case .ebook: .books
        case .live: .live
        case .sports: .sports
        case .library: .library
        case .discover: .discover
        default: nil
        }
    }
}

/// The pages that have no route of their own.
enum HomePageRoute: Hashable {
    case calendar, downloads
    @MainActor @ViewBuilder var destination: some View {
        switch self {
        case .calendar: LibraryCalendarView()
        case .downloads: DownloadsView()
        }
    }
}

/// A button to another page of Pier.
struct HomePageTile: View {
    let tile: HomeTile
    @Binding var filter: HomeFilter
    @Environment(AppRouter.self) private var router

    var body: some View {
        if let page = tile.source.flatMap(HomeTilePage.init) {
            Button { open(page) } label: {
                HStack(spacing: 10) {
                    Image(systemName: page.symbol).font(.system(size: 18)).foregroundStyle(Color.inkMuted)
                    Text(tile.name ?? page.title).font(.studio(16, .semibold)).foregroundStyle(Color.ink).lineLimit(2).minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, tile.size == .third ? 12 : 16)
                .frame(maxWidth: .infinity, minHeight: 64)
                .background(Color.elevated, in: RoundedRectangle(cornerRadius: Studio.homeRadius, style: .continuous))
            }
            .buttonStyle(.pressScale)
        }
    }

    private func open(_ page: HomeTilePage) {
        Haptics.tap()
        if let part = page.filter {
            withAnimation(.harbor()) { filter = part }
        } else if let tab = page.tab {
            router.show(tab)
        } else {
            switch page {
            case .collections: router.homePath.append(BrowseRoute.collections)
            case .videoSites: router.homePath.append(VideoSitesRoute.hub)
            case .calendar: router.homePath.append(HomePageRoute.calendar)
            case .downloads: router.homePath.append(HomePageRoute.downloads)
            case .subling: SublingPages.present(SublingPage.home.url)
            case .addons: router.sheet = .addons
            case .settings: router.sheet = .settings
            default: break
            }
        }
    }
}
