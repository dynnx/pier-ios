import Foundation
import Observation

// The community addon store: desktop Harbor's stremio-addons.net integration (src/lib/providers/stremio-addons.ts).

struct CommunityCategory: Decodable, Hashable, Identifiable {
    var name: String
    var slug: String
    var id: String { slug }
    var title: String { name == "nsfw" ? "NSFW" : name.capitalized.replacingOccurrences(of: "Tv", with: "TV").replacingOccurrences(of: "Http", with: "HTTP") }

    /// What the API serves when the categories request fails (the desktop app's fallback list).
    static let defaults: [CommunityCategory] = [
        ("anime", "anime"), ("asian drama", "asian+drama"), ("bollywood", "bollywood"),
        ("debrid support", "debrid+support"), ("http streams", "http+streams"), ("live tv", "live+tv"),
        ("metadata", "metadata"), ("misc", "misc"), ("movies", "movies"), ("music", "music"), ("nsfw", "nsfw"),
        ("radios", "radios"), ("subtitles", "subtitles"), ("torrents", "torrents"), ("tv shows", "tv+shows"),
        ("usenet", "usenet"),
    ].map { CommunityCategory(name: $0.0, slug: $0.1) }
}

struct StremioCommunityAddon: Decodable, Hashable, Identifiable {
    var uuid: String
    var manifestUrl: String
    var manifest: AddonManifest
    var slug: String
    var stars: Int
    var nsfw: Bool
    var categories: [CommunityCategory]
    var configureUrl: String?
    /// Stars gained recently; only present in the trending list.
    var recentStars: Int?

    var id: String { uuid }

    enum CodingKeys: String, CodingKey {
        case uuid, manifestUrl, manifest, slug, stars, nsfw, categories, configureUrl, recentStars
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        manifestUrl = c.lossyString(.manifestUrl) ?? ""
        manifest = try c.decode(AddonManifest.self, forKey: .manifest)
        guard !manifestUrl.isEmpty, !manifest.id.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .manifestUrl, in: c, debugDescription: "No manifest")
        }
        uuid = c.lossyString(.uuid) ?? manifestUrl
        slug = c.lossyString(.slug) ?? ""
        stars = c.lossyInt(.stars) ?? 0
        nsfw = (try? c.decode(Bool.self, forKey: .nsfw)) ?? false
        categories = c.lossyArray(CommunityCategory.self, .categories) ?? []
        configureUrl = c.lossyString(.configureUrl)
        recentStars = c.lossyInt(.recentStars)
    }

    /// The site's own flag, the manifest's flag, an adult category or type, or an adult-sounding name.
    var isAdult: Bool {
        if nsfw || manifest.isAdult { return true }
        let pattern = #"porn|onlyfans|hentai|\bxxx\b|\bnsfw\b|\badult\b|camgirl|\bsex\b"#
        func hit(_ s: String) -> Bool { s.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        return categories.contains { hit($0.slug) || hit($0.name) } || manifest.types.contains(where: hit) || hit(manifest.name)
    }

    var sitePage: URL? {
        slug.isEmpty ? nil : URL(string: "https://stremio-addons.net/addons/" + (slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? slug))
    }

    func matches(search q: String) -> Bool {
        manifest.name.lowercased().contains(q) || (manifest.description?.lowercased().contains(q) ?? false) || slug.lowercased().contains(q)
    }
}

enum CommunityAddonsAPI {
    static let base = "https://stremio-addons.net/api/v0"

    enum Sort: String { case stars, createdAt }

    struct Page {
        var addons: [StremioCommunityAddon]
        var hasNextPage: Bool
    }

    private struct ListResponse: Decodable {
        struct Pagination: Decodable { var hasNextPage: Bool? }
        var addons: [StremioCommunityAddon]
        var pagination: Pagination?
        enum CodingKeys: String, CodingKey { case addons, pagination }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            addons = c.lossyArray(StremioCommunityAddon.self, .addons) ?? []
            pagination = try? c.decode(Pagination.self, forKey: .pagination)
        }
    }

    private struct CategoriesResponse: Decodable {
        var categories: [CommunityCategory]
        enum CodingKeys: String, CodingKey { case categories }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            categories = c.lossyArray(CommunityCategory.self, .categories) ?? []
        }
    }

    /// GET /addons. `includeAdult` false sends `nsfw=exclude`, as the desktop app does.
    static func list(page: Int, limit: Int = 50, sort: Sort, search: String?, category: String?, includeAdult: Bool) async throws -> Page {
        var items = [
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        if let search, !search.isEmpty { items.append(URLQueryItem(name: "search", value: search)) }
        if !includeAdult, category != "nsfw" { items.append(URLQueryItem(name: "nsfw", value: "exclude")) }
        items.append(URLQueryItem(name: "sort_by", value: sort.rawValue))
        items.append(URLQueryItem(name: "order", value: "desc"))
        if let category, !category.isEmpty { items.append(URLQueryItem(name: "category", value: category)) }
        guard var components = URLComponents(string: base + "/addons") else { throw HTTPError.badURL }
        components.queryItems = items
        // Category slugs contain a literal "+" ("live+tv"), which URLComponents leaves bare and servers read as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw HTTPError.badURL }
        let response = try await HTTP.json(ListResponse.self, url, timeout: 20)
        return Page(addons: response.addons, hasNextPage: response.pagination?.hasNextPage ?? false)
    }

    /// GET /rising: addons gaining stars fastest.
    static func rising() async throws -> [StremioCommunityAddon] {
        try await HTTP.json(ListResponse.self, base + "/rising", timeout: 20).addons
    }

    /// GET /categories, falling back to the built-in list.
    static func categories() async -> [CommunityCategory] {
        let fetched = (try? await HTTP.json(CategoriesResponse.self, base + "/categories", timeout: 15))?.categories ?? []
        return fetched.isEmpty ? CommunityCategory.defaults : fetched
    }
}

/// State for the community store screen: mode, category, search and paging.
@MainActor
@Observable
final class CommunityAddonsModel {
    enum Mode: String, CaseIterable, Identifiable {
        case top = "Top", trending = "Trending", new = "New"
        var id: String { rawValue }
    }
    enum Phase { case loading, loaded, failed }

    var mode: Mode = .top
    var category: CommunityCategory?
    private(set) var query = ""
    private(set) var items: [StremioCommunityAddon] = []
    private(set) var phase: Phase = .loading
    private(set) var isLoadingMore = false
    private(set) var hasMore = false
    private(set) var categories: [CommunityCategory] = CommunityCategory.defaults

    @ObservationIgnored private var page = 1
    @ObservationIgnored private var seen = Set<String>()
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var rising: [StremioCommunityAddon]?

    /// Adult addons show only when Hide adult content is off and parental controls don't lock them.
    var allowsAdult: Bool { ParentalStore.shared.allowsAdult }

    var visibleCategories: [CommunityCategory] {
        allowsAdult ? categories : categories.filter { $0.slug != "nsfw" }
    }

    func loadCategories() async {
        guard categories == CommunityCategory.defaults else { return }
        categories = await CommunityAddonsAPI.categories()
    }

    func setQuery(_ text: String) { query = text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Starts over with the current mode / category / search.
    func reload() async {
        generation += 1
        let run = generation
        if category?.slug == "nsfw", !allowsAdult { category = nil }
        page = 1
        seen = []
        hasMore = false
        isLoadingMore = false
        if items.isEmpty { phase = .loading }
        do {
            let fresh = try await fetch(page: 1)
            guard run == generation else { return }
            items = fresh
            phase = .loaded
        } catch is CancellationError {
        } catch {
            guard run == generation, !Task.isCancelled else { return }
            items = []
            phase = .failed
        }
    }

    func loadMoreIfNeeded(after item: StremioCommunityAddon) async {
        guard hasMore, !isLoadingMore, phase == .loaded, item.id == items.last?.id else { return }
        let run = generation
        isLoadingMore = true
        defer { if run == generation { isLoadingMore = false } }
        do {
            let fresh = try await fetch(page: page + 1)
            guard run == generation else { return }
            page += 1
            items.append(contentsOf: fresh)
        } catch {
            if run == generation { hasMore = false }
        }
    }

    private func fetch(page: Int) async throws -> [StremioCommunityAddon] {
        let run = generation
        let allowAdult = allowsAdult
        let slug = category?.slug
        var batch: [StremioCommunityAddon]
        var more = false
        if mode == .trending {
            // One unpaged list; category and search are applied here, like the desktop app's Trending tab.
            let all: [StremioCommunityAddon]
            if let rising { all = rising } else {
                all = try await CommunityAddonsAPI.rising()
                rising = all
            }
            let q = query.lowercased()
            batch = all.filter { a in
                if let slug, slug != "nsfw", !a.categories.contains(where: { $0.slug == slug }) { return false }
                if slug == "nsfw", !a.isAdult { return false }
                return q.isEmpty || a.matches(search: q)
            }
        } else {
            let result = try await CommunityAddonsAPI.list(page: page, sort: mode == .top ? .stars : .createdAt,
                                                           search: query, category: slug, includeAdult: allowAdult)
            batch = result.addons
            more = result.hasNextPage
        }
        guard run == generation else { throw CancellationError() }
        // Never trust the server alone for the adult filter.
        if !allowAdult { batch.removeAll { $0.isAdult } }
        batch = batch.filter { seen.insert($0.id).inserted }
        hasMore = more
        return batch
    }
}
