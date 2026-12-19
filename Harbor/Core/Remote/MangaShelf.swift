import Foundation

/// The manga followed and read on this phone, the way a paired screen and the Pier account are told about it. Both go
/// through here, so a title taken off or read on either side is settled the same way.
@MainActor
final class MangaShelf: LibraryShelf {
    static let shared = MangaShelf()
    private init() { (space, removals) = Self.load() }

    private static let removalsKey = "tv.mangaRemovals", maxRemovals = 2000
    /// Whose removals these are.
    private var space: ProfileSpace
    private(set) var removals: LibraryRemovals

    private static func load() -> (ProfileSpace, LibraryRemovals) {
        let space = ProfileSpace.current
        return (space, LibraryRemovals(space.defaults.dictionary(forKey: removalsKey) as? [String: Double] ?? [:]))
    }
    /// Call after the person watching changes.
    func openSpace() { (space, removals) = Self.load() }

    static var now: Double { (Date().timeIntervalSince1970 * 1000).rounded() }

    @discardableResult
    private func keep(_ new: LibraryRemovals) -> Bool {
        let new = LibraryRemovals(new.kept(Self.maxRemovals, now: Self.now))
        guard new != removals else { return false }
        removals = new
        space.defaults.set(new.times, forKey: Self.removalsKey)
        return true
    }

    // MARK: Names

    /// MangaDex and extension titles have the same id everywhere. A Suwayomi server's are only known to this phone.
    static func shared(_ id: String) -> String? { LibraryTitle.isShared(id) ? id : nil }
    private static func names(_ id: String) -> [String] { LibraryTitle.names(shared(id), MangaTracking.shared.anilistId(id)) }

    static func title(_ id: String, title: String, cover: String?, at: Double) -> LibraryTitle? {
        let tracking = MangaTracking.shared, known = shared(id), al = tracking.anilistId(id)
        guard known != nil || al != nil else { return nil }
        // A server of the viewer's own serves its covers with a password.
        let cover = cover.flatMap { (known != nil || TVMangaLink.needsSource(id)) && $0.hasPrefix("https://") ? $0 : nil }
        return LibraryTitle(id: known, anilistID: al, malID: tracking.links[id]?.malId, title: title, cover: cover, at: at.rounded())
    }

    // MARK: Changes made here

    /// Remembers that a title was taken off a list (or put back), so the copies elsewhere don't undo it.
    func changed(_ mangaId: String, in list: LibraryTitle.List, removed: Bool) {
        var times = removals.times
        for name in Self.names(mangaId) { times[list.rawValue + "|" + name] = removed ? Self.now : nil }
        keep(LibraryRemovals(times))
    }

    // MARK: Telling

    func told(_ list: LibraryTitle.List) -> [LibraryTitle] {
        let store = MangaStore.shared
        var seen = Set<String>()
        func once(_ title: LibraryTitle) -> Bool { title.names.last.map { seen.insert($0).inserted } ?? false }
        switch list {
        case .follow:
            return store.favorites.compactMap { Self.title($0.id, title: $0.title, cover: $0.cover, at: $0.addedAt) }.filter(once)
        case .reading:
            return store.progress.compactMap { p in
                guard var title = Self.title(p.id, title: p.title, cover: p.cover, at: p.updatedAt) else { return nil }
                title.reading = .init(chapterID: Self.shared(p.chapterId), number: p.chapterNumber, label: p.chapterLabel,
                                      page: max(0, p.page - 1), pages: p.totalPages, isDone: p.completed == true)
                return title
            }.filter(once)
        }
    }

    // MARK: Taking

    func take(reading: [LibraryTitle], follows: [LibraryTitle], removals: LibraryRemovals, now: Double) {
        if takeIn(reading: reading, follows: follows, removals: removals, now: now) { TVMangaLink.shared.sync() }
    }

    /// Whether anything here changed.
    func takeIn(reading: [LibraryTitle], follows: [LibraryTitle], removals: LibraryRemovals, now: Double) -> Bool {
        let store = MangaStore.shared, tracking = MangaTracking.shared
        var isNew = keep(removals)
        var progress = LibraryIndex(store.progress.filter { !removals.isGone(.reading, Self.names($0.id), at: $0.updatedAt) }) { Self.names($0.id) }
        var favorites = LibraryIndex(store.favorites.filter { !removals.isGone(.follow, Self.names($0.id), at: $0.addedAt) }) { Self.names($0.id) }
        var read: [(mangaId: String, chapterId: String)] = []

        /// Where the title lives here: in its own source, else wherever its page finds it.
        func place(_ title: LibraryTitle) -> (id: String, source: String?)? {
            if let id = title.id, let source = id.firstIndex(of: "~").map({ String(id[..<$0]) }), store.server(source) != nil {
                if let al = title.anilistID { tracking.adopt(al, malId: title.malID, title: title.title, for: id) }
                return (id, source)
            }
            return title.anilistID.map { (TVMangaLink.unsourced + "\($0)", nil) }
        }
        tracking.together {
            for title in reading {
                let at = min(title.at, now), held = progress.held(title.names)
                // Half a second either way is the same moment, rounded.
                guard let r = title.reading, !removals.isGone(.reading, title.names, at: at),
                      !held.contains(where: { $0.updatedAt + 500 >= at }), let home = place(title) else { continue }
                let entry = MangaProgressEntry(id: home.id, title: title.title, cover: title.cover ?? held.lazy.compactMap(\.cover).first, sourceId: home.source,
                                               chapterId: home.source == nil ? "" : r.chapterID ?? "", chapterNumber: r.number, chapterLabel: r.label,
                                               page: r.isDone ? r.pages : min(r.page + 1, max(1, r.pages)), totalPages: r.pages, updatedAt: at, completed: r.isDone)
                progress.remove(title.names)
                progress.add(entry, names: title.names)
                if r.isDone, !entry.chapterId.isEmpty { read.append((home.id, entry.chapterId)) }
                if title.anilistID != nil, let n = r.number.flatMap(Double.init) { tracking.noteRead(r.isDone ? Int(n) : Int(n) - 1, series: tracking.series(home.id)) }
            }
            for title in follows {
                let at = min(title.at, now)
                guard !removals.isGone(.follow, title.names, at: at), !favorites.has(title.names), let home = place(title) else { continue }
                favorites.add(MangaFavEntry(id: home.id, title: title.title, cover: title.cover, sourceId: home.source, addedAt: at), names: title.names)
            }
            if store.adopt(progress: progress.all, favorites: favorites.all, read: read) { isNew = true }
        }
        return isNew
    }
}
