import Foundation

/// What the manga room needs from a source. `SuwayomiClient` (a server the user runs) and `MangaDexClient`
/// (built in, no setup) both answer it, so the screens don't care which one a title comes from.
protocol MangaSourceClient: Sendable {
    func tags() async throws -> [MangaTag]
    func browse(_ sourceId: String, _ kind: SuwayomiClient.Kind, offset: Int, query: String) async throws -> [MangaSummary]
    func mergedPopular(refresh: Bool) async throws -> [MangaSummary]
    func categoryManga(_ tagId: String, query: String) async throws -> [MangaSummary]
    func searchEverySource(_ query: String, onChunk: @escaping @Sendable ([MangaSummary]) async -> Void) async throws
    func detail(_ id: String) async throws -> MangaSummary?
    func chapters(_ id: String, refresh: Bool) async throws -> [MangaChapter]
    func pageUrls(_ chapterId: String) async throws -> [String]
    /// The same pages, smaller where the source has them smaller: for the picture beside a chapter.
    func previewUrls(_ chapterId: String) async throws -> [String]
    @discardableResult
    func pushProgress(chapterId: String, page: Int, totalPages: Int, completed: Bool?) async -> Bool
    func setLibrary(_ id: String, inLibrary: Bool) async throws
}

extension MangaSourceClient {
    func previewUrls(_ chapterId: String) async throws -> [String] { try await pageUrls(chapterId) }
}

extension SuwayomiClient: MangaSourceClient {}

struct MangaDexError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// MangaDex's public API (api.mangadex.org/docs), read without an account.
/// Ids follow the app's source encoding: "mangadex~<manga uuid>" and "mangadex~<manga uuid>~<chapter uuid>".
actor MangaDexClient: MangaSourceClient {
    static let shared = MangaDexClient()
    static let serverId = "mangadex"
    static let server = MangaServer(id: serverId, name: "MangaDex", baseUrl: "https://mangadex.org", username: nil)

    private static let api: String = {
        #if DEBUG
        // `-debugMangaURL http://127.0.0.1:1` stands in for being offline.
        if let raw = UserDefaults.standard.string(forKey: "debugMangaURL") { return raw }
        #endif
        return "https://api.mangadex.org"
    }()
    private static let pageSize = 30
    /// Drawn minors in sexual contexts are never listed, whatever the adult setting says.
    private static let alwaysExcluded = ["2d1f5d56-a1e5-4d0d-a961-2193588b08ec", "ddefd648-5140-4e5f-ba18-4eca4071d19b"]
    private static let sexualViolence = "97893a4c-12af-4dac-b6be-0dffb353568e"

    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 20
        // MangaDex asks clients to name themselves honestly.
        c.httpAdditionalHeaders = ["User-Agent": TrackerHTTP.userAgent, "Accept": "application/json"]
        return URLSession(configuration: c)
    }()

    private var nextSlot = Date.distantPast
    private var genreTags: [MangaTag]?
    private var popular: (key: String, at: Date, items: [MangaSummary])?
    private var feeds: [String: (at: Date, rows: [MangaDexChapter])] = [:]
    private var byAniList: [Int: String] = [:]

    // MARK: Requests

    /// The API allows about five requests a second per address, so calls are spaced out.
    private func get(_ path: String, _ items: [URLQueryItem]) async throws -> [String: Any] {
        var comps = URLComponents(string: Self.api + path)!
        if !items.isEmpty { comps.queryItems = items }
        guard let url = comps.url else { throw HTTPError.badURL }
        for attempt in 0..<3 {
            let slot = max(nextSlot, Date())
            nextSlot = slot.addingTimeInterval(0.22)
            let wait = slot.timeIntervalSinceNow
            if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
            let data: Data, resp: URLResponse
            do {
                (data, resp) = try await Self.session.data(from: url)
            } catch let e as URLError where e.code == .cancelled {
                throw CancellationError()
            } catch {
                throw MangaDexError(message: "Couldn't reach MangaDex. Check your connection.")
            }
            let http = resp as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if status == 429, attempt == 0 {
                let until = http?.value(forHTTPHeaderField: "X-RateLimit-Retry-After").flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
                try await Task.sleep(for: .seconds(min(max(until?.timeIntervalSinceNow ?? 2, 1), 10)))
                continue
            }
            // Its servers drop the odd request; the same one usually works a moment later.
            if [502, 503, 504].contains(status), attempt < 2 {
                try await Task.sleep(for: .seconds(attempt == 0 ? 0.7 : 1.8))
                continue
            }
            guard (200..<300).contains(status), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                switch status {
                case 404: throw MangaDexError(message: "MangaDex no longer has this title.")
                case 429: throw MangaDexError(message: "MangaDex is asking for a short break. Try again in a minute.")
                case 500...: throw MangaDexError(message: "MangaDex is having trouble right now (\(status)).")
                default: throw MangaDexError(message: "MangaDex answered with an error (\(status)).")
                }
            }
            return json
        }
        throw MangaDexError(message: "MangaDex is asking for a short break. Try again in a minute.")
    }

    /// AniList ids of what carries exactly this name here, for an import. Some names are shared, so there can be more.
    func anilistIDs(named name: String) async throws -> [Int] {
        let wanted = MangaTitleKey.of(name)
        guard !wanted.isEmpty else { return [] }
        let ratings = ["safe", "suggestive", "erotica", "pornographic"].map { URLQueryItem(name: "contentRating[]", value: $0) }
        // Leaves room for the rest of the app, as a library can be thousands of names.
        nextSlot = max(nextSlot, Date()).addingTimeInterval(0.1)
        let page = try await get("/manga", [URLQueryItem(name: "title", value: name), URLQueryItem(name: "limit", value: "10"),
                                            URLQueryItem(name: "order[relevance]", value: "desc")] + ratings)
        return Self.anilistIDs(named: wanted, in: page)
    }
    static func anilistIDs(named wanted: String, in page: [String: Any]) -> [Int] {
        (page["data"] as? [[String: Any]] ?? []).compactMap { one in
            let about = one["attributes"] as? [String: Any] ?? [:]
            let names = [about["title"] as? [String: String] ?? [:]] + (about["altTitles"] as? [[String: String]] ?? [])
            guard let id = ((about["links"] as? [String: Any])?["al"] as? String).flatMap(Int.init), id > 0,
                  names.contains(where: { $0.values.contains { MangaTitleKey.of($0) == wanted } }) else { return nil }
            return id
        }
    }

    private struct Scope { var language: String; var adult: Bool; var key: String { "\(language)|\(adult)" } }

    private func scope() async -> Scope {
        await MainActor.run { Scope(language: MangaStore.shared.prefs.language, adult: ParentalStore.shared.allowsAdult) }
    }

    private func listItems(_ scope: Scope, offset: Int, limit: Int) -> [URLQueryItem] {
        var q = [URLQueryItem(name: "limit", value: String(limit)), URLQueryItem(name: "offset", value: String(offset)),
                 URLQueryItem(name: "includes[]", value: "cover_art"), URLQueryItem(name: "includes[]", value: "author"),
                 URLQueryItem(name: "contentRating[]", value: "safe"), URLQueryItem(name: "contentRating[]", value: "suggestive")]
        if scope.adult { q.append(URLQueryItem(name: "contentRating[]", value: "erotica")) }
        for tag in Self.alwaysExcluded + (scope.adult ? [] : [Self.sexualViolence]) {
            q.append(URLQueryItem(name: "excludedTags[]", value: tag))
        }
        return q
    }

    private func list(_ extra: [URLQueryItem], offset: Int, limit: Int = MangaDexClient.pageSize, readable: Bool = true) async throws -> [MangaSummary] {
        guard offset + limit <= 10_000 else { return [] }
        let scope = await scope()
        var q = listItems(scope, offset: offset, limit: limit)
        if readable {
            q += [URLQueryItem(name: "availableTranslatedLanguage[]", value: scope.language),
                  URLQueryItem(name: "hasAvailableChapters", value: "true")]
        }
        let json = try await get("/manga", q + extra)
        return (json["data"] as? [[String: Any]] ?? []).compactMap { map($0, language: scope.language) }
    }

    // MARK: Listings

    private static let sections: [(id: String, name: String, items: [URLQueryItem])] = [
        ("md:latest", "Latest updates", [URLQueryItem(name: "order[latestUploadedChapter]", value: "desc")]),
        ("md:rated", "Top rated", [URLQueryItem(name: "order[rating]", value: "desc")]),
        ("md:new", "New titles", [URLQueryItem(name: "order[createdAt]", value: "desc")]),
        ("md:done", "Completed", [URLQueryItem(name: "status[]", value: "completed"), URLQueryItem(name: "order[followedCount]", value: "desc")]),
    ]

    func tags() async throws -> [MangaTag] {
        let fixed = Self.sections.map { MangaTag(id: $0.id, name: $0.name, group: "Sections") }
        if let genreTags { return fixed + genreTags }
        let json = try await get("/manga/tag", [])
        let genres = (json["data"] as? [[String: Any]] ?? []).compactMap { raw -> MangaTag? in
            guard let id = raw["id"] as? String, let a = raw["attributes"] as? [String: Any], a["group"] as? String == "genre",
                  let name = (a["name"] as? [String: String])?["en"] else { return nil }
            return MangaTag(id: "md:tag:" + id, name: name, group: "Genres")
        }.sorted { $0.name < $1.name }
        if !genres.isEmpty { genreTags = genres }
        return fixed + genres
    }

    func browse(_ sourceId: String, _ kind: SuwayomiClient.Kind, offset: Int, query: String) async throws -> [MangaSummary] {
        var extra: [URLQueryItem]
        if let section = Self.sections.first(where: { $0.id == sourceId }) {
            extra = section.items
        } else {
            extra = [URLQueryItem(name: "order[followedCount]", value: "desc")]
            if sourceId.hasPrefix("md:tag:") { extra.append(URLQueryItem(name: "includedTags[]", value: String(sourceId.dropFirst(7)))) }
        }
        if !query.isEmpty { extra.append(URLQueryItem(name: "title", value: query)) }
        return try await list(extra, offset: offset)
    }

    func mergedPopular(refresh: Bool) async throws -> [MangaSummary] {
        let key = await scope().key
        if !refresh, let popular, popular.key == key, Date().timeIntervalSince(popular.at) < 1800 { return popular.items }
        let items = try await browse("md:popular", .popular, offset: 0, query: "")
        popular = (key, Date(), items)
        return items
    }

    func categoryManga(_ tagId: String, query: String) async throws -> [MangaSummary] {
        try await browse(tagId, .popular, offset: 0, query: query)
    }

    func searchEverySource(_ query: String, onChunk: @escaping @Sendable ([MangaSummary]) async -> Void) async throws {
        await onChunk(try await search(query))
    }

    /// `readable` keeps only titles with chapters in the reading language.
    func search(_ query: String, limit: Int = MangaDexClient.pageSize, readable: Bool = true) async throws -> [MangaSummary] {
        try await list([URLQueryItem(name: "title", value: query), URLQueryItem(name: "order[relevance]", value: "desc")],
                       offset: 0, limit: limit, readable: readable)
    }

    /// The MangaDex title that names this AniList entry as itself. MangaDex can't be asked by AniList id, so the
    /// names are searched and only a result carrying the same id counts.
    func find(anilistId: Int, titles: [String]) async throws -> MangaSummary? {
        if let uuid = byAniList[anilistId], let hit = try? await detail(SuwayomiID.manga(Self.serverId, uuid)) { return hit }
        var tried = Set<String>(), asked = 0
        for title in titles where title.count > 1 && tried.insert(title.lowercased()).inserted {
            guard asked < 3 else { break }
            asked += 1
            let hits = try await search(title, limit: 20, readable: false)
            let same = hits.filter { $0.anilistId == anilistId }
            let language = await scope().language
            if let hit = same.first(where: { $0.languages?.contains(language) == true }) ?? same.first {
                byAniList[anilistId] = SuwayomiID.decodeManga(hit.id)?.mangaId
                return hit
            }
        }
        return nil
    }

    // MARK: Title

    func detail(_ id: String) async throws -> MangaSummary? {
        guard let uuid = SuwayomiID.decodeManga(id)?.mangaId else { return nil }
        let json = try await get("/manga/\(uuid)", [URLQueryItem(name: "includes[]", value: "cover_art"),
                                                    URLQueryItem(name: "includes[]", value: "author")])
        let language = await scope().language
        return (json["data"] as? [String: Any]).flatMap { map($0, language: language) }
    }

    private func map(_ raw: [String: Any], language: String) -> MangaSummary? {
        guard let uuid = raw["id"] as? String, let a = raw["attributes"] as? [String: Any] else { return nil }
        let names = a["title"] as? [String: String] ?? [:]
        let alts = (a["altTitles"] as? [[String: String]] ?? []).flatMap { $0.map { ($0.key, $0.value) } }
        let english = names["en"] ?? alts.first { $0.0 == "en" }?.1
        let title = english ?? names["ja-ro"] ?? names.values.sorted().first ?? alts.first?.1 ?? "Untitled"
        let rel = raw["relationships"] as? [[String: Any]] ?? []
        func attribute(_ type: String, _ key: String) -> String? {
            rel.first { $0["type"] as? String == type }.flatMap { ($0["attributes"] as? [String: Any])?[key] as? String }
        }
        let synopsis = a["description"] as? [String: String] ?? [:]
        let links = a["links"] as? [String: Any] ?? [:]
        let tags = (a["tags"] as? [[String: Any]] ?? []).compactMap { t -> String? in
            guard let ta = t["attributes"] as? [String: Any], ta["group"] as? String == "genre" else { return nil }
            return (ta["name"] as? [String: String])?["en"]
        }
        var m = MangaSummary(id: SuwayomiID.manga(Self.serverId, uuid), title: title,
                             cover: attribute("cover_art", "fileName").map { "https://uploads.mangadex.org/covers/\(uuid)/\($0).512.jpg" },
                             author: attribute("author", "name"), status: a["status"] as? String,
                             description: Self.plain(synopsis[language] ?? synopsis["en"]), serverId: Self.serverId)
        m.year = a["year"] as? Int
        m.genres = tags.isEmpty ? nil : tags
        m.languages = (a["availableTranslatedLanguages"] as? [Any])?.compactMap { $0 as? String }
        m.anilistId = (links["al"] as? String).flatMap(Int.init)
        m.malId = (links["mal"] as? String).flatMap(Int.init)
        let romanized = [names["ja-ro"], names["ko-ro"], names["zh-ro"]].compactMap { $0 }
        m.altTitles = Array((romanized + alts.filter { ["en", "ja-ro", "ko-ro", "zh-ro"].contains($0.0) }.map(\.1)).filter { $0 != title }.prefix(8))
        return m
    }

    /// Descriptions are Markdown with a links footer after a rule.
    private static func plain(_ text: String?) -> String? {
        guard var s = text?.components(separatedBy: "\n---").first else { return nil }
        s = s.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
        return s.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }

    // MARK: Chapters

    struct MangaDexChapter: Sendable {
        var id: String
        var number: String?
        var title: String?
        var volume: String?
        var language: String
        var pages: Int
        var group: String?
        var groupId: String?
        var published: Date?
        var external: String?
    }

    func chapters(_ id: String, refresh: Bool) async throws -> [MangaChapter] {
        guard let uuid = SuwayomiID.decodeManga(id)?.mangaId else { return [] }
        let language = await MainActor.run { MangaStore.shared.language(for: id) }
        let key = uuid + "|" + language
        var rows: [MangaDexChapter] = []
        if !refresh, let hit = feeds[key], Date().timeIntervalSince(hit.at) < 900 {
            rows = hit.rows
        } else {
            var offset = 0
            while offset < 5000 {
                let ratings = ["safe", "suggestive", "erotica"].map { URLQueryItem(name: "contentRating[]", value: $0) }
                let json = try await get("/manga/\(uuid)/feed", [
                    URLQueryItem(name: "limit", value: "500"), URLQueryItem(name: "offset", value: String(offset)),
                    URLQueryItem(name: "translatedLanguage[]", value: language),
                    URLQueryItem(name: "order[chapter]", value: "asc"), URLQueryItem(name: "includes[]", value: "scanlation_group"),
                ] + ratings)
                let data = json["data"] as? [[String: Any]] ?? []
                rows += data.compactMap(Self.chapter)
                offset += 500
                if data.isEmpty || offset >= (json["total"] as? Int ?? 0) { break }
            }
            feeds[key] = (Date(), rows)
        }
        return Self.onePerChapter(rows).map { c in
            MangaChapter(id: SuwayomiID.chapter(Self.serverId, uuid, c.id), chapter: c.number, title: c.title, pages: c.pages,
                         language: c.language, group: c.group, publishAt: c.published, externalURL: c.external, volume: c.volume)
        }
    }

    private static func chapter(_ raw: [String: Any]) -> MangaDexChapter? {
        guard let id = raw["id"] as? String, let a = raw["attributes"] as? [String: Any], a["isUnavailable"] as? Bool != true else { return nil }
        var pages = a["pages"] as? Int ?? 0
        var external = (a["externalUrl"] as? String)?.nilIfEmpty
        // Publisher chapters carry no pages, or a single "read it there" placeholder.
        if pages <= 1, external != nil { pages = 0 } else { external = nil }
        guard pages > 0 || external != nil else { return nil }
        let group = (raw["relationships"] as? [[String: Any]] ?? []).first { $0["type"] as? String == "scanlation_group" }
        return MangaDexChapter(id: id, number: (a["chapter"] as? String)?.nilIfEmpty, title: (a["title"] as? String)?.nilIfEmpty,
                               volume: (a["volume"] as? String)?.nilIfEmpty, language: a["translatedLanguage"] as? String ?? "en",
                               pages: pages, group: (group?["attributes"] as? [String: Any])?["name"] as? String,
                               groupId: group?["id"] as? String,
                               published: (a["readableAt"] as? String).flatMap { TrackerHTTP.date($0) },
                               external: external)
    }

    /// Several groups often translate the same chapter. One copy is kept so "next chapter" moves on: readable here
    /// before ones hosted elsewhere, then the group that did most of the series, then the newest upload.
    static func onePerChapter(_ rows: [MangaDexChapter]) -> [MangaDexChapter] {
        var share: [String: Int] = [:]
        for r in rows where r.external == nil { share[r.groupId ?? "", default: 0] += 1 }
        func better(_ a: MangaDexChapter, _ b: MangaDexChapter) -> Bool {
            if (a.external == nil) != (b.external == nil) { return a.external == nil }
            let x = share[a.groupId ?? ""] ?? 0, y = share[b.groupId ?? ""] ?? 0
            if x != y { return x > y }
            return (a.published ?? .distantPast) > (b.published ?? .distantPast)
        }
        var best: [String: MangaDexChapter] = [:], order: [String] = []
        for r in rows {
            let key = r.number ?? "one:" + r.id
            if let held = best[key] { if better(r, held) { best[key] = r } } else { best[key] = r; order.append(key) }
        }
        return order.compactMap { best[$0] }.enumerated().sorted { a, b in
            let x = a.element.number.flatMap(Double.init) ?? -1, y = b.element.number.flatMap(Double.init) ?? -1
            return x == y ? a.offset < b.offset : x < y
        }.map(\.element)
    }

    // MARK: Pages

    /// Page addresses are handed out per reading session and stop working after about 15 minutes.
    func pageUrls(_ chapterId: String) async throws -> [String] {
        try await pages(chapterId, saver: await MainActor.run { MangaStore.shared.prefs.dataSaver })
    }
    func previewUrls(_ chapterId: String) async throws -> [String] { try await pages(chapterId, saver: true) }

    private func pages(_ chapterId: String, saver: Bool) async throws -> [String] {
        guard let c = SuwayomiID.decodeChapter(chapterId) else { return [] }
        let json = try await get("/at-home/server/\(c.key)", [])
        guard let base = json["baseUrl"] as? String, let chapter = json["chapter"] as? [String: Any], let hash = chapter["hash"] as? String else {
            throw MangaDexError(message: "MangaDex didn't send this chapter's pages.")
        }
        let files = chapter[saver ? "dataSaver" : "data"] as? [String] ?? []
        return files.map { "\(base)/\(saver ? "data-saver" : "data")/\(hash)/\($0)" }
    }

    /// Covers of the printed volumes by volume number, the original edition's where there are several.
    func volumeCovers(_ uuid: String) async throws -> [String: String] {
        var out: [String: (address: String, isOriginal: Bool)] = [:]
        for offset in stride(from: 0, to: 400, by: 100) {
            let json = try await get("/cover", [URLQueryItem(name: "manga[]", value: uuid), URLQueryItem(name: "limit", value: "100"),
                                                URLQueryItem(name: "offset", value: String(offset)), URLQueryItem(name: "order[volume]", value: "asc")])
            for raw in json["data"] as? [[String: Any]] ?? [] {
                guard let a = raw["attributes"] as? [String: Any], let file = (a["fileName"] as? String)?.nilIfEmpty,
                      let volume = (a["volume"] as? String)?.nilIfEmpty else { continue }
                let original = ["ja", "ko", "zh", "zh-hk"].contains(a["locale"] as? String ?? "")
                if let held = out[volume], held.isOriginal || !original { continue }
                out[volume] = ("https://uploads.mangadex.org/covers/\(uuid)/\(file).512.jpg", original)
            }
            if offset + 100 >= (json["total"] as? Int ?? 0) { break }
        }
        return out.mapValues(\.address)
    }

    // Nothing to write back: the app reads MangaDex without an account.
    @discardableResult
    func pushProgress(chapterId: String, page: Int, totalPages: Int, completed: Bool?) async -> Bool { true }
    func setLibrary(_ id: String, inLibrary: Bool) async throws {}

    /// MangaDex's volunteer image servers are health-checked by the apps that use them.
    nonisolated static func reportImage(_ url: URL, ok: Bool, bytes: Int, ms: Int, cached: Bool) {
        guard isPage(url), let host = url.host, !host.hasSuffix("mangadex.org") else { return }
        var req = URLRequest(url: URL(string: "https://api.mangadex.network/report")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["url": url.absoluteString, "success": ok, "bytes": bytes,
                                                                   "duration": ms, "cached": cached])
        session.dataTask(with: req).resume()
    }

    nonisolated static func isPage(_ url: URL) -> Bool {
        guard let host = url.host else { return false }
        return host.hasSuffix(".mangadex.network") || host.hasSuffix("mangadex.org")
    }
}
