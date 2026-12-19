import Foundation
import Observation

enum HomeFilter: String, CaseIterable, Identifiable {
    case all, anime, movies, series
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: "Home"
        case .movies: "Movies"
        case .series: "Shows"
        case .anime: "Anime"
        }
    }
}

struct HomeRow: Identifiable {
    /// The next three are Studio's: a big picture before the posters, wide pictures of episodes, and posters beside their day.
    /// The last is a tile's.
    enum Style { case posters, rank, led, episodes, days, wide }
    var id: String
    var title: String
    var style: Style = .posters
    var metas: [MetaItem] = []
    var route: CatalogRoute? = nil
    /// "See all" target for TMDB-backed rails.
    var tmdbRoute: TMDBGridRoute? = nil
    var animeRoute: AnimeGridRoute? = nil
    var isLoaded = false
}

/// Builds the home board: hero + rails. Rows are declared up front and fill in as their requests land.
@MainActor
@Observable
final class HomeModel {
    private(set) var hero: [MetaItem] = []
    private(set) var rows: [HomeRow] = []
    private(set) var isLoading = false
    private(set) var failed = false
    private(set) var loadedSignature: String?
    /// Home's own, for the pictures in the list of things to add.
    private(set) static weak var latest: HomeModel?

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var isTiled = false
    @ObservationIgnored private var needsHero = true
    @ObservationIgnored private var specs: [RowSpec] = []
    @ObservationIgnored private var requested: Set<String> = []
    @ObservationIgnored private var franchises: [AnimeRail.Pool: Set<String>] = [:]

    private struct RowSpec {
        var id: String
        var title: String
        var style: HomeRow.Style = .posters
        var route: CatalogRoute? = nil
        var tmdbRoute: TMDBGridRoute? = nil
        var animeRoute: AnimeGridRoute? = nil
        var limit = 24
        var drop = 0
        /// Rows of one pool don't repeat a franchise an earlier-loaded row already shows.
        var pool: AnimeRail.Pool? = nil
        /// Loaded when its slot scrolls into view instead of with the room.
        var lazy = false
        var load: () async -> [MetaItem]
    }

    /// Changes whenever the inputs that shape the board change.
    func signature(for filter: HomeFilter) -> String {
        let addons = AddonStore.shared.active.map(\.id).joined(separator: ",")
        return "\(filter.rawValue)|\(AppSettings.shared.tmdbKey.isEmpty ? "cm" : "tmdb")|\(addons)|\(HomeRailsStore.shared.signature)|\(TraktStore.shared.isConnected)|\(LetterboxdStore.shared.homeShelves.sorted().joined())|\(Studio.on ? "studio" : "")\(ParentalStore.shared.hidesAnime)|\(MetadataStore.shared.listLanguage ?? "")"
    }

    func load(filter: HomeFilter, force: Bool = false) async {
        let sig = signature(for: filter)
        if !force, loadedSignature == sig, !rows.isEmpty, !failed { return }
        generation += 1
        let gen = generation
        isLoading = true
        failed = false
        let store = HomeRailsStore.shared
        let isHome = filter == .all && !store.classicHome
        let tiled = isHome && store.usesTiles
        if filter == .all { Self.latest = self }
        // Tiles ask for their rows themselves, as they come into view.
        needsHero = tiled ? store.tiles.contains { $0.kind == .banner && ($0.source == HomeTiles.mix || $0.source == HomeTiles.picks) } : store.showBanner
        isTiled = tiled
        var specs = specs(for: filter, everything: tiled)
        if tiled { for i in specs.indices { specs[i].lazy = true } }
        let picks = isHome && needsHero && !ProfileStore.shared.active.isKid
        let chosen = picks ? store.bannerRow.flatMap(HomeRailsStore.names().own).flatMap { id in specs.firstIndex { $0.id == id && !Self.isLive(id) } } : nil
        if let chosen { specs[chosen].lazy = false }
        self.specs = specs
        requested = []
        franchises = [:]
        rows = specs.map { HomeRow(id: $0.id, title: $0.title, style: $0.style, route: $0.route, tmdbRoute: $0.tmdbRoute, animeRoute: $0.animeRoute) }
        if loadedSignature != sig { hero = [] }
        loadedSignature = sig

        // Pier's own list, unless a row was chosen or Classic, which is the rows below.
        let feed = picks && chosen == nil && store.feed != .classic ? Task {
            let found = await HeroFeed.load(store.feed).filter { !ParentalStore.shared.hidesAnime || !$0.isAnimeRecord }
            if gen == generation, !found.isEmpty { hero = Array(found.prefix(8)) }
        } : nil
        let leader = chosen ?? (feed == nil ? specs.firstIndex { !$0.lazy } : nil)

        await withTaskGroup(of: (Int, [MetaItem]).self) { group in
            for (i, spec) in specs.enumerated() where !spec.lazy {
                group.addTask { (i, await spec.load()) }
            }
            for await (i, metas) in group {
                guard gen == generation, i < rows.count else { continue }
                fill(i, spec: specs[i], metas)
                if i == leader, chosen != nil || hero.isEmpty {
                    hero = Self.dedupe(metas).filter { $0.heroBackgroundURL != nil }.prefix(8).map { $0 }
                }
            }
        }
        await feed?.value
        guard gen == generation else { return }
        if tiled, needsHero, hero.isEmpty, let i = specs.firstIndex(where: { $0.lazy && Self.isCatalog($0.id) }), requested.insert(specs[i].id).inserted {
            let metas = await specs[i].load()
            guard gen == generation else { return }
            fill(i, spec: specs[i], metas)
        }
        if filter == .anime, hero.isEmpty { await loadAnimeHero(generation: gen) }
        guard gen == generation else { return }
        isLoading = false
        failed = nothingCame(filter)
        if hero.isEmpty {
            // First rail that can actually fill a hero (some addon catalogs carry no backdrops).
            let candidates = rows.map { $0.metas.filter { $0.heroBackgroundURL != nil } }
            hero = (candidates.first { $0.count >= 3 } ?? candidates.first { !$0.isEmpty } ?? []).prefix(8).map { $0 }
        }
    }

    private func fill(_ i: Int, spec: RowSpec, _ metas: [MetaItem]) {
        var list = Self.dedupe(Array(metas.dropFirst(spec.drop)))
        if let pool = spec.pool, spec.id != "anime-upcoming" {
            var seen = franchises[pool] ?? []
            let fresh = list.filter { seen.insert(AnimeText.franchiseKey($0.name)).inserted }
            // A shelf that is mostly repeats still shows its own list rather than disappearing.
            if fresh.count >= 8 { list = fresh; franchises[pool] = seen }
        }
        rows[i].metas = Array(list.prefix(spec.limit))
        rows[i].isLoaded = true
    }

    /// Home's rows that wait to be scrolled to don't count until they were asked for.
    private func nothingCame(_ filter: HomeFilter?) -> Bool {
        if isTiled {
            let wanted = rows.filter { requested.contains($0.id) || $0.isLoaded }
            return needsHero && hero.isEmpty && !wanted.isEmpty && wanted.allSatisfy { $0.isLoaded && $0.metas.isEmpty }
        }
        let waits = filter != nil && filter != .anime
        return rows.indices.allSatisfy { i in (waits && specs[i].lazy && !rows[i].isLoaded) || (rows[i].isLoaded && rows[i].metas.isEmpty) }
    }

    /// Loads a lazy row the first time its placeholder appears.
    func request(_ id: String) {
        guard let i = specs.firstIndex(where: { $0.id == id }), specs[i].lazy, requested.insert(id).inserted else { return }
        let spec = specs[i], gen = generation
        Task {
            let metas = await spec.load()
            guard gen == generation, i < rows.count else { return }
            fill(i, spec: spec, metas)
            if !isLoading { failed = nothingCame(nil) }
        }
    }

    /// MyAnimeList has posters only, so the hero's backdrops and logos come from each title's Kitsu record.
    private func loadAnimeHero(generation gen: Int) async {
        let picks = Array((rows.first { $0.id.hasPrefix("anime-") && !$0.metas.isEmpty }?.metas ?? []).prefix(8))
        var found: [Int: MetaItem] = [:]
        await withTaskGroup(of: (Int, MetaItem?).self) { group in
            for (i, meta) in picks.enumerated() {
                group.addTask { (i, await AddonStore.shared.meta(type: meta.type, id: meta.id)) }
            }
            for await (i, full) in group {
                guard let full, full.background != nil else { continue }
                var item = picks[i]
                item.background = full.background
                item.logo = full.logo
                item.imdbId = full.imdb
                found[i] = item
            }
        }
        guard gen == generation else { return }
        hero = picks.indices.compactMap { found[$0] }
    }

    var visibleRows: [HomeRow] {
        rows.compactMap { row in Self.isLive(row.id) ? Self.live(row) : !row.isLoaded || row.metas.count >= 3 ? row : nil }
    }

    /// Every row a page can have, without loading any, for arranging them. `everything` has the lists that aren't on the normal Home too.
    func outline(for filter: HomeFilter = .all, everything: Bool = false) -> [HomeRow] {
        specs(for: filter, everything: everything).map { HomeRow(id: $0.id, title: $0.title, style: $0.style) }
    }

    // MARK: The person's own: added sources, lists, the watchlist

    static let watchlistRow = "harbor-watchlist"
    /// Rows that come straight from a store on the phone, so a change shows at once.
    static func isLive(_ id: String) -> Bool { id.hasPrefix("source-") || id.hasPrefix(HomeRailsStore.listPrefix) || id == watchlistRow }
    /// An ordinary list of titles, not one of Harbor's own rows.
    static func isCatalog(_ id: String) -> Bool { !isLive(id) && !id.hasPrefix("svc-") && !id.hasPrefix("anime-") && !id.hasPrefix("trakt-") }

    private static func live(_ row: HomeRow) -> HomeRow? {
        var row = row
        row.isLoaded = true
        if let source = HomeRailsStore.shared.source(row.id) {
            row.title = source.title
            return row
        }
        if row.id == watchlistRow {
            row.metas = LibraryStore.shared.watchlist.prefix(24).map(\.meta)
        } else if let list = ListsStore.shared.lists.first(where: { HomeRailsStore.listPrefix + $0.id == row.id }) {
            row.title = list.name
            row.metas = list.items.prefix(24).map(\.meta)
        }
        return row.metas.isEmpty ? nil : row
    }

    private func ownRows(everything: Bool) -> [RowSpec] {
        let store = HomeRailsStore.shared
        var out = store.sources.map { RowSpec(id: $0.rowID, title: $0.title, lazy: true) { [] } }
        out += ListsStore.shared.lists.filter { everything || store.listRows.contains($0.id) }.map {
            RowSpec(id: HomeRailsStore.listPrefix + $0.id, title: $0.name, lazy: true) { [] }
        }
        if everything { out.append(RowSpec(id: Self.watchlistRow, title: "My Watchlist", lazy: true) { [] }) }
        return out
    }

    private static func dedupe(_ metas: [MetaItem]) -> [MetaItem] {
        var seen = Set<String>(), out: [MetaItem] = []
        for m in metas {
            let nameKey = m.name.lowercased().filter { $0.isLetter || $0.isNumber } + (m.year ?? "")
            guard !seen.contains(m.id), nameKey.isEmpty || !seen.contains(nameKey) else { continue }
            seen.insert(m.id)
            if !nameKey.isEmpty { seen.insert(nameKey) }
            out.append(m)
        }
        return out
    }

    // MARK: Row recipes

    private func cinemeta(_ type: String, _ id: String, _ title: String, catalog: String = "top", genre: String? = nil,
                          style: HomeRow.Style = .posters, limit: Int = 24, drop: Int = 0) -> RowSpec {
        let store = AddonStore.shared
        let c = store.cinemeta
        let def = c.manifest.catalogs.first { $0.type == type && $0.id == catalog } ?? CatalogDef(type: type, id: catalog)
        let route = CatalogRoute(ref: CatalogRef(addon: c, catalog: def), genre: genre, title: title)
        return RowSpec(id: id, title: title, style: style, route: style == .rank ? nil : route, limit: limit, drop: drop) {
            (try? await store.cinemetaCatalog(type: type, id: catalog, genre: genre)) ?? []
        }
    }

    private func tmdb(_ id: String, _ title: String, _ path: String, type: String? = nil, style: HomeRow.Style = .posters,
                      query: [String: String] = [:]) -> RowSpec {
        let source = TMDBSource(path: path, query: query, type: type)
        return RowSpec(id: id, title: title, style: style,
                       tmdbRoute: style == .rank ? nil : TMDBGridRoute(title: title, sources: [source]),
                       limit: style == .rank ? 10 : 20) { await HomeTMDB.list(source) }
    }

    /// "Popular on Netflix" style rails for the services the user picked. `kinds` narrows to movies or shows.
    private func streamingRows(kinds: [String] = ["tv", "movie"]) -> [RowSpec] {
        let store = HomeRailsStore.shared
        return store.activeServices.map { service in
            let sources = kinds.map { TMDBSource.provider(service, kind: $0, region: store.region) }
            let title = "Popular on \(service.name)"
            return RowSpec(id: "svc-\(service.id)-\(kinds.joined())", title: title,
                           tmdbRoute: TMDBGridRoute(title: title, sources: sources), limit: 24,
                           // Studio shows one service at a time.
                           lazy: Studio.on) {
                await HomeTMDB.merged(sources)
            }
        }
    }

    /// Anime shelves MyAnimeList has no filter for, shown when a TMDB key is set.
    private func tmdbAnimeRows() -> [RowSpec] {
        let tv = ["with_genres": "16", "with_origin_country": "JP", "sort_by": "popularity.desc"]
        func q(_ more: [String: String]) -> [String: String] { tv.merging(more) { $1 } }
        let tenYearsAgo = "\(Calendar(identifier: .gregorian).component(.year, from: Date()) - 10)-12-31"
        return [
            tmdb("a-tmdb-crunchyroll", "On Crunchyroll", "/discover/tv", type: "tv", query: q(["with_networks": "1112"])),
            tmdb("a-tmdb-netflix", "Netflix Anime", "/discover/tv", type: "tv", query: q(["with_networks": "213"])),
            tmdb("a-tmdb-manga", "Based on Manga", "/discover/tv", type: "tv", query: q(["with_keywords": "13141"])),
            tmdb("a-tmdb-long", "Long-Running Series", "/discover/tv", type: "tv",
                 query: q(["sort_by": "vote_count.desc", "with_runtime.lte": "30", "first_air_date.lte": tenYearsAgo, "with_status": "0"])),
        ]
    }

    private func animeRow(_ rail: AnimeRail, lazy: Bool) -> RowSpec {
        RowSpec(id: "anime-" + rail.id, title: rail.title, style: rail.ranked ? .rank : .posters,
                animeRoute: rail.ranked ? nil : AnimeGridRoute(rail: rail), limit: rail.ranked ? 10 : 30,
                pool: rail.ranked ? nil : rail.pool, lazy: lazy) {
            (try? await AnimeCatalog.load(rail)) ?? []
        }
    }

    /// Rows from a linked Trakt account.
    private func letterboxdRows() -> [RowSpec] {
        let store = LetterboxdStore.shared
        guard store.isConnected else { return [] }
        return LetterboxdStore.Shelf.allCases.filter { store.homeShelves.contains($0.rawValue) }.map { shelf in
            RowSpec(id: shelf.rawValue, title: shelf.homeTitle) { ((try? await store.films(shelf)) ?? []).prefix(30).map { $0 } }
        }
    }

    private func traktRows() -> [RowSpec] {
        guard TraktStore.shared.isConnected else { return [] }
        return [RowSpec(id: "trakt-watchlist", title: "Your Trakt Watchlist") { (try? await TraktStore.shared.watchlistItems()) ?? [] },
                RowSpec(id: "trakt-upcoming", title: "Up Next on Trakt") { await TraktStore.shared.upcoming(from: Date(), days: 14).map(\.meta) }]
    }

    private func addonRows(types: [String]?, excludingCinemeta: Bool = true, limit: Int = 18) -> [RowSpec] {
        let store = AddonStore.shared
        return store.browsableCatalogs()
            .filter { ref in
                if excludingCinemeta, ref.addon.manifest.id == "com.linvo.cinemeta" { return false }
                if let types {
                    if types == ["anime"], ref.catalog.id.lowercased().contains("kitsu") { return true }
                    return types.contains(ref.catalog.type)
                }
                return !["tv", "channel", "events", "other"].contains(ref.catalog.type)
            }
            .prefix(limit)
            .map { ref in
                RowSpec(id: "addon-" + ref.id, title: ref.title, route: CatalogRoute(ref: ref)) {
                    (try? await store.catalog(ref)) ?? []
                }
            }
    }

    /// Studio's Home in its own order and shapes. The classic look keeps the list as it is.
    private func mixed(_ specs: [RowSpec]) -> [RowSpec] {
        guard Studio.on else { return specs }
        var specs = specs
        for i in specs.indices where Self.led.contains(specs[i].id) { specs[i].style = .led }
        return specs
    }
    private static let led: Set<String> = ["tmdb-popular-movies", "tmdb-popular-tv", "cm-popular-movies", "cm-popular-series", "m-popular", "s-popular"]

    private func animeHomeRows() -> [RowSpec] {
        guard !ParentalStore.shared.hidesAnime else { return [] }
        let kinds: [(String, String, HomeRow.Style)] = [("anime-new", "New anime episodes", .episodes), ("anime-popular", "Popular anime", .posters),
                                                        ("anime-upcoming", "Upcoming anime", .days)]
        return kinds.map { id, title, style in RowSpec(id: id, title: title, style: style, lazy: true) { await HomeAnime.shared.metas(id) } }
    }

    /// Streaming, anime, the Top 10 and what is popular first; then the rest as it was.
    private func studioHome(_ specs: [RowSpec]) -> [RowSpec] {
        let first = ["tmdb-trending", "cm-top-movies", "tmdb-popular-movies", "tmdb-popular-tv", "cm-popular-movies", "cm-popular-series"]
        return specs.filter { $0.id.hasPrefix("svc-") } + animeHomeRows() + first.compactMap { id in specs.first { $0.id == id } }
            + specs.filter { !$0.id.hasPrefix("svc-") && !first.contains($0.id) }
    }

    private func specs(for filter: HomeFilter, everything: Bool = false) -> [RowSpec] { mixed(rowSpecs(for: filter, everything: everything)) }

    private func rowSpecs(for filter: HomeFilter, everything: Bool) -> [RowSpec] {
        let hasTMDB = AppSettings.shared.hasTMDB
        switch filter {
        case .all:
            // Classic mode: every addon catalog as its own row, in addon order, and nothing else.
            if HomeRailsStore.shared.classicHome {
                let classic = addonRows(types: nil, excludingCinemeta: false, limit: 60)
                if !classic.isEmpty { return classic }
            }
            var out: [RowSpec] = []
            if hasTMDB {
                out += [tmdb("tmdb-trending", "Top 10 Today", "/trending/all/day", style: .rank),
                        tmdb("tmdb-trending-movies", "Trending Movies", "/trending/movie/week", type: "movie"),
                        tmdb("tmdb-now-playing", "In Theaters", "/movie/now_playing", type: "movie"),
                        tmdb("tmdb-trending-tv", "Trending Shows", "/trending/tv/week", type: "tv"),
                        tmdb("tmdb-on-the-air", "On the Air", "/tv/on_the_air", type: "tv")]
                out += streamingRows()
                out += traktRows()
                out += letterboxdRows()
                out += addonRows(types: nil)
                out += [tmdb("tmdb-popular-movies", "Popular Movies", "/movie/popular", type: "movie"),
                        tmdb("tmdb-popular-tv", "Popular Shows", "/tv/popular", type: "tv"),
                        tmdb("tmdb-top-movies", "Top Rated Movies", "/movie/top_rated", type: "movie"),
                        tmdb("tmdb-top-tv", "Top Rated Shows", "/tv/top_rated", type: "tv")]
            } else {
                out += [cinemeta("movie", "cm-top-movies", "Top 10 Today", style: .rank, limit: 10),
                        cinemeta("movie", "cm-popular-movies", "Popular Movies", limit: 30, drop: 10),
                        cinemeta("series", "cm-popular-series", "Popular Shows", limit: 30)]
                out += letterboxdRows()
                out += addonRows(types: nil)
                out += [cinemeta("movie", "cm-featured-movies", "Critically Acclaimed", catalog: "imdbRating"),
                        cinemeta("movie", "cm-action", "Action", genre: "Action"),
                        cinemeta("series", "cm-s-drama", "Drama Series", genre: "Drama"),
                        cinemeta("movie", "cm-comedy", "Comedy", genre: "Comedy"),
                        cinemeta("movie", "cm-scifi", "Sci-Fi", genre: "Sci-Fi"),
                        cinemeta("series", "cm-s-crime", "Crime Series", genre: "Crime"),
                        cinemeta("movie", "cm-thriller", "Thrillers", genre: "Thriller"),
                        cinemeta("movie", "cm-animation", "Animation", genre: "Animation"),
                        cinemeta("movie", "cm-horror", "Horror", genre: "Horror"),
                        cinemeta("series", "cm-s-comedy", "Comedy Series", genre: "Comedy"),
                        cinemeta("movie", "cm-documentary", "Documentaries", genre: "Documentary")]
            }
            if Studio.on { out = studioHome(out) }
            out.insert(contentsOf: ownRows(everything: everything), at: out.lastIndex { $0.id.hasPrefix("svc-") }.map { $0 + 1 } ?? 0)
            return out
        case .movies:
            var out: [RowSpec] = []
            if hasTMDB {
                // The first rail feeds the room's hero.
                out += [tmdb("m-top", "Top 10 Movies Today", "/trending/movie/day", type: "movie", style: .rank),
                        tmdb("m-trending", "Trending This Week", "/trending/movie/week", type: "movie"),
                        tmdb("m-now", "In Theaters", "/movie/now_playing", type: "movie"),
                        tmdb("m-upcoming", "Coming Soon", "/movie/upcoming", type: "movie")]
                out += addonRows(types: ["movie"])
                out += [tmdb("m-top-rated", "Top Rated", "/movie/top_rated", type: "movie"),
                        tmdb("m-popular", "Popular", "/movie/popular", type: "movie")]
                out += streamingRows(kinds: ["movie"])
            } else {
                out += [cinemeta("movie", "m-top", "Top 10 Movies", style: .rank, limit: 10),
                        cinemeta("movie", "m-popular", "Popular", limit: 30, drop: 10)]
                out += addonRows(types: ["movie"])
                out.append(cinemeta("movie", "m-featured", "Critically Acclaimed", catalog: "imdbRating"))
            }
            out += ["Action", "Comedy", "Drama", "Sci-Fi", "Thriller", "Horror", "Romance", "Adventure", "Animation",
                    "Fantasy", "Mystery", "Crime", "Family", "Documentary", "War", "Western"].map {
                cinemeta("movie", "m-g-\($0)", $0, genre: $0)
            }
            return out
        case .series:
            var out: [RowSpec] = []
            if hasTMDB {
                out += [tmdb("s-top", "Top 10 Shows Today", "/trending/tv/day", type: "tv", style: .rank),
                        tmdb("s-trending", "Trending This Week", "/trending/tv/week", type: "tv"),
                        tmdb("s-on-air", "On the Air", "/tv/on_the_air", type: "tv"),
                        tmdb("s-air", "Airing Today", "/tv/airing_today", type: "tv")]
                out += addonRows(types: ["series"])
                out += [tmdb("s-top-rated", "Top Rated", "/tv/top_rated", type: "tv"),
                        tmdb("s-popular", "Popular", "/tv/popular", type: "tv")]
                out += streamingRows(kinds: ["tv"])
            } else {
                out += [cinemeta("series", "s-top", "Top 10 Shows", style: .rank, limit: 10),
                        cinemeta("series", "s-popular", "Popular", limit: 30, drop: 10)]
                out += addonRows(types: ["series"])
                out.append(cinemeta("series", "s-featured", "Critically Acclaimed", catalog: "imdbRating"))
            }
            out += ["Drama", "Comedy", "Crime", "Sci-Fi", "Action", "Mystery", "Fantasy", "Thriller", "Animation",
                    "Documentary", "Reality-TV", "Family", "Romance", "Horror"].map {
                cinemeta("series", "s-g-\($0)", $0, genre: $0)
            }
            return out
        case .anime:
            // Any anime catalog addon first, then MyAnimeList and AniList, which need no key or addon.
            var out = addonRows(types: ["anime"], excludingCinemeta: false, limit: 30)
            if AnimePicks.isAvailable { out.append(RowSpec(id: "anime-picks", title: "Top Picks for You", limit: 30) { await AnimePicks.load() }) }
            // The first few load with the room; the rest as they scroll into view, to respect the mirrors' rate limits.
            out += AnimeRail.all.enumerated().map { animeRow($1, lazy: $0 >= 3) }
            out.insert(RowSpec(id: "anime-awards", title: "Award Winners", limit: 40, lazy: true) {
                await AwardsStore.shared.ensureLoaded()
                return AwardsStore.shared.recentAnimeWinners()
            }, at: min(out.count, 6))
            if hasTMDB { out += tmdbAnimeRows() }
            return out
        }
    }
}

extension MetaItem {
    /// Backdrop for hero use; IMDb ids fall back to Metahub artwork.
    var heroBackgroundURL: URL? {
        if let b = background, let u = URL(string: b) { return u }
        if let imdb { return URL(string: "https://images.metahub.space/background/medium/\(imdb)/img") }
        return nil
    }
    var heroLogoURL: URL? {
        if let l = logo, let u = URL(string: l) { return u }
        if let imdb { return URL(string: "https://images.metahub.space/logo/medium/\(imdb)/img") }
        return nil
    }
}
