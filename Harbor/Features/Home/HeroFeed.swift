import Foundation

/// What fills the banner when no row is chosen for it: Pier's own fresh lists, the same three as on the desktop.
@MainActor
enum HeroFeed {
    private struct Safe: Decodable {
        var meta: MetaItem?
        init(from decoder: Decoder) throws { meta = try? MetaItem(from: decoder) }
    }
    private struct Pool: Decodable { var sources: [String: [Safe]] }
    private static let address = URL(string: "https://harborcommunity.site/feed/hero-pool.json")!
    private static var held: (at: Date, lists: [String: [MetaItem]])?

    /// Empty for Classic, and when fewer than four came: then the rows fill it.
    static func load(_ feed: HomeRailsStore.Feed) async -> [MetaItem] {
        guard feed != .classic else { return [] }
        if held.map({ Date().timeIntervalSince($0.at) > 3 * 3600 }) ?? true, let data = try? await HTTP.data(address, timeout: 6), let lists = read(data) {
            held = (Date(), lists)
        }
        return pick(held?.lists ?? [:], feed)
    }

    nonisolated static func read(_ data: Data) -> [String: [MetaItem]]? {
        (try? JSONDecoder().decode(Pool.self, from: data))?.sources.mapValues { list in
            list.compactMap(\.meta).filter { !$0.id.isEmpty && $0.background?.nilIfEmpty != nil }
        }
    }
    nonisolated static func pick(_ lists: [String: [MetaItem]], _ feed: HomeRailsStore.Feed) -> [MetaItem] {
        let own = lists[feed == .trending ? "now" : feed.rawValue] ?? []
        let list = own.count >= 4 ? own : lists["now"] ?? []
        return list.count >= 4 ? list : []
    }
}
