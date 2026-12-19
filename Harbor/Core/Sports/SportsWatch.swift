import Foundation

/// Something that can be played for a game: a matched Live TV channel, a listing from a sports addon,
/// or whatever the app supplies through `SportsWatchHooks.findSources`.
struct SportsWatchSource: Identifiable {
    enum Kind: String { case channel, addon, custom }

    var id: String
    /// "Sky Sports Main Event"
    var title: String
    /// Why it is offered: "TV guide matchup · Sky Sports · GB", or the addon's name.
    var detail: String
    var kind: Kind = .custom
    var logo: URL?
    /// True when the source names this very fixture (not just a network that usually carries the league).
    var isExact = false
    /// Starts playback. Throws with a readable message when the source turns out to have nothing playable.
    var play: @MainActor () async throws -> Void
}

/// A service the feed lists for a game, or the league's usual home. Informational: these are other apps.
struct SportsWatchProvider: Identifiable, Hashable {
    var id: String
    var name: String
    /// True when the game's own broadcast list names it; false for the league's customary rights holder.
    var listed: Bool
    var url: URL? { SportsWatchFinder.page(id) }
}

/// The Sports room's seams to Live TV and to the app. Live TV is wired to `LiveTVStore` by default (`SportsLiveTV`).
enum SportsWatchHooks {
    /// Every Live TV channel the viewer has, for matching.
    static var channels: @MainActor () async -> [SportsChannelCandidate] = { await SportsLiveTV.channels() }
    /// TV guide entries overlapping a window, by channel id, for the channels that have a guide.
    static var programmes: @MainActor (_ channelIDs: [String], _ from: Date, _ to: Date) async -> [String: [SportsChannelCandidate.Programme]] = {
        SportsLiveTV.programmes(channelIDs: $0, from: $1, to: $2)
    }
    /// Plays a matched channel.
    static var playChannel: @MainActor (SportsChannelCandidate, SportsGame) -> Void = { channel, game in
        SportsLiveTV.play(channel, game: game)
    }
    /// Extra playable sources the app knows about for a game (title + a closure that starts playback).
    static var findSources: (SportsGame) async -> [SportsWatchSource] = { _ in [] }
}

enum SportsWatchError: LocalizedError {
    case nothingPlayable(String)
    var errorDescription: String? {
        switch self {
        case .nothingPlayable(let name): return "\(name) has no stream this \(CastHere.name) can play right now."
        }
    }
}

/// Finds where a game can be watched.
actor SportsWatchFinder {
    static let shared = SportsWatchFinder()

    private var index = SportsChannelIndex()
    private var signature = ""

    private func prepared(_ channels: [SportsChannelCandidate]) -> SportsChannelIndex {
        let sig = "\(channels.count)|\(channels.first?.id ?? "")|\(channels.last?.id ?? "")"
        if sig != signature {
            index = SportsChannelMatcher.index(channels)
            signature = sig
        }
        return index
    }

    /// Live TV channels ranked for `game`.
    func channelMatches(for game: SportsGame, limit: Int = 8) async -> [SportsChannelMatch] {
        let channels = await SportsWatchHooks.channels()
        guard !channels.isEmpty else { return [] }
        var index = prepared(channels)
        if let start = game.start {
            // Only guide entries on air around the start can name the fixture (the matcher's own window).
            let guide = await SportsWatchHooks.programmes(index.channels.map(\.channel.id), start.addingTimeInterval(-60), start.addingTimeInterval(31 * 60))
            if !guide.isEmpty {
                for i in index.channels.indices {
                    if let programmes = guide[index.channels[i].channel.id] { index.channels[i].channel.programmes = programmes }
                }
            }
        }
        return SportsChannelMatcher.matches(for: game, in: index, limit: limit)
    }

    /// True when the viewer has any Live TV channels at all (so "no match" can be told from "nothing set up").
    func hasChannels() async -> Bool { !(await SportsWatchHooks.channels()).isEmpty }

    /// The viewer's sports channels, the ones with a guide entry on now first, one per channel name.
    func sportsChannels(limit: Int) async -> [SportsChannelCandidate] {
        let index = prepared(await SportsWatchHooks.channels())
        let now = Date()
        let guide = await SportsWatchHooks.programmes(index.channels.map(\.channel.id), now, now.addingTimeInterval(60))
        var seen = Set<String>()
        let named = index.channels.filter { seen.insert($0.norm).inserted }.map { row in
            var channel = row.channel
            channel.programmes = guide[channel.id] ?? []
            return channel
        }
        return Array((named.filter { !$0.programmes.isEmpty } + named.filter { $0.programmes.isEmpty }).prefix(limit))
    }

    /// Everything playable for `game`: exact fixtures first, then likely channels, then addon listings.
    func sources(for game: SportsGame) async -> [SportsWatchSource] {
        async let matched = channelMatches(for: game)
        async let addons = SportsAddonSources.sources(for: game)
        async let extra = SportsWatchHooks.findSources(game)

        let channelSources: [SportsWatchSource] = await matched.map { match in
            SportsWatchSource(
                id: "channel:\(match.channel.id)", title: match.label,
                detail: match.explanation.isEmpty ? "Live TV" : match.explanation,
                kind: .channel, logo: match.channel.logo, isExact: match.tier == .exact,
                play: { SportsWatchHooks.playChannel(match.channel, game) })
        }
        let all = await extra + channelSources + addons
        var seen = Set<String>()
        let unique = all.filter { seen.insert($0.id).inserted }
        return unique.filter(\.isExact) + unique.filter { !$0.isExact }
    }

    // MARK: Providers

    private static let providers: [(id: String, name: String, matches: [String])] = [
        ("nwsl", "NWSL+", ["nwsl+"]), ("dazn", "DAZN", ["dazn"]), ("f1tv", "F1 TV", ["f1 tv"]), ("espn", "ESPN", ["espn", "abc"]),
        ("apple", "Apple TV", ["apple tv"]), ("prime", "Prime Video", ["prime video", "amazon"]),
        ("peacock", "Peacock", ["peacock", "nbc", "usa network"]), ("paramount", "Paramount+", ["paramount", "cbs"]),
        ("nba", "NBA League Pass", ["nba league pass", "nba tv"]), ("wnba", "WNBA League Pass", ["wnba league pass", "wnba tv"]),
        ("mlb", "MLB.TV", ["mlb.tv", "mlb tv"]), ("ufc", "UFC Fight Pass", ["ufc fight pass"]),
        ("one", "ONE Championship", ["one championship"]), ("sky", "Sky Sports", ["sky sports"]), ("tnt", "TNT Sports", ["tnt sports"]),
    ]
    /// Each service's own front page. Nothing plays from here.
    private static let pages: [String: String] = [
        "nwsl": "https://www.nwslsoccer.com/plus", "dazn": "https://www.dazn.com/", "f1tv": "https://f1tv.formula1.com/", "espn": "https://www.espn.com/watch/", "apple": "https://tv.apple.com/",
        "prime": "https://www.primevideo.com/", "peacock": "https://www.peacocktv.com/sports", "paramount": "https://www.paramountplus.com/sports/", "nba": "https://www.nba.com/watch/league-pass-stream",
        "wnba": "https://www.wnba.com/leaguepass", "mlb": "https://www.mlb.com/live-stream-games/subscribe", "ufc": "https://ufcfightpass.com/", "one": "https://www.onefc.com/how-to-watch/",
        "sky": "https://www.skysports.com/watch", "tnt": "https://www.tntsports.co.uk/",
    ]
    private static let suggested: [String: [String]] = [
        "BOXING": ["dazn"], "ONE": ["one"], "F1": ["f1tv"], "UFC": ["paramount", "ufc"], "NBA": ["nba"], "WNBA": ["wnba"], "MLB": ["mlb"], "MLS": ["apple"], "NWSL": ["nwsl"],
    ]

    nonisolated static func page(_ id: String) -> URL? { pages[id].flatMap(URL.init(string:)) }

    /// Streaming services for a game: the ones its broadcast list names, then the league's usual home.
    /// A channel name is a token, not a substring: WNBA TV is not NBA TV and NBC is not CNBC.
    nonisolated static func providers(for game: SportsGame) -> [SportsWatchProvider] {
        let names = game.broadcasts.map { $0.lowercased() }
        func named(_ alias: String) -> Bool {
            names.contains { name in
                var from = name.startIndex
                while let range = name.range(of: alias, range: from..<name.endIndex) {
                    let before = range.lowerBound == name.startIndex ? nil : name[name.index(before: range.lowerBound)]
                    let after = range.upperBound == name.endIndex ? nil : name[range.upperBound]
                    let edge: (Character?) -> Bool = { c in c.map { !($0.isASCII && ($0.isLetter || $0.isNumber)) } ?? true }
                    if edge(before), edge(after) { return true }
                    from = name.index(after: range.lowerBound)
                }
                return false
            }
        }
        let listed = providers.filter { $0.matches.contains(where: named) }
        let listedIDs = Set(listed.map(\.id))
        let usual = providers.filter { (suggested[game.league] ?? []).contains($0.id) && !listedIDs.contains($0.id) }
        return listed.map { SportsWatchProvider(id: $0.id, name: $0.name, listed: true) }
            + usual.map { SportsWatchProvider(id: $0.id, name: $0.name, listed: false) }
    }
}
