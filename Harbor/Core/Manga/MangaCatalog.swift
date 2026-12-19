import Foundation
import Observation

/// One manga in Harbor's catalogue, whichever sources carry it.
enum MangaItem: Hashable, Identifiable {
    /// AniList knows it; its page finds it in the sources.
    case listed(AniListEntry)
    /// Only a source knows it.
    case title(MangaSummary)

    var id: String {
        switch self {
        case .listed(let e): "a:\(e.id)"
        case .title(let m): "s:" + m.id
        }
    }
}

/// Ways to look through the catalogue.
struct MangaFilter: Hashable, Identifiable {
    var title: String
    var symbol: String?
    var sort = "POPULARITY_DESC"
    var genres: [String] = []
    var country: String?
    var recent = false
    /// "FINISHED" or "RELEASING".
    var status: String?
    /// Average score out of 100.
    var minScore = 0
    var id: String { title }
    var cacheKey: String { ([title, sort, country ?? "", status ?? "", "\(minScore)"] + genres).joined(separator: "-").replacingOccurrences(of: "/", with: "_") }

    static let genreNames = ["Action", "Adventure", "Comedy", "Drama", "Fantasy", "Horror", "Mahou Shoujo", "Mecha", "Music", "Mystery", "Psychological",
                             "Romance", "Sci-Fi", "Slice of Life", "Sports", "Supernatural", "Thriller"]
    static let sorts: [(title: String, value: String)] = [("Most popular", "POPULARITY_DESC"), ("Trending now", "TRENDING_DESC"), ("Best rated", "SCORE_DESC"),
                                                          ("Most loved", "FAVOURITES_DESC"), ("Newest", "START_DATE_DESC")]
    /// Put together in the filter sheet.
    var isCustom: Bool { title == Self.customTitle }
    static let customTitle = "Filters"
    var customCount: Int { genres.count + (country == nil ? 0 : 1) + (status == nil ? 0 : 1) + (minScore == 0 ? 0 : 1) }

    static let popular = MangaFilter(title: "Popular", symbol: "flame")
    static let all: [MangaFilter] = [
        popular,
        .init(title: "Trending", symbol: "chart.line.uptrend.xyaxis", sort: "TRENDING_DESC"),
        .init(title: "Top rated", symbol: "star", sort: "SCORE_DESC"),
        .init(title: "New", symbol: "sparkles", recent: true),
        .init(title: "Manhwa", country: "KR"),
        .init(title: "Manhua", country: "CN"),
    ] + ["Action", "Adventure", "Comedy", "Drama", "Fantasy", "Horror", "Mystery", "Psychological", "Romance", "Sci-Fi", "Slice of Life",
         "Sports", "Supernatural", "Thriller"].map { .init(title: $0, genres: [$0]) }
}

@MainActor
enum MangaCatalog {
    /// Searches AniList and every source at once and answers with one list: AniList's titles, then what only a source has.
    static func search(_ text: String, update: @escaping @MainActor ([MangaItem]) -> Void) async throws {
        let found = Found(text)
        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in
                do { found.page = try await AniListStore.shared.mangaPage(search: text, page: 1) } catch { found.failure = error }
                if !Task.isCancelled { update(found.items) }
            }
            for server in MangaStore.shared.mangaSources {
                guard let client = MangaStore.shared.client(for: server.id) else { continue }
                group.addTask { @MainActor in
                    let box = MangaHits()
                    try? await client.searchEverySource(text) { await box.add($0) }
                    found.hits[server.id] = await box.items
                    // AniList's titles lead the list, so wait for them instead of shuffling it.
                    if !Task.isCancelled, found.page != nil || found.failure != nil { update(found.items) }
                }
            }
        }
        try Task.checkCancellation()
        if let failure = found.failure, found.items.isEmpty { throw failure }
    }

    @MainActor
    private final class Found {
        let words: [String]
        var page: AniListStore.MangaPage?
        var failure: Error?
        var hits: [String: [MangaSummary]] = [:]

        init(_ text: String) { words = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init) }

        var items: [MangaItem] {
            let listed = page?.entries ?? []
            // `hidden` holds the names of adult titles AniList left out, so a source can't bring them back.
            var taken = page?.hidden ?? []
            for e in listed { taken.formUnion(([e.title] + e.altTitles).map(AniListEntry.key)) }
            taken.remove("")
            let ids = Set(listed.map(\.id))
            var extra: [MangaItem] = []
            let strict = !ParentalStore.shared.allowsAdult && page != nil
            for server in MangaStore.shared.mangaSources {
                // Nobody vouches for what only an extension has, so adult content being off leaves it out.
                if strict, server.id.hasPrefix(MangaExtensionStore.prefix) || server.id.hasPrefix(ForeignAddons.mangaPrefix) { continue }
                for m in hits[server.id] ?? [] {
                    let names = [m.title] + (m.altTitles ?? [])
                    let keys = names.map(AniListEntry.key).filter { !$0.isEmpty }
                    guard m.anilistId.map({ !ids.contains($0) }) ?? true, !keys.contains(where: taken.contains),
                          names.contains(where: { name in let n = name.lowercased(); return words.allSatisfy(n.contains) }) else { continue }
                    taken.formUnion(keys)
                    extra.append(.title(m))
                }
            }
            return listed.map(MangaItem.listed) + extra
        }
    }
}

/// The Manga tab's list: every manga AniList has, a page at a time, or the results of a search.
@MainActor
@Observable
final class MangaCatalogModel {
    var query = ""
    private(set) var filter = MangaFilter.popular
    private(set) var items: [MangaItem] = []
    private(set) var isLoading = false
    private(set) var isLoadingMore = false
    private(set) var error: String?

    @ObservationIgnored private var nextPage: Int?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    func select(_ f: MangaFilter) {
        filter = f
        items = []
        reload()
    }

    func loadIfNeeded() { if items.isEmpty, !isLoading { reload() } }

    func reload() {
        task?.cancel()
        generation += 1
        let gen = generation, text = trimmed, filter = filter
        isLoading = true
        isLoadingMore = false
        error = nil
        nextPage = nil
        task = Task {
            if text.isEmpty { await browse(filter, gen) } else { await search(text, gen) }
            if gen == generation { isLoading = false }
        }
    }

    private func search(_ text: String, _ gen: Int) async {
        items = []
        do {
            try await MangaCatalog.search(text) { [weak self] found in
                guard let self, self.generation == gen else { return }
                self.items = found
            }
        } catch { if gen == generation, !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func browse(_ filter: MangaFilter, _ gen: Int) async {
        let key = "manga-catalogue-" + filter.cacheKey
        // What was here last time, while the current list loads.
        let saved = AnimeDiskCache.load([AniListEntry].self, key, maxAge: 30 * 86_400) ?? []
        if !saved.isEmpty { items = saved.map(MangaItem.listed) } else { items = [] }
        do {
            let page = try await AniListStore.shared.mangaPage(filter, page: 1)
            guard gen == generation else { return }
            items = page.entries.map(MangaItem.listed)
            nextPage = page.hasMore ? 2 : nil
            AnimeDiskCache.save(page.entries, key)
        } catch {
            guard gen == generation, !Task.isCancelled, items.isEmpty else { return }
            // AniList is out of reach: MangaDex has a list of its own.
            if MangaStore.shared.usesMangaDex, let popular = try? await MangaDexClient.shared.mergedPopular(refresh: false), !popular.isEmpty {
                if gen == generation { items = popular.map(MangaItem.title) }
            } else if gen == generation { self.error = error.localizedDescription }
        }
    }

    func loadMoreIfNeeded(after item: MangaItem) {
        guard let page = nextPage, !isLoadingMore, items.suffix(12).contains(where: { $0.id == item.id }) else { return }
        let gen = generation, filter = filter
        isLoadingMore = true
        Task {
            for wait in [0, 4, 15] {
                // AniList limits how often it can be asked; a later try usually goes through.
                try? await Task.sleep(for: .seconds(wait))
                guard gen == generation else { return }
                guard let more = try? await AniListStore.shared.mangaPage(filter, page: page) else { continue }
                guard gen == generation else { return }
                let seen = Set(items.map(\.id))
                items += more.entries.map(MangaItem.listed).filter { !seen.contains($0.id) }
                nextPage = more.hasMore ? page + 1 : nil
                break
            }
            if gen == generation { isLoadingMore = false }
        }
    }
}

/// Which sources have one title, and how much of it.
@MainActor
@Observable
final class MangaSourcesModel {
    enum State: Equatable {
        case looking, missing
        case failed(String)
        /// `language` is a code, "en" when the source doesn't say.
        case found(MangaSummary, chapters: Int, latest: Double, language: String)
    }
    struct Row: Identifiable {
        let server: MangaServer
        var state: State = .looking
        var id: String { server.id }
        var hit: MangaSummary? { if case .found(let m, _, _, _) = state { m } else { nil } }
    }

    private(set) var rows: [Row] = []
    private(set) var firstHit: Date?
    @ObservationIgnored private var generation = 0

    /// A source in the reader's language has answered.
    var hasOwnLanguage: Bool {
        rows.contains { row in
            guard case .found(_, _, _, let code) = row.state, !MangaStore.shared.shuffledServers.contains(row.id) else { return false }
            return Self.matches(code, MangaStore.shared.prefs.language)
        }
    }
    var isSettled: Bool { !rows.contains { $0.state == .looking } }

    /// Asks every source at once. `known` titles are already matched to their source.
    func load(_ listing: AniListEntry, known: [MangaSummary], refresh: Bool = false) async {
        generation += 1
        let gen = generation
        firstHit = nil
        // Comics sources have no manga to find, but a title already matched to one stays there.
        let manga = MangaStore.shared.mangaSources
        rows = (manga + MangaStore.shared.servers.filter { s in known.contains { $0.serverId == s.id } && !manga.contains(s) }).map { Row(server: $0) }
        await withTaskGroup(of: Void.self) { group in
            for server in rows.map(\.server) {
                group.addTask { @MainActor [weak self] in
                    let state = await Self.check(server, listing, known.first { $0.serverId == server.id }, refresh)
                    guard let self, gen == self.generation, let i = self.rows.firstIndex(where: { $0.id == server.id }) else { return }
                    self.rows[i].state = state
                    if self.rows[i].hit != nil, self.firstHit == nil { self.firstHit = Date() }
                }
            }
        }
    }

    private static func check(_ server: MangaServer, _ listing: AniListEntry, _ known: MangaSummary?, _ refresh: Bool) async -> State {
        do {
            var hit = known
            if hit == nil { hit = try await find(listing, on: server) }
            guard let hit else { return .missing }
            let readable = try await MangaStore.shared.chapters(for: hit, refresh: refresh).filter { $0.externalURL == nil }
            guard !readable.isEmpty else { return .missing }
            let numbers = readable.compactMap { $0.chapter.flatMap(Double.init) }
            let code = readable.last?.language.lowercased() ?? ""
            let language = code.isEmpty || code == "localsourcelang" ? "en" : code
            // Some sources split chapters into 12.1, 12.2…: whole chapters make them comparable.
            return .found(hit, chapters: numbers.isEmpty ? readable.count : Set(numbers.map { $0.rounded(.down) }).count, latest: numbers.max() ?? 0,
                          language: language)
        } catch { return .failed(error.localizedDescription) }
    }

    /// Exact names only: a near miss would show, and track, somebody else's series.
    private static func find(_ e: AniListEntry, on server: MangaServer) async throws -> MangaSummary? {
        let names = [e.title] + e.altTitles
        if server.id == MangaDexClient.serverId, e.id > 0 { return try await MangaDexClient.shared.find(anilistId: e.id, titles: names) }
        guard let client = MangaStore.shared.client(for: server.id) else { return nil }
        // Sources file titles under their English or their romaji name.
        for name in names.filter({ $0.allSatisfy { $0.isASCII || $0.isPunctuation } }).prefix(2) {
            let box = MangaHits()
            try await client.searchEverySource(name) { await box.add($0) }
            if let hit = await box.items.first(where: { hit in e.matches(title: hit.title) || (hit.altTitles ?? []).contains { e.matches(title: $0) } }) { return hit }
        }
        return nil
    }

    static func matches(_ code: String, _ wanted: String) -> Bool { code.prefix(2) == wanted.lowercased().prefix(2) }

    /// The source to open on: one in the reader's language, up to date and with (nearly) every chapter; the one last picked by hand first.
    var best: MangaSummary? {
        let wanted = MangaStore.shared.prefs.language
        let all = rows.compactMap { r -> (id: String, hit: MangaSummary, chapters: Int, latest: Double, mine: Bool)? in
            if case .found(let m, let n, let latest, let code) = r.state { (r.id, m, n, latest, Self.matches(code, wanted)) } else { nil }
        }
        let ordered = all.filter { !MangaStore.shared.shuffledServers.contains($0.id) }
        let sound = ordered.isEmpty ? all : ordered
        let mine = sound.filter(\.mine)
        let found = mine.isEmpty ? sound : mine
        let latest = found.map { $0.latest.rounded(.down) }.max() ?? 0
        let current = found.filter { $0.latest.rounded(.down) >= latest }
        let most = current.map { $0.chapters }.max() ?? 0
        let good = current.filter { Double($0.chapters) >= Double(most) * 0.85 }
        return (good.first { $0.id == MangaStore.shared.activeServerId } ?? good.first)?.hit
    }
}

actor MangaHits {
    private(set) var items: [MangaSummary] = []
    func add(_ more: [MangaSummary]) { items += more }
}
