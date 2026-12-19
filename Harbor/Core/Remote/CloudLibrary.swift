import Foundation

// The manga a person follows and how far each was read, kept the same on every device of a Pier account. A library brought
// from another app can be far longer than any list of choices, so it has two files of its own in the gist. Whatever happened
// last wins here too.
//
// This file is the same in Pier for iPhone and Pier for Apple TV; on the Mac and Google TV it is src/lib/cloud/library.ts,
// with the titles of src/lib/tv-link/manga.ts.

/// One title as devices tell each other about it.
struct LibraryTitle: Equatable, Sendable {
    struct Reading: Equatable, Sendable {
        /// Only where both devices have the same source.
        var chapterID: String?
        var number: String?
        var label: String
        /// From 0.
        var page: Int
        var pages: Int
        var isDone: Bool
    }
    /// The id every device knows the title by, when it comes from MangaDex or an extension.
    var id: String?
    var anilistID: Int?
    var malID: Int?
    var title: String
    var cover: String?
    var at: Double
    var reading: Reading?

    enum List: String, CaseIterable { case follow = "f", reading = "r" }

    /// The AniList name comes last: it is the same in every app.
    static func names(_ id: String?, _ anilistID: Int?) -> [String] { [id, anilistID.map { "a:\($0)" }].compactMap { $0 } }
    var names: [String] { Self.names(id, anilistID) }
    func keys(_ list: List) -> [String] { names.map { list.rawValue + "|" + $0 } }

    /// Ids that mean the same title on every device: MangaDex's, and those of extensions.
    static func isShared(_ id: String) -> Bool {
        ["mangadex~", "sx:", "fx-manga:", "free-comics~"].contains { id.hasPrefix($0) } && id.firstIndex(of: "~").map { $0 != id.index(before: id.endIndex) } == true
    }

    private static func line(_ value: LinkValue?, _ limit: Int) -> String? { value?.text(limit) }
    private static func whole(_ value: LinkValue?, _ range: ClosedRange<Double>) -> Int? { value?.number.flatMap { range.contains($0) ? Int($0) : nil } }

    init(id: String?, anilistID: Int?, malID: Int?, title: String, cover: String?, at: Double, reading: Reading? = nil) {
        (self.id, self.anilistID, self.malID, self.title, self.cover, self.at, self.reading) = (id, anilistID, malID, title, cover, at, reading)
    }

    init?(_ value: LinkValue, at: Double) {
        guard let title = Self.line(value["title"], 200) else { return nil }
        id = Self.line(value["id"], 400).flatMap { Self.isShared($0) ? $0 : nil }
        anilistID = Self.whole(value["al"], 1...100_000_000)
        guard id != nil || anilistID != nil else { return nil }
        malID = Self.whole(value["mal"], 1...100_000_000)
        self.title = title
        cover = Self.line(value["cover"], 600).flatMap(URL.init(string:)).flatMap { $0.scheme == "https" && $0.user == nil && $0.password == nil ? $0.absoluteString : nil }
        self.at = max(0, at)
        let number = Self.line(value["chapter"], 12).flatMap { n in Double(n).map { (0..<100_000).contains($0) } == true ? n : nil }
        if let label = Self.line(value["label"], 160) ?? number.map({ "Chapter \($0)" }) {
            let pages = Self.whole(value["pages"], 0...5000) ?? 0, page = Self.whole(value["page"], 0...5000) ?? 0
            reading = Reading(chapterID: Self.line(value["chapterId"], 800).flatMap { Self.isShared($0) ? $0 : nil }, number: number, label: label,
                              page: pages > 0 ? min(page, pages - 1) : page, pages: pages, isDone: value["done"]?.bool == true)
        }
    }

    /// Without the moment, which is kept next to it.
    func value(_ list: List) -> LinkValue {
        var out: [String: LinkValue] = ["title": .string(title)]
        out["id"] = id.map { .string($0) }
        out["al"] = anilistID.map { .number(Double($0)) }
        out["mal"] = malID.map { .number(Double($0)) }
        out["cover"] = cover.map { .string($0) }
        if list == .reading, let reading {
            out["chapterId"] = reading.chapterID.map { .string($0) }
            out["chapter"] = reading.number.map { .string($0) }
            out["label"] = .string(reading.label)
            out["page"] = .number(Double(reading.page))
            out["pages"] = .number(Double(reading.pages))
            out["done"] = .bool(reading.isDone)
        }
        return .object(out)
    }
}

/// Entries found by any of the names their title goes by, so that thousands can be compared with thousands.
struct LibraryIndex<Entry> {
    private var entries: [Entry?] = []
    private var places: [String: [Int]] = [:]

    init(_ entries: [Entry] = [], names: (Entry) -> [String]) {
        self.entries.reserveCapacity(entries.count)
        for entry in entries { add(entry, names: names(entry)) }
    }
    mutating func add(_ entry: Entry, names: [String]) {
        for name in names { places[name, default: []].append(entries.count) }
        entries.append(entry)
    }
    func held(_ names: [String]) -> [Entry] { Set(names.flatMap { places[$0] ?? [] }).sorted().compactMap { entries[$0] } }
    func has(_ names: [String]) -> Bool { names.contains { places[$0]?.contains { entries[$0] != nil } == true } }
    mutating func remove(_ names: [String]) { for place in names.flatMap({ places[$0] ?? [] }) { entries[place] = nil } }
    var all: [Entry] { entries.compactMap { $0 } }
}

/// When titles were taken off a list: "f|" or "r|" and a name of the title.
struct LibraryRemovals: Equatable, Sendable {
    private(set) var times: [String: Double]
    init(_ times: [String: Double]) { self.times = times }

    mutating func note(_ key: String, at: Double) { times[key] = max(times[key] ?? 0, at) }
    /// Taken off since: a title followed or read after that stays.
    func isGone(_ list: LibraryTitle.List, _ names: [String], at: Double) -> Bool { names.contains { (times[list.rawValue + "|" + $0] ?? -1) >= at.rounded() } }
    func last(_ keys: [String]) -> Double { keys.compactMap { times[$0] }.max() ?? 0 }
    func kept(_ count: Int, now: Double) -> [String: Double] {
        let recent = times.filter { $0.value > now - 90 * 86_400_000 }
        guard recent.count > count else { return recent }
        return Dictionary(uniqueKeysWithValues: recent.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(count).map { ($0.key, $0.value) })
    }
}

/// The open profile's manga, as its app keeps it.
@MainActor
protocol LibraryShelf {
    var removals: LibraryRemovals { get }
    /// Takes off what is gone, then takes in what is newer than what is held here.
    func take(reading: [LibraryTitle], follows: [LibraryTitle], removals: LibraryRemovals, now: Double)
    /// Everything on a list that another device can know, the newest first and each series once.
    func told(_ list: LibraryTitle.List) -> [LibraryTitle]
}

@MainActor
enum CloudLibrary {
    static let maxItems = 6000
    nonisolated static func name(_ list: LibraryTitle.List, _ id: String) -> String { (list == .follow ? "manga." : "manga-read.") + id + ".json" }

    /// Adds up the manga kept on GitHub with what is here. The files come back with what they were missing.
    static func merge(_ shelf: any LibraryShelf, _ files: inout [LibraryTitle.List: CloudFile], now: Double) {
        var removals = shelf.removals, live: [LibraryTitle.List: [(key: String, title: LibraryTitle)]] = [:]
        for list in LibraryTitle.List.allCases {
            for (key, item) in files[list]?.readable(now: now, max: maxItems) ?? [:] where key.hasPrefix(list.rawValue + "|") {
                if item.v.isNull { removals.note(key, at: item.at); continue }
                guard let title = LibraryTitle(item.v, at: item.at), title.keys(list).contains(key) else { continue }
                live[list, default: []].append((key, title))
            }
            // The newest first, whatever order a dictionary has: of two names for one title the older one changes nothing.
            live[list]?.sort { ($0.title.at, $1.key) > ($1.title.at, $0.key) }
        }
        shelf.take(reading: live[.reading]?.map(\.title) ?? [], follows: live[.follow]?.map(\.title) ?? [], removals: removals, now: now)

        for list in LibraryTitle.List.allCases {
            guard var file = files[list] else { continue }
            var news: [String: LinkItem] = [:]
            for (key, title) in live[list] ?? [] where removals.isGone(list, title.names, at: title.at) {
                news[key] = LinkItem(at: removals.last(title.keys(list)), v: .null)
            }
            let known = file.times
            for title in shelf.told(list) {
                let at = min(title.at.rounded(), now)
                guard let key = title.keys(list).last, known[key].map({ $0 < at }) ?? true else { continue }
                news[key] = LinkItem(at: at, v: title.value(list))
            }
            file.take(news, now: now, max: maxItems)
            files[list] = file
        }
    }
}
