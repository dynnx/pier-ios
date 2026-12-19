import Foundation
import Observation

/// Manga state: the Suwayomi servers the user added, favourites, reading progress and reader preferences.
/// Mirrors desktop's manga sources / manga-favorites / manga-progress stores. Sources are MangaDex (built in)
/// and any Suwayomi servers the user adds.
@Observable
@MainActor
final class MangaStore {
    private(set) static var shared = MangaStore()
    static func useActiveProfile() { shared = MangaStore() }
    @ObservationIgnored private let space = ProfileSpace.current

    /// Desktop's CONTINUE_READING_LIMIT.
    static let continueLimit = 24

    /// Every source: MangaDex unless it was switched off, the installed extensions, then the user's own servers.
    var servers: [MangaServer] { (usesMangaDex ? [MangaDexClient.server] : []) + MangaExtensionStore.shared.servers + ForeignAddons.shared.mangaServers + ownServers + OwnServerStore.shared.mangaServers
        + (usesFreeComics ? [FreeComicsSource.server] : []) }
    /// The sources asked for manga, and those asked for comics. One that holds both is in each.
    var mangaSources: [MangaServer] { servers.filter { Comics.shared.holds($0.id).fits(.manga) } }
    var comicSources: [MangaServer] { servers.filter { Comics.shared.holds($0.id).fits(.comics) } }
    /// Suwayomi servers the user added.
    private(set) var ownServers: [MangaServer] = []
    var usesMangaDex: Bool {
        didSet {
            space.defaults.set(usesMangaDex, forKey: "manga.usesMangaDex")
            if !servers.contains(where: { $0.id == activeServerId }) { activeServerId = servers.first?.id ?? "" }
        }
    }
    /// The free comics library, which needs no setup.
    var usesFreeComics: Bool {
        didSet {
            space.defaults.set(usesFreeComics, forKey: "manga.usesFreeComics")
            if !servers.contains(where: { $0.id == activeServerId }) { activeServerId = servers.first?.id ?? "" }
        }
    }
    /// Titles read in another language than the usual one: manga id → language code.
    private(set) var titleLanguages: [String: String] = [:]
    var activeServerId: String {
        didSet { space.defaults.set(activeServerId, forKey: Self.activeKey) }
    }
    private(set) var favorites: [MangaFavEntry] = [] { didSet { forgetNames() } }
    /// Layouts picked by hand, and ones worked out from a title's pages; by series.
    private(set) var layouts: [String: MangaReaderMode] = [:]
    private(set) var seenLayouts: [String: MangaReaderMode] = [:]
    /// Chapters finished per day, by `dayKey`.
    private(set) var readingLog: [String: Int] = ProfileSpace.current.defaults.dictionary(forKey: "manga.readingLog") as? [String: Int] ?? [:]
    /// Newest first.
    private(set) var progress: [MangaProgressEntry] = [] { didSet { forgetNames() } }
    /// Pages marked to come back to, newest first.
    private(set) var bookmarks: [MangaBookmark] = []
    /// Manga id → chapter ids marked read on this device.
    private(set) var readChapters: [String: [String]] = [:]
    var prefs: MangaReaderPrefs {
        didSet { if let d = try? JSONEncoder().encode(prefs) { space.defaults.set(d, forKey: Self.prefsKey) } }
    }

    private static let activeKey = "manga.activeServer"
    private static let prefsKey = "manga.readerPrefs"
    private static let serversFile = "manga-servers.json"
    private static let favoritesFile = "manga-favorites.json"
    private static let progressFile = "manga-progress.json"
    private static let readFile = "manga-read.json"
    private static let bookmarksFile = "manga-bookmarks.json"

    @ObservationIgnored private var clients: [String: SuwayomiClient] = [:]
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var pushTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var chapterCache: [String: [MangaChapter]] = [:]

    private init() {
        ownServers = Storage.load([MangaServer].self, from: ProfileSpace.current.file(Self.serversFile)) ?? []
        usesMangaDex = ProfileSpace.current.defaults.object(forKey: "manga.usesMangaDex") as? Bool ?? true
        usesFreeComics = ProfileSpace.current.defaults.object(forKey: "manga.usesFreeComics") as? Bool ?? true
        titleLanguages = ProfileSpace.current.defaults.dictionary(forKey: "manga.titleLanguages") as? [String: String] ?? [:]
        func modes(_ key: String) -> [String: MangaReaderMode] {
            (ProfileSpace.current.defaults.dictionary(forKey: key) as? [String: String] ?? [:]).compactMapValues(MangaReaderMode.init)
        }
        layouts = modes("manga.layouts")
        seenLayouts = modes("manga.seenLayouts")
        favorites = Storage.load([MangaFavEntry].self, from: ProfileSpace.current.file(Self.favoritesFile)) ?? []
        progress = (Storage.load([MangaProgressEntry].self, from: ProfileSpace.current.file(Self.progressFile)) ?? []).sorted { $0.updatedAt > $1.updatedAt }
        readChapters = Storage.load([String: [String]].self, from: ProfileSpace.current.file(Self.readFile)) ?? [:]
        bookmarks = Storage.load([MangaBookmark].self, from: ProfileSpace.current.file(Self.bookmarksFile)) ?? []
        activeServerId = ProfileSpace.current.defaults.string(forKey: Self.activeKey) ?? ""
        prefs = ProfileSpace.current.defaults.data(forKey: Self.prefsKey)
            .flatMap { try? JSONDecoder().decode(MangaReaderPrefs.self, from: $0) } ?? MangaReaderPrefs()
        if !servers.contains(where: { $0.id == activeServerId }) { activeServerId = servers.first?.id ?? "" }
        syncImageAuth()
    }

    // MARK: Servers

    var activeServer: MangaServer? { servers.first { $0.id == activeServerId } ?? servers.first }

    func server(_ id: String) -> MangaServer? { servers.first { $0.id == id } }

    func client(for serverId: String) -> (any MangaSourceClient)? {
        if serverId == MangaDexClient.serverId { return MangaDexClient.shared }
        if serverId == FreeComicsSource.serverId { return FreeComicsSource.shared }
        if serverId.hasPrefix(MangaExtensionStore.prefix) { return MangaExtensionStore.shared.client(for: serverId) }
        if serverId.hasPrefix(ForeignAddons.mangaPrefix) { return ForeignAddons.shared.mangaClient(serverId) }
        if let c = clients[serverId] { return c }
        if let own = OwnServerStore.shared.mangaClient(serverId) { return own }
        guard let s = ownServers.first(where: { $0.id == serverId }) else { return nil }
        let c = SuwayomiClient(serverId: s.id, base: s.baseUrl, user: s.username, password: MangaKeychain.get(s.id))
        clients[serverId] = c
        return c
    }

    /// The client that owns a title: its recorded server, else the active one.
    func client(owning manga: MangaSummary) -> (any MangaSourceClient)? {
        if manga.serverId == FreeComicsSource.serverId || manga.serverId.hasPrefix(MangaExtensionStore.prefix) || manga.serverId.hasPrefix(ForeignAddons.mangaPrefix) { return client(for: manga.serverId) }   // its ids mean nothing elsewhere
        if TVMangaLink.needsSource(manga.id) { return nil }
        return client(for: manga.serverId) ?? activeServer.flatMap { client(for: $0.id) }
    }

    /// Checks the address against a live server, then saves it and makes it the active source.
    /// Returns the probe so the caller can show why it failed.
    func addServer(name: String, address: String, username: String, password: String) async -> SuwayomiProbe {
        guard let n = SuwayomiURL.normalize(address) else { return SuwayomiProbe(ok: false, reason: .notFound) }
        let user = username.trimmingCharacters(in: .whitespaces).nilIfEmpty ?? n.user
        let pass = username.trimmingCharacters(in: .whitespaces).isEmpty ? (n.pass ?? "") : password
        // Desktop's id: "custom-suwayomi-" + the credential-free address, slugged, at most 72 characters.
        let slug = n.base.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
        let id = String("custom-suwayomi-\(slug)".prefix(72))
        let probe = await SuwayomiClient(serverId: id, base: n.base, user: user, password: pass).probe()
        guard probe.ok else { return probe }
        let server = MangaServer(id: id, name: name.trimmingCharacters(in: .whitespaces).nilIfEmpty ?? probe.name ?? n.base,
                                 baseUrl: n.base, username: user)
        if user != nil { MangaKeychain.set(pass, for: id) } else { MangaKeychain.remove(id) }
        ownServers.removeAll { $0.id == id }
        ownServers.append(server)
        clients[id] = nil
        activeServerId = id
        persistServers()
        return probe
    }

    func removeServer(_ id: String) {
        guard id != MangaDexClient.serverId else { usesMangaDex = false; return }
        guard id != FreeComicsSource.serverId else { usesFreeComics = false; return }
        if id.hasPrefix(MangaExtensionStore.prefix) { MangaExtensionStore.shared.remove(String(id.dropFirst(MangaExtensionStore.prefix.count))); return }
        if id.hasPrefix(ForeignAddons.mangaPrefix) { ForeignAddons.shared.remove(String(id.dropFirst(ForeignAddons.mangaPrefix.count))); return }
        if OwnServerStore.shared.server(id) != nil { OwnServerStore.shared.remove(id); return }
        ownServers.removeAll { $0.id == id }
        clients[id] = nil
        MangaKeychain.remove(id)
        if activeServerId == id { activeServerId = servers.first?.id ?? "" }
        persistServers()
    }

    /// An extension was added, removed, updated or switched.
    func sourcesChanged() {
        if !servers.contains(where: { $0.id == activeServerId }) { activeServerId = servers.first?.id ?? "" }
        forgetChapters()
    }

    private func persistServers() {
        Storage.save(ownServers, to: space.file(Self.serversFile))
        syncImageAuth()
    }

    /// Covers and pages are served by the Suwayomi server itself, so its basic-auth header goes with them.
    private func syncImageAuth() {
        var map: [String: String] = [:]
        for s in ownServers {
            guard let user = s.username, !user.isEmpty else { continue }
            let pass = MangaKeychain.get(s.id) ?? ""
            map[s.baseUrl] = "Basic " + Data("\(user):\(pass)".utf8).base64EncodedString()
        }
        MangaImageLoader.shared.setAuth(map)
    }

    // MARK: Chapters (memory cache so the reader and the title page share one list)

    func language(for mangaId: String) -> String { titleLanguages[mangaId] ?? prefs.language }

    func setLanguage(_ code: String, for mangaId: String) {
        titleLanguages[mangaId] = code == prefs.language ? nil : code
        chapterCache[mangaId] = nil
        space.defaults.set(titleLanguages, forKey: "manga.titleLanguages")
    }

    /// The reading language changed, so every cached chapter list is for the wrong one.
    func forgetChapters() { chapterCache = [:] }

    func cachedChapters(_ mangaId: String) -> [MangaChapter]? { chapterCache[mangaId] }

    func chapters(for manga: MangaSummary, refresh: Bool = false) async throws -> [MangaChapter] {
        // Offline only what is saved can be opened, so going on to the next chapter skips the rest.
        if OfflineMode.shared.isOn {
            let local = MangaDownloads.shared.chapters(of: manga.id)
            if !local.isEmpty { return local }
        }
        if !refresh, let hit = chapterCache[manga.id], !hit.isEmpty { return hit }
        guard let client = client(owning: manga) else { throw SuwayomiError(message: "The source this title came from is no longer added.") }
        do {
            let list = try await client.chapters(manga.id, refresh: refresh)
            if !list.isEmpty { chapterCache[manga.id] = list }
            return list
        } catch {
            // Offline: what is saved on the device can still be read.
            let local = MangaDownloads.shared.chapters(of: manga.id)
            if !local.isEmpty { return local }
            throw error
        }
    }

    // MARK: Favourites

    /// A favourite stays one whichever source it is opened from.
    func isFavorite(_ id: String) -> Bool {
        guard !favorites.isEmpty else { return false }
        let tracking = MangaTracking.shared
        let names = favoriteNames ?? Set(favorites.flatMap { [$0.id, tracking.series($0.id)] })
        favoriteNames = names
        return names.contains(id) || names.contains(tracking.series(id))
    }
    /// Where a series stands, in whichever sources it was read. Asked for every chapter of a list.
    func progress(ofSeries series: String) -> [MangaProgressEntry] {
        guard !progress.isEmpty else { return [] }
        let all = progressBySeries ?? Dictionary(grouping: progress) { MangaTracking.shared.series($0.id) }
        progressBySeries = all
        return all[series] ?? []
    }
    /// A library brought from elsewhere can hold thousands of titles, so these are looked up, not searched.
    @ObservationIgnored private var favoriteNames: Set<String>?
    @ObservationIgnored private var progressBySeries: [String: [MangaProgressEntry]]?
    /// Call when the lists, or what their titles are matched to, change.
    func forgetNames() { (favoriteNames, progressBySeries) = (nil, nil) }

    /// Toggles a favourite and mirrors it into the Suwayomi server's own library, as desktop does.
    func toggleFavorite(_ manga: MangaSummary) {
        let adding = !isFavorite(manga.id)
        if adding {
            favorites.insert(MangaFavEntry(id: manga.id, title: manga.title, cover: manga.cover,
                                           sourceId: manga.serverId.nilIfEmpty ?? activeServer?.id,
                                           addedAt: Date().timeIntervalSince1970 * 1000), at: 0)
        } else {
            let tracking = MangaTracking.shared, key = tracking.series(manga.id)
            favorites.removeAll { $0.id == manga.id || tracking.series($0.id) == key }
        }
        Storage.save(favorites, to: space.file(Self.favoritesFile))
        TVMangaLink.shared.changed(manga.id, in: .follow, removed: !adding)
        if let client = client(owning: manga) {
            Task { try? await client.setLibrary(manga.id, inLibrary: adding) }
        }
    }

    // MARK: Bookmarks

    func isBookmarked(_ chapterId: String, page: Int) -> Bool { bookmarks.contains { $0.chapterId == chapterId && $0.page == page } }

    /// Marks a page, or takes the mark away. `page` counts from zero.
    func toggleBookmark(manga: MangaSummary, chapter: MangaChapter, page: Int, of total: Int) {
        if isBookmarked(chapter.id, page: page) { bookmarks.removeAll { $0.chapterId == chapter.id && $0.page == page } }
        else { bookmarks.insert(MangaBookmark(manga: manga, chapterId: chapter.id, chapterLabel: chapter.label, page: page, totalPages: total, addedAt: Date()), at: 0) }
        Storage.save(bookmarks, to: space.file(Self.bookmarksFile))
    }
    func removeBookmark(_ bookmark: MangaBookmark) {
        bookmarks.removeAll { $0.id == bookmark.id }
        Storage.save(bookmarks, to: space.file(Self.bookmarksFile))
    }

    // MARK: Progress

    func progressEntry(_ mangaId: String) -> MangaProgressEntry? { progress.first { $0.id == mangaId } }

    /// Desktop's `resumePageForChapter`: the zero-based page to reopen a chapter at, when it is the one in progress.
    func resumePage(mangaId: String, chapterId: String) -> Int? {
        guard let e = progressEntry(mangaId), e.chapterId == chapterId, e.completed != true else { return nil }
        return max(0, e.page - 1)
    }

    func isRead(_ mangaId: String, _ chapter: MangaChapter) -> Bool {
        if chapter.serverRead || (readChapters[mangaId]?.contains(chapter.id) ?? false) { return true }
        // Read somewhere else, according to AniList.
        guard let n = chapter.chapter.flatMap(Double.init), let done = MangaTracking.shared.listProgress(mangaId) else { return false }
        return n <= Double(done)
    }

    /// Desktop's `recordMangaProgress`: moves the title to the front of the continue list, marks the chapter
    /// read when completed, and pushes the position to the server after a 1.5 s pause.
    func record(manga: MangaSummary, chapter: MangaChapter, page: Int, totalPages: Int, completed: Bool) {
        guard !manga.id.isEmpty, !manga.title.isEmpty else { return }
        let entry = MangaProgressEntry(id: manga.id, title: manga.title, cover: manga.cover,
                                       sourceId: manga.serverId.nilIfEmpty ?? activeServer?.id,
                                       chapterId: chapter.id, chapterNumber: chapter.chapter, chapterLabel: chapter.label,
                                       page: page, totalPages: totalPages,
                                       updatedAt: Date().timeIntervalSince1970 * 1000, completed: completed)
        progress.removeAll { $0.id == manga.id }
        progress.insert(entry, at: 0)
        mergeSources()
        CloudSync.shared.changedLibrary()
        if completed {
            let isNew = !(readChapters[manga.id]?.contains(chapter.id) ?? false)
            setRead(manga.id, chapter.id, true, save: false)
            if isNew {
                readingLog[Self.dayKey(Date()), default: 0] += 1
                space.defaults.set(readingLog, forKey: "manga.readingLog")
                MangaTracking.shared.finished(chapter, of: manga)
                MangaDownloads.shared.finished(chapter, of: manga)
            }
        }
        scheduleSave()

        guard let client = client(owning: manga) else { return }
        let key = chapter.id
        pushTasks[key]?.cancel()
        pushTasks[key] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            await client.pushProgress(chapterId: key, page: max(0, page - 1), totalPages: totalPages, completed: completed)
            self?.pushTasks[key] = nil
        }
    }

    nonisolated static func dayKey(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
    /// Days in a row with a finished chapter, up to today or yesterday.
    var readingStreak: Int {
        let cal = Calendar.current
        var day = Date(), n = 0
        if readingLog[Self.dayKey(day)] == nil { day = cal.date(byAdding: .day, value: -1, to: day) ?? day }
        while readingLog[Self.dayKey(day)] != nil { n += 1; day = cal.date(byAdding: .day, value: -1, to: day) ?? .distantPast }
        return n
    }

    func removeProgress(_ mangaId: String) {
        let tracking = MangaTracking.shared, key = tracking.series(mangaId)
        progress.removeAll { $0.id == mangaId || tracking.series($0.id) == key }
        tracking.forgetCarried(key)
        scheduleSave()
        TVMangaLink.shared.changed(mangaId, in: .reading, removed: true)
    }

    /// Takes over what this phone and the Apple TV agreed on. Servers and lists hear nothing of it: the device it was
    /// read on has told them.
    @discardableResult
    func adopt(progress newProgress: [MangaProgressEntry], favorites newFavorites: [MangaFavEntry], read: [(mangaId: String, chapterId: String)]) -> Bool {
        var isNew = false
        let newProgress = newProgress.sorted { $0.updatedAt > $1.updatedAt }, tracking = MangaTracking.shared
        if newProgress != progress {
            let kept = Set(newProgress.map { tracking.series($0.id) })
            isNew = true
            tracking.together { for gone in progress.map({ tracking.series($0.id) }) where !kept.contains(gone) { tracking.forgetCarried(gone) } }
            progress = newProgress
            mergeSources()
        }
        let newFavorites = newFavorites.sorted { $0.addedAt > $1.addedAt }
        if newFavorites != favorites {
            isNew = true
            favorites = newFavorites
            Storage.save(favorites, to: space.file(Self.favoritesFile))
        }
        for r in read { setRead(r.mangaId, r.chapterId, true, save: false) }
        scheduleSave()
        return isNew
    }

    func setRead(_ mangaId: String, _ chapterId: String, _ read: Bool, save: Bool = true) {
        var list = readChapters[mangaId] ?? []
        if read {
            guard !list.contains(chapterId) else { return }
            list.insert(chapterId, at: 0)
        } else {
            guard list.contains(chapterId) else { return }
            list.removeAll { $0 == chapterId }
        }
        readChapters[mangaId] = list.isEmpty ? nil : list
        if save { scheduleSave() }
    }

    /// Marks everything up to and including a chapter as read; the trackers hear of the last one only.
    func markRead(upTo chapter: MangaChapter, in chapters: [MangaChapter], of manga: MangaSummary) {
        guard let i = chapters.firstIndex(where: { $0.id == chapter.id }) else { return }
        var list = readChapters[manga.id] ?? []
        let have = Set(list)
        list += chapters[...i].map(\.id).filter { !have.contains($0) }
        readChapters[manga.id] = list
        if let e = progressEntry(manga.id), let here = chapters.firstIndex(where: { $0.id == e.chapterId }), here <= i { moveOn(manga.id, past: chapter) }
        scheduleSave()
        MangaTracking.shared.finished(chapter, of: manga)
    }

    /// The chapter in progress was marked read, so reading goes on after it. The title keeps its place on the shelf.
    private func moveOn(_ mangaId: String, past chapter: MangaChapter) {
        guard let i = progress.firstIndex(where: { $0.id == mangaId }) else { return }
        var e = progress[i]
        if e.chapterId != chapter.id { e.totalPages = max(1, chapter.pages) }
        e.chapterId = chapter.id
        e.chapterNumber = chapter.chapter
        e.chapterLabel = chapter.label
        e.page = e.totalPages
        e.completed = true
        progress[i] = e
    }

    /// nil goes back to the automatic layout.
    func setLayout(_ mode: MangaReaderMode?, for mangaId: String) {
        layouts[MangaTracking.shared.series(mangaId)] = mode
        space.defaults.set(layouts.mapValues(\.rawValue), forKey: "manga.layouts")
    }
    /// Layouts by series, as linked devices have them; nil for the automatic one.
    func adoptLayouts(_ changes: [String: MangaReaderMode?]) {
        var next = layouts
        for (series, mode) in changes { next[series] = mode }
        guard next != layouts else { return }
        layouts = next
        space.defaults.set(layouts.mapValues(\.rawValue), forKey: "manga.layouts")
    }
    func noteLayout(_ mode: MangaReaderMode, for mangaId: String) {
        seenLayouts[MangaTracking.shared.series(mangaId)] = mode
        space.defaults.set(seenLayouts.mapValues(\.rawValue), forKey: "manga.seenLayouts")
    }
    /// One entry per series, where it was read last; what was finished in another source stays marked.
    func mergeSources() {
        let tracking = MangaTracking.shared
        var seen: Set<String> = [], kept: [MangaProgressEntry] = []
        tracking.together {
            for p in progress {
                let series = tracking.series(p.id)
                if seen.insert(series).inserted { kept.append(p); continue }
                if let n = p.chapterNumber.flatMap(Double.init) { tracking.noteRead(p.completed == true ? Int(n) : Int(n) - 1, series: series) }
            }
        }
        guard kept.count != progress.count else { return }
        progress = kept
        scheduleSave()
    }

    /// Sources caught sending pages in the wrong order. They are never picked by themselves.
    private(set) var shuffledServers = MangaRecommendation.shuffled.union(ProfileSpace.current.defaults.stringArray(forKey: "manga.shuffled") ?? [])

    /// Pages named by number that don't come in that order. Names that aren't numbers say nothing either way.
    func noteOrder(of pages: [URL], from serverId: String) {
        let names = pages.compactMap { Int($0.deletingPathExtension().lastPathComponent) }
        guard !shuffledServers.contains(serverId), names.count == pages.count, names.count >= 8, Set(names).count == names.count,
              let low = names.min(), let high = names.max(), high - low == names.count - 1,
              zip(names, names.dropFirst()).filter({ $0 > $1 }).count > names.count / 4 else { return }
        shuffledServers.insert(serverId)
        space.defaults.set(Array(shuffledServers), forKey: "manga.shuffled")
    }

    func layout(for mangaId: String) -> MangaReaderMode? { layouts[MangaTracking.shared.series(mangaId)] }

    /// Marks a chapter read from the chapter list and tells the server (which only ever sets "read").
    func markRead(manga: MangaSummary, chapter: MangaChapter, read: Bool) {
        setRead(manga.id, chapter.id, read)
        if read, progressEntry(manga.id)?.chapterId == chapter.id { moveOn(manga.id, past: chapter) }
        if read { MangaTracking.shared.finished(chapter, of: manga) }
        guard read, let client = client(owning: manga) else { return }
        Task { await client.pushProgress(chapterId: chapter.id, page: max(0, chapter.pages - 1), totalPages: chapter.pages, completed: true) }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Writes progress now (call when the reader closes).
    func flush() {
        saveTask?.cancel()
        Storage.save(progress, to: space.file(Self.progressFile))
        Storage.save(readChapters, to: space.file(Self.readFile))
    }
}
