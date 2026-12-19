import Foundation

// A Home somebody put together from tiles: the same JSON, the same reading rules and the same edits as the Mac's
// `src/lib/home-tiles.ts`. This file is the same in the iPhone and the Apple TV app.
//
// `source` always holds the SHARED name of a row (`CloudLayout.Names.shared`), also on the device itself: the desktop's names for
// Harbor's own rows and `addon:<manifest id>:<type>:<catalog id>` for an addon's. Turn it into this device's row with
// `Names.own(_:)` when drawing. A tile whose row, page or banner isn't here stays in the list and simply isn't drawn.

struct HomeTile: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case banner, `continue`, row, streaming, collections, page

        var needsSource: Bool { self == .banner || self == .row || self == .page }
        /// Rows and pages carry a name of their own. A banner shows the titles' names instead.
        var canRename: Bool { self == .row || self == .page }
        var looks: [Look] {
            switch self {
            case .banner: [.auto, .slim]
            case .row: [.auto, .posters, .wide, .top10]
            default: []
            }
        }
    }
    enum Size: String, Codable, CaseIterable, Sendable {
        case full, half, third
        /// Of a line that is twelve wide.
        var columns: Int { self == .full ? 12 : self == .half ? 6 : 4 }
    }
    enum Look: String, Codable, CaseIterable, Sendable { case auto, slim, posters, wide, top10 }

    /// What somebody picks for a tile. Its place and its size belong to the tile itself.
    struct Choice: Hashable, Sendable {
        var kind: Kind
        var source: String?
        init(_ kind: Kind, _ source: String? = nil) { (self.kind, self.source) = (kind, source) }
    }

    var id: String
    var kind: Kind
    var size: Size = .full
    /// A row's shared name, a page's id, or what a banner shows: `mix`, `picks` or a row's shared name.
    var source: String?
    /// Never `.auto`, which is the same as none.
    var look: Look?
    var name: String?

    var choice: Choice { Choice(kind, source) }
}

enum HomeTiles {
    static let max = 150
    /// What is being watched, then the featured picks, as on the normal Home.
    static let mix = "mix"
    static let picks = "picks"
    private static let maxSource = 300, maxName = 80

    // MARK: Reading and writing

    /// The saved tiles that make sense. They also arrive from other devices, and an address could hold a key, so a tile that names
    /// one is left out.
    static func read(_ saved: LinkValue?) -> [HomeTile] {
        var out: [HomeTile] = [], ids = Set<String>()
        for raw in saved?.array ?? [] {
            if out.count >= max { break }
            guard let id = raw["id"]?.string, !id.isEmpty, !ids.contains(id), let kind = raw["kind"]?.string.flatMap(HomeTile.Kind.init) else { continue }
            var tile = HomeTile(id: id, kind: kind, size: raw["size"]?.string.flatMap(HomeTile.Size.init) ?? .full)
            if kind.needsSource {
                guard let source = raw["source"]?.string, !source.isEmpty, source.utf16.count <= maxSource, !source.contains("://") else { continue }
                tile.source = source
            }
            if let look = raw["look"]?.string.flatMap(HomeTile.Look.init), look != .auto, kind.looks.contains(look) { tile.look = look }
            let words = cut((raw["name"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
            if !words.isEmpty, kind.canRename, !words.contains("://") { tile.name = words }
            ids.insert(id)
            out.append(tile)
        }
        return out
    }
    static func read(_ data: Data?) -> [HomeTile] { read(data.flatMap { LinkValue(data: $0) }) }

    static func value(_ tiles: [HomeTile]) -> LinkValue {
        .array(tiles.map { tile in
            var out: [String: LinkValue] = ["id": .string(tile.id), "kind": .string(tile.kind.rawValue), "size": .string(tile.size.rawValue)]
            if let source = tile.source { out["source"] = .string(source) }
            if let look = tile.look, look != .auto { out["look"] = .string(look.rawValue) }
            if let name = tile.name { out["name"] = .string(name) }
            return .object(out)
        })
    }
    static func data(_ tiles: [HomeTile]) -> Data { value(tiles).data }

    /// Eighty UTF-16 units, as JavaScript counts, without cutting a character in half.
    private static func cut(_ words: String) -> String {
        guard words.utf16.count > maxName else { return words }
        var out = "", size = 0
        for character in words {
            size += character.utf16.count
            if size > maxName { break }
            out.append(character)
        }
        return out
    }

    // MARK: Edits

    static func newID(_ tiles: [HomeTile]) -> String {
        let used = Set(tiles.map(\.id)), letters = Array("0123456789abcdefghijklmnopqrstuvwxyz")
        while true {
            let id = "t" + String((0..<7).map { _ in letters.randomElement()! })
            if !used.contains(id) { return id }
        }
    }

    /// The banner that opens the page: first, as wide as the page, and tall.
    static func leadBanner(_ tiles: [HomeTile]) -> HomeTile? {
        tiles.first.flatMap { $0.kind == .banner && $0.size == .full && $0.look != .slim ? $0 : nil }
    }

    /// A new tile goes to the top, right under the banner that opens the page. `id` is nil when there is no room.
    static func add(_ tiles: [HomeTile], _ choice: HomeTile.Choice) -> (tiles: [HomeTile], id: String?) {
        guard tiles.count < max else { return (tiles, nil) }
        let tile = HomeTile(id: newID(tiles), kind: choice.kind, size: choice.kind == .page ? .third : .full, source: choice.source)
        var next = tiles
        next.insert(tile, at: leadBanner(tiles) == nil ? 0 : 1)
        return (next, tile.id)
    }

    /// Puts something else in a tile's place. A name or a look only stays while it still fits.
    static func swap(_ tiles: [HomeTile], _ id: String, _ choice: HomeTile.Choice) -> [HomeTile] {
        tiles.map { tile in
            guard tile.id == id, tile.choice != choice else { return tile }
            return HomeTile(id: id, kind: choice.kind, size: tile.size, source: choice.source, look: tile.kind == choice.kind ? tile.look : nil)
        }
    }

    static func move(_ tiles: [HomeTile], _ id: String, to: Int) -> [HomeTile] {
        guard let from = tiles.firstIndex(where: { $0.id == id }) else { return tiles }
        let at = Swift.max(0, min(tiles.count - 1, to))
        guard from != at else { return tiles }
        var next = tiles
        next.insert(next.remove(at: from), at: at)
        return next
    }

    static func remove(_ tiles: [HomeTile], _ id: String) -> [HomeTile] { tiles.filter { $0.id != id } }

    private static func patch(_ tiles: [HomeTile], _ id: String, _ change: (inout HomeTile) -> Void) -> [HomeTile] {
        var next = tiles
        if let at = next.firstIndex(where: { $0.id == id }) { change(&next[at]) }
        return read(value(next))
    }
    static func resize(_ tiles: [HomeTile], _ id: String, _ size: HomeTile.Size) -> [HomeTile] { patch(tiles, id) { $0.size = size } }
    static func look(_ tiles: [HomeTile], _ id: String, _ look: HomeTile.Look) -> [HomeTile] { patch(tiles, id) { $0.look = look } }
    /// An empty name gives the tile its own name back.
    static func rename(_ tiles: [HomeTile], _ id: String, _ name: String) -> [HomeTile] { patch(tiles, id) { $0.name = name } }

    // MARK: From the normal Home

    struct SeedRow: Hashable, Sendable {
        /// The row's shared name.
        var key: String
        /// It is a Top 10 of itself.
        var rank = false
        /// It is shown as a Top 10 now.
        var ranked = false
    }
    /// The normal Home, in the order it shows its parts.
    struct Parts: Sendable {
        var banner: String?
        var continueWatching = false
        var continueFirst = false
        var top: [SeedRow] = []
        var streaming = false
        var middle: [SeedRow] = []
        /// The row shown as a Top 10 above the others.
        var top10: String?
        var collections = false
        var rest: [SeedRow] = []
    }

    /// The normal Home as tiles, so somebody starts from what they already have.
    static func fromHome(_ parts: Parts) -> [HomeTile] {
        var out: [HomeTile] = []
        func put(_ kind: HomeTile.Kind, _ source: String? = nil, _ look: HomeTile.Look? = nil) {
            out.append(HomeTile(id: "t\(out.count + 1)", kind: kind, source: source, look: look))
        }
        func row(_ row: SeedRow) { put(.row, row.key, row.ranked == row.rank ? nil : row.ranked ? .top10 : .posters) }
        if parts.continueWatching, parts.continueFirst { put(.continue) }
        if let banner = parts.banner { put(.banner, banner) }
        if parts.continueWatching, !parts.continueFirst { put(.continue) }
        parts.top.forEach(row)
        if parts.streaming { put(.streaming) }
        parts.middle.forEach(row)
        if let top10 = parts.top10 { put(.row, top10, .top10) }
        if parts.collections { put(.collections) }
        parts.rest.forEach(row)
        return read(value(out))
    }

    // MARK: For drawing

    /// The rows the tiles ask for, banners' included, by their shared names.
    static func rows(_ tiles: [HomeTile]) -> Set<String> {
        Set(tiles.filter { $0.kind == .row || ($0.kind == .banner && $0.source != mix && $0.source != picks) }.compactMap(\.source))
    }

    /// Tiles side by side as they fit on lines twelve wide, in their order. `shows` says which have something to show now.
    static func lines(_ tiles: [HomeTile], shows: (HomeTile) -> Bool = { _ in true }) -> [[HomeTile]] {
        var out: [[HomeTile]] = [], used = 12
        for tile in tiles where shows(tile) {
            if used + tile.size.columns > 12 { out.append([]); used = 0 }
            out[out.count - 1].append(tile)
            used += tile.size.columns
        }
        return out
    }
}
