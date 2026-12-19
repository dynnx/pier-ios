import CryptoKit
import Foundation

/// Everything kept the same on this iPhone and its paired screens, one line each.
///
/// To add a setting, add a line to `lines`: `.toggle("pref|name", start: false, read: { … }, write: { … = $0 })` for a
/// switch, `.one(key, start:read:write:)` for anything else. `read` gives the value, `write` takes one from another device
/// (`.null`: back to how it started) and `start` is what it is before anyone touched it. The same key goes into
/// LinkSyncTable.swift in HarborTV and src/lib/tv-link/sync-lines.ts. Nothing else is needed: changes in an `@Observable`
/// store are noticed by themselves, and a key an app has no line for passes through it untouched.
@MainActor
enum LinkSyncTable {
    /// `held` gives what is remembered under a key, for lines that share a value with something this app doesn't have.
    static func lines(held: @escaping (String) -> LinkValue?, playlists: LinkPlaylistKeys) -> [LinkLine] {
        var s: AppSettings { .shared }
        var all: [LinkLine] = [
            .toggle("pref|skipIntro", start: false, read: { s.autoSkipIntro }, write: { s.autoSkipIntro = $0 }),
            .toggle("pref|autoPlayNext", start: true, read: { s.autoPlayNext }, write: { s.autoPlayNext = $0 }),
            .toggle("pref|hideSpoilers", start: false, read: { s.blurUnwatchedEpisodes }, write: { s.blurUnwatchedEpisodes = $0 }),
            .toggle("pref|subtitlesOff", start: false, read: { s.subtitlesOffByDefault }, write: { s.subtitlesOffByDefault = $0 }),
            .toggle("pref|keepSameSource", start: true, read: { s.keepSameSource }, write: { s.keepSameSource = $0 }),
            .toggle("pref|hideCinema", start: true, read: { s.hideCamRips }, write: { s.hideCamRips = $0 }),
            .one("pref|holdSpeed", start: .number(2), read: { .number(s.holdSpeed) },
                 write: { v in if let x = v.isNull ? 2 : v.number, (1...4).contains(x) { s.holdSpeed = x } }),
            .one("pref|maxQuality", start: .string(""), read: { .string(caps.first { $0.value == s.qualityCap }?.key ?? "") },
                 write: { s.qualityCap = $0.string.flatMap { caps[$0] } ?? .any }),
            .one("pref|minQuality", start: .string(""), read: { .string(s.minQuality.hasPrefix("p") ? String(s.minQuality.dropFirst()) : "") },
                 write: { v in s.minQuality = v.string.map { ["720", "1080"].contains($0) ? "p" + $0 : $0 == "2160" ? "p1080" : "any" } ?? "any" }),
            language("pref|audioLanguages", start: Locale.current.language.languageCode?.identifier ?? "en", read: { s.audioLanguage }, write: { s.audioLanguage = $0 }),
            language("pref|subtitleLanguages", start: "", read: { s.subtitleLanguage }, write: { s.subtitleLanguage = $0 }),
            .toggle("sports.only", start: false, read: { sports.onlyMyTeams }, write: { if sports.onlyMyTeams != $0 { sports.onlyMyTeams = $0 } }),
            .toggle("sports.hideScores", start: false, read: { SportsSettings.shared.hidesScores }, write: { SportsSettings.shared.hidesScores = $0 }),
        ]
        all += sportsLines
        all += mangaLines(held)
        all += liveLines(held, playlists)
        all += titleLines
        all += themeLines
        // After the theme, which brings an accent of its own.
        all += CloudSettings.lines
        return all
    }

    private static let caps: [String: QualityCap] = ["2160": .uhd, "1080": .p1080, "720": .p720]

    /// The phone keeps one language where others keep several; the first one counts.
    private static func language(_ key: String, start: String, read: @escaping () -> String, write: @escaping (String) -> Void) -> LinkLine {
        func list(_ code: String) -> LinkValue { .array(code.isEmpty ? [] : [.string(code)]) }
        return .one(key, start: list(start), read: { list(read()) }, write: { value in
            if value.isNull { write(start); return }
            guard let codes = value.array?.compactMap(\.string) else { return }
            if codes.isEmpty { write("") } else if let first = codes.first(where: { (2...3).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isLowercase } }) { write(first) }
        })
    }

    static func tail(_ key: String) -> String { key.firstIndex(of: "|").map { String(key[key.index(after: $0)...]) } ?? "" }
    private static func parts(_ key: String) -> (String, String) { let t = tail(key); return (t.firstIndex(of: "|").map { String(t[..<$0]) } ?? t, tail(t)) }

    // MARK: Sports

    private static var sports: SportsFavoritesStore { .shared }

    private static var sportsLines: [LinkLine] {
        var all: [LinkLine] = [
            .toggle("sports.chosen", start: false, read: { sports.favorites.chosen == true }, write: { if $0 { sports.adopt { $0.chosen = true } } }),
            LinkLine(key: "team|", read: {
                Dictionary(sports.favorites.teams.map { t in
                    ("team|\(t.leagueKey)|\(t.id)", .object(["id": .string(t.id), "leagueKey": .string(t.leagueKey), "group": .string(t.group), "name": .string(t.name),
                                                             "abbr": .string(t.abbr), "logo": .string(LinkValue.string(t.logo).badge)]))
                }) { $1 }
            }, write: { changes in
                sports.adopt { favorites in
                    for (key, value) in changes.sorted(by: { $0.key < $1.key }) {
                        let held = favorites.teams.firstIndex { "team|\($0.leagueKey)|\($0.id)" == key }
                        if value.isNull { if let held { favorites.teams.remove(at: held) }; continue }
                        guard held == nil, let id = value["id"]?.text(60), let league = value["leagueKey"]?.text(60).flatMap(SportsLeagueCatalog.league(key:)),
                              let name = value["name"]?.text(120) else { continue }
                        favorites.teams.append(SportsTeam(id: id, leagueKey: league.key, group: league.group, name: name, abbr: value["abbr"]?.text(20) ?? "",
                                                          logo: value["logo"]?.badge ?? ""))
                    }
                }
            }, mark: { .array([$0["leagueKey"] ?? .null, $0["id"] ?? .null]) }),
            LinkLine(key: "league|", read: {
                // The starter leagues are not a choice, so they are not sent as one.
                guard sports.favorites.personalized else { return [:] }
                return Dictionary(sports.favorites.leagues.enumerated().map { ("league|" + $1, .object(["n": .number(Double($0))])) }) { $1 }
            }, write: { changes in
                let added = changes.filter { !$0.value.isNull }.sorted { ($0.value["n"]?.number ?? 0, $0.key) < ($1.value["n"]?.number ?? 0, $1.key) }.map { tail($0.key) }
                sports.adopt { favorites in
                    let before = favorites.personalized ? favorites.leagues : []
                    var next = before.filter { changes["league|" + $0]?.isNull != true }
                    next += added.filter { !next.contains($0) && SportsLeagueCatalog.league(key: $0) != nil }
                    guard next != before else { return }
                    favorites.leagues = next
                    favorites.personalized = true
                    favorites.chosen = true
                }
            }, mark: { _ in .number(1) }),
            LinkLine(key: "esports|", read: {
                Dictionary(SportsEsportsStore.shared.teams.map { t in
                    ("esports|\(t.title.rawValue)|\(t.key)", .object(["game": .string(t.title.rawValue), "id": .string(t.teamID), "name": .string(t.name),
                                                                      "logo": .string(LinkValue.string(t.logo ?? "").badge)]))
                }) { $1 }
            }, write: { changes in
                let store = SportsEsportsStore.shared
                for (key, value) in changes {
                    let held = store.teams.first { "esports|\($0.title.rawValue)|\($0.key)" == key }
                    if value.isNull { if let held { store.toggle(held) }; continue }
                    guard held == nil, let title = SportsEsportsTitle(rawValue: parts(key).0), let name = value["name"]?.text(120) else { continue }
                    store.toggle(SportsEsportsClub(title: title, teamID: value["id"]?.text(80) ?? "", name: name, logo: value["logo"]?.badge.nilIfEmpty))
                }
            }, mark: { _ in .number(1) }),
            LinkLine(key: "twitch|", read: {
                Dictionary(uniqueKeysWithValues: SportsLiveAlerts.shared.followed.map { login in
                    ("twitch|" + login, .object(["name": .string(SportsTwitch.channels.first { $0.login == login }?.name ?? login)]))
                })
            }, write: { changes in
                for (key, value) in changes {
                    let login = tail(key)
                    guard (3...25).contains(login.count), login.allSatisfy({ $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "_") }) else { continue }
                    SportsLiveAlerts.shared.adopt(login, !value.isNull)
                }
            }, mark: { _ in .number(1) }),
        ]
        for row in SportsPageRow.allCases {
            all.append(.toggle("sports.hidden|" + row.rawValue, start: SportsPageRow.hiddenAtFirst.contains(row.rawValue),
                               read: { !sports.shows(row) }, write: { if sports.shows(row) == $0 { sports.set(row, shown: !$0) } }))
        }
        for sport in SportsCalendarSport.allCases {
            all.append(.toggle("sports.calendar|" + sport.groupKey, start: false, read: { sports.favorites.calendarSports?.contains(sport.groupKey) ?? false },
                               write: { if (sports.favorites.calendarSports?.contains(sport.groupKey) ?? false) != $0 { sports.setWatches(sport, $0) } }))
        }
        return all
    }

    // MARK: Manga

    private static func mangaLines(_ held: @escaping (String) -> LinkValue?) -> [LinkLine] {
        var m: MangaStore { .shared }
        return [
            .one("manga.pref|language", start: .string("en"), read: { .string(m.prefs.language) },
                 write: { v in if let code = v.isNull ? "en" : v.string, MangaReaderPrefs.languages.contains(code) { m.prefs.language = code } }),
            .toggle("manga.pref|autoNext", start: true, read: { m.prefs.autoNextChapter }, write: { m.prefs.autoNextChapter = $0 }),
            .toggle("manga.pref|rtl", start: true, read: { m.prefs.rtl }, write: { m.prefs.rtl = $0 }),
            .toggle("manga.pref|dataSaver", start: false, read: { m.prefs.dataSaver }, write: { m.prefs.dataSaver = $0 }),
            LinkLine(key: "manga.layout|", read: {
                var out: LinkLine.Values = [:]
                for (series, mode) in m.layouts where series.hasPrefix("a:") {
                    let key = "manga.layout|" + series
                    // Two pages at once is the phone's "paged", and a reading direction has no place here per title.
                    let name = mode == .long ? "strip" : held(key)?["mode"]?.string == "double" ? "double" : "paged"
                    var row: [String: LinkValue] = ["mode": .string(name)]
                    row["dir"] = held(key)?["dir"]
                    out[key] = .object(row)
                }
                return out
            }, write: { changes in
                var next: [String: MangaReaderMode?] = [:]
                for (key, value) in changes where tail(key).hasPrefix("a:") {
                    switch value["mode"]?.string {
                    case "strip": next.updateValue(.long, forKey: tail(key))
                    case "paged", "double": next.updateValue(.paged, forKey: tail(key))
                    default: next.updateValue(nil, forKey: tail(key))
                    }
                }
                m.adoptLayouts(next)
            }, mark: { $0["mode"] ?? .null }),
        ]
    }

    // MARK: Live TV

    /// What makes the same playlist on two devices one.
    static var playlistIdentities: [(id: String, identity: String?)] {
        LiveTVStore.shared.playlists.map { list in
            guard let draft = LiveTVStore.shared.sharedDraft(list.id) else { return (list.id, nil) }
            return (list.id, draft.kind == .xtream ? LinkPlaylist.identity(address: draft.server, user: draft.username) : LinkPlaylist.identity(address: draft.url))
        }
    }

    static func channelKey(_ channel: LiveChannel) -> String {
        if let id = channel.streamID { return "x:\(id)" }
        if let id = channel.tvgID, !id.isEmpty { return "t:" + id }
        return "n:" + channel.name.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// Favourites are kept by this phone's own channel ids. What they are elsewhere is remembered here, so a channel that is
    /// missing from a provider's list for a day doesn't look taken off.
    private static let namesKey = "link.channels"
    private static var names: [String: [String]] = UserDefaults.standard.dictionary(forKey: namesKey) as? [String: [String]] ?? [:]

    private static func favourites(_ keys: [String: String]) -> LinkLine.Values? {
        let live = LiveTVStore.shared
        guard live.isReady || live.favouriteIDs.isEmpty else { return nil }
        // Read so a change in either is noticed.
        _ = live.favouritesRevision
        _ = live.catalogRevision
        var out: LinkLine.Values = [:], known: [String: [String]] = [:]
        let lists = Dictionary(grouping: live.favouriteIDs) { id in live.playlists.first { id.hasPrefix($0.id + "::") }?.id ?? "" }
        for (list, ids) in lists {
            guard let key = keys[list] else { continue }
            let wanted = Set(ids)
            for channel in live.loadedChannels(list) ?? [] where wanted.contains(channel.id) { known[channel.id] = [channelKey(channel), channel.name] }
            for id in ids {
                guard let name = known[id] ?? names[id], name.count == 2 else { continue }
                known[id] = name
                out["live.fav|\(key)|\(name[0])"] = .object(["name": .string(name[1])])
            }
        }
        if known != names {
            names = known
            UserDefaults.standard.set(known, forKey: namesKey)
        }
        return out
    }

    private static func liveLines(_ held: @escaping (String) -> LinkValue?, _ playlists: LinkPlaylistKeys) -> [LinkLine] {
        var live: LiveTVStore { .shared }
        func keys() -> [String: String]? { playlists.keys(playlistIdentities) }
        func lists(_ key: String) -> [String] { (keys() ?? [:]).filter { $0.value == parts(key).0 }.keys.sorted() }
        return [
            LinkLine(key: "live.fav|", read: { keys().flatMap(favourites) }, write: { changes in
                for (key, value) in changes {
                    let channel = parts(key).1
                    for list in lists(key) {
                        guard let all = live.loadedChannels(list) else { continue }
                        let same = all.filter { channelKey($0) == channel }
                        if value.isNull {
                            for found in same where live.isFavourite(found) { live.toggleFavourite(found) }
                            continue
                        }
                        if same.contains(where: live.isFavourite) { break }
                        let name = value["name"]?.string ?? ""
                        guard let found = same.first(where: { $0.name == name }) ?? same.first ?? (name.isEmpty ? nil : all.first { $0.name == name }) else { continue }
                        if !live.isFavourite(found) { live.toggleFavourite(found) }
                        break
                    }
                }
            }, mark: { _ in .number(1) }, retry: true, away: { lists($0).isEmpty }),
            // The phone hides a group by its name, whichever playlist it is in, and doesn't pin any.
            LinkLine(key: "live.group|", read: {
                guard live.isReady, let keys = keys() else { return nil }
                _ = live.catalogRevision
                var out: LinkLine.Values = [:]
                for list in live.playlists {
                    guard let key = keys[list.id], let channels = live.loadedChannels(list.id) else { continue }
                    for group in Set(channels.map(\.group)) {
                        let name = "live.group|\(key)|\(group)", hidden = live.isHidden(group), pinned = held(name)?["pinned"]?.bool == true
                        if hidden || pinned { out[name] = .object(["hidden": .bool(hidden), "pinned": .bool(pinned)]) }
                    }
                }
                return out
            }, write: { changes in
                for (key, value) in changes where !lists(key).isEmpty {
                    let group = parts(key).1, hidden = value["hidden"]?.bool == true
                    if !group.isEmpty, live.isHidden(group) != hidden { live.setGroup(group, hidden: hidden) }
                }
            }, mark: { $0["hidden"] ?? .null }, retry: true, away: { lists($0).isEmpty }),
        ]
    }

    // MARK: Lists, the watchlist and Continue Watching

    private static func isTitle(_ id: String) -> Bool { !id.isEmpty && id.count <= 200 && !id.contains { $0 == "|" || $0.isWhitespace } }
    private static func type(_ value: LinkValue?) -> String { value?.string == "series" ? "series" : "movie" }
    private static func meta(_ id: String, _ value: LinkValue, _ name: String) -> MetaItem {
        MetaItem(id: id, type: type(value["type"]), name: name, poster: value["poster"]?.poster)
    }
    private static func milliseconds(_ date: Date) -> Double { (date.timeIntervalSince1970 * 1000).rounded() }

    private static var titleLines: [LinkLine] {
        var library: LibraryStore { .shared }
        return [
            LinkLine(key: "list|", read: {
                Dictionary(ListsStore.shared.lists.map { list in
                    ("list|" + list.id.lowercased(), .object(["name": .string(list.name), "items": .array(list.items.filter { isTitle($0.id) }.map {
                        .object(["id": .string($0.id), "type": .string($0.type), "name": .string($0.name), "poster": .string(LinkValue.poster($0.poster) ?? "")])
                    })]))
                }) { $1 }
            }, write: { changes in
                let store = ListsStore.shared
                for (key, value) in changes {
                    let held = store.lists.first { $0.id.lowercased() == tail(key) }
                    if value.isNull { if let held { store.adopt(held.id, nil) }; continue }
                    guard let name = value["name"]?.text(120), let rows = value["items"]?.array else { continue }
                    var list = held ?? UserList(id: tail(key), name: name)
                    list.name = name
                    list.items = rows.prefix(500).compactMap { row in
                        guard let id = row["id"]?.text(200), isTitle(id) else { return nil }
                        return held?.items.first { $0.id == id } ?? UserListItem(meta: meta(id, row, row["name"]?.text(200) ?? ""))
                    }
                    if list != held { list.updatedAt = Date() }
                    store.adopt(list.id, list)
                }
            }),
            LinkLine(key: "watchlist|", read: {
                Dictionary(uniqueKeysWithValues: library.watchlist.filter { isTitle($0.id) }.map {
                    ("watchlist|" + $0.id, .object(["type": .string($0.type), "name": .string($0.name), "poster": .string(LinkValue.poster($0.poster) ?? "")]))
                })
            }, write: { changes in
                for (key, value) in changes {
                    let id = tail(key), name = value["name"]?.text(200)
                    guard isTitle(id), value.isNull || name != nil else { continue }
                    library.adoptWatchlist(library.entry(id)?.meta ?? meta(id, value, name ?? ""), !value.isNull)
                }
            }, mark: { _ in .number(1) }, when: { library.entry(tail($0)).map { milliseconds($0.addedAt) } }),
            LinkLine(key: "watch|", read: {
                Dictionary(library.continueWatching.prefix(100).compactMap { entry -> (String, LinkValue)? in
                    guard let p = entry.progress, isTitle(entry.id), !p.videoId.contains("|"), p.duration > 0 || p.upNext else { return nil }
                    var row: [String: LinkValue] = ["type": .string(entry.type), "name": .string(entry.name), "poster": .string(LinkValue.poster(entry.poster) ?? ""),
                                                    "position": .number(p.upNext ? 0 : p.position.rounded()), "duration": .number(p.upNext ? 0 : p.duration.rounded())]
                    // Ready to start, after the one before it was finished.
                    if p.upNext { row["next"] = .bool(true) }
                    return ("watch|\(entry.id)|\(p.videoId)", .object(row))
                }) { $1 }
            }, write: { changes in
                // The next episode comes with the one before it taken off; that goes first.
                for (key, value) in changes.sorted(by: { $0.value.isNull && !$1.value.isNull }) {
                    let (id, video) = parts(key)
                    // The title on screen keeps its place until it is closed.
                    guard isTitle(id), !video.isEmpty, PlayerPresenter.shared.current?.media?.metaId != id else { continue }
                    if value.isNull { library.dropProgress(id, videoId: video); continue }
                    let next = value["next"]?.bool == true, position = value["position"]?.number ?? -1, duration = value["duration"]?.number ?? 0
                    guard let name = value["name"]?.text(200), next || (position >= 0 && duration > 0 && position <= duration) else { continue }
                    let tag = episode(video)
                    library.adoptProgress(library.entry(id)?.meta ?? meta(id, value, name),
                                          WatchProgress(videoId: video, position: next ? 0 : position, duration: next ? 0 : duration, season: tag?.season, episode: tag?.episode,
                                                        updatedAt: Date(), upNext: next))
                }
            }, mark: { .array([.number((($0["position"]?.number ?? 0) / 15).rounded(.down)), $0["next"] ?? .null]) },
            when: { key in library.entry(parts(key).0)?.progress.map { milliseconds($0.updatedAt) } }),
        ]
    }

    static func episode(_ video: String) -> (season: Int, episode: Int)? {
        let p = video.split(separator: ":")
        if p.count == 3, ["kitsu", "mal", "anilist", "anidb"].contains(String(p[0])) { return Int(p[2]).map { (1, $0) } }
        guard p.count >= 3, let season = Int(p[p.count - 2]), let episode = Int(p[p.count - 1]), season < 100_000, episode < 100_000 else { return nil }
        return (season, episode)
    }

    // MARK: Themes

    private static var artStamps: [String: String] = [:]
    static func forgetArtStamps() { artStamps = [:] }

    private static var themeLines: [LinkLine] {
        var store: ThemeStore { .shared }
        return [
            LinkLine(key: "theme|", read: {
                Dictionary(store.customThemes.compactMap { theme in LinkValue(theme).map { ("theme|" + theme.id, $0) } }) { $1 }
            }, write: { changes in
                for (key, value) in changes {
                    if value.isNull { store.remove(tail(key)); continue }
                    guard let theme = value.decoded(PortableTheme.self), theme.id == tail(key) else { continue }
                    store.save(theme)
                }
            }),
            LinkLine(key: "theme.art|", read: {
                var out: LinkLine.Values = [:]
                for theme in store.customThemes where theme.background != nil {
                    if artStamps[theme.id] == nil, let data = store.artData(theme.id) { artStamps[theme.id] = stamp(data) }
                    if let stamp = artStamps[theme.id] { out["theme.art|" + theme.id] = .string(stamp) }
                }
                return out
            }, write: { changes in
                for (key, value) in changes {
                    guard let data = value["jpeg"]?.string.flatMap({ Data(base64Encoded: $0) }), var theme = store.customThemes.first(where: { $0.id == tail(key) }) else { continue }
                    if theme.background == nil { theme.background = .init(dim: 0.65) }
                    store.save(theme, art: data)
                }
                // Saving tells of a change a moment later; the new stamp is needed now.
                forgetArtStamps()
            }, away: { key in store.customThemes.contains { $0.id == tail(key) && $0.background != nil } },
            load: { key in store.artData(tail(key)).map { .object(["jpeg": .string($0.base64EncodedString())]) } }),
            LinkLine(key: "theme.use", read: { store.followsOthers ? ["theme.use": sharedTheme(store.activeID)] : nil }, write: { changes in
                guard store.followsOthers, let sent = changes["theme.use"] else { return }
                if let look = sent["look"]?.string, store.use(look) { return }
                if let id = sent["id"]?.string { store.use(id) }
            }),
        ]
    }
    /// The desktop's names are the shared ones. This app's only MinUI is the dark one.
    private static func sharedName(_ id: String) -> String { ["harbor": "cool-grey", "crunchy": "crunch", "royal": "tokyo-night", "minui": "minui-dark"][id] ?? id }
    /// Studio grey goes out as Studio with a `look`: apps from before it know only the first part.
    private static func sharedTheme(_ id: String) -> LinkValue {
        id == ThemePreset.studioGrey.rawValue ? .object(["id": .string(ThemePreset.studio.rawValue), "look": .string(id)]) : .object(["id": .string(sharedName(id))])
    }
    static func stamp(_ data: Data) -> String { SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined() }

    // MARK: Sealed

    /// Channel lists, keys, sign-ins, PINs and addons. They travel sealed: to screens the person shares them with, and in the
    /// sealed file on GitHub (CloudSync), which only the sync passphrase opens.
    static func sealedLines(_ playlists: LinkPlaylistKeys) -> [LinkLine] {
        func sealed(_ key: String, _ values: @escaping () -> LinkLine.Values?, _ write: @escaping (LinkLine.Values) -> Void) -> LinkLine {
            LinkLine(key: key, read: { values()?.mapValues { .string(stamp($0.data)) } }, write: write, load: { values()?[$0] })
        }
        func secret(_ key: String, _ read: @escaping () -> String?, _ write: @escaping (String?) -> Void) -> LinkLine {
            sealed(key, { read().flatMap { $0.isEmpty ? nil : [key: .string($0)] } ?? [:] }, { changes in
                guard let value = changes[key] else { return }
                if value.isNull { write(nil) }
                else if let text = value.string, (4...400).contains(text.count), text.unicodeScalars.allSatisfy({ (0x21...0x7e).contains($0.value) }) { write(text) }
            })
        }
        var live: LiveTVStore { .shared }
        func keys() -> [String: String]? { playlists.keys(playlistIdentities) }
        var all: [LinkLine] = [
            sealed("live.list|", {
                guard let keys = keys() else { return nil }
                return Dictionary(live.playlists.compactMap { list -> (String, LinkValue)? in
                    guard let key = keys[list.id], let draft = live.sharedDraft(list.id) else { return nil }
                    let value: [String: LinkValue] = draft.kind == .xtream
                        ? ["kind": .string("xtream"), "name": .string(draft.name), "server": .string(draft.server), "username": .string(draft.username), "password": .string(draft.password)]
                        : ["kind": .string("m3u"), "name": .string(draft.name), "url": .string(draft.url), "epg": .string(draft.epgURL)]
                    return ("live.list|" + key, .object(value))
                }) { a, _ in a }
            }, { changes in
                guard let keys = keys() else { return }
                for (key, value) in changes {
                    let held = keys.filter { $0.value == tail(key) }.keys.sorted()
                    if value.isNull { held.forEach(live.removePlaylist); continue }
                    guard let name = value["name"]?.text(120) else { continue }
                    var draft = LivePlaylistDraft()
                    draft.name = name
                    if value["kind"]?.string == "xtream" {
                        guard let server = webAddress(value["server"]), let user = value["username"]?.text(300), let password = value["password"]?.text(300) else { continue }
                        draft.kind = .xtream
                        (draft.server, draft.username, draft.password) = (server, user, password)
                    } else {
                        guard value["kind"]?.string == "m3u", let url = webAddress(value["url"]) else { continue }
                        draft.url = url
                        draft.epgURL = webAddress(value["epg"]) ?? ""
                    }
                    // A new password or name on the same list: it keeps its id, and so its favourites.
                    if held.isEmpty { live.adopt(draft, as: nil) } else { held.forEach { live.adopt(draft, as: $0) } }
                }
            }),
            secret("key|tmdb", { AppSettings.shared.tmdbKey }, { AppSettings.shared.tmdbKey = $0 ?? "" }),
            secret("together", { TogetherStore.shared.relayURL }, { value in
                if let value { if ["ws://", "wss://", "http://", "https://"].contains(where: value.hasPrefix), !value.contains("@") { TogetherStore.shared.relayURL = value } }
                else { TogetherStore.shared.relayURL = "" }
            }),
        ]
        var servers = sealed(OwnServerLink.family, { OwnServerLink.values(OwnServerStore.shared.shared) }, { OwnServerStore.shared.adopt($0) })
        // A sign-in that can't be read right now isn't a server that was removed.
        servers.away = { _ in OwnServerStore.shared.shared.contains { $0.secret == nil } }
        all.append(servers)
        let services: [(DebridService, String)] = [(.realDebrid, "realdebrid"), (.torBox, "torbox"), (.allDebrid, "alldebrid"), (.premiumize, "premiumize"), (.debridLink, "debridlink")]
        for (service, name) in services {
            all.append(secret("key|debrid|" + name, { _ = DebridStore.shared.linked; return DebridStore.shared.sharedKey(service) }, { key in
                if let key { DebridStore.shared.adopt(service, key: key) } else { DebridStore.shared.unlink(service) }
            }))
        }
        var metadata: MetadataStore { .shared }
        all += [
            secret("key|omdb", { metadata.omdbKey }, { metadata.setOMDBKey($0 ?? "") }),
            secret("key|rpdb", { metadata.rpdbKey }, { metadata.setRPDBKey($0 ?? "") }),
            secret("key|mdblist", { metadata.mdblistKey }, { metadata.setMDBListKey($0 ?? "") }),
            secret("key|fanart", { metadata.fanartKey }, { metadata.setFanartKey($0 ?? "") }),
        ]
        // Sign-ins. A sign-out, or a refresh that failed, on one device never signs the others out; the newest pair
        // arrives whenever any device refreshes.
        func session(_ key: String, _ read: @escaping () -> LinkValue?, _ adopt: @escaping (LinkValue) -> Void) -> LinkLine {
            var line = sealed(key, { read().map { [key: $0] } ?? [:] }, { changes in if let value = changes[key], !value.isNull { adopt(value) } })
            line.away = { _ in true }
            return line
        }
        all += [
            session("key|trakt", { TraktStore.shared.sharedSession }, { TraktStore.shared.adoptShared($0) }),
            session("key|simkl", { SimklStore.shared.sharedSession }, { SimklStore.shared.adoptShared($0) }),
            session("key|anilist", { AniListStore.shared.sharedSession }, { AniListStore.shared.adoptShared($0) }),
            session("key|mal", { MALStore.shared.sharedSession }, { MALStore.shared.adoptShared($0) }),
            session("key|stremio", { StremioAccount.shared.sharedSession }, { StremioAccount.shared.adoptShared($0) }),
        ]
        // PINs, as typed. One set before Harbor kept it can't be sent, and that is no reason to take it away elsewhere.
        var profiles: ProfileStore { .shared }
        var pin = secret("key|pin", { profiles.sharedPin(profiles.activeID) }, { profiles.adoptPin($0, for: profiles.activeID) })
        pin.away = { _ in profiles.hasPin(profiles.activeID) }
        var parental = secret("key|pin|parental", { ParentalStore.shared.sharedPin }, { ParentalStore.shared.adoptPin($0) })
        parental.away = { _ in ParentalStore.shared.hasPin }
        all += [pin, parental]
        // Addons: an address can hold a key. They are placed after they were installed, so they are offered again.
        all.append(LinkLine(key: CloudAddons.family, read: { AddonStore.shared.syncValues }, write: { AddonStore.shared.applySynced($0) }, retry: true))
        // Manga, book and stream extensions, the same way.
        all.append(ExtensionHost.placer.line)
        // The whole of Home, addon rows too, the same on every Harbor; the plain `set|ios|homeLayout` leaves addon rows out.
        var rails: HomeRailsStore { .shared }
        let carryKey = "homeRails.sharedCarry"
        all.append(CloudLayout.line(names: {
            CloudLayout.phone(AddonStore.shared.addons.map { addon in
                CloudLayout.Addon(url: addon.transportUrl, manifest: addon.manifest.id, catalogs: addon.manifest.catalogs.map { ($0.type, $0.id) })
            })
        }, rows: { carry in
            let layout = rails.layout
            return CloudLayout.Shared(order: layout.order, hidden: layout.hidden, names: layout.names, ranked: layout.ranked, plain: layout.plain,
                                      shown: carry.shown.filter { !$0.hasPrefix(HomeRailsStore.listPrefix) } + rails.listRows.map { HomeRailsStore.listPrefix + $0 })
        }, apply: { rows in
            let layout = HomeRailsStore.Layout(order: rows.order, hidden: rows.hidden, names: rows.names, ranked: rows.ranked, plain: rows.plain)
            if layout != rails.layout { rails.layout = layout }
            let came = rows.shown.filter { $0.hasPrefix(HomeRailsStore.listPrefix) }.map { String($0.dropFirst(HomeRailsStore.listPrefix.count)) }
            let lists = rails.listRows.filter(came.contains) + came.filter { !rails.listRows.contains($0) }
            if lists != rails.listRows { rails.listRows = lists }
        }, carry: {
            ProfileSpace.current.defaults.data(forKey: carryKey).flatMap { try? JSONDecoder().decode(CloudLayout.Carry.self, from: $0) } ?? CloudLayout.Carry()
        }, keep: { carry in
            if let data = try? JSONEncoder().encode(carry) { ProfileSpace.current.defaults.set(data, forKey: carryKey) }
        }))
        all += homeLines
        return all
    }

    /// What fills the banner, rows from a link, and a Home made of tiles. They travel sealed, like the rest of Home, and keep
    /// their values in the book, so one that came in before this app knew it is still handed over.
    static var homeLines: [LinkLine] {
        var rails: HomeRailsStore { .shared }
        func value(_ key: String, _ read: @escaping () -> LinkValue?, _ write: @escaping (LinkValue) -> Void) -> LinkLine {
            LinkLine(key: key, read: { read().map { [key: $0] } ?? [:] }, write: { if let v = $0[key] { write(v) } })
        }
        let family = "key|home|source|"
        return [
            value("key|home|banner", { rails.bannerRow.map(LinkValue.string) }, { v in
                if v.isNull { rails.bannerRow = nil } else if let row = v.text(300), !row.contains("://") { rails.bannerRow = row }
            }),
            value("key|home|feed", { rails.feed == .trending ? nil : .string(rails.feed.rawValue) }, { v in
                if v.isNull { rails.feed = .trending } else if let feed = v.string.flatMap(HomeRailsStore.Feed.init) { rails.feed = feed }
            }),
            LinkLine(key: family, read: {
                Dictionary(rails.sources.map { (family + $0.id, $0.value) }) { a, _ in a }
            }, write: { changes in
                var next = rails.sources
                for key in changes.keys.sorted() {
                    guard let v = changes[key] else { continue }
                    let id = String(key.dropFirst(family.count)), at = next.firstIndex { $0.id == id }
                    if v.isNull { if let at { next.remove(at: at) } }
                    else if let source = HomeSource(v), source.id == id { if let at { next[at] = source } else { next.append(source) } }
                }
                if next != rails.sources { rails.sources = next }
            }),
            value("key|home|tiles", { rails.tiles.isEmpty ? nil : HomeTiles.value(rails.tiles) }, { v in
                let tiles = HomeTiles.read(v)
                if v.isNull || v.array != nil, tiles != rails.tiles { rails.tiles = tiles }
            }),
            value("key|home|tilesOn", { rails.tilesOn ? .bool(true) : nil }, { v in
                if v.isNull || v.bool != nil { rails.tilesOn = v.bool ?? false }
            }),
        ]
    }

    private static func webAddress(_ value: LinkValue?) -> String? {
        guard let text = value?.text(2000), let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              parts.host?.isEmpty == false else { return nil }
        return text
    }
}
