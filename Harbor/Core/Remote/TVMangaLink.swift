import Foundation
import Observation
import UIKit

/// Manga on the paired screens: follows and reading places kept the same on all of them, chapters sent there to be read, and
/// extensions of every kind installed from the links they were added from here. The TV side is HarborTV/Services/Remote/RemoteManga.swift.
///
/// Both sides keep when a title was read, saved or taken off, and whatever happened last wins, so it doesn't matter how
/// often or in which order they talk.
@Observable
@MainActor
final class TVMangaLink {
    static let shared = TVMangaLink()

    /// The title to open there. Pages count from 0 here and on the TV, from 1 in `MangaProgressEntry`.
    struct Item: Codable {
        var id: String?
        var al: Int?
        var mal: Int?
        var title: String
        var cover: String?
        var at: Double
        var chapterId: String?
        var chapter: String?
        var label: String?
        var page: Int?
        var pages: Int?
        var done: Bool?
    }
    var isOn: Bool {
        didSet {
            UserDefaults.standard.set(isOn, forKey: Self.onKey)
            if isOn { sync() }
        }
    }
    private(set) var syncedAt: Date?
    /// Why the last sync didn't work.
    private(set) var problem: String?
    /// The TV is looking for this chapter (or title).
    private(set) var opening: String?
    /// What the viewer should know about the chapter they sent.
    var failure: String?
    private(set) var isSendingExtensions = false
    private(set) var extensionsNote: String?
    /// What the TV said it has, and which TV that was.
    private var listed: (tv: String, ids: Set<String>)?
    private var tvExtensions: Set<String>? { listed.flatMap { $0.tv == target?.id ? $0.ids : nil } }

    private static let onKey = "tv.mangaLink"
    static let unsourced = "anilist-"
    /// How much a screen takes at once, where it says so. Others take 64 KB.
    @ObservationIgnored private var room: [String: Int] = [:]
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var again = false

    private init() {
        isOn = UserDefaults.standard.object(forKey: Self.onKey) as? Bool ?? true
        NotificationCenter.default.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { TVMangaLink.shared.openSpace() }
        }
    }

    private func openSpace() {
        running?.cancel()
        MangaShelf.shared.openSpace()
    }

    /// Nobody can tell which titles are adult, so with the adult filter locked nothing comes over.
    private var target: TVRemoteTarget? { ParentalStore.shared.locksAdult ? nil : TVRemoteStore.shared.target }
    /// Every paired screen that shares this person's lists.
    private var screens: [TVRemoteTarget] { ParentalStore.shared.locksAdult ? [] : LinkCenter.shared.screens.filter(\.keepsInSync) }
    var tvName: String? { target?.name }

    // MARK: Ids

    /// A title the TV sent that none of the sources here has been matched to yet. Its page looks for one.
    static func needsSource(_ mangaId: String) -> Bool { mangaId.hasPrefix(unsourced) }

    /// A title was followed, read or taken off here.
    func changed(_ mangaId: String, in list: LibraryTitle.List, removed: Bool) {
        MangaShelf.shared.changed(mangaId, in: list, removed: removed)
        sync()
        CloudSync.shared.changedLibrary()
    }

    // MARK: Sync

    /// Exchanges lists with the TV. Says nothing when the TV is off: the next time both are on settles it.
    func sync() {
        guard isOn, !screens.isEmpty else { return }
        guard running == nil else { again = true; return }
        running = Task {
            repeat {
                again = false
                for screen in screens where !Task.isCancelled { await exchange(screen) }
            } while again && !Task.isCancelled
            running = nil
        }
    }

    /// Waits for what `sync` started, before iOS stops the app.
    func finish() async { await running?.value }

    private func exchange(_ screen: TVRemoteTarget) async {
        // What another screen says, or doesn't, isn't this one's problem.
        let isSelected = screen.id == target?.id
        do {
            let known = room[screen.id] ?? 0
            let told = outgoing(known)
            let answer = try await TVRemoteAPI(screen).manga("sync", body: told.body, timeout: known > 0 ? 30 : 10)
            try Task.checkCancellation()
            guard isOn, screens.contains(where: { $0.id == screen.id }) else { return }
            guard let library = LinkValue(data: answer) else { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "")) }
            room[screen.id] = library["takes"]?.number.map { Int(min(max($0, 0), 450_000)) } ?? 0
            if take(library, isSelected: isSelected) {
                CloudSync.shared.changedLibrary()
                // Something new for the screens that came before this one.
                if screens.count > 1 { again = true }
            }
            // The first time it wasn't known yet that the whole library fits.
            if told.isCut, room[screen.id] ?? 0 > known { again = true }
            if isSelected {
                syncedAt = Date()
                problem = nil
            }
        } catch is CancellationError {
        } catch { if isSelected { problem = Self.message(error) } }
    }

    /// What the screen this phone controls is called: a TV, a Mac, a browser.
    private static var there: String { TVRemoteStore.shared.target?.name ?? "the TV" }

    private static func message(_ error: Error) -> String {
        if case TVRemoteError.server(404)? = error as? TVRemoteError { return "Update Pier on \(there) to share manga with it." }
        return error is DecodingError ? "The answer from \(there) is something this version of Pier can't read." : error.localizedDescription
    }

    /// A TV takes 64 KB at a time unless it said otherwise; the oldest titles stay behind if there are that many.
    private func outgoing(_ room: Int) -> (body: [String: Any], isCut: Bool) {
        let shelf = MangaShelf.shared, all = (reading: shelf.told(.reading), follows: shelf.told(.follow)), isLarge = room > 60_000
        var reading = Array(all.reading.prefix(isLarge ? 400 : 60)), follows = Array(all.follows.prefix(isLarge ? 1500 : 200))
        let removed = shelf.removals.kept(isLarge ? 2000 : 300, now: MangaShelf.now)
        func line(_ title: LibraryTitle, _ list: LibraryTitle.List) -> LinkValue {
            .object((title.value(list).object ?? [:]).merging(["at": .number(title.at)]) { $1 })
        }
        while true {
            let body = LinkValue.object(["reading": .array(reading.map { line($0, .reading) }), "follows": .array(follows.map { line($0, .follow) }),
                                         "removed": .object(removed.mapValues { .number($0) })]).data
            if body.count < max(60_000, room) || (reading.count < 10 && follows.count < 10) {
                return ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:], reading.count < all.reading.count || follows.count < all.follows.count)
            }
            if follows.count >= reading.count { follows.removeLast(max(1, follows.count / 5)) } else { reading.removeLast(max(1, reading.count / 5)) }
        }
    }

    /// Whether anything here changed.
    private func take(_ library: LinkValue, isSelected: Bool) -> Bool {
        let now = MangaShelf.now
        var removals = MangaShelf.shared.removals
        for (key, at) in library["removed"]?.object ?? [:] { if let at = at.number { removals.note(key, at: min(at, now)) } }
        func titles(_ key: String) -> [LibraryTitle] { (library[key]?.array ?? []).compactMap { LibraryTitle($0, at: $0["at"]?.number ?? 0) } }
        if isSelected, let tv = target?.id { listed = library["extensions"]?.array.map { (tv, Set($0.compactMap(\.string))) } }
        return MangaShelf.shared.takeIn(reading: titles("reading"), follows: titles("follows"), removals: removals, now: now)
    }

    // MARK: Reading on the TV

    /// Opens a chapter in the TV's reader; without one, wherever reading stands. True once it is on the TV's screen.
    /// `page` counts from 0.
    @discardableResult
    func read(_ manga: MangaSummary, chapter: MangaChapter?, page: Int?, pages: Int?) async -> Bool {
        guard let target, opening == nil else { return false }
        failure = nil
        opening = chapter?.id ?? manga.id
        defer { opening = nil }
        await MangaTracking.shared.link(manga)
        let known = MangaShelf.title(manga.id, title: manga.title, cover: manga.cover, at: MangaShelf.now)
        var item = Item(id: known?.id, al: known?.anilistID, mal: known?.malID, title: manga.title, cover: known?.cover, at: MangaShelf.now)
        if item.al == nil { item.al = manga.anilistId }
        guard item.id != nil || item.al != nil else {
            failure = "This title's source can't be reached on \(Self.there), and it has no AniList page to find it by."
            return false
        }
        if let chapter {
            item.chapterId = MangaShelf.shared(chapter.id)
            item.chapter = chapter.chapter
            item.label = chapter.label
            // A place in shuffled pages means nothing in another source.
            let isShuffled = MangaStore.shared.shuffledServers.contains(manga.serverId)
            item.page = isShuffled ? 0 : page
            item.pages = isShuffled ? nil : pages
        }
        do {
            let api = TVRemoteAPI(target)
            guard let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any] else { return false }
            _ = try await api.manga("open", body: body)
            // It looks through its own sources first.
            for _ in 0..<60 {
                try await Task.sleep(for: .seconds(1))
                let state = try await api.state()
                guard state.opening == nil else { continue }
                failure = state.openError
                return state.openError == nil
            }
            failure = "Still looking for a source on \(Self.there)."
        } catch is CancellationError {
        } catch { failure = Self.message(error) }
        return false
    }

    // MARK: Extensions

    /// An extension on this phone, the way the TV is told about it.
    struct Outgoing {
        /// What the TV lists it as once it has it.
        var listedAs: String
        var id: String
        var name: String
        var url: String
        /// Nothing for Seanime's manga extensions: their address says it all.
        var format: String?
        var hasSettings: Bool
    }

    /// Installed here from a link, and not on the TV as far as its last answer says. With the lists off nobody asked it yet.
    var missingExtensions: [Outgoing] {
        guard target != nil, let has = tvExtensions ?? (isOn ? nil : []) else { return [] }
        let manga = MangaExtensionStore.shared, others = ForeignAddons.shared, sites = VideoSites.shared
        var all: [Outgoing] = manga.isBlocked ? [] : manga.installed.compactMap { e in
            guard e.isEnabled, let url = e.manifest.manifestURI, url.hasPrefix("https://"), !MangaStore.shared.shuffledServers.contains(e.serverId) else { return nil }
            return Outgoing(listedAs: e.id, id: e.id, name: e.manifest.name, url: url, hasSettings: !e.values.isEmpty || e.manifest.userConfig?.requiresConfig == true)
        }
        all += others.installed.compactMap { a in
            guard a.isOn, !others.isBlocked(a.kind), let url = a.home else { return nil }
            return Outgoing(listedAs: a.id, id: a.entry.id, name: a.entry.name, url: url, format: a.entry.format, hasSettings: !a.fields.isEmpty)
        }
        all += sites.usable.map { Outgoing(listedAs: $0.id, id: $0.id, name: $0.name, url: $0.address, format: "grayjay", hasSettings: !$0.settings.isEmpty) }
        return all.filter { !has.contains($0.listedAs) }
    }

    /// The TV downloads them itself, from where this phone did. Their settings stay here.
    func sendExtensions() async {
        struct Answer: Codable {
            struct Failed: Codable { var url: String?; var id: String?; var message: String }
            var added: [String]
            /// Missing on a TV that only knows Seanime's manga extensions and ignored the others.
            var waiting: [String]?
            var failed: [Failed]
            var extensions: [String]
        }
        let missing = missingExtensions
        guard let target, !missing.isEmpty, !isSendingExtensions else { return }
        isSendingExtensions = true
        extensionsNote = nil
        defer { isSendingExtensions = false }
        var added: [String] = [], waiting: [String] = [], failed: [Answer.Failed] = [], tooNew: [Outgoing] = [], taken: [Outgoing] = [], problem: String?
        // It takes twelve of each kind at a time.
        let manga = missing.filter { $0.format == nil }, others = missing.filter { $0.format != nil }
        for start in stride(from: 0, to: max(manga.count, others.count), by: 12) {
            let urls = Array(manga.dropFirst(start).prefix(12)), addons = tooNew.isEmpty ? Array(others.dropFirst(start).prefix(12)) : []
            tooNew += tooNew.isEmpty ? [] : Array(others.dropFirst(start).prefix(12))
            if urls.isEmpty, addons.isEmpty { continue }
            do {
                var body: [String: Any] = ["urls": urls.map(\.url)]
                if !addons.isEmpty { body["addons"] = addons.map { ["url": $0.url, "format": $0.format ?? "", "id": $0.id, "name": String($0.name.prefix(120))] } }
                let answer = try JSONDecoder().decode(Answer.self, from: try await TVRemoteAPI(target).manga("extensions", body: body, timeout: 180))
                listed = (target.id, Set(answer.extensions))
                added += answer.added
                waiting += answer.waiting ?? []
                failed += answer.failed
                if answer.waiting == nil { tooNew += addons }
                taken += (urls + (answer.waiting == nil ? [] : addons)).filter { one in
                    !answer.failed.contains { $0.id.map { id in one.format != nil && id == one.id } ?? (one.format == nil && $0.url == one.url) }
                }
            } catch TVRemoteError.refused where urls.isEmpty && added.isEmpty && waiting.isEmpty && failed.isEmpty {
                // With no manga extension in it, an older TV finds the message empty.
                tooNew += addons
            } catch {
                problem = error is DecodingError || error as? TVRemoteError == .server(404) ? "Update Pier on \(Self.there) to send extensions to it." : error.localizedDescription
                break
            }
        }
        let setUp = taken.filter { one in
            one.hasSettings || one.format == "grayjay" && VideoSites.shared.site(one.id).map { !VideoSites.shared.fields($0).isEmpty } == true
        }.map(\.name)
        extensionsNote = [added.isEmpty ? nil : "Added \(added.formatted()).",
                          waiting.isEmpty ? nil : "Say yes on \(Self.there) to add \(waiting.formatted()).",
                          tooNew.isEmpty ? nil : "Update Pier on \(Self.there) to add \(tooNew.map(\.name).formatted()).",
                          failed.first.map { "\(failed.count) couldn't be added: \($0.message)" },
                          setUp.isEmpty ? nil : "Settings aren't sent, so set up \(setUp.formatted()) on \(Self.there).",
                          problem].compactMap { $0 }.joined(separator: " ")
        if failed.isEmpty, tooNew.isEmpty, problem == nil { Haptics.success() } else { Haptics.warn() }
    }
}
