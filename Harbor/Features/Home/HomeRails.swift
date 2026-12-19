import SwiftUI
import Observation

// Home board options (streaming-service rails, classic mode) and the small TMDB fetch that feeds them.

/// A streaming service that can have its own rail on Home (TMDB watch-provider ids).
struct StreamingService: Identifiable, Hashable {
    var id: String
    var name: String
    var providerId: Int
    /// Every id TMDB uses for the service, when there is more than one.
    var otherIds: [Int] = []
    /// Brand colour.
    var tint: String = "#5b6270"
    var providerIds: [Int] { [providerId] + otherIds }

    static let all: [StreamingService] = [
        .init(id: "netflix", name: "Netflix", providerId: 8, tint: "#e50914"),
        .init(id: "disney", name: "Disney+", providerId: 337, tint: "#0e47a1"),
        .init(id: "hulu", name: "Hulu", providerId: 15, tint: "#1ce783"),
        .init(id: "prime", name: "Prime Video", providerId: 9, otherIds: [119], tint: "#00a8e1"),
        .init(id: "appletv", name: "Apple TV+", providerId: 350, tint: "#8e9299"),
        .init(id: "max", name: "Max", providerId: 1899, otherIds: [384], tint: "#9b6cff"),
        .init(id: "paramount", name: "Paramount+", providerId: 531, otherIds: [582, 1715, 1854], tint: "#0064ff"),
        .init(id: "peacock", name: "Peacock", providerId: 386, otherIds: [387], tint: "#ff7112"),
        .init(id: "crunchyroll", name: "Crunchyroll", providerId: 283, tint: "#f47521"),
        .init(id: "amcplus", name: "AMC+", providerId: 526, tint: "#0a9bd8"),
        .init(id: "starz", name: "STARZ", providerId: 43, tint: "#3b4754"),
        .init(id: "shudder", name: "Shudder", providerId: 99, tint: "#e4181c"),
        .init(id: "tubi", name: "Tubi", providerId: 73, tint: "#7c3aed"),
        .init(id: "plutotv", name: "Pluto TV", providerId: 300, tint: "#2b2d7c"),
        .init(id: "roku", name: "The Roku Channel", providerId: 207, tint: "#662d91"),
        .init(id: "fubo", name: "Fubo", providerId: 257, tint: "#fa4616"),
        .init(id: "mgmplus", name: "MGM+", providerId: 34, otherIds: [583, 636], tint: "#c6a15b"),
        .init(id: "philo", name: "Philo", providerId: 2383, tint: "#e5177e"),
        .init(id: "britbox", name: "BritBox", providerId: 151, tint: "#163bd6"),
        .init(id: "acorntv", name: "Acorn TV", providerId: 87, tint: "#6e9f4b"),
        .init(id: "mubi", name: "MUBI", providerId: 11, tint: "#2563c9"),
        .init(id: "curiositystream", name: "CuriosityStream", providerId: 190, tint: "#0089cf"),
        .init(id: "kanopy", name: "Kanopy", providerId: 191, tint: "#e4552a"),
        .init(id: "hoopla", name: "Hoopla", providerId: 212, tint: "#0077c8"),
        .init(id: "pbs", name: "PBS", providerId: 209, tint: "#2638c4"),
        .init(id: "cw", name: "The CW", providerId: 83, tint: "#2ba84a"),
        .init(id: "hidive", name: "HIDIVE", providerId: 430, tint: "#00aeef"),
    ]
    /// The ones that have a row on Home until someone chooses.
    static let usual = ["netflix", "disney", "hulu", "prime", "appletv", "max", "paramount", "peacock"]
}

/// What the Home board shows. Persisted in UserDefaults under `homeRails.*`.
@MainActor
@Observable
final class HomeRailsStore {
    private(set) static var shared = HomeRailsStore()
    static func useActiveProfile() { shared = HomeRailsStore() }
    @ObservationIgnored private let space = ProfileSpace.current
    @ObservationIgnored private let d = ProfileSpace.current.defaults

    /// Desktop's "Classic Stremio home mode": one row per installed addon catalog, nothing else.
    var classicHome: Bool { didSet { d.set(classicHome, forKey: "homeRails.classic") } }
    var showStreamingRails: Bool { didSet { d.set(showStreamingRails, forKey: "homeRails.streaming") } }
    /// Ids of the services that get a rail.
    var enabledServices: Set<String> { didSet { d.set(Array(enabledServices).sorted(), forKey: "homeRails.services") } }
    /// ISO 3166-1 region used for watch-provider availability.
    var region: String { didSet { d.set(region, forKey: "homeRails.region") } }

    /// How someone arranged Home. Rows the order doesn't name keep their usual place after the ones it does.
    struct Layout: Codable, Equatable {
        var order: [String] = []
        var hidden: [String] = []
        var names: [String: String] = [:]
        /// Rows shown as a numbered Top 10.
        var ranked: [String] = []
        /// Rows that come as a Top 10 and were turned back into plain ones.
        var plain: [String] = []
    }
    var layout: Layout { didSet { if let data = try? JSONEncoder().encode(layout) { d.set(data, forKey: "homeRails.layout") } } }
    /// MyAnimeList genre ids the anime picks lean towards.
    var animeGenres: [Int] { didSet { d.set(animeGenres, forKey: "homeRails.animeGenres") } }

    /// Harbor's own rows, under the names every Harbor gives them. Whether they show and where they stand is part of `layout`, so a
    /// change on the Mac or the TV does it here too. Until someone moves one, it stands above the catalog rows.
    enum OwnRow: String, CaseIterable {
        case christmas = "christmas-picks", reading = "home-manga", newEpisodes = "new-episodes", comingUp = "coming-up", teams = "home-sports", trakt = "trakt-recommended"

        @MainActor var usualTitle: String {
            switch self {
            case .christmas: "Christmas picks"
            case .reading: Studio.on ? "Continue reading" : "Continue Reading"
            case .newEpisodes: Studio.on ? "New releases" : "New Episodes"
            case .comingUp: "Coming up"
            case .teams: "Your teams"
            case .trakt: "Recommended by Trakt"
            }
        }
        /// Whether it could have anything to show here and now.
        @MainActor var isPossible: Bool {
            switch self {
            case .christmas: FestiveStore.shared.isSeason
            case .reading: !ParentalStore.shared.hidesAnime
            case .newEpisodes: true
            case .comingUp: Studio.on
            case .teams: !SportsFavoritesStore.shared.teams.isEmpty
            case .trakt: !TraktStore.shared.recommendations.isEmpty
            }
        }
        /// The classic look has Christmas after what is being read and watched.
        @MainActor static var usualOrder: [OwnRow] {
            (Studio.on ? [.christmas, .reading, .newEpisodes, .comingUp, .teams, .trakt] : [.reading, .newEpisodes, .christmas, .teams, .trakt]).filter(\.isPossible)
        }
    }
    func isOn(_ row: OwnRow) -> Bool {
        switch row {
        case .christmas: showChristmas
        case .newEpisodes: newEpisodesOn
        default: shows(row)
        }
    }
    func turn(_ row: OwnRow, _ on: Bool) {
        switch row {
        case .christmas: showChristmas = on
        case .newEpisodes: newEpisodesOn = on
        default: show(row, on)
        }
    }
    /// The big pictures at the top. Its switch is kept with the rows', under the name every device gives it.
    private static let banner = "hero"
    var showBanner: Bool {
        get { !layout.hidden.contains(Self.banner) }
        set { if newValue { layout.hidden.removeAll { $0 == Self.banner } } else if showBanner { layout.hidden.append(Self.banner) } }
    }
    /// The phone's own switch and this person's row in one: both have to be on.
    var showChristmas: Bool {
        get { FestiveStore.shared.home && shows(.christmas) }
        set { if newValue { FestiveStore.shared.home = true }; show(.christmas, newValue) }
    }

    /// Home under the banner and Continue watching.
    enum Slot: Identifiable {
        case own(OwnRow), row(HomeRow)
        var id: String {
            switch self {
            case .own(let row): row.rawValue
            case .row(let row): row.id
            }
        }
    }
    /// Harbor's own rows and `rows`, the way the person arranged them; hidden ones only when asked for.
    func slots(_ rows: [HomeRow], includingHidden: Bool = false) -> [Slot] {
        let place = Dictionary(layout.order.enumerated().map { ($1, $0) }) { a, _ in a }
        var list = arranged(rows, includingHidden: includingHidden).map(Slot.row)
        let own = OwnRow.usualOrder.filter { includingHidden || isOn($0) }
        for row in own.filter({ place[$0.rawValue] != nil }).sorted(by: { place[$0.rawValue]! < place[$1.rawValue]! }) {
            let before = list.lastIndex { place[$0.id].map { $0 < place[row.rawValue]! } ?? false }
            list.insert(.own(row), at: before.map { $0 + 1 } ?? 0)
        }
        // Studio opens with its Streaming row.
        let start = Studio.on ? list.firstIndex { !$0.id.hasPrefix("svc-") } ?? list.count : 0
        list.insert(contentsOf: own.filter { place[$0.rawValue] == nil }.map(Slot.own), at: start)
        return list
    }

    func shows(_ row: OwnRow) -> Bool { !layout.hidden.contains(row.rawValue) }
    func show(_ row: OwnRow, _ on: Bool) {
        guard on != shows(row) else { return }
        if on { layout.hidden.removeAll { $0 == row.rawValue } } else { layout.hidden.append(row.rawValue) }
    }
    /// The name someone gave it, on this device or another.
    func title(_ row: OwnRow) -> String { layout.names[row.rawValue] ?? row.usualTitle }

    var showContinueReading: Bool { get { shows(.reading) } set { show(.reading, newValue) } }
    /// Fresh episodes of shows being watched. Off until someone turns it on.
    var showNewEpisodes: Bool { didSet { d.set(showNewEpisodes, forKey: "homeRails.newEpisodes") } }
    /// What Home does with it: Studio shows the episodes until someone turns them off.
    var newEpisodesOn: Bool {
        get { shows(.newEpisodes) && (Studio.on || showNewEpisodes) }
        set { show(.newEpisodes, newValue); showNewEpisodes = newValue }
    }
    /// Only Studio has this row.
    var comingUpOn: Bool { get { Studio.on && shows(.comingUp) } set { show(.comingUp, newValue) } }

    /// `rows` the way the person arranged them; hidden ones only when asked for.
    func arranged(_ rows: [HomeRow], includingHidden: Bool = false) -> [HomeRow] {
        let layout = layout
        let place = Dictionary(layout.order.enumerated().map { ($1, $0) }) { a, _ in a }
        var list = rows
        // Rows that came with Studio's Home stand where they usually do until someone moves them, not under everything else.
        if !layout.order.isEmpty {
            let fresh = rows.filter { HomeAnime.rows.contains($0.id) && place[$0.id] == nil }
            if !fresh.isEmpty {
                let known = arrange(rows.filter { row in !fresh.contains { $0.id == row.id } }, place)
                let at = known.lastIndex { $0.id.hasPrefix("svc-") }.map { $0 + 1 } ?? 0
                list = known; list.insert(contentsOf: fresh, at: at)
            } else { list = arrange(rows, place) }
        }
        return list
            .filter { includingHidden || !layout.hidden.contains($0.id) }
            .map { row in
                var row = row
                if let name = layout.names[row.id] { row.title = name }
                if layout.ranked.contains(row.id) { row.style = .rank }
                if layout.plain.contains(row.id) { row.style = .posters }
                return row
            }
    }
    private func arrange(_ rows: [HomeRow], _ place: [String: Int]) -> [HomeRow] {
        rows.enumerated().sorted { a, b in (place[a.element.id] ?? Int.max, a.offset) < (place[b.element.id] ?? Int.max, b.offset) }.map(\.element)
    }

    // MARK: The banner, sources and tiles. `parity/shared/KEYS.md` says how they travel.

    /// What fills the banner until a row is chosen for it.
    enum Feed: String, CaseIterable, Identifiable {
        case trending, trakt, simkl, classic
        var id: String { rawValue }
        var title: String {
            switch self {
            case .trending: "Trending"
            case .trakt: "Trakt"
            case .simkl: "Simkl"
            case .classic: "Classic"
            }
        }
    }
    var feed: Feed { didSet { d.set(feed.rawValue, forKey: "homeRails.feed") } }
    /// The row that fills the banner, under its shared name. It goes before the feed.
    var bannerRow: String? { didSet { d.set(bannerRow, forKey: "homeRails.banner") } }
    /// Rows someone added from a link or a file.
    var sources: [HomeSource] { didSet { d.set(LinkValue.array(sources.map(\.value)).data, forKey: "homeRails.sources") } }
    /// Ids of the person's own lists that are rows on the normal Home.
    var listRows: [String] { didSet { d.set(listRows, forKey: "homeRails.listRows") } }
    /// A Home of one's own. The tiles stay when the normal Home is in use.
    var tiles: [HomeTile] { didSet { d.set(HomeTiles.data(tiles), forKey: "homeRails.tiles") } }
    var tilesOn: Bool { didSet { d.set(tilesOn, forKey: "homeRails.tilesOn") } }
    /// A kid's Home and the classic one stay as they are.
    var canUseTiles: Bool { !classicHome && !ProfileStore.shared.active.isKid }
    var usesTiles: Bool { tilesOn && canUseTiles }

    static let listPrefix = "list-"
    func source(_ row: String) -> HomeSource? { sources.first { $0.rowID == row } }
    /// New sources join the others, and one that was added before is brought up to date.
    func add(_ new: [HomeSource]) {
        var next = sources
        for source in new {
            if let at = next.firstIndex(where: { $0.id == source.id }) { next[at] = source } else { next.append(source) }
        }
        sources = next
    }
    /// Every name a row has, here and on the other devices.
    static func names() -> CloudLayout.Names {
        CloudLayout.phone(AddonStore.shared.addons.map { addon in
            CloudLayout.Addon(url: addon.transportUrl, manifest: addon.manifest.id, catalogs: addon.manifest.catalogs.map { ($0.type, $0.id) })
        })
    }

    static let regions = ["US", "CA", "GB", "IE", "AU", "NZ", "DE", "FR", "ES", "IT", "NL", "SE", "NO", "DK", "FI",
                          "PL", "PT", "BR", "MX", "AR", "IN", "JP", "KR", "PH", "SG", "ZA"]

    private init() {
        let d = ProfileSpace.current.defaults
        classicHome = d.bool(forKey: "homeRails.classic")
        showStreamingRails = d.object(forKey: "homeRails.streaming") as? Bool ?? true
        enabledServices = Set(d.stringArray(forKey: "homeRails.services") ?? StreamingService.usual)
        let local = Locale.current.region?.identifier ?? "US"
        region = d.string(forKey: "homeRails.region") ?? (Self.regions.contains(local) ? local : "US")
        var layout = d.data(forKey: "homeRails.layout").flatMap { try? JSONDecoder().decode(Layout.self, from: $0) } ?? Layout()
        // These switches were this iPhone's own. What someone switched off stays off, now for every device.
        if !d.bool(forKey: "homeRails.ownRowsMoved") {
            var off: [OwnRow] = []
            if d.object(forKey: "homeRails.reading") as? Bool == false { off.append(.reading) }
            if d.object(forKey: "homeRails.newEpisodes") as? Bool == false { off += [.newEpisodes, .comingUp] }
            layout.hidden += off.map(\.rawValue).filter { !layout.hidden.contains($0) }
            if !off.isEmpty, let data = try? JSONEncoder().encode(layout) { d.set(data, forKey: "homeRails.layout") }
            d.set(true, forKey: "homeRails.ownRowsMoved")
        }
        // The banner's switch had a name only this iPhone knew.
        if layout.hidden.contains("home-banner") {
            layout.hidden.removeAll { $0 == "home-banner" || $0 == Self.banner }
            layout.hidden.append(Self.banner)
            if let data = try? JSONEncoder().encode(layout) { d.set(data, forKey: "homeRails.layout") }
        }
        self.layout = layout
        feed = d.string(forKey: "homeRails.feed").flatMap(Feed.init) ?? .trending
        bannerRow = d.string(forKey: "homeRails.banner")
        sources = HomeSource.read(d.data(forKey: "homeRails.sources").flatMap { LinkValue(data: $0) })
        // Lists another device shows may have come here before this app knew what they were.
        listRows = d.stringArray(forKey: "homeRails.listRows")
            ?? (d.data(forKey: "homeRails.sharedCarry").flatMap { try? JSONDecoder().decode(CloudLayout.Carry.self, from: $0) }?.shown ?? [])
                .filter { $0.hasPrefix(Self.listPrefix) }.map { String($0.dropFirst(Self.listPrefix.count)) }
        tiles = HomeTiles.read(d.data(forKey: "homeRails.tiles"))
        tilesOn = d.bool(forKey: "homeRails.tilesOn")
        animeGenres = d.array(forKey: "homeRails.animeGenres") as? [Int] ?? []
        showNewEpisodes = d.bool(forKey: "homeRails.newEpisodes")
    }

    var activeServices: [StreamingService] {
        showStreamingRails ? StreamingService.all.filter { enabledServices.contains($0.id) } : []
    }

    func isEnabled(_ service: StreamingService) -> Bool { enabledServices.contains(service.id) }
    func setEnabled(_ on: Bool, _ service: StreamingService) {
        if on { enabledServices.insert(service.id) } else { enabledServices.remove(service.id) }
    }

    /// Changes whenever something that shapes the board changes.
    var signature: String {
        let own = "\(feed.rawValue)|\(bannerRow ?? "")|\(showBanner)|\(sources.map(\.id).joined(separator: ","))|\(listRows.joined(separator: ","))"
        let built = usesTiles ? "tiles\(tiles.contains { $0.kind == .banner && ($0.source == HomeTiles.mix || $0.source == HomeTiles.picks) })\(ListsStore.shared.lists.map(\.id).joined(separator: ","))" : ""
        return "\(classicHome ? "classic" : "std")|\(activeServices.map(\.id).joined(separator: ","))|\(region)|\(own)|\(built)"
    }
}

// MARK: - TMDB fetch

/// One TMDB list request: a path plus query, and the media type to assume when results don't carry one.
struct TMDBSource: Hashable {
    var path: String
    var query: [String: String] = [:]
    /// "movie" or "tv"; nil for mixed lists such as /trending/all.
    var type: String? = nil
    /// Always request this page, whatever page the caller asks for (random picks).
    var pinnedPage: Int? = nil

    func paged(_ page: Int) -> TMDBSource {
        var s = self
        s.pinnedPage = page
        return s
    }

    static func provider(_ service: StreamingService, kind: String, region: String) -> TMDBSource {
        TMDBSource(path: "/discover/\(kind)",
                   query: ["with_watch_providers": service.providerIds.map(String.init).joined(separator: "|"), "watch_region": region,
                           "sort_by": "popularity.desc"],
                   type: kind)
    }
}

/// Pushes a paged poster grid for one or more TMDB lists ("See all" on TMDB-backed rails).
struct TMDBGridRoute: Hashable {
    var title: String
    var sources: [TMDBSource]
}

/// Minimal TMDB v3 list client for Home rails. Results become the same `tmdb:<id>` metas that
/// `TMDB.list` produces, so the detail page resolves them to IMDb ids the usual way.
enum HomeTMDB {
    @MainActor static var key: String { AppSettings.shared.tmdbKey.trimmingCharacters(in: .whitespacesAndNewlines) }

    @MainActor
    static func list(_ source: TMDBSource, page: Int = 1) async -> [MetaItem] {
        let key = key
        guard !key.isEmpty else { return [] }
        let hideAdult = AppSettings.shared.hideAdult
        var comps = URLComponents(string: "https://api.themoviedb.org/3" + source.path)!
        var items = source.query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        items.append(URLQueryItem(name: "page", value: String(source.pinnedPage ?? page)))
        if let language = MetadataStore.shared.listLanguage, source.query["language"] == nil { items.append(URLQueryItem(name: "language", value: language)) }
        if hideAdult { items.append(URLQueryItem(name: "include_adult", value: "false")) }
        var headers = ["Accept": "application/json"]
        if key.count > 40 { headers["Authorization"] = "Bearer \(key)" } else { items.append(URLQueryItem(name: "api_key", value: key)) }
        comps.queryItems = items
        guard let url = comps.url, let data = try? await HTTP.data(url, headers: headers, timeout: 15),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]] else { return [] }
        return results.filter { !hideAdult || ($0["adult"] as? Bool) != true }.compactMap { item(from: $0, fallbackType: source.type) }
    }

    /// Several lists at once, interleaved so a mixed rail alternates between them.
    @MainActor
    static func merged(_ sources: [TMDBSource], page: Int = 1) async -> [MetaItem] {
        var lists = Array(repeating: [MetaItem](), count: sources.count)
        await withTaskGroup(of: (Int, [MetaItem]).self) { group in
            for (i, s) in sources.enumerated() { group.addTask { (i, await list(s, page: page)) } }
            for await (i, metas) in group { lists[i] = metas }
        }
        var out: [MetaItem] = [], seen = Set<String>()
        for row in 0..<(lists.map(\.count).max() ?? 0) {
            for l in lists where row < l.count && seen.insert(l[row].id).inserted { out.append(l[row]) }
        }
        return out
    }

    private static func item(from r: [String: Any], fallbackType: String?) -> MetaItem? {
        guard let id = r["id"] as? Int else { return nil }
        let media = (r["media_type"] as? String) ?? fallbackType ?? "movie"
        guard media == "movie" || media == "tv" else { return nil }
        let name = (r["title"] as? String) ?? (r["name"] as? String) ?? ""
        guard !name.isEmpty, let poster = r["poster_path"] as? String else { return nil }
        var m = MetaItem(id: "tmdb:\(id)", type: media == "tv" ? "series" : "movie", name: name,
                         poster: TMDB.image(poster, "w500"),
                         background: TMDB.image(r["backdrop_path"] as? String, "w1280"),
                         description: r["overview"] as? String)
        let date = (r["release_date"] as? String) ?? (r["first_air_date"] as? String)
        m.releaseInfo = date.map { String($0.prefix(4)) }?.nilIfEmpty
        m.released = date
        let vote = (r["vote_average"] as? Double) ?? (r["vote_average"] as? NSNumber)?.doubleValue ?? 0
        if vote > 0 { m.imdbRating = String(format: "%.1f", vote) }
        return m
    }
}

/// Endless grid behind a TMDB rail's "See all".
struct TMDBGridView: View {
    let route: TMDBGridRoute

    var body: some View {
        ScrollView {
            MetaGrid(reloadKey: route.title) { skip in
                // TMDB pages hold 20 results per list.
                let perPage = 20 * max(route.sources.count, 1)
                let page = skip / perPage + 1
                guard page <= 25 else { return [] }
                return await HomeTMDB.merged(route.sources, page: page)
            }
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .harborBackground()
        .navigationTitle(route.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Settings

/// Home options for the Settings form: classic mode and which streaming services get a rail.
struct HomeRailsSettingsSection: View {
    var body: some View {
        @Bindable var store = HomeRailsStore.shared
        let hasTMDB = AppSettings.shared.hasTMDB
        Section {
            NavigationLink { HomeCustomizeView() } label: {
                SettingLabel(title: "Customize Home", detail: "Move, hide and rename rows, add your own, or build Home from tiles.")
            }
            if !store.classicHome {
                NavigationLink { HomeBannerView() } label: {
                    LabeledContent("Banner shows", value: HomeBannerView.current)
                }
            }
            if !ParentalStore.shared.hidesAnime {
                NavigationLink { AnimeGenresView() } label: {
                    SettingLabel(title: "Favorite anime genres", detail: "Your picks on the Anime page lean towards these.")
                }
            }
            Toggle("Continue Reading", isOn: $store.showContinueReading)
            Toggle(Studio.on ? "New releases" : "New episodes", isOn: $store.newEpisodesOn)
            if Studio.on { Toggle("Coming up", isOn: $store.comingUpOn) }
            Toggle("Classic home", isOn: $store.classicHome)
        } header: {
            SettingsHeader("Home")
        } footer: {
            Text("Shows every catalog from your addons as its own row, in addon order, like Stremio's home. Pier's curated rails are hidden.")
        }
        .studioRows()
        Section {
            Toggle("Streaming service rails", isOn: $store.showStreamingRails)
            if store.showStreamingRails {
                ForEach(StreamingService.all) { service in
                    Toggle(service.name, isOn: Binding(get: { store.isEnabled(service) },
                                                       set: { store.setEnabled($0, service) }))
                }
                Picker("Region", selection: $store.region) {
                    ForEach(HomeRailsStore.regions, id: \.self) { code in
                        Text(Locale.current.localizedString(forRegionCode: code) ?? code).tag(code)
                    }
                }
            }
        } header: {
            SettingsHeader("Streaming services")
        } footer: {
            Text(hasTMDB
                 ? "Adds a \"Popular on…\" rail to Home for each service, using what is available in your region."
                 : "Needs a TMDB key. Add one under Metadata and these rails will appear on Home.")
        }
        .studioRows()
        .disabled(store.classicHome)
    }
}
