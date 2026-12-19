import Foundation

/// A Seanime manga provider as a Harbor source. Providers can search, list chapters and list pages; they have no
/// catalogue to browse and no title details, so those come from AniList when it knows the title by the same name.
/// Ids: "sx:<extension>~<base64 of the provider's id>" (provider ids can hold any character).
actor SeanimeMangaClient: MangaSourceClient {
    nonisolated let serverId: String
    nonisolated let name: String
    private let installed: MangaExtensionStore.Installed
    private var script: MangaScript?
    private var found: [String: MangaSummary] = [:]

    init(_ e: MangaExtensionStore.Installed) {
        installed = e
        serverId = MangaExtensionStore.prefix + e.manifest.id
        name = e.manifest.name
    }

    private func call<T: Decodable>(_ method: String, _ args: [Any], as: T.Type) async throws -> T {
        if script == nil { script = try await MangaExtensionStore.script(installed) }
        if script?.isStuck == true { throw MangaScriptError(message: "\(name) stopped responding. Close Pier and open it again, or remove the extension.") }
        guard let running = script else { throw MangaScriptError(message: "\(name) couldn't start.") }
        do {
            let data = try await SiteCheckList.watch(name, isNothing: { $0.count < 5 }) { try await running.call(method, args) }
            do { return try JSONDecoder().decode(T.self, from: data) } catch {
                throw MangaScriptError(message: "\(name) answered with something Pier can't read.")
            }
        } catch let e as MangaScriptError {
            if e.timedOut, !running.isStuck { script = nil }      // a clean start next time
            throw e.message.hasPrefix(name) ? e : MangaScriptError(message: "\(name): \(e.message)")
        }
    }

    static func encode(_ id: String) -> String {
        Data(id.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func decode(_ id: String) -> String? {
        let s = id.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: s + String(repeating: "=", count: (4 - s.count % 4) % 4)).map { String(decoding: $0, as: UTF8.self) }
    }

    // MARK: What providers answer

    /// Providers are loosely typed, so numbers may arrive as text and the reverse.
    private struct Loose: Decodable {
        var text: String?
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let s = try? c.decode(String.self) { text = s }
            else if let n = try? c.decode(Double.self) { text = MangaFormat.number(String(n)) }
        }
    }
    private struct Hit: Decodable {
        var id: Loose?; var title: Loose?; var synonyms: [Loose]?; var year: Loose?; var image: String?; var imageHeaders: [String: String]?
    }
    private struct Chapter: Decodable {
        var id: Loose?; var url: String?; var title: Loose?; var chapter: Loose?; var index: Loose?
        var scanlator: Loose?; var language: Loose?; var updatedAt: Loose?
    }
    private struct Page: Decodable { var url: String?; var index: Loose?; var headers: [String: String]? }

    // MARK: Source

    func tags() async throws -> [MangaTag] { [] }
    func mergedPopular(refresh: Bool) async throws -> [MangaSummary] { [] }
    func categoryManga(_ tagId: String, query: String) async throws -> [MangaSummary] { [] }
    func browse(_ sourceId: String, _ kind: SuwayomiClient.Kind, offset: Int, query: String) async throws -> [MangaSummary] {
        query.isEmpty || offset > 0 ? [] : try await search(query)
    }
    func searchEverySource(_ query: String, onChunk: @escaping @Sendable ([MangaSummary]) async -> Void) async throws {
        await onChunk(try await search(query))
    }

    func search(_ query: String) async throws -> [MangaSummary] {
        let hits = try await call("search", [["query": query, "year": 0] as [String: Any]], as: [Hit]?.self) ?? []
        let filtered = await MainActor.run { !ParentalStore.shared.allowsAdult }
        return hits.compactMap { h in
            guard let id = h.id?.text?.nilIfEmpty, let title = h.title?.text?.nilIfEmpty else { return nil }
            if filtered, Self.soundsAdult(title) { return nil }
            if let image = h.image, let headers = h.imageHeaders, !headers.isEmpty { MangaImageLoader.shared.setHeaders(headers, for: [image], keepForHost: true) }
            var m = MangaSummary(id: SuwayomiID.manga(serverId, Self.encode(id)), title: title, cover: Self.isImage(h.image) ? h.image : nil, serverId: serverId)
            m.year = h.year?.text.flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
            m.altTitles = h.synonyms?.compactMap(\.text).filter { $0 != title }
            found[m.id] = m
            return m
        }
    }

    /// Extensions don't say what is adult, so with adult content off the names that give it away are left out.
    static func soundsAdult(_ title: String) -> Bool {
        title.range(of: #"\b(dj|doujin(shi)?|r-?18|hentai|ecchi|smut|nsfw|uncensored|adult)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    func detail(_ id: String) async throws -> MangaSummary? { found[id] }

    func detail(for manga: MangaSummary) async throws -> MangaSummary? {
        var m = found[manga.id] ?? manga
        let link = await MangaTracking.shared.anilistId(manga.id)
        var entry: AniListEntry?
        if let link { entry = try? await AniListStore.shared.media(link, .manga) }
        else if !m.title.isEmpty { entry = try? await AniListStore.shared.search(m.title, .manga).first { $0.matches(title: m.title) } }
        guard let entry else { return m }
        m.cover = m.cover ?? entry.cover
        m.description = entry.synopsis
        m.genres = entry.genres
        m.year = m.year ?? entry.year
        m.status = entry.mediaStatus?.lowercased()
        if link == nil { m.anilistId = entry.id; m.malId = entry.malId }
        return m
    }

    func chapters(_ id: String, refresh: Bool) async throws -> [MangaChapter] {
        guard let key = SuwayomiID.decodeManga(id)?.mangaId, let raw = Self.decode(key) else { return [] }
        let answer = try await call("findChapters", [raw], as: [Chapter]?.self) ?? []
        var rows = answer.compactMap { c -> MangaDexClient.MangaDexChapter? in
            guard let cid = c.id?.text?.nilIfEmpty else { return nil }
            let title = c.title?.text?.nilIfEmpty
            let number = Self.number(c.chapter?.text) ?? Self.number(title)
            return .init(id: cid, number: number, title: Self.name(title), volume: nil, language: c.language?.text?.nilIfEmpty ?? "", pages: 0,
                         group: c.scanlator?.text?.nilIfEmpty, groupId: c.scanlator?.text?.nilIfEmpty,
                         published: c.updatedAt?.text.flatMap(Self.date), external: nil)
        }
        // Providers with several languages list them all together.
        let wanted = await MainActor.run { MangaStore.shared.language(for: id) }
        // Where the reader's language is missing, English beats a mix of all of them.
        func written(in code: String) -> [MangaDexClient.MangaDexChapter] {
            let codes = code == "es-la" ? ["es-la", "es-419"] : [code]
            return rows.filter { r in codes.contains { r.language.lowercased() == $0 || r.language.lowercased().hasPrefix($0 + "-") } }
        }
        if let mine = [wanted, "en"].lazy.map(written).first(where: { !$0.isEmpty }) { rows = mine }
        // `index` runs from the first chapter up; it orders what has no number.
        let index = Dictionary(answer.compactMap { c in c.id?.text.map { ($0, c.index?.text.flatMap(Double.init) ?? 0) } }, uniquingKeysWith: { a, _ in a })
        rows.sort { (index[$0.id] ?? 0) < (index[$1.id] ?? 0) }
        return MangaDexClient.onePerChapter(rows).map { c in
            MangaChapter(id: SuwayomiID.chapter(serverId, key, Self.encode(c.id)), chapter: c.number, title: c.title, pages: 0,
                         language: c.language, group: c.group, publishAt: c.published)
        }
    }

    func pageUrls(_ chapterId: String) async throws -> [String] {
        guard let c = SuwayomiID.decodeChapter(chapterId), let raw = Self.decode(c.key) else { return [] }
        let pages = (try await call("findChapterPages", [raw], as: [Page]?.self) ?? []).enumerated()
            .sorted { ($0.element.index?.text.flatMap(Double.init) ?? Double($0.offset)) < ($1.element.index?.text.flatMap(Double.init) ?? Double($1.offset)) }
            .map(\.element).filter { Self.isImage($0.url) }
        guard !pages.isEmpty else { throw MangaScriptError(message: "\(name) found no pages for this chapter.") }
        for p in pages { if let url = p.url, let h = p.headers, !h.isEmpty { MangaImageLoader.shared.setHeaders(h, for: [url]) } }
        return pages.compactMap(\.url)
    }

    @discardableResult
    func pushProgress(chapterId: String, page: Int, totalPages: Int, completed: Bool?) async -> Bool { true }
    func setLibrary(_ id: String, inLibrary: Bool) async throws {}

    /// Extensions name pictures by address; only public web addresses are loaded for them.
    private static func isImage(_ text: String?) -> Bool {
        guard let url = text.flatMap(URL.init(string:)), ["http", "https"].contains(url.scheme?.lowercased()), let host = url.host else { return false }
        return MangaScript.isPublic(host)
    }

    // MARK: Reading loose text

    /// "12", "012", "Chapter 12.5 - Title" → "12", "12", "12.5".
    static func number(_ text: String?) -> String? {
        guard let text else { return nil }
        if let n = Double(text.trimmingCharacters(in: .whitespaces)) { return MangaFormat.number(String(n)) }
        guard let r = text.range(of: #"(?i)(?:ch(?:apter|ap)?\.?|ep(?:isode)?\.?|#)\s*(\d+(?:\.\d+)?)"#, options: .regularExpression),
              let d = text[r].range(of: #"\d+(?:\.\d+)?"#, options: .regularExpression) else { return nil }
        return Double(text[r][d]).map { MangaFormat.number(String($0)) }
    }

    /// The part after the number: "Chapter 12 - The Deal" → "The Deal". nil when the title is only the number.
    static func name(_ title: String?) -> String? {
        guard let title else { return nil }
        let rest = title.replacingOccurrences(of: #"(?i)^\s*(?:vol(?:ume)?\.?\s*\d+\s*)?(?:ch(?:apter|ap)?\.?|ep(?:isode)?\.?|#)?\s*\d+(?:\.\d+)?\s*(?:[-–—:|.]\s*|$)"#,
                                              with: "", options: .regularExpression)
        return rest.trimmingCharacters(in: .whitespaces).nilIfEmpty
    }

    private static func date(_ text: String) -> Date? {
        if let d = TrackerHTTP.date(text) { return d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: String(text.prefix(10)))
    }
}
