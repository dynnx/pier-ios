import Foundation
import Observation

/// Connects a source's manga to its AniList (and MyAnimeList) entry: finished chapters move the list forward,
/// and list entries open the right title in a source.
@MainActor
@Observable
final class MangaTracking {
    private(set) static var shared = MangaTracking()
    static func useActiveProfile() { shared = MangaTracking() }
    @ObservationIgnored private let space = ProfileSpace.current

    struct Link: Codable, Hashable {
        /// nil when the user said this title is not on AniList.
        var anilistId: Int?
        var malId: Int?
        var title: String?
        /// Picked by hand, so a source's own id never replaces it.
        var chosen = false
        /// The entry's country of origin, which says how it is laid out.
        var country: String?
    }

    private(set) var links: [String: Link] { didSet { MangaStore.shared.forgetNames() } }
    /// Chapters finished but not yet accepted by AniList: manga id → chapter number.
    private var pending: [String: Int]
    private static let linksFile = "manga-links.json"
    private static let pendingFile = "manga-pending.json"
    @ObservationIgnored private var isRetrying = false
    @ObservationIgnored private var isFilling = false
    @ObservationIgnored private var pushes: [String: Task<Void, Never>] = [:]

    private init() {
        links = Storage.load([String: Link].self, from: ProfileSpace.current.file(Self.linksFile)) ?? [:]
        pending = Storage.load([String: Int].self, from: ProfileSpace.current.file(Self.pendingFile)) ?? [:]
    }

    // MARK: Saving

    /// A library from elsewhere changes thousands of titles at once, and each file is written once for all of them.
    func together(_ work: () -> Void) {
        depth += 1
        work()
        depth -= 1
        guard depth == 0 else { return }
        if hasNewLinks { saveLinks() }
        if hasNewCarried { saveCarried() }
    }
    @ObservationIgnored private var depth = 0
    @ObservationIgnored private var hasNewLinks = false
    @ObservationIgnored private var hasNewCarried = false
    private func saveLinks() {
        hasNewLinks = depth > 0
        if depth == 0 { Storage.save(links, to: space.file(Self.linksFile)) }
    }
    private func saveCarried() {
        hasNewCarried = depth > 0
        if depth == 0 { space.defaults.set(carried, forKey: "manga.carried") }
    }

    // MARK: Matching

    /// The AniList entry of a title. One that came from elsewhere and has no source here yet is named after it.
    func anilistId(_ mangaId: String) -> Int? {
        links[mangaId]?.anilistId ?? (TVMangaLink.needsSource(mangaId) ? Int(mangaId.dropFirst(TVMangaLink.unsourced.count)) : nil)
    }

    func entry(for mangaId: String) -> AniListEntry? {
        anilistId(mangaId).flatMap { AniListLibrary.shared.entry($0, .manga) }
    }
    /// Chapters read according to the list, or to the same series read from another source.
    func listProgress(_ mangaId: String) -> Int? {
        guard let id = anilistId(mangaId) else { return nil }
        let e = entry(for: mangaId)
        guard e?.status != .repeating else { return nil }
        var done = e?.progress ?? 0
        done = max(done, carried["a:\(id)"] ?? 0)
        for p in MangaStore.shared.progress(ofSeries: "a:\(id)") where p.id != mangaId {
            let n = Int(p.chapterNumber.flatMap(Double.init) ?? 0)
            done = max(done, p.completed == true ? n : n - 1)
        }
        return done > 0 ? done : nil
    }

    /// How far a series was read in a source it has since been moved from.
    private var carried: [String: Int] = ProfileSpace.current.defaults.dictionary(forKey: "manga.carried") as? [String: Int] ?? [:]
    func noteRead(_ n: Int, series: String) {
        guard n > carried[series] ?? 0 else { return }
        carried[series] = n
        saveCarried()
    }
    /// Reading starts over: what another source had read no longer counts.
    func forgetCarried(_ series: String) {
        guard carried.removeValue(forKey: series) != nil else { return }
        saveCarried()
    }

    func choose(_ entry: AniListEntry?, for mangaId: String) {
        links[mangaId] = Link(anilistId: entry?.id, malId: entry?.malId, title: entry?.title, chosen: true, country: entry?.country)
        saveLinks()
    }

    /// MangaDex names the AniList entry itself. Other sources are matched by exact name only: a near miss would
    /// write progress to somebody else's series.
    @discardableResult
    func link(_ manga: MangaSummary) async -> Link? { Comics.shared.isComic(manga) ? nil : try? await match(manga) }

    /// nil when AniList has nothing by that name; throws when it couldn't be asked.
    private func match(_ manga: MangaSummary) async throws -> Link? {
        if let held = links[manga.id], held.chosen || held.anilistId != nil { return held }
        if let id = anilistId(manga.id) { return Link(anilistId: id, malId: manga.malId, title: manga.title) }
        var manga = manga
        // Titles reopened from the reading history carry only a name.
        if manga.serverId == MangaDexClient.serverId, manga.anilistId == nil, manga.malId == nil,
           let full = try await MangaDexClient.shared.detail(manga.id) { manga = full }
        var found: Link?
        if let id = manga.anilistId {
            found = Link(anilistId: id, malId: manga.malId, title: manga.title)
        } else {
            let hits = try await AniListStore.shared.search(manga.title, .manga)
            if let hit = hits.first(where: { manga.malId != nil ? $0.malId == manga.malId : $0.matches(title: manga.title) }) {
                found = Link(anilistId: hit.id, malId: hit.malId, title: hit.title, country: hit.country)
            } else if let mal = manga.malId {
                found = Link(anilistId: nil, malId: mal, title: manga.title)
            }
        }
        guard let found else { return nil }
        links[manga.id] = found
        saveLinks()
        return found
    }

    /// The same series in the sources it was already read, saved or favourited from; the latest read first.
    func known(_ anilistId: Int) -> [MangaSummary] {
        let store = MangaStore.shared
        let all = store.progress.map(\.summary) + store.favorites.map(\.summary) + MangaDownloads.shared.titles.map(\.manga)
        return all.filter { self.anilistId($0.id) == anilistId && store.server($0.serverId) != nil }
    }

    /// Ties a source's title to the AniList entry it was found for.
    func attach(_ e: AniListEntry, to mangaId: String) {
        if let held = links[mangaId], held.chosen || held.anilistId != nil {
            guard held.anilistId == e.id, held.country == nil, e.country != nil else { return }
            links[mangaId]?.country = e.country
            saveLinks()
            return
        }
        guard e.id > 0 else { return }
        links[mangaId] = Link(anilistId: e.id, malId: e.malId, title: e.title, country: e.country)
        saveLinks()
    }

    /// The Apple TV's match for a title, unless there is one here.
    func adopt(_ anilistId: Int, malId: Int?, title: String, for mangaId: String) {
        if let held = links[mangaId], held.chosen || held.anilistId != nil { return }
        links[mangaId] = Link(anilistId: anilistId, malId: malId, title: title)
        saveLinks()
    }

    /// One name for a series whichever source it is read from.
    func series(_ mangaId: String) -> String { anilistId(mangaId).map { "a:\($0)" } ?? mangaId }
    func country(_ mangaId: String) -> String? { links[mangaId]?.country }

    /// Titles matched before countries were kept, or by id alone, don't have one yet.
    func fillCountries() async {
        let ids = Array(Set(links.values.filter { $0.country == nil }.compactMap(\.anilistId)).prefix(50))
        guard !ids.isEmpty, !isFilling else { return }
        isFilling = true
        defer { isFilling = false }
        guard let found = try? await AniListStore.shared.countries(of: ids), !found.isEmpty else { return }
        for (id, link) in links where link.country == nil { links[id]?.country = link.anilistId.flatMap { found[$0] } }
        saveLinks()
    }

    /// AniList's page for a source's title, when it has one.
    func listing(for manga: MangaSummary) async -> AniListEntry? {
        guard let id = await link(manga)?.anilistId else { return nil }
        return await Self.full(id)
    }

    /// Everything AniList says about a title, from the user's list when it is there.
    static func full(_ id: Int) async -> AniListEntry? {
        if let mine = AniListLibrary.shared.entry(id, .manga) { return mine }
        return try? await AniListStore.shared.media(id, .manga)
    }

    // MARK: Progress

    var isOn: Bool {
        (AniListStore.shared.isConnected && AniListStore.shared.mangaSyncEnabled) || (MALStore.shared.isConnected && MALStore.shared.mangaSyncEnabled)
    }

    /// A chapter was finished or marked read. Several in a row become one write, for the furthest.
    func finished(_ chapter: MangaChapter, of manga: MangaSummary) {
        guard isOn, !Comics.shared.isComic(manga), let n = chapter.trackedNumber else { return }
        pending[manga.id] = max(pending[manga.id] ?? 0, n)
        Storage.save(pending, to: space.file(Self.pendingFile))
        pushes[manga.id]?.cancel()
        pushes[manga.id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            await self?.push(manga)
        }
    }

    private func push(_ manga: MangaSummary) async {
        guard let n = pending[manga.id] else { return }
        let link: Link?
        do { link = try await match(manga) } catch { return }   // offline: stays queued
        var ok = true
        if let id = link?.anilistId, AniListStore.shared.isConnected, AniListStore.shared.mangaSyncEnabled {
            ok = await AniListStore.shared.markRead(mediaId: id, chapter: n, title: manga.title)
        }
        if let id = link?.malId, MALStore.shared.isConnected, MALStore.shared.mangaSyncEnabled {
            ok = await MALStore.shared.markRead(malId: id, chapter: n, title: manga.title) && ok
        }
        if ok, pending[manga.id] == n {
            pending[manga.id] = nil
            Storage.save(pending, to: space.file(Self.pendingFile))
        }
    }

    /// Sends what couldn't be sent before (offline, or the service was down).
    func retryPending() async {
        guard isOn, !isRetrying else { return }
        isRetrying = true
        defer { isRetrying = false }
        let known = Dictionary(MangaStore.shared.progress.map { ($0.id, $0.summary) }, uniquingKeysWith: { a, _ in a })
        for id in Array(pending.keys) {
            if let manga = known[id] ?? links[id].map({ MangaSummary(id: id, title: $0.title ?? "", anilistId: $0.anilistId, malId: $0.malId) }) {
                await push(manga)
            }
        }
    }

    func forgetPending() {
        pending = [:]
        Storage.remove(space.file(Self.pendingFile))
    }
}
