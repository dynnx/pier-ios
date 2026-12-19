import Foundation

/// A Mangayomi or Aidoku source as a Harbor source: it has a popular list, search, details, chapters and pages.
/// Ids are the Apple TV app's: "fx-manga:<extension>~<base64 of the source's own id>".
actor ForeignMangaClient: MangaSourceClient {
    /// What `browse` is given for the popular list.
    static let popular = "popular"

    nonisolated let serverId: String
    nonisolated let name: String
    private let plugin: ForeignPlugin
    private let entry: ForeignEntry
    private let language: String
    private var found: [String: MangaSummary] = [:]
    /// What a listing has shown so far and how far the source itself has counted: some of its titles may be left out.
    private var listings: [String: (shown: Set<String>, from: Int)] = [:]

    init(_ a: ForeignAddon, _ plugin: ForeignPlugin) {
        serverId = ForeignAddons.mangaPrefix + a.id
        name = a.entry.name
        entry = a.entry
        self.plugin = plugin
        language = a.entry.lang.count == 1 ? a.entry.lang[0] : ""
    }
    private var web: ForeignWeb { ForeignAddons.web(entry) }

    private func told<T>(isNothing: (T) -> Bool = { _ in false }, _ work: () async throws -> T) async throws -> T {
        if await OfflineMode.shared.isOn { throw MangaDexError(message: "Pier is in offline mode.") }
        do { return try await SiteCheckList.watch(name, isNothing: isNothing, work) } catch let e as ForeignError {
            throw e.message.hasPrefix(name) ? e : ForeignError(message: "\(name): \(e.message)", timedOut: e.timedOut, isOffline: e.isOffline)
        }
    }

    private func summary(_ t: ForeignTitle, id: String? = nil, filtered: Bool) -> MangaSummary? {
        guard !t.title.isEmpty, !filtered || !SeanimeMangaClient.soundsAdult(t.title) else { return nil }
        var m = MangaSummary(id: id ?? SuwayomiID.manga(serverId, SeanimeMangaClient.encode(t.id)), title: t.title, cover: t.cover, serverId: serverId)
        m.year = t.year
        m.altTitles = t.altTitle.map { [$0] }
        found[m.id] = m
        return m
    }

    // MARK: Lists

    func tags() async throws -> [MangaTag] {
        if await OfflineMode.shared.isOn { return [] }
        return await plugin.tags().map { MangaTag(id: "tag:" + $0.id, name: $0.name, group: $0.group ?? "Genres") }
    }
    func mergedPopular(refresh: Bool) async throws -> [MangaSummary] { try await browse(Self.popular, .popular, offset: 0, query: "") }
    func categoryManga(_ tagId: String, query: String) async throws -> [MangaSummary] { [] }
    func searchEverySource(_ query: String, onChunk: @escaping @Sendable ([MangaSummary]) async -> Void) async throws {
        await onChunk(try await browse("", .search, offset: 0, query: query))
    }

    /// `offset` is what the screen has; where the source is goes by what it sent.
    func browse(_ sourceId: String, _ kind: SuwayomiClient.Kind, offset: Int, query: String) async throws -> [MangaSummary] {
        let tag = sourceId.hasPrefix("tag:") ? String(sourceId.dropFirst(4)) : nil, listing = (tag ?? "") + "?" + query
        var held = offset == 0 ? (shown: Set<String>(), from: 0) : listings[listing] ?? (shown: [], from: offset)
        let filtered = await MainActor.run { !ParentalStore.shared.allowsAdult }
        // A page that brings nothing new isn't the end: all of it may have been left out, so a few more are tried.
        for _ in 0..<3 {
            let at = held.from
            let titles = try await told(isNothing: \.isEmpty) {
                query.isEmpty ? try await plugin.popular(offset: at, tag: tag, web: web) : try await plugin.search(query, offset: at, tag: tag, web: web)
            }
            // A Mangayomi source counts its own pages, which its script takes to be 48 titles long whatever came.
            held.from += entry.format == "mangayomi" ? 48 : titles.count
            let fresh = titles.compactMap { summary($0, filtered: filtered) }.filter { held.shown.insert($0.id).inserted }
            listings[listing] = held
            if titles.isEmpty, offset == 0, tag == nil, found.isEmpty { try await askWhy(query) }
            if !fresh.isEmpty || titles.isEmpty { return fresh }
        }
        return []
    }

    /// A source that has never shown a title, not even a popular one, isn't short of matches: its website no longer
    /// answers the way the extension expects.
    private func askWhy(_ query: String) async throws {
        if !query.isEmpty { guard let popular = try? await plugin.popular(offset: 0, tag: nil, web: web), popular.isEmpty else { return } }
        throw ForeignError(message: "\(name) gives Pier nothing at all. Its website has probably changed since this extension was made, so try another source.")
    }

    // MARK: One title

    func detail(_ id: String) async throws -> MangaSummary? {
        let held = found[id]
        guard let key = SuwayomiID.decodeManga(id)?.mangaId, let raw = SeanimeMangaClient.decode(key) else { return held }
        guard let t = try await told({ try await plugin.detail(raw, web: web) }), var m = summary(t, id: id, filtered: false) else { return held }
        m.cover = m.cover ?? held?.cover
        m.description = t.description
        m.author = t.author
        m.status = t.status
        m.genres = t.genres
        return m
    }

    func chapters(_ id: String, refresh: Bool) async throws -> [MangaChapter] {
        guard let key = SuwayomiID.decodeManga(id)?.mangaId, let raw = SeanimeMangaClient.decode(key) else { return [] }
        let listed = try await told(isNothing: \.isEmpty) { try await plugin.chapters(raw) }
        var rows = listed.map { c in
            let title = c.title?.nilIfEmpty
            return MangaDexClient.MangaDexChapter(id: c.id, number: SeanimeMangaClient.number(c.chapter) ?? SeanimeMangaClient.number(title),
                                                  title: SeanimeMangaClient.name(title), volume: c.volume?.nilIfEmpty, language: c.language?.nilIfEmpty ?? language, pages: 0,
                                                  group: c.group?.nilIfEmpty, groupId: c.group?.nilIfEmpty, published: c.publishedAt, external: nil)
        }
        // A source with several languages lists them together. Where the reader's is missing, English beats a mix.
        let wanted = await MainActor.run { MangaStore.shared.language(for: id) }
        func written(in code: String) -> [MangaDexClient.MangaDexChapter] {
            let codes = code == "es-la" ? ["es-la", "es-419"] : [code]
            return rows.filter { r in codes.contains { r.language.lowercased() == $0 || r.language.lowercased().hasPrefix($0 + "-") } }
        }
        if let mine = [wanted, "en"].lazy.map(written).first(where: { !$0.isEmpty }) { rows = mine }
        return MangaDexClient.onePerChapter(rows).map { c in
            MangaChapter(id: SuwayomiID.chapter(serverId, key, SeanimeMangaClient.encode(c.id)), chapter: c.number, title: c.title, pages: 0,
                         language: c.language, group: c.group, publishAt: c.published)
        }
    }

    func pageUrls(_ chapterId: String) async throws -> [String] {
        guard let c = SuwayomiID.decodeChapter(chapterId), let raw = SeanimeMangaClient.decode(c.key) else { return [] }
        let pages = try await told(isNothing: \.isEmpty) { try await plugin.pages(raw, web: web) }
        guard !pages.isEmpty else { throw MangaDexError(message: "\(name) found no pages for this chapter.") }
        let plugin = plugin
        for p in pages {
            if !p.headers.isEmpty { MangaImageLoader.shared.setHeaders(p.headers, for: [p.url]) }
            // Some Aidoku sources send a page in pieces, or as something else than a picture.
            if p.process != nil { MangaImageLoader.shared.setFinish(for: p.url) { try await plugin.finished($0, of: p) } }
        }
        return pages.map(\.url)
    }

    @discardableResult
    func pushProgress(chapterId: String, page: Int, totalPages: Int, completed: Bool?) async -> Bool { true }
    func setLibrary(_ id: String, inLibrary: Bool) async throws {}
}
