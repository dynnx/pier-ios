import Foundation
import Observation

/// What a source holds. It decides on which side of the Manga tab its titles are.
enum MangaHolds: String, CaseIterable {
    case manga, comics, both

    var title: String {
        switch self {
        case .manga: "Manga"
        case .comics: "Comics"
        case .both: "Both"
        }
    }
    func fits(_ side: ReadingSide) -> Bool { self == .both || self == (side == .comics ? .comics : .manga) }
}

/// The two sides of the Manga tab.
enum ReadingSide: String, CaseIterable {
    case manga, comics
    var title: String { self == .comics ? "Comics" : "Manga" }
}

/// Which sources and titles are comics, and how those are read. Everything here stays on the device.
@Observable
@MainActor
final class Comics {
    static let shared = Comics()
    nonisolated static let holdsKey = "harbor.manga.sourceholds.v1"
    private static let sideKey = "manga.side"
    private static let directionsKey = "manga.reader.comicDirections"
    @ObservationIgnored private let defaults = UserDefaults.standard

    /// The side the Manga tab shows.
    var side: ReadingSide { didSet { defaults.set(side.rawValue, forKey: Self.sideKey) } }
    /// What the reader said a source holds: source id → manga, comics or both.
    private(set) var chosen: [String: String]
    /// Which way the pages turn, where that was changed or had to be remembered: manga id → "ltr" or "rtl".
    private(set) var directions: [String: String]

    private init() {
        side = defaults.string(forKey: Self.sideKey).flatMap(ReadingSide.init) ?? .manga
        chosen = defaults.dictionary(forKey: Self.holdsKey) as? [String: String] ?? [:]
        directions = defaults.dictionary(forKey: Self.directionsKey) as? [String: String] ?? [:]
    }

    // MARK: Sources

    /// What a source holds unless the reader says otherwise.
    private func guess(_ id: String) -> MangaHolds {
        func told(_ name: String, _ site: String?, _ about: String?) -> MangaHolds {
            ComicSource.isComic(name: name, site: site, about: about) ? .comics : .manga
        }
        if id == FreeComicsSource.serverId { return .comics }
        if id.hasPrefix(MangaExtensionStore.prefix) {
            guard let e = MangaExtensionStore.shared.installed.first(where: { $0.serverId == id }) else { return .manga }
            return told(e.manifest.name, e.manifest.website, e.manifest.description)
        }
        if id.hasPrefix(ForeignAddons.mangaPrefix) {
            return ForeignAddons.shared.addon(String(id.dropFirst(ForeignAddons.mangaPrefix.count))).map { told($0.entry.name, nil, $0.entry.description) } ?? .manga
        }
        // Komga, Kavita and feeds hold whatever was put on them.
        return OwnServerStore.shared.server(id) == nil ? .manga : .both
    }

    func holds(_ id: String) -> MangaHolds { chosen[id].flatMap(MangaHolds.init) ?? guess(id) }

    func set(_ holds: MangaHolds, for id: String) {
        guard holds != self.holds(id) else { return }
        chosen[id] = holds == guess(id) ? nil : holds.rawValue
        defaults.set(chosen, forKey: Self.holdsKey)
    }

    /// Whether it can be changed: MangaDex and the free library hold one kind.
    func canChange(_ id: String) -> Bool { id != MangaDexClient.serverId && id != FreeComicsSource.serverId }

    // MARK: Titles

    private static func source(_ mangaID: String) -> String? { SuwayomiID.decodeManga(mangaID)?.sourceId }

    /// Tells which of many titles belong to a side; each source is looked up once.
    func sorter(_ side: ReadingSide) -> (MangaSummary) -> Bool {
        var known: [String: Bool] = [:]
        return { [self] manga in
            let source = manga.serverId.nilIfEmpty ?? Self.source(manga.id) ?? ""
            if let hit = known[source] { return hit }
            let fits = holds(source).fits(side)
            known[source] = fits
            return fits
        }
    }

    /// Whether a title is read as a comic: left to right, page by page, and without AniList or MyAnimeList. A title on a
    /// server that holds both is one when it was opened among the comics and isn't known as a manga.
    func isComic(_ manga: MangaSummary) -> Bool {
        let source = manga.serverId.nilIfEmpty ?? Self.source(manga.id) ?? ""
        switch holds(source) {
        case .comics: return true
        case .manga: return false
        case .both: return directions[manga.id] != nil || (side == .comics && MangaTracking.shared.anilistId(manga.id) == nil)
        }
    }

    // MARK: Direction

    func readsRightToLeft(_ mangaID: String) -> Bool { directions[mangaID] == "rtl" }

    func setRightToLeft(_ on: Bool, for mangaID: String) {
        directions[mangaID] = on ? "rtl" : "ltr"
        defaults.set(directions, forKey: Self.directionsKey)
    }

    /// Keeps a title from a server that holds both among the comics, wherever it is opened from next.
    func remember(_ manga: MangaSummary) {
        guard directions[manga.id] == nil, holds(manga.serverId) == .both, isComic(manga) else { return }
        setRightToLeft(false, for: manga.id)
    }

    // MARK: Search

    /// Asks every comics source at once and answers with what there is so far, in the order of the sources.
    static func search(_ text: String, update: @escaping @MainActor ([MangaSummary]) -> Void) async {
        let sources = MangaStore.shared.comicSources
        let found = Found()
        await withTaskGroup(of: Void.self) { group in
            for server in sources {
                guard let client = MangaStore.shared.client(for: server.id) else { continue }
                group.addTask { @MainActor in
                    let box = MangaHits()
                    try? await client.searchEverySource(text) { await box.add($0) }
                    found.hits[server.id] = Array(await box.items.prefix(20))
                    if !Task.isCancelled { update(sources.flatMap { found.hits[$0.id] ?? [] }) }
                }
            }
        }
    }
    private final class Found { var hits: [String: [MangaSummary]] = [:] }
}

/// The free library as a source. Addresses of pages change, so they are asked for each time.
struct FreeComicsSource: MangaSourceClient {
    static let shared = FreeComicsSource()
    static let serverId = FreeComicsClient.sourceId
    static let server = MangaServer(id: serverId, name: FreeComicsClient.sourceName, baseUrl: FreeComicsClient.about, username: nil)
    private let client = FreeComicsClient()

    private func summaries(_ query: String, page: Int) async throws -> [MangaSummary] {
        try await client.search(query, page: page).map {
            MangaSummary(id: SuwayomiID.manga(Self.serverId, $0.id), title: $0.name, cover: $0.cover.absoluteString, serverId: Self.serverId, year: $0.year)
        }
    }

    func tags() async throws -> [MangaTag] { [] }
    func browse(_ sourceId: String, _ kind: SuwayomiClient.Kind, offset: Int, query: String) async throws -> [MangaSummary] {
        try await summaries(query, page: (offset + FreeComicsClient.pageSize - 1) / FreeComicsClient.pageSize + 1)
    }
    func mergedPopular(refresh: Bool) async throws -> [MangaSummary] { try await summaries("", page: 1) }
    func categoryManga(_ tagId: String, query: String) async throws -> [MangaSummary] { try await summaries(query, page: 1) }
    func searchEverySource(_ query: String, onChunk: @escaping @Sendable ([MangaSummary]) async -> Void) async throws {
        await onChunk(try await summaries(query, page: 1))
    }
    /// The archive says no more than the card already does.
    func detail(_ id: String) async throws -> MangaSummary? { nil }

    func chapters(_ id: String, refresh: Bool) async throws -> [MangaChapter] {
        guard let title = SuwayomiID.decodeManga(id)?.mangaId else { return [] }
        return try await client.issues(of: title).map {
            MangaChapter(id: SuwayomiID.chapter(Self.serverId, title, $0.id), chapter: nil, title: $0.name, pages: 0, language: "en")
        }
    }
    func pageUrls(_ chapterId: String) async throws -> [String] {
        guard let c = SuwayomiID.decodeChapter(chapterId) else { return [] }
        return try await client.pages(identifier: c.mangaId, issue: c.key).map(\.absoluteString)
    }
    func previewUrls(_ chapterId: String) async throws -> [String] {
        try await pageUrls(chapterId).map { $0.replacingOccurrences(of: "&scale=[0-9]+", with: "&scale=4", options: .regularExpression) }
    }
    func pushProgress(chapterId: String, page: Int, totalPages: Int, completed: Bool?) async -> Bool { true }
    func setLibrary(_ id: String, inLibrary: Bool) async throws {}
}

#if DEBUG
/// `-debugRoute comicstest` checks the rules without the network.
@MainActor
enum ComicsSelfTest {
    static func run() {
        var passed = 0, failed = 0
        func check(_ name: String, _ ok: Bool) { if ok { passed += 1 } else { failed += 1; print("[Comics] FAILED \(name)") } }
        check("saved id is shared", LibraryTitle.isShared("free-comics~fawcett_Whiz_Comics_153"))
        check("read id is shared", LibraryTitle.isShared("free-comics~fawcett_Whiz_Comics_153~Whiz Comics 153"))
        check("an id without a title isn't", !LibraryTitle.isShared("free-comics~"))
        check("another source's still isn't", !LibraryTitle.isShared("suwayomi~1"))
        for (name, about, want) in [("BatCave", "BatCave.biz comics reader", true), ("Read Comics Online", "", true), ("ReadComicOnline", "", true),
                                    ("Flame Comics", "", false), ("xComic", "English manga provider for xComic.", false), ("MangaFire", "", false)] {
            check(name, ComicSource.isComic(name: name, site: nil, about: about) == want)
        }
        let address = FreeComicsClient.searchAddress("Captain: Marvel (Jr.)", page: 2)?.absoluteString ?? ""
        check("search address", address.contains("captain%20marvel%20jr") && address.contains("page=2") && address.contains("ace-comics"))
        let issues = FreeComicsClient.issues(["files": [["name": "Whiz 2_scandata.xml"], ["name": "Whiz 2_page_numbers.json"], ["name": "Whiz 2.cbz"], ["name": "x_scandata.xml.bak"]]])
        check("issues from the metadata", issues.map(\.id) == ["Whiz 2"])
        let unread = FreeComicsClient.issues(["files": [["name": "Rex_10.cbz"], ["name": "Rex_2.CBR"], ["name": "Rex_2_jp2.zip"], ["name": "a.jpg"]]])
        check("comic files without scan data", unread.map(\.id) == ["Rex_2.CBR", "Rex_10.cbz"] && unread.first?.name == "Rex 2")
        let loose: [String: Any] = ["metadata": ["title": "Dennis 64"], "files": [["name": "D 64-10.jpeg"], ["name": "D 64-2.jpeg"], ["name": "D 64-2_thumb.jpg"], ["name": "__ia_thumb.jpg"]]]
        check("a picture for each page", FreeComicsClient.issues(loose).map(\.name) == ["Dennis 64"] && FreeComicsClient.pictures(loose) == ["D 64-2.jpeg", "D 64-10.jpeg"])
        let inside = FreeComicsClient.pages(inListing: #"<a href="//archive.org/download/x/R.cbz/a%2310%2F10.jpg">10</a><a href="//archive.org/download/x/R.cbz/a%2310%2F2.jpg">2</a><a href="/about">x</a>"#)
        check("pages inside a comic file", inside.map(\.absoluteString) == ["https://archive.org/download/x/R.cbz/a%2310%2F2.jpg", "https://archive.org/download/x/R.cbz/a%2310%2F10.jpg"])
        let comic = MangaSummary(id: "free-comics~a", title: "A", serverId: "free-comics"), manga = MangaSummary(id: "mangadex~a", title: "A", serverId: "mangadex")
        check("the free library is comics", Comics.shared.isComic(comic) && !Comics.shared.isComic(manga))
        check("shelves", Comics.shared.sorter(.comics)(comic) && !Comics.shared.sorter(.manga)(comic) && Comics.shared.sorter(.manga)(manga))
        let read = MangaReaderModel(manga: comic), held = Comics.shared.directions[comic.id]
        check("left to right, page by page", held != nil || (!read.isRTL && read.mode == .paged))
        Comics.shared.setRightToLeft(true, for: comic.id)
        check("changed for one title", read.isRTL)
        Comics.shared.forget(comic.id, to: held)
        print("[Comics] \(passed) passed, \(failed) failed")
    }
}
extension Comics { func forget(_ id: String, to held: String?) { directions[id] = held; defaults.set(directions, forKey: Self.directionsKey) } }
#endif
