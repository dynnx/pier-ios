import Foundation

// Port of desktop's Suwayomi provider (src/lib/manga/sources/suwayomi/*): the same REST (/api/v1) and
// GraphQL (/api/graphql) calls, the same REST-first transport pick with fallback, and the same id encoding.

struct SuwayomiError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
    static let unreachable = SuwayomiError(message: "The server did not respond.")
}

enum SuwayomiURL {
    private static let apiSuffixes = ["/api/v1", "/api/graphql", "/graphql", "/api"]

    /// base-url.ts `normalizeSuwayomiBase` + model.ts `makeServer`: strips trailing slashes and API path
    /// suffixes, and lifts `user:pass@` credentials out of the address.
    static func normalize(_ raw: String) -> (base: String, user: String?, pass: String?)? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard trimmed.range(of: #"^https?://.+"#, options: [.regularExpression, .caseInsensitive]) != nil,
              var comps = URLComponents(string: trimmed), let scheme = comps.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = comps.host, !host.isEmpty else { return nil }
        var path = comps.path
        var changed = true
        while changed {
            changed = false
            while path.hasSuffix("/") { path.removeLast() }
            let lower = path.lowercased()
            for s in apiSuffixes where lower.hasSuffix(s) {
                path = String(path.dropLast(s.count))
                changed = true
                break
            }
        }
        let user = comps.user?.nilIfEmpty, pass = comps.password
        comps.user = nil; comps.password = nil
        let port = comps.port.map { ":\($0)" } ?? ""
        return ("\(scheme)://\(host)\(port)\(path)", user, user == nil ? nil : (pass ?? ""))
    }
}

enum SuwayomiID {
    static func manga(_ sourceId: String, _ mangaId: String) -> String { "\(sourceId)~\(mangaId)" }
    static func chapter(_ sourceId: String, _ mangaId: String, _ key: String) -> String { "\(sourceId)~\(mangaId)~\(key)" }

    static func decodeManga(_ id: String) -> (sourceId: String, mangaId: String)? {
        guard let at = id.firstIndex(of: "~") else { return nil }
        let mangaId = String(id[id.index(after: at)...])
        guard !mangaId.isEmpty else { return nil }
        return (String(id[..<at]), mangaId)
    }

    static func decodeChapter(_ id: String) -> (sourceId: String, mangaId: String, key: String)? {
        let parts = id.components(separatedBy: "~")
        guard parts.count >= 3 else { return nil }
        let key = parts[2...].joined(separator: "~")
        guard !parts[1].isEmpty, !key.isEmpty else { return nil }
        return (parts[0], parts[1], key)
    }

    static func isDigits(_ s: String) -> Bool { !s.isEmpty && s.allSatisfy { $0.isASCII && $0.isNumber } }
}

struct SuwayomiProbe {
    enum Reason { case auth, notFound, unreachable, unsupported }
    var ok: Bool
    var name: String?
    var version: String?
    var reason: Reason?

    var message: String {
        switch reason {
        case .auth: "The server rejected the username or password."
        case .notFound: "No Suwayomi API was found at that address."
        case .unreachable: "Could not reach the server. Check the address and that this \(CastHere.name) can see it."
        case .unsupported: "That address answered, but not like a Suwayomi server."
        case nil: ok ? "Connected" : "Could not connect."
        }
    }
}

actor SuwayomiClient {
    enum Transport { case rest, graphql }
    enum Kind: String { case popular, latest, search
        var gql: String { rawValue.uppercased() }
    }
    private struct Page { var items: [[String: Any]]; var hasNext: Bool }
    private struct RawChapter {
        var key: String
        var number: Double?
        var name: String?
        var scanlator: String?
        var upload: Date?
        var pageCount: Int
        var downloaded: Bool
        var isRead: Bool
        var lastPageRead: Int?
    }

    nonisolated let serverId: String
    nonisolated let base: String
    nonisolated let authHeader: String?

    private var transport: Transport?
    private var sourceList: [SuwayomiSource]?
    private var cursors: [String: (page: Int, hasNext: Bool)] = [:]
    private var popularCache: (at: Date, items: [MangaSummary])?

    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 25
        c.httpMaximumConnectionsPerHost = 6
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    init(serverId: String, base: String, user: String?, password: String?) {
        self.serverId = serverId
        self.base = base
        if let user, !user.isEmpty {
            authHeader = "Basic " + Data("\(user):\(password ?? "")".utf8).base64EncodedString()
        } else {
            authHeader = nil
        }
    }

    // MARK: HTTP

    private func send(_ path: String, method: String = "GET", body: Data? = nil, contentType: String? = nil) async -> (Data, Int)? {
        guard let url = URL(string: base + path) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.httpBody = body
        if let contentType { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        if let authHeader { req.setValue(authHeader, forHTTPHeaderField: "Authorization") }
        guard let (data, resp) = try? await Self.session.data(for: req), let http = resp as? HTTPURLResponse else { return nil }
        return (data, http.statusCode)
    }

    private func getJSON(_ path: String) async -> Any? {
        guard let (data, status) = await send(path), (200..<300).contains(status) else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    private func ok(_ path: String, method: String = "GET") async -> Bool {
        guard let (_, status) = await send(path, method: method) else { return false }
        return (200..<300).contains(status)
    }

    /// The `data` member of a GraphQL response, nil when the request failed or carried none.
    private func gql(_ query: String, _ variables: [String: Any] = [:]) async -> [String: Any]? {
        guard let body = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let (data, status) = await send("/api/graphql", method: "POST", body: body, contentType: "application/json"),
              (200..<300).contains(status),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj["data"] as? [String: Any]
    }

    private func gqlData(_ query: String, _ variables: [String: Any] = [:]) async throws -> [String: Any] {
        guard let d = await gql(query, variables) else { throw SuwayomiError(message: "The server's GraphQL API failed.") }
        return d
    }

    // MARK: Loose JSON

    private static func str(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }
    private static func num(_ v: Any?) -> Double? {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }
    private static func flag(_ v: Any?) -> Bool { (v as? Bool) ?? ((v as? NSNumber)?.boolValue ?? false) }

    /// model.ts `toDateIso`: epoch milliseconds (number or digits) or a parseable date string.
    private static func date(_ v: Any?) -> Date? {
        if let n = v as? NSNumber { return n.doubleValue > 0 ? Date(timeIntervalSince1970: n.doubleValue / 1000) : nil }
        guard let s = (v as? String)?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if SuwayomiID.isDigits(s), let n = Double(s) { return n > 0 ? Date(timeIntervalSince1970: n / 1000) : nil }
        return DateParsing.parse(s)
    }

    private func absolute(_ path: String) -> String { path.hasPrefix("http") ? path : base + path }

    private func mapManga(_ sourceId: String, _ raw: [String: Any]) -> MangaSummary? {
        guard let mangaId = Self.str(raw["id"]) else { return nil }
        let author = (raw["author"] as? String)?.nilIfEmpty ?? (raw["artist"] as? String)?.nilIfEmpty
        return MangaSummary(id: SuwayomiID.manga(sourceId, mangaId),
                            title: (raw["title"] as? String) ?? "Untitled",
                            cover: base + "/api/v1/manga/\(mangaId)/thumbnail",
                            author: author,
                            status: (raw["status"] as? String)?.lowercased(),
                            description: (raw["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                            serverId: serverId)
    }

    // MARK: Transport

    private func restSourceList() async -> [[String: Any]]? { await getJSON("/api/v1/source/list") as? [[String: Any]] }
    private func gqlAvailable() async -> Bool { await gql("query { aboutServer { version } }") != nil }

    /// transport.ts `pickTransport`: REST when it lists sources, else GraphQL when it answers.
    private func pickTransport() async -> Transport {
        if let transport { return transport }
        let rest = await restSourceList()
        if let rest, !rest.isEmpty { transport = .rest; return .rest }
        if await gqlAvailable() { transport = .graphql; return .graphql }
        if rest != nil { transport = .rest }
        return .rest
    }

    /// transport.ts `withTransportFallback`: retry once on the other transport when it is reachable.
    private func withFallback<T>(_ run: (Transport) async throws -> T) async throws -> T {
        let first = await pickTransport()
        do {
            return try await run(first)
        } catch {
            let alt: Transport = first == .rest ? .graphql : .rest
            let altOK: Bool
            if alt == .rest { altOK = await restSourceList() != nil } else { altOK = await gqlAvailable() }
            guard altOK else { throw error }
            transport = alt
            return try await run(alt)
        }
    }

    // MARK: Sources

    func sources(refresh: Bool = false) async throws -> [SuwayomiSource] {
        if !refresh, let sourceList, !sourceList.isEmpty { return sourceList }
        let list: [SuwayomiSource] = try await withFallback { t in
            if t == .rest {
                guard let res = await self.restSourceList() else { throw SuwayomiError.unreachable }
                return res.compactMap { s in
                    guard let id = Self.str(s["id"]) else { return nil }
                    return SuwayomiSource(id: id, name: (s["name"] as? String) ?? (s["displayName"] as? String) ?? id,
                                          lang: (s["lang"] as? String) ?? "en",
                                          iconUrl: (s["iconUrl"] as? String).map { self.base + $0 },
                                          supportsLatest: Self.flag(s["supportsLatest"]), isNsfw: Self.flag(s["isNsfw"]),
                                          isLocal: Self.flag(s["isLocal"]))
                }
            }
            let data = await self.gql("query { sources { nodes { id name lang iconUrl supportsLatest isNsfw } } }")
            guard let nodes = (data?["sources"] as? [String: Any])?["nodes"] as? [[String: Any]] else {
                throw SuwayomiError(message: "The server did not list its sources.")
            }
            return nodes.compactMap { s in
                guard let id = Self.str(s["id"]) else { return nil }
                let lang = (s["lang"] as? String) ?? "en"
                return SuwayomiSource(id: id, name: (s["name"] as? String) ?? id, lang: lang,
                                      iconUrl: (s["iconUrl"] as? String).map { self.absolute($0) },
                                      supportsLatest: Self.flag(s["supportsLatest"]), isNsfw: Self.flag(s["isNsfw"]),
                                      isLocal: id == "0" || lang.lowercased() == "localsourcelang")
            }
        }
        if !list.isEmpty { sourceList = list }
        return list
    }

    private func sourceLang(_ sourceId: String) async -> String {
        let list = (try? await sources()) ?? []
        return list.first { $0.id == sourceId }?.lang ?? "en"
    }

    /// provider.ts `tags`: library categories, then the installed sources.
    func tags() async throws -> [MangaTag] {
        let sources = try await sources(refresh: true)
        let cats: [[String: Any]] = (try? await withFallback { t in
            if t == .rest {
                guard let list = await self.getJSON("/api/v1/category") as? [[String: Any]] else { throw SuwayomiError.unreachable }
                return list
            }
            let data = try await self.gqlData("query { categories { nodes { id name order } } }")
            guard let nodes = (data["categories"] as? [String: Any])?["nodes"] as? [[String: Any]] else { throw SuwayomiError.unreachable }
            return nodes
        }) ?? []
        let categoryTags: [MangaTag] = cats
            .filter { Self.str($0["id"]).map(SuwayomiID.isDigits) == true && $0["name"] is String }
            .sorted { (Self.num($0["order"]) ?? 0) < (Self.num($1["order"]) ?? 0) }
            .map { MangaTag(id: "category:" + (Self.str($0["id"]) ?? ""), name: ($0["name"] as? String) ?? "", group: "Categories") }
        let sourceTags = sources.map { s -> MangaTag in
            let name = s.lang.lowercased() == "localsourcelang" ? "Local Source"
                : (!s.lang.isEmpty && s.lang != "en" ? "\(s.name) (\(s.lang.uppercased()))" : s.name)
            return MangaTag(id: s.id, name: name, group: "Sources")
        }
        return categoryTags + sourceTags
    }

    // MARK: Browse

    private func pageList(_ res: Any?) -> Page {
        if let d = res as? [String: Any] {
            return Page(items: (d["mangaList"] as? [[String: Any]]) ?? [], hasNext: Self.flag(d["hasNextPage"]))
        }
        return Page(items: (res as? [[String: Any]]) ?? [], hasNext: false)
    }

    /// provider.ts `browse` with model.ts' page cursors: offset 0 restarts at page 1.
    func browse(_ sourceId: String, _ kind: Kind, offset: Int, query: String = "") async throws -> [MangaSummary] {
        let key = "\(sourceId)|\(kind.rawValue)|\(query)"
        let page: Int
        if offset == 0 {
            cursors[key] = nil
            page = 1
        } else if let c = cursors[key] {
            guard c.hasNext else { return [] }
            page = c.page + 1
        } else {
            page = 1 + offset / 24
        }
        let res: Page = try await withFallback { t in
            if t == .rest {
                let path: String
                if kind == .search {
                    let q = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? query
                    path = "/api/v1/source/\(sourceId)/search?searchTerm=\(q)&pageNum=\(page)"
                } else {
                    path = "/api/v1/source/\(sourceId)/\(kind == .latest ? "latest" : "popular")/\(page)"
                }
                guard let json = await self.getJSON(path) else { throw SuwayomiError.unreachable }
                return self.pageList(json)
            }
            guard SuwayomiID.isDigits(sourceId) else { return Page(items: [], hasNext: false) }
            let q = """
            mutation($page: Int!, $query: String) {
              fetchSourceManga(input: { source: "\(sourceId)", type: \(kind.gql), page: $page, query: $query }) {
                hasNextPage
                mangas { id title thumbnailUrl author artist status description }
              }
            }
            """
            let data = try await self.gqlData(q, ["page": page, "query": kind == .search ? query : NSNull()])
            guard let payload = data["fetchSourceManga"] as? [String: Any] else {
                throw SuwayomiError(message: "The server returned an unexpected answer.")
            }
            return Page(items: (payload["mangas"] as? [[String: Any]]) ?? [], hasNext: Self.flag(payload["hasNextPage"]))
        }
        cursors[key] = (page, res.hasNext)
        return res.items.compactMap { mapManga(sourceId, $0) }
    }

    private func popularSlice(_ sourceId: String, cap: Int) async -> [MangaSummary] {
        var out: [MangaSummary] = []
        var offset = 0
        for _ in 0..<3 {
            guard let items = try? await browse(sourceId, .popular, offset: offset), !items.isEmpty else { break }
            out += items
            offset += items.count
            if out.count >= cap { break }
        }
        return out
    }

    /// provider.ts `mergedPopular`: the first pages of every source's popular list, each source given an
    /// equal share of 150 titles, shuffled so extensions interleave. Cached for five minutes.
    func mergedPopular(refresh: Bool = false) async throws -> [MangaSummary] {
        if !refresh, let c = popularCache, Date().timeIntervalSince(c.at) < 300 { return c.items }
        let list = Array(try await sources().prefix(20))
        guard !list.isEmpty else { popularCache = (Date(), []); return [] }
        let cap = Int((150.0 / Double(list.count)).rounded(.up))
        var seen = Set<String>()
        var out: [MangaSummary] = []
        await withTaskGroup(of: [MangaSummary].self) { group in
            var next = 0
            while next < min(4, list.count) {
                let id = list[next].id
                group.addTask { await self.popularSlice(id, cap: cap) }
                next += 1
            }
            for await items in group {
                for m in items where seen.insert(m.id).inserted { out.append(m) }
                if next < list.count, out.count < 150 {
                    let id = list[next].id
                    group.addTask { await self.popularSlice(id, cap: cap) }
                    next += 1
                }
            }
        }
        out.shuffle()
        popularCache = (Date(), out)
        return out
    }

    /// A saved category's titles (both endpoints return the whole list at once).
    func categoryManga(_ tagId: String, query: String = "") async throws -> [MangaSummary] {
        let id = String(tagId.dropFirst("category:".count))
        guard SuwayomiID.isDigits(id) else { return [] }
        let list: [[String: Any]] = try await withFallback { t in
            if t == .rest {
                guard let l = await self.getJSON("/api/v1/category/\(id)") as? [[String: Any]] else { throw SuwayomiError.unreachable }
                return l
            }
            let q = "query($id: Int!) { category(id: $id) { mangas { nodes { id title thumbnailUrl author artist status description sourceId } } } }"
            let data = try await self.gqlData(q, ["id": Int(id) ?? 0])
            guard let nodes = ((data["category"] as? [String: Any])?["mangas"] as? [String: Any])?["nodes"] as? [[String: Any]] else {
                throw SuwayomiError.unreachable
            }
            return nodes
        }
        let lower = query.lowercased()
        var seen = Set<String>()
        return list.compactMap { m -> MangaSummary? in
            let sourceId = Self.str(m["sourceId"]) ?? Self.str((m["source"] as? [String: Any])?["id"]) ?? ""
            guard let s = mapManga(sourceId, m), lower.isEmpty || s.title.lowercased().contains(lower),
                  seen.insert(s.id).inserted else { return nil }
            return s
        }
    }

    /// provider.ts `browseSearch`: the first search page of every source, four at a time, handed over as
    /// each source answers. Throws only when every source failed.
    func searchEverySource(_ query: String, onChunk: @escaping @Sendable ([MangaSummary]) async -> Void) async throws {
        let list = try await sources()
        guard !list.isEmpty else { return }
        var successes = 0
        await withTaskGroup(of: [MangaSummary]?.self) { group in
            var next = 0
            while next < min(4, list.count) {
                let id = list[next].id
                group.addTask { try? await self.browse(id, .search, offset: 0, query: query) }
                next += 1
            }
            for await items in group {
                if Task.isCancelled { group.cancelAll(); break }
                if let items {
                    successes += 1
                    if !items.isEmpty { await onChunk(items) }
                }
                if next < list.count {
                    let id = list[next].id
                    group.addTask { try? await self.browse(id, .search, offset: 0, query: query) }
                    next += 1
                }
            }
        }
        if !Task.isCancelled, successes == 0 { throw SuwayomiError(message: "Every source on this server failed to search.") }
    }

    // MARK: Library

    func library() async throws -> [MangaSummary] {
        let list: [[String: Any]] = try await withFallback { t in
            if t == .rest {
                let direct = await self.getJSON("/api/v1/library")
                if let a = direct as? [[String: Any]] { return a }
                if let a = (direct as? [String: Any])?["mangaList"] as? [[String: Any]] { return a }
                guard let cats = await self.getJSON("/api/v1/category") as? [[String: Any]] else {
                    if direct == nil { throw SuwayomiError.unreachable }
                    return []
                }
                var merged: [[String: Any]] = []
                var seen = Set<String>()
                for cat in cats {
                    guard let cid = Self.str(cat["id"]) else { continue }
                    let res = await self.getJSON("/api/v1/category/\(cid)")
                    let arr = (res as? [[String: Any]]) ?? ((res as? [String: Any])?["manga"] as? [[String: Any]]) ?? []
                    for m in arr {
                        guard let id = Self.str(m["id"]), seen.insert(id).inserted else { continue }
                        merged.append(m)
                    }
                }
                return merged
            }
            let q = "query { mangas(condition: { inLibrary: true }) { nodes { id title thumbnailUrl author artist status description sourceId } } }"
            guard let data = await self.gql(q) else { throw SuwayomiError.unreachable }
            return ((data["mangas"] as? [String: Any])?["nodes"] as? [[String: Any]]) ?? []
        }
        return list.compactMap { mapManga(Self.str($0["sourceId"]) ?? "", $0) }
    }

    func setLibrary(_ id: String, inLibrary: Bool) async throws {
        guard let p = SuwayomiID.decodeManga(id) else { return }
        try await withFallback { t in
            let done: Bool
            if t == .rest {
                done = await self.ok("/api/v1/manga/\(p.mangaId)/library", method: inLibrary ? "GET" : "DELETE")
            } else if SuwayomiID.isDigits(p.mangaId) {
                let q = "mutation($id: Int!, $inLibrary: Boolean!) { updateManga(input: { id: $id, patch: { inLibrary: $inLibrary } }) { manga { id } } }"
                let data = await self.gql(q, ["id": Int(p.mangaId) ?? 0, "inLibrary": inLibrary])
                done = ((data?["updateManga"] as? [String: Any])?["manga"] as? [String: Any])?["id"] != nil
            } else {
                done = false
            }
            if !done { throw SuwayomiError(message: "The server did not update its library.") }
        }
    }

    // MARK: Title

    func detail(_ id: String) async throws -> MangaSummary? {
        guard let p = SuwayomiID.decodeManga(id) else { return nil }
        let raw: [String: Any]? = try await withFallback { t in
            if t == .rest {
                if let full = await self.getJSON("/api/v1/manga/\(p.mangaId)/full") as? [String: Any] { return full }
                guard let basic = await self.getJSON("/api/v1/manga/\(p.mangaId)") else { throw SuwayomiError.unreachable }
                return basic as? [String: Any]
            }
            guard SuwayomiID.isDigits(p.mangaId) else { return nil }
            let fields = "id title thumbnailUrl author artist status description sourceId"
            let data = await self.gql("query { manga(id: \(p.mangaId)) { \(fields) initialized } }")
            let cached = data?["manga"] as? [String: Any]
            if let cached, (cached["initialized"] as? Bool) != false { return cached }
            let fq = "mutation { fetchMangaAndChapters(input: { id: \(p.mangaId), fetchManga: true, fetchChapters: false }) { manga { \(fields) } } }"
            let fdata = await self.gql(fq)
            if data == nil, fdata == nil { throw SuwayomiError.unreachable }
            return ((fdata?["fetchMangaAndChapters"] as? [String: Any])?["manga"] as? [String: Any]) ?? cached
        }
        return raw.flatMap { mapManga(p.sourceId, $0) }
    }

    private func mapGqlChapters(_ list: [[String: Any]]) -> [RawChapter] {
        list.compactMap { ch in
            guard let key = Self.str(ch["sourceOrder"]), SuwayomiID.isDigits(key) else { return nil }
            let cn = Self.num(ch["chapterNumber"]), pc = Self.num(ch["pageCount"])
            return RawChapter(key: key, number: cn.flatMap { $0 >= 0 ? $0 : nil }, name: (ch["name"] as? String)?.nilIfEmpty,
                              scanlator: (ch["scanlator"] as? String)?.nilIfEmpty, upload: Self.date(ch["uploadDate"]),
                              pageCount: pc.flatMap { $0 >= 0 ? Int($0) : nil } ?? 0, downloaded: Self.flag(ch["isDownloaded"]),
                              isRead: (ch["isRead"] as? Bool) == true, lastPageRead: Self.num(ch["lastPageRead"]).map { Int($0) })
        }
    }

    func chapters(_ id: String, refresh: Bool = false) async throws -> [MangaChapter] {
        guard let p = SuwayomiID.decodeManga(id) else { return [] }
        let raw: [RawChapter] = try await withFallback { t in
            if t == .rest {
                let path = "/api/v1/manga/\(p.mangaId)/chapters"
                var json: Any?
                if refresh { json = await self.getJSON(path + "?onlineFetch=true") }
                if json == nil { json = await self.getJSON(path) }
                guard let json else { throw SuwayomiError.unreachable }
                return ((json as? [[String: Any]]) ?? []).compactMap { ch in
                    guard let key = Self.str(ch["index"]) else { return nil }
                    let cn = Self.num(ch["chapterNumber"])
                    return RawChapter(key: key, number: cn.flatMap { $0 >= 0 ? $0 : nil }, name: (ch["name"] as? String)?.nilIfEmpty,
                                      scanlator: (ch["scanlator"] as? String)?.nilIfEmpty, upload: Self.date(ch["uploadDate"]),
                                      pageCount: Self.num(ch["pageCount"]).map { Int($0) } ?? 0, downloaded: Self.flag(ch["downloaded"]),
                                      isRead: (ch["read"] as? Bool) == true, lastPageRead: Self.num(ch["lastPageRead"]).map { Int($0) })
                }
            }
            guard SuwayomiID.isDigits(p.mangaId) else { return [] }
            let fields = "id sourceOrder name chapterNumber scanlator uploadDate pageCount isDownloaded isRead lastPageRead"
            let data = await self.gql("query { chapters(condition: { mangaId: \(p.mangaId) }) { nodes { \(fields) } } }")
            let cached = (data?["chapters"] as? [String: Any])?["nodes"] as? [[String: Any]]
            if !refresh, let cached, !cached.isEmpty { return self.mapGqlChapters(cached) }
            let fdata = await self.gql("mutation { fetchChapters(input: { mangaId: \(p.mangaId) }) { chapters { \(fields) } } }")
            if data == nil, fdata == nil { throw SuwayomiError.unreachable }
            if let fetched = (fdata?["fetchChapters"] as? [String: Any])?["chapters"] as? [[String: Any]] {
                return self.mapGqlChapters(fetched)
            }
            if let cached { return self.mapGqlChapters(cached) }
            throw SuwayomiError(message: "The server returned an unexpected answer.")
        }
        let lang = await sourceLang(p.sourceId)
        var mapped = raw.map { c in
            MangaChapter(id: SuwayomiID.chapter(p.sourceId, p.mangaId, c.key),
                         chapter: c.number.map { $0 == $0.rounded() ? String(Int($0)) : String($0) },
                         title: c.name, pages: c.pageCount, language: lang, group: c.scanlator, publishAt: c.upload,
                         downloaded: c.downloaded, serverRead: c.isRead, serverPage: c.lastPageRead)
        }
        // provider.ts `mapChapters`: ascending by number when every chapter has one.
        if mapped.count > 1, mapped.allSatisfy({ $0.chapter != nil }) {
            mapped.sort { (Double($0.chapter ?? "") ?? 0) < (Double($1.chapter ?? "") ?? 0) }
        }
        return mapped
    }

    /// graphql.ts `gqlChapterIdForIndex`: the database id of a manga-scoped chapter index.
    private func gqlChapterId(_ mangaId: String, _ index: String) async throws -> String {
        let bad = SuwayomiError(message: "The server could not identify that chapter.")
        guard SuwayomiID.isDigits(mangaId), SuwayomiID.isDigits(index) else { throw bad }
        let data = try await gqlData("query { chapters(condition: { mangaId: \(mangaId), sourceOrder: \(index) }) { nodes { id mangaId sourceOrder } } }")
        guard let nodes = (data["chapters"] as? [String: Any])?["nodes"] as? [[String: Any]], nodes.count == 1,
              Self.str(nodes[0]["mangaId"]) == mangaId, Self.str(nodes[0]["sourceOrder"]) == index,
              let id = Self.str(nodes[0]["id"]), SuwayomiID.isDigits(id) else { throw bad }
        return id
    }

    func pageUrls(_ chapterId: String) async throws -> [String] {
        guard let p = SuwayomiID.decodeChapter(chapterId) else { return [] }
        return try await withFallback { t in
            if t == .rest {
                guard let ch = await self.getJSON("/api/v1/manga/\(p.mangaId)/chapter/\(p.key)") as? [String: Any] else {
                    throw SuwayomiError.unreachable
                }
                guard let count = Self.num(ch["pageCount"]).map({ Int($0) }), count > 0 else { return [] }
                return (0..<count).map { self.base + "/api/v1/manga/\(p.mangaId)/chapter/\(p.key)/page/\($0)" }
            }
            let id = try await self.gqlChapterId(p.mangaId, p.key)
            let data = try await self.gqlData("mutation { fetchChapterPages(input: { chapterId: \(id) }) { pages } }")
            guard let pages = (data["fetchChapterPages"] as? [String: Any])?["pages"] as? [Any] else {
                throw SuwayomiError(message: "The server returned an unexpected answer.")
            }
            return pages.compactMap { $0 as? String }.filter { !$0.isEmpty }.map { self.absolute($0) }
        }
    }

    /// sync.ts `pushChapterProgress`: GraphQL first, REST PATCH as the fallback. `page` is zero-based.
    /// Only ever sets "read", never clears it, so a chapter finished elsewhere stays finished.
    @discardableResult
    func pushProgress(chapterId: String, page: Int, totalPages: Int, completed: Bool?) async -> Bool {
        guard let p = SuwayomiID.decodeChapter(chapterId) else { return false }
        let finished = completed ?? (totalPages > 0 && page >= totalPages - 1)
        let last = max(0, page)
        if let id = try? await gqlChapterId(p.mangaId, p.key) {
            let patch = finished ? "isRead: true, lastPageRead: $last" : "lastPageRead: $last"
            let q = "mutation($id: Int!, $last: Int!) { updateChapter(input: { id: $id, patch: { \(patch) } }) { chapter { id isRead lastPageRead } } }"
            let data = await gql(q, ["id": Int(id) ?? 0, "last": last])
            if ((data?["updateChapter"] as? [String: Any])?["chapter"] as? [String: Any])?["id"] != nil { return true }
        }
        guard SuwayomiID.isDigits(p.mangaId), SuwayomiID.isDigits(p.key) else { return false }
        var form = "lastPageRead=\(last)"
        if finished { form += "&read=true" }
        guard let (_, status) = await send("/api/v1/manga/\(p.mangaId)/chapter/\(p.key)", method: "PATCH",
                                           body: Data(form.utf8), contentType: "application/x-www-form-urlencoded") else { return false }
        return (200..<300).contains(status)
    }

    // MARK: Probe

    private func gqlAbout() async -> (name: String?, version: String?)? {
        guard let v = await gql("query { aboutServer { name version } }")?["aboutServer"] as? [String: Any] else { return nil }
        return (v["name"] as? String, v["version"] as? String)
    }

    /// api.ts `testConnection` + `classifyFailure`.
    func probe() async -> SuwayomiProbe {
        if await pickTransport() == .rest {
            if let about = await getJSON("/api/v1/settings/about") as? [String: Any] {
                return SuwayomiProbe(ok: true, name: about["name"] as? String, version: about["version"] as? String)
            }
            if await restSourceList() != nil { return SuwayomiProbe(ok: true) }
        } else if let info = await gqlAbout() {
            return SuwayomiProbe(ok: true, name: info.name, version: info.version)
        }
        transport = nil
        guard let (_, status) = await send("/api/v1/settings/about") else { return SuwayomiProbe(ok: false, reason: .unreachable) }
        if status == 401 || status == 403 { return SuwayomiProbe(ok: false, reason: .auth) }
        if status == 404 {
            if let info = await gqlAbout() { return SuwayomiProbe(ok: true, name: info.name, version: info.version) }
            return SuwayomiProbe(ok: false, reason: .notFound)
        }
        return SuwayomiProbe(ok: false, reason: .unsupported)
    }
}
