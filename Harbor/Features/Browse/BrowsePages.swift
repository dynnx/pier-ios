import SwiftUI

/// The pages Discover and a title's own page lead to.
enum BrowseRoute: Hashable {
    case forYou, moods, collections, franchises, lists, keys
    case brands(BrowseBrandKind)
    case brand(BrowseBrandKind, id: Int, name: String)
    case service(String)
    case list(String)
    case year(Int, kind: String)
    case keyword(id: Int, name: String, kind: String)

    @MainActor @ViewBuilder var destination: some View {
        switch self {
        case .forYou: DiscoverForYou()
        case .moods: BrowseMoodsView()
        case .collections: BrowseCollectionsView()
        case .franchises: BrowseFranchisesView()
        case .lists: BrowseListsView()
        case .keys: Form { SettingsMetadataSection(settings: .shared); MetadataKeysSection() }.formStyle(.grouped).harborList().navigationTitle("Metadata").navigationBarTitleDisplayMode(.inline)
        case .brands(let kind): BrowseBrandsView(kind: kind)
        case .service(let id): BrowseServiceView(service: StreamingService.all.first { $0.id == id } ?? StreamingService.all[0])
        case .list(let id): BrowseCuratedListView(listID: id)
        case .brand, .year, .keyword: BrowseFilterView(route: self)
        }
    }

    #if DEBUG
    init?(debug parts: [String]) {
        switch parts.first {
        case "foryou": self = .forYou
        case "keys": self = .keys
        case "moods": self = .moods
        case "collections": self = .collections
        case "franchises": self = .franchises
        case "lists": self = .lists
        case "studios": self = .brands(.studio)
        case "networks": self = .brands(.network)
        case "service" where parts.count > 1: self = .service(parts[1])
        case "list" where parts.count > 1: self = .list(parts[1])
        case "studio" where parts.count > 1: self = .brand(.studio, id: Int(parts[1]) ?? 41077, name: "Studio")
        default: return nil
        }
    }
    #endif
}

private struct BrowsePage<Content: View>: View {
    let title: String
    var needsKey = false
    /// Studio's grey number beside the title, and the line under it.
    var count: Int? = nil
    var caption: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Spacing.section) {
                StudioPageHeader(title: title, count: count, caption: caption)
                if needsKey, !AppSettings.shared.hasTMDB {
                    StudioEmpty(title: "This page needs a TMDB key", message: "It's free, and it opens studios, services and collections.").padding(.top, 60)
                    BrowseKeyNotice(title: "Add a TMDB key", message: "Opens the metadata settings.")
                } else {
                    content
                }
            }
            .padding(.top, 4).padding(.bottom, 32)
        }
        .studioBarTitle(title)
        .harborBackground()
    }

    private var classic: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Spacing.section) {
                if needsKey, !AppSettings.shared.hasTMDB {
                    EmptyStateView(symbol: "key.horizontal", title: "This page needs a TMDB key", message: "It's free, and it opens studios, services and collections.")
                    BrowseKeyNotice(title: "Add a TMDB key", message: "Opens the metadata settings.")
                } else {
                    content
                }
            }
            .padding(.top, 10).padding(.bottom, 32)
        }
        .harborBackground()
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    }
}

/// Tiles loading, in the columns they will have.
private struct StudioTileSkeleton: View {
    var minimum: CGFloat = 150
    var aspect: CGFloat = 16 / 9

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: 12, alignment: .top)], spacing: 20) {
            ForEach(0..<10, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 8) {
                    Skeleton(radius: 10).aspectRatio(aspect, contentMode: .fit)
                    Skeleton(radius: 4).frame(width: 90, height: 12)
                }
            }
        }
        .padding(.horizontal, Spacing.page)
        .accessibilityElement(children: .ignore).accessibilityLabel("Loading")
    }
}

// MARK: - Moods

private struct BrowseMoodsView: View {
    @State private var model = BrowseRailsModel()

    var body: some View {
        BrowsePage(title: "Moods", needsKey: true, caption: "Rows for how you feel tonight") { BrowseRailsList(model: model) }
            .task {
                let now = BrowseMoods.pick().map { BrowseRail.discover($0.id, $0.title, $0.parameters) }
                let shown = Set(now.map(\.id))
                model.show(now + BrowseMoods.everyMood.filter { !shown.contains($0.id) })
            }
    }
}

// MARK: - A streaming service

private struct BrowseServiceView: View {
    let service: StreamingService
    @State private var model = BrowseRailsModel()

    private struct Category { var name: String; var movies: [Int]?; var shows: [Int]? }
    /// nil leaves that kind out; an empty list means every genre.
    private static let categories = [
        Category(name: "Popular", movies: [], shows: []), Category(name: "Films", movies: [], shows: nil), Category(name: "Shows", movies: nil, shows: []),
        Category(name: "Documentaries", movies: [99], shows: [99]), Category(name: "Animation", movies: [16], shows: [16]),
        Category(name: "Kids and Family", movies: [10751], shows: [10751]), Category(name: "Reality", movies: nil, shows: [10764]),
        Category(name: "Action", movies: [28], shows: [10759]), Category(name: "Comedy", movies: [35], shows: [35]),
        Category(name: "Drama", movies: [18], shows: [18]), Category(name: "Horror", movies: [27], shows: [9648]),
        Category(name: "Sci-Fi and Fantasy", movies: [878], shows: [10765]), Category(name: "Thriller", movies: [53], shows: nil),
        Category(name: "Romance", movies: [10749], shows: nil),
    ]

    var body: some View {
        let region = HomeRailsStore.shared.region
        let place = "What's streaming in \(Locale.current.localizedString(forRegionCode: region) ?? region)"
        BrowsePage(title: service.name, needsKey: true, caption: place) {
            if !Studio.on {
                Text(place)
                    .font(.subheadline).foregroundStyle(Color.inkMuted).padding(.horizontal, Spacing.page)
            }
            BrowseRailsList(model: model)
        }
        .task(id: region) {
            func source(_ kind: String, _ genres: [Int]) -> TMDBSource {
                var query = ["with_watch_providers": service.providerIds.map(String.init).joined(separator: "|"), "watch_region": region,
                             "with_watch_monetization_types": "flatrate|free|ads", "sort_by": "popularity.desc"]
                if !genres.isEmpty { query["with_genres"] = genres.map(String.init).joined(separator: ",") }
                return TMDBSource(path: "/discover/\(kind)", query: query, type: kind)
            }
            model.show(Self.categories.map { c in
                BrowseRail(id: c.name + region, title: c.name, origin: .tmdb([c.movies.map { source("movie", $0) }, c.shows.map { source("tv", $0) }].compactMap { $0 }))
            })
        }
    }
}

// MARK: - A studio, network, year or keyword

private struct BrowseFilterView: View {
    let route: BrowseRoute
    @State private var kind = "movie"
    @State private var model = BrowseRailsModel()

    private var title: String {
        switch route {
        case .brand(_, _, let name): name
        case .year(let year, _): String(year)
        case .keyword(_, let name, _): name.prefix(1).uppercased() + name.dropFirst()
        default: ""
        }
    }
    private var switches: Bool { if case .brand(.network, _, _) = route { false } else { true } }

    var body: some View {
        BrowsePage(title: title, needsKey: true) {
            if switches {
                HarborSegments("Kind", selection: $kind, options: [("movie", "Films"), ("tv", "Shows")])
                    .frame(maxWidth: Studio.on ? 220 : nil).padding(.horizontal, Spacing.page)
            }
            BrowseRailsList(model: model)
        }
        .onAppear {
            switch route {
            case .year(_, let k), .keyword(_, _, let k): if model.rails.isEmpty { kind = k }
            default: break
            }
        }
        .task(id: kind) { model.show(rails) }
    }

    private var rails: [BrowseRail] {
        func rail(_ id: String, _ title: String, _ kind: String, _ base: [String: String], _ more: [String: String]) -> BrowseRail {
            .discover("\(kind)-\(id)", title, kind: kind, base.merging(more) { a, _ in a })
        }
        func standard(_ base: [String: String], popular: String, rated: String, gems: (String, String)) -> [BrowseRail] {
            [rail("popular", "Most popular", kind, base, ["sort_by": "popularity.desc", "vote_count.gte": popular]),
             rail("top", "Highest rated", kind, base, ["sort_by": "vote_average.desc", "vote_count.gte": rated]),
             rail("gems", "Hidden gems", kind, base, ["sort_by": "vote_average.desc", "vote_count.gte": gems.0, "vote_count.lte": gems.1, "vote_average.gte": "7"])]
        }
        let date = kind == "movie" ? "primary_release_date" : "first_air_date"
        switch route {
        case .brand(.studio, let id, _):
            let base = ["with_companies": String(id)]
            return [rail("popular", "Most popular", kind, base, ["sort_by": "popularity.desc", "vote_count.gte": "100"]),
                    rail("top", "Highest rated", kind, base, ["sort_by": "vote_average.desc", "vote_count.gte": "500"]),
                    rail("recent", "Recent releases", kind, base, ["\(date).gte": "2020-01-01", "sort_by": "popularity.desc", "vote_count.gte": "30"]),
                    rail("gems", "Hidden gems", kind, base, ["sort_by": "vote_average.desc", "vote_count.gte": "80", "vote_count.lte": "1500", "vote_average.gte": "7"])]
        case .brand(.network, let id, _):
            let base = ["with_networks": String(id)]
            return [rail("popular", "Most popular", "tv", base, ["sort_by": "popularity.desc", "vote_count.gte": "50"]),
                    rail("top", "Highest rated", "tv", base, ["sort_by": "vote_average.desc", "vote_count.gte": "200"]),
                    rail("classics", "Classics from before 2013", "tv", base, ["first_air_date.lte": "2012-12-31", "sort_by": "vote_average.desc", "vote_count.gte": "300"]),
                    rail("new", "New in the last year", "tv", base, ["first_air_date.gte": BrowseDates.iso(daysAgo: 365), "sort_by": "popularity.desc", "vote_count.gte": "10"])]
        case .year(let year, _):
            return standard([kind == "movie" ? "primary_release_year" : "first_air_date_year": String(year)], popular: "50", rated: "300", gems: ("60", "1500"))
        case .keyword(let id, _, _):
            return standard(["with_keywords": String(id)], popular: "20", rated: "100", gems: ("20", "800"))
        default: return []
        }
    }
}

// MARK: - Collections

private struct BrowseCollectionsView: View {
    @State private var lists: [BrowseCuratedList] = []
    @State private var studios: [BrowseBrand] = []
    @State private var networks: [BrowseBrand] = []
    @State private var isLoading = true

    var body: some View {
        BrowsePage(title: "Collections") {
            if AppSettings.shared.hasTMDB {
                rail("Film series", .franchises) {
                    ForEach(BrowseCollectionsCatalog.all.prefix(16)) { entry in FranchiseTile(entry: entry).frame(width: Studio.on ? 230 : 210) }
                }
            } else {
                BrowseKeyNotice(title: "Add a TMDB key for film series", message: "It also opens each studio's and network's page.")
            }
            if isLoading, lists.isEmpty { RailSkeleton() }
            if !lists.isEmpty {
                rail("Curated lists", .lists) { ForEach(lists) { CuratedCard(list: $0).frame(width: 260) } }
            }
            if AppSettings.shared.hasTMDB, !studios.isEmpty {
                rail("Studios", .brands(.studio)) { ForEach(studios.prefix(16)) { BrandTile(brand: $0).frame(width: 170) } }
            }
            if AppSettings.shared.hasTMDB, !networks.isEmpty {
                rail("Networks", .brands(.network)) { ForEach(networks.prefix(16)) { BrandTile(brand: $0).frame(width: 170) } }
            }
            if !isLoading, lists.isEmpty {
                EmptyStateView(symbol: "wifi.exclamationmark", title: "Couldn't load the lists", message: "Check the connection and try again.", actionTitle: "Try again") {
                    Task { await load() }
                }
            }
        }
        .task { if lists.isEmpty { await load() } }
    }

    private func load() async {
        isLoading = true
        async let l = try? BrowseCuratedLists.lists()
        async let s = try? BrowseBrands.ranking(.studio)
        async let n = try? BrowseBrands.ranking(.network)
        (lists, studios, networks) = (await l ?? [], await s ?? [], await n ?? [])
        isLoading = false
    }

    private func rail<Tiles: View>(_ title: String, _ route: BrowseRoute, @ViewBuilder tiles: () -> Tiles) -> some View {
        VStack(alignment: .leading, spacing: Studio.on ? Studio.headerGap : 10) {
            SectionHeader(title: title, destination: route)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: Spacing.rail) { tiles() }.padding(.horizontal, Spacing.page)
            }
            .scrollClipDisabled()
        }
    }
}

private struct BrowseFranchisesView: View {
    @State private var category: String?

    var body: some View {
        BrowsePage(title: "Film series", needsKey: true, count: BrowseCollectionsCatalog.entries(in: category).count) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Chip(title: "All", isSelected: category == nil) { category = nil }
                    ForEach(BrowseCollectionsCatalog.categories, id: \.self) { c in Chip(title: c, isSelected: category == c) { category = c } }
                }
                .padding(.horizontal, Spacing.page)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 280), spacing: 12, alignment: Studio.on ? .top : .center)], spacing: Studio.on ? 20 : 14) {
                ForEach(BrowseCollectionsCatalog.entries(in: category)) { FranchiseTile(entry: $0) }
            }
            .padding(.horizontal, Spacing.page)
        }
    }
}

/// Found pictures and ids, so scrolling back doesn't ask again.
@MainActor private enum FranchiseCache { static var found: [String: (id: Int, art: URL?)] = [:] }

private struct FranchiseTile: View {
    let entry: BrowseCollectionsCatalog.Entry
    @State private var found: (id: Int, art: URL?)?

    var body: some View {
        Group {
            if let found {
                NavigationLink(value: CollectionRoute(id: found.id, name: entry.name)) { card(found.art) }.buttonStyle(.pressScale)
            } else {
                card(nil)
            }
        }
        .task {
            if let hit = FranchiseCache.found[entry.id] { found = hit; return }
            guard let hit = await BrowseCollectionsCatalog.resolve(entry) else { return }
            FranchiseCache.found[entry.id] = hit
            withAnimation(.harbor()) { found = hit }
        }
    }

    @ViewBuilder private func card(_ art: URL?) -> some View {
        if Studio.on {
            VStack(alignment: .leading, spacing: 8) {
                Color.surface
                    .overlay { if let art { RemoteImage(url: art, maxPoints: 320) { Color.surface } } }
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text(entry.name).font(.studio(Studio.labelSize, .semibold)).foregroundStyle(Color.ink).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .ignore).accessibilityLabel(entry.name)
        } else { classicCard(art) }
    }

    private func classicCard(_ art: URL?) -> some View {
        Color.surface
            .overlay { if let art { RemoteImage(url: art, maxPoints: 320) } }
            .overlay { LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .center, endPoint: .bottom) }
            .overlay(alignment: .bottomLeading) {
                Text(entry.name).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(2).multilineTextAlignment(.leading).padding(10)
            }
            .aspectRatio(16 / 10, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
            .accessibilityElement(children: .ignore).accessibilityLabel(entry.name)
    }
}

// MARK: - Studios and networks

enum BrowseBrandKind: String, Hashable { case studio, network }

/// A studio or network from the desktop app's ranking.
struct BrowseBrand: Identifiable, Hashable {
    let kind: BrowseBrandKind
    let id: Int
    let name: String
    let logo: URL?
    let titleCount: Int
    let span: String
    let rating: Double?
}

enum BrowseBrands {
    private struct Index: Decodable {
        struct Brand: Decodable { var i: Int; var n: String; var l: String?; var k: Int; var y: String; var r: Double? }
        var studio: [Brand]
        var network: [Brand]
    }

    /// The sixty most watched, most popular first.
    static func ranking(_ kind: BrowseBrandKind) async throws -> [BrowseBrand] {
        let index: Index = try await BrowseRemoteData.fetch("lib/providers/tmdb/brand-index-top.json")
        return (kind == .studio ? index.studio : index.network).map {
            BrowseBrand(kind: kind, id: $0.i, name: $0.n, logo: TMDB.image($0.l, "w300").flatMap(URL.init(string:)), titleCount: $0.k, span: $0.y, rating: $0.r)
        }
    }
}

private struct BrandTile: View {
    let brand: BrowseBrand

    var body: some View {
        NavigationLink(value: BrowseRoute.brand(brand.kind, id: brand.id, name: brand.name)) {
            if Studio.on { studio } else { classic }
        }
        .buttonStyle(.pressScale)
        .accessibilityElement(children: .ignore).accessibilityLabel(brand.name).accessibilityAddTraits(.isButton)
    }

    private var studio: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The logos are made for white paper. Turned inside out they read as light shapes on a dark tile.
            ZStack {
                Color.surface
                Color.white
                    .overlay {
                        if let logo = brand.logo {
                            AsyncImage(url: logo) { $0.resizable().scaledToFit() } placeholder: { name }.padding(.horizontal, 26).padding(.vertical, 24)
                        } else { name }
                    }
                    .grayscale(1).colorInvert().blendMode(.screen)
            }
            .compositingGroup()
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            StudioCardText(title: brand.name, detail: "\(brand.titleCount) titles")
        }
    }

    private var classic: some View {
            VStack(alignment: .leading, spacing: 6) {
                // Logos come in black as well as in colour, so they always sit on white.
                RoundedRectangle(cornerRadius: Radius.lg, style: .continuous).fill(.white)
                    .overlay {
                        if let logo = brand.logo {
                            AsyncImage(url: logo) { $0.resizable().scaledToFit() } placeholder: { name }.padding(18)
                        } else { name }
                    }
                    .aspectRatio(16 / 9, contentMode: .fit)
                Text(brand.name).font(.footnote.weight(.semibold)).foregroundStyle(Color.ink).lineLimit(1)
                Text("\(brand.titleCount) titles").font(.caption).foregroundStyle(Color.inkSubtle)
            }
    }

    private var name: some View {
        Text(brand.name).font(.subheadline.weight(.bold)).foregroundStyle(.black).multilineTextAlignment(.center).minimumScaleFactor(0.7).padding(10)
    }
}

private struct BrowseBrandsView: View {
    enum Sort: String, CaseIterable { case popular = "Most popular", titles = "Most titles", rated = "Highest rated", name = "A to Z" }
    let kind: BrowseBrandKind
    @State private var brands: [BrowseBrand] = []
    @State private var sort = Sort.popular
    @State private var failure: String?

    var body: some View {
        BrowsePage(title: kind == .studio ? "Studios" : "Networks", needsKey: true, count: brands.count) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) { ForEach(Sort.allCases, id: \.self) { s in Chip(title: s.rawValue, isSelected: sort == s) { sort = s } } }
                    .padding(.horizontal, Spacing.page)
            }
            if let failure {
                EmptyStateView(symbol: "wifi.exclamationmark", title: "Couldn't load the list", message: failure, actionTitle: "Try again") { Task { await load() } }
            } else if brands.isEmpty, Studio.on {
                StudioTileSkeleton()
            } else if brands.isEmpty {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 80)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 240), spacing: 12, alignment: .top)], spacing: Studio.on ? 22 : 16) {
                    ForEach(sorted) { BrandTile(brand: $0) }
                }
                .padding(.horizontal, Spacing.page)
            }
        }
        .task { if brands.isEmpty { await load() } }
    }

    private var sorted: [BrowseBrand] {
        switch sort {
        case .popular: brands
        case .titles: brands.sorted { $0.titleCount > $1.titleCount }
        case .rated: brands.sorted { ($0.rating ?? 0) > ($1.rating ?? 0) }
        case .name: brands.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    private func load() async {
        failure = nil
        do { brands = try await BrowseBrands.ranking(kind) } catch { failure = error.localizedDescription }
    }
}

// MARK: - Curated lists

private struct CuratedCard: View {
    let list: BrowseCuratedList

    var body: some View {
        NavigationLink(value: BrowseRoute.list(list.id)) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    ForEach(Array(list.head.prefix(4)), id: \.imdb) { item in
                        Color.raised.overlay { RemoteImage(url: list.meta(item).posterURL, maxPoints: 90) }
                            .aspectRatio(2 / 3, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
                Text(list.title).font(Studio.on ? .studio(Studio.bodySize, .semibold) : .subheadline.weight(.semibold)).foregroundStyle(Color.ink)
                    .lineLimit(2, reservesSpace: true)
                Text(Studio.on ? "\(list.curator), \(list.count) titles" : "\(list.curator) · \(list.count)")
                    .font(Studio.on ? .studio(Studio.metaSize) : .caption).foregroundStyle(Color.inkSubtle).lineLimit(1)
            }
            .multilineTextAlignment(.leading).padding(12)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
        }
        .buttonStyle(.pressScale)
        .accessibilityElement(children: .ignore).accessibilityLabel("\(list.title), \(list.curator)").accessibilityAddTraits(.isButton)
    }
}

private struct BrowseListsView: View {
    @State private var lists: [BrowseCuratedList] = []
    @State private var failure: String?

    var body: some View {
        BrowsePage(title: "Curated lists", count: lists.count) {
            if let failure {
                EmptyStateView(symbol: "wifi.exclamationmark", title: "Couldn't load the lists", message: failure, actionTitle: "Try again") { Task { await load() } }
            } else if lists.isEmpty, Studio.on {
                StudioTileSkeleton(minimum: 250, aspect: 2.1)
            } else if lists.isEmpty {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 80)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 380), spacing: 12, alignment: .top)], spacing: 14) {
                    ForEach(lists) { CuratedCard(list: $0) }
                }
                .padding(.horizontal, Spacing.page)
            }
        }
        .task { if lists.isEmpty { await load() } }
    }

    private func load() async {
        failure = nil
        do { lists = try await BrowseCuratedLists.lists() } catch { failure = error.localizedDescription }
    }
}

private struct BrowseCuratedListView: View {
    let listID: String
    @State private var list: BrowseCuratedList?
    @State private var items: [BrowseCuratedList.Item] = []
    @State private var failure: String?

    var body: some View {
        BrowsePage(title: list?.title ?? "List", count: list?.count, caption: list?.curator) {
            if let list {
                VStack(alignment: .leading, spacing: 6) {
                    if !Studio.on { Text(list.curator).font(.subheadline.weight(.semibold)).foregroundStyle(Color.accent) }
                    Text(list.blurb).font(Studio.on ? .studio(Studio.labelSize) : .subheadline).foregroundStyle(Color.inkMuted)
                    Text(caption(list)).font(Studio.on ? .studio(Studio.metaSize) : .footnote).foregroundStyle(Color.inkSubtle)
                }
                .padding(.horizontal, Spacing.page)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 170), spacing: 12, alignment: .top)], spacing: Studio.on ? 22 : 16) {
                    ForEach(items, id: \.imdb) { item in
                        let meta = list.meta(item)
                        NavigationLink(value: meta) {
                            VStack(alignment: .leading, spacing: Studio.on ? 8 : 6) {
                                PosterImage(meta: meta).aspectRatio(2 / 3, contentMode: .fit)
                                    .overlay(alignment: .topLeading) {
                                        if let badge = list.cardBadge(item), Studio.on {
                                            StudioArtPill(text: badge).padding(6)
                                        } else if let badge = list.cardBadge(item) {
                                            Text(badge).font(.caption.weight(.bold)).foregroundStyle(.white).padding(.horizontal, 7).frame(minHeight: 22)
                                                .background(.black.opacity(0.7), in: Capsule()).padding(6)
                                        }
                                    }
                                if Studio.on { StudioCardText(title: item.title, detail: meta.studioLine) } else {
                                    Text(item.title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.inkMuted).lineLimit(1)
                                }
                            }
                        }
                        .buttonStyle(.pressScale)
                        .metaContextMenu(meta)
                    }
                }
                .padding(.horizontal, Spacing.page)
            } else if let failure {
                EmptyStateView(symbol: "wifi.exclamationmark", title: "Couldn't load this list", message: failure, actionTitle: "Try again") { Task { await load() } }
            } else if Studio.on {
                StudioTileSkeleton(minimum: 104, aspect: 2 / 3)
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 80)
            }
        }
        .task { if list == nil { await load() } }
    }

    private func caption(_ list: BrowseCuratedList) -> String {
        let count = "\(list.count) \(list.type == "series" ? "shows" : "films")"
        return switch list.ordering {
        case .ranked: count + ", ranked"
        case .spine: count + ", in spine order"
        case .awarded: count + ", newest first"
        case .unordered: count
        }
    }

    private func load() async {
        failure = nil
        do {
            guard let found = try await BrowseCuratedLists.lists().first(where: { $0.id == listID }) else { failure = "This list isn't there any more."; return }
            list = found
            show(found.head)
            show(try await BrowseCuratedLists.items(found))
        } catch {
            if items.isEmpty { failure = error.localizedDescription }
        }
    }

    private func show(_ entries: [BrowseCuratedList.Item]) {
        var seen = Set<String>()
        items = entries.filter { seen.insert($0.imdb).inserted }
    }
}

/// The film series as a row on a Home made of tiles.
struct HomeCollectionsRail: View {
    var title = "Collections"

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.on ? Studio.headerGap : 10) {
            SectionHeader(title: title, destination: BrowseRoute.collections)
            HomeStrip(gap: 12) {
                ForEach(BrowseCollectionsCatalog.all.prefix(16)) { entry in FranchiseTile(entry: entry).frame(width: Studio.on ? 230 : 210) }
            }
        }
    }
}
