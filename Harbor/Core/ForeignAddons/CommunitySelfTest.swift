#if DEBUG
import Foundation

/// `-debugRoute communitytest`: adds a few add-ons of every community list, looks for a free title with each, opens it
/// as far as the list of pages or streams, and takes the add-on away again.
/// `-communityLinks "https://…,https://…"` tries what is at these links instead (the first three of a list).
@MainActor
enum CommunitySelfTest {
    private static func say(_ text: String) { print("[Community] \(text)") }

    static var opens: ((VideoSitesRoute) -> Void)?

    static func run() async {
        let links = (UserDefaults.standard.string(forKey: "communityLinks") ?? "").split(separator: ",").map(String.init)
        if links.isEmpty { await lists() } else { for link in links { await self.link(link) } }
        say("done")
    }

    /// `-communityKind books` tries one kind alone, with more add-ons of it.
    private static let only = CommunityKind(rawValue: UserDefaults.standard.string(forKey: "communityKind") ?? "")

    private static func lists() async {
        let lists = CommunityLists.shared
        await lists.load()
        say("lists that failed: \(lists.failed)")
        if only == .comics {
            for id in (UserDefaults.standard.string(forKey: "comicItems") ?? "").split(separator: ",").map(String.init) {
                say("free comic \(id): " + (await result {
                    let free = FreeComicsClient(), issues = try await free.issues(of: id)
                    guard let first = issues.first else { return "no chapters" }
                    let pages = try await free.pages(identifier: id, issue: first.id)
                    return "OK \(issues.count) chapters, \(pages.count) pages in “\(first.name)”, first picture \(pages.first?.lastPathComponent ?? "none")"
                }))
            }
        }
        for kind in only.map({ [$0] }) ?? CommunityKind.allCases {
            let all = lists.search("", kind: kind, language: CommunityLists.mine, adult: false)
            for (family, group) in Dictionary(grouping: all, by: { $0.family + " " + $0.format }).sorted(by: { $0.key < $1.key }) {
                var worked = 0
                for a in group.prefix(only == nil ? 8 : 30) where worked < 2 {
                    let answer = await result { try await open(a, kind) }
                    say("\(kind.rawValue) | \(family) | \(a.name): \(answer)")
                    if answer.hasPrefix("OK") { worked += 1 }
                }
                if worked == 0 { say("\(kind.rawValue) | \(family): NONE of \(min(8, group.count)) worked, \(group.count) in the list") }
            }
        }
    }

    private static func link(_ typed: String) async {
        guard let address = await ForeignAddons.formats.address(typed) else { return say("\(typed): not an address") }
        do {
            let found = try await ForeignAddons.formats.lookUp(address, web: ForeignWeb(limit: ForeignWeb.limit("lnreader")))
            say("\(address): \(found.entries.count) entries, \(Set(found.entries.map(\.format)).sorted())")
            if found.entries.isEmpty { say("site: " + (await result { try await site(address) })) }
            let wanted = UserDefaults.standard.string(forKey: "communityName")
            for e in found.entries.filter({ wanted == nil || $0.name == wanted }).prefix(3) { say("\(e.format) | \(e.name): " + (await result { try await open(e, from: address, kind: e.kind == .streams ? e.animeOnly ? .anime : .video : .manga) })) }
        } catch { say("\(address): FAILED \(error.localizedDescription)") }
    }

    private static func result(_ work: @escaping @MainActor () async throws -> String) async -> String {
        let start = Date()
        do {
            let text = try await work()
            return text + String(format: " (%.0f s)", Date().timeIntervalSince(start))
        } catch { return "failed: \(error.localizedDescription)" }
    }

    private static func site(_ address: String) async throws -> String {
        guard case .offer(let offer) = try await VideoSites.sites.look(address, installed: []) else { return "no site there" }
        let sites = VideoSites.shared, had = sites.site(offer.site.id) != nil
        try await sites.add(offer)
        defer { if !had, opens == nil { sites.remove(offer.site.id) } }
        let runner = sites.runner(offer.site)
        say("home: " + (await result { "\(try await runner.home().items.count) rows" }))
        let found = try await runner.search("Big Buck Bunny").items
        guard let video = found.first(where: { $0.kind == .video }) else { return "nothing found (\(found.count) rows)" }
        say("video \(video.url), YouTube's player: \(YouTubeVideo.id(ofLink: video.url) ?? "no")")
        opens?(.video(site: offer.site.id, item: video))
        let v = try await runner.video(video.url)
        return v.choices.isEmpty ? "found, doesn't play: \(v.problem ?? "no reason")" : "OK \(found.count) found, \(v.choices.count) qualities"
    }

    private static func open(_ a: CommunityAddon, _ kind: CommunityKind) async throws -> String {
        switch a.format {
        case "grayjay":
            return try await site(a.address)
        case "seanime-manga":
            let store = MangaExtensionStore.shared
            guard let one = try await store.lookUp(a.address).first(where: { $0.id == a.entryId }) else { return "not at its address" }
            let had = store.installed.contains { $0.id == one.id }
            try await store.install(one, makeActive: false)
            defer { if !had { store.remove(one.id) } }
            guard let client = store.client(for: MangaExtensionStore.prefix + one.id) else { return "needs settings first" }
            var found: [MangaSummary] = []
            for word in ["Pepper", "Alice"] where found.isEmpty { found = try await client.browse(client.serverId, .search, offset: 0, query: word) }
            guard !found.isEmpty else { return "nothing found" }
            var chapters: [MangaChapter] = []
            for title in found.prefix(5) where chapters.isEmpty { chapters = try await client.chapters(title.id, refresh: true) }
            guard let chapter = chapters.last else { return "\(found.count) found, no chapters" }
            let pages = try await client.pageUrls(chapter.id)
            return pages.isEmpty ? "\(found.count) found, \(chapters.count) chapters, no pages" : "OK \(found.count) found, \(chapters.count) chapters, \(pages.count) pages"
        default:
            guard let entry = CommunityLists.shared.entry(a) else { return "not in its list" }
            return try await open(entry, from: a.listAddress, kind: kind)
        }
    }

    private static func open(_ entry: ForeignEntry, from list: String, kind: CommunityKind) async throws -> String {
        if let problem = entry.problem { return "can't run here: \(problem)" }
        let store = ForeignAddons.shared, had = store.addon(entry.key) != nil
        try await store.add(entry, from: list)
        defer { if !had { store.remove(entry.key) } }
        guard let there = store.addon(entry.key) else { return "not added" }
        if store.needsSetup(there) { return "needs settings first" }
        let plugin = store.plugin(there), web = ForeignAddons.web(entry)
        if entry.kind == .manga, let client = store.mangaClient(ForeignAddons.mangaPrefix + there.id) {
            say("as shown: " + (await result { "\(try await client.browse("", .search, offset: 0, query: "Pepper").count) found" }))
            say("popular as shown: " + (await result { "\(try await client.browse(ForeignMangaClient.popular, .popular, offset: 0, query: "").count) titles" }))
            say("waiting for a check: \(SiteCheckList.shared.waiting.map(\.id))")
        }
        if entry.kind == .streams {
            // Night of the Living Dead (1968) is free; the first Astro Boy (1963) stands for an anime.
            var film = MetaItem(id: "tt0063350", type: "movie", name: "Night of the Living Dead"), show = MetaItem(id: "kitsu:2507", type: "series", name: "Astro Boy")
            (film.releaseInfo, show.releaseInfo) = ("1968", "1963")
            let title = kind == .anime || entry.animeOnly
                ? ForeignStreams.Title(meta: show, video: Video(id: "kitsu:2507:1", season: 1, episode: 1), ids: ["kitsu:2507:1"])
                : ForeignStreams.Title(meta: film, video: nil, ids: ["tt0063350", "tmdb:10331"])
            let rows = try await plugin.streams(await ForeignStreams.request(title), limit: 40, web: web)
            return rows.isEmpty ? "answered, no streams" : "OK \(rows.count) streams, \(rows.filter { $0.infoHash != nil }.count) torrents"
        }
        var found: [ForeignTitle] = []
        for word in kind == .books ? ["Alice", "Pride"] : ["Pepper", "Alice"] where found.isEmpty { found = try await plugin.search(word, offset: 0, web: web) }
        guard !found.isEmpty else { return "nothing found" }
        // Some titles are listed without anything to read.
        var chapters: [ForeignChapter] = []
        for title in found.prefix(5) where chapters.isEmpty { chapters = try await plugin.chapters(title.id) }
        guard let chapter = chapters.last else { return "\(found.count) found, no chapters" }
        if kind == .books {
            let text = try await plugin.content(chapter.id, web: web).text
            return text.isEmpty ? "\(found.count) found, \(chapters.count) chapters, no text" : "OK \(found.count) found, \(chapters.count) chapters, \(text.count) letters"
        }
        let pages = try await plugin.pages(chapter.id, web: web)
        return pages.isEmpty ? "\(found.count) found, \(chapters.count) chapters, no pages" : "OK \(found.count) found, \(chapters.count) chapters, \(pages.count) pages"
    }

    /// `-debugExtension <file>`: puts the extensions written out in a file in place, without a web address.
    static func putDebugExtension() async {
        guard let path = UserDefaults.standard.string(forKey: "debugExtension"), let text = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        do {
            for entry in try await ForeignAddons.formats.entries(in: text, at: "https://example.com/list.json") { try await ForeignAddons.shared.put(entry); say("put \(entry.name)") }
        } catch { say("put failed: \(error.localizedDescription)") }
    }
}

extension ForeignAddons {
    fileprivate func put(_ listed: ForeignEntry) async throws {
        var entry = listed
        guard let code = entry.code else { throw ForeignError(message: "no code in the file") }
        (entry.code, entry.manifestUrl, entry.codeUrl) = (nil, nil, nil)
        try await keep(entry, code: code, from: nil)
    }
}
#endif
