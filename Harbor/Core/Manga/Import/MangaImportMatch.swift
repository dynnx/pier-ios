import Foundation

/// AniList's entry for a title, as far as an import needs it.
struct ImportMatch: Equatable, Sendable {
    var id: Int
    var malID: Int?
    var title: String
    var altTitles: [String] = []
    var cover: String?
    var popularity = 0
    var isAdult = false
    var isNovel = false
}

struct MatchedManga: Equatable, Sendable { var from: ImportedManga; var to: ImportMatch }

struct ImportMatches: Equatable, Sendable {
    var matched: [MatchedManga] = []
    /// Nobody knows these by that name.
    var missing: [ImportedManga] = []
    /// Found, but Pier doesn't show adult titles or novels among its manga.
    var hidden: [ImportedManga] = []
}

/// Where titles are looked up.
struct ImportLookups: Sendable {
    enum Kind: String, Sendable { case anilist = "id_in", mal = "idMal_in" }
    /// Up to 50 ids in one request.
    var byID: @Sendable (Kind, [Int]) async throws -> [ImportMatch]
    /// AniList ids of what carries exactly this name elsewhere. Quick, so asked first.
    var idsByName: @Sendable (String) async throws -> [Int]
    /// AniList's own search. Slow: it allows about 30 names a minute.
    var search: @Sendable (String) async throws -> [ImportMatch]
}

enum MangaImportMatcher {
    static func match(_ titles: [ImportedManga], _ lookups: ImportLookups,
                      onProgress: @Sendable (_ done: Int, _ total: Int) async -> Void = { _, _ in }) async throws -> ImportMatches {
        var found: [Int: ImportMatch] = [:], known: [Int: ImportMatch] = [:], lost = 0

        func lookUp(_ kind: ImportLookups.Kind, _ ids: [Int]) async throws -> [ImportMatch] {
            var seen = Set<Int>(), out: [ImportMatch] = []
            let asked = ids.filter { seen.insert($0).inserted && (kind == .mal || known[$0] == nil) }
            for at in stride(from: 0, to: asked.count, by: 50) {
                try Task.checkCancellation()
                out += try await lookups.byID(kind, Array(asked[at..<min(at + 50, asked.count)]))
            }
            for one in out { known[one.id] = one }
            return out
        }

        // What the other app was tracking says for certain which title it is.
        _ = try await lookUp(.anilist, titles.compactMap(\.al))
        for (i, one) in titles.enumerated() { found[i] = one.al.flatMap { known[$0] } }
        let byMAL = Dictionary(try await lookUp(.mal, titles.indices.filter { found[$0] == nil }.compactMap { titles[$0].mal }).compactMap { one in one.malID.map { ($0, one) } }) { $1 }
        for (i, one) in titles.enumerated() where found[i] == nil { found[i] = one.mal.flatMap { byMAL[$0] } }
        await onProgress(found.count, titles.count)

        var unsure: [Int] = [], waiting: [(at: Int, ids: [Int])] = []
        let unknown = titles.indices.filter { found[$0] == nil }
        for (n, i) in unknown.enumerated() {
            try Task.checkCancellation()
            waiting.append((i, try await lookups.idsByName(titles[i].title)))
            guard waiting.count == 20 || n == unknown.count - 1 else { continue }
            _ = try await lookUp(.anilist, waiting.flatMap(\.ids))
            for one in waiting {
                if let match = best(one.ids.compactMap { known[$0] }) { found[one.at] = match } else { unsure.append(one.at) }
            }
            waiting = []
            await onProgress(found.count, titles.count)
        }
        var missing = Set<Int>()
        for i in unsure {
            try Task.checkCancellation()
            let wanted = Set(([titles[i].title] + titles[i].altTitles).map(MangaTitleKey.of)).subtracting([""])
            let answers = try await lookups.search(titles[i].title)
            if let match = best(answers.filter { ([$0.title] + $0.altTitles).contains { wanted.contains(MangaTitleKey.of($0)) } }) { found[i] = match }
            else { missing.insert(i); lost += 1 }
            await onProgress(found.count + lost, titles.count)
        }

        var out = ImportMatches()
        for (i, one) in titles.enumerated() {
            guard let to = found[i] else { out.missing.append(one); continue }
            if to.isAdult || to.isNovel { out.hidden.append(one) } else { out.matched.append(MatchedManga(from: one, to: to)) }
        }
        return out
    }

    /// Names are shared now and then; the one most people mean is the better guess.
    private static func best(_ matches: [ImportMatch]) -> ImportMatch? {
        let comics = matches.filter { !$0.isNovel }
        return (comics.isEmpty ? matches : comics).max { $0.popularity < $1.popularity }
    }
}

extension ImportLookups {
    static let live = ImportLookups(
        byID: { kind, ids in
            try await ask("query ($ids: [Int]) { Page(perPage: 50) { media(type: MANGA, \(kind.rawValue): $ids) { \(fields) } } }", .ids(ids))
        },
        idsByName: { name in
            do { return try await MangaDexClient.shared.anilistIDs(named: name) } catch is CancellationError { throw CancellationError() } catch {
                // AniList's own search is asked instead.
                return []
            }
        },
        search: { name in
            try await ask("query ($name: String) { Page(perPage: 15) { media(type: MANGA, search: $name, sort: SEARCH_MATCH) { \(fields) } } }", .name(name))
        })

    private enum Asked: Sendable { case ids([Int]), name(String) }
    private static let fields = "id idMal isAdult synonyms format popularity title { romaji english native } coverImage { extraLarge large }"

    /// Asked without the viewer's sign-in. AniList says how long to wait when it has had enough; an import can wait.
    private static func ask(_ query: String, _ asked: Asked) async throws -> [ImportMatch] {
        let variables: [String: Any] = switch asked { case .ids(let ids): ["ids": ids]; case .name(let name): ["name": name] }
        for turn in 0... {
            let answer: TrackerResponse
            do {
                answer = try await TrackerHTTP.send(URL(string: "https://graphql.anilist.co")!, method: "POST", body: .json(["query": query, "variables": variables]))
            } catch TrackerError.unreachable where turn < 3 {
                // The phone was locked for a moment, or moved to another network.
                try await Task.sleep(for: .seconds(3))
                continue
            }
            if answer.status == 429, turn < 5 {
                try await Task.sleep(for: .seconds(min(max(answer.retryAfter, 1), 90) + 0.5))
                continue
            }
            guard answer.ok, let page = (answer.dict["data"] as? [String: Any])?["Page"] as? [String: Any] else { throw TrackerError.http(answer.status, "") }
            return (page["media"] as? [[String: Any]] ?? []).compactMap(match)
        }
        throw TrackerError.unreachable
    }
    private static func match(_ media: [String: Any]) -> ImportMatch? {
        guard let id = media["id"] as? Int, let titles = media["title"] as? [String: Any] else { return nil }
        let names = ["english", "romaji", "native"].compactMap { (titles[$0] as? String)?.nilIfEmpty }
        guard let title = names.first else { return nil }
        let cover = media["coverImage"] as? [String: Any]
        return ImportMatch(id: id, malID: media["idMal"] as? Int, title: title, altTitles: Array(names.dropFirst()) + (media["synonyms"] as? [String] ?? []),
                           cover: cover?["extraLarge"] as? String ?? cover?["large"] as? String, popularity: media["popularity"] as? Int ?? 0,
                           isAdult: media["isAdult"] as? Bool == true, isNovel: media["format"] as? String == "NOVEL")
    }
}
