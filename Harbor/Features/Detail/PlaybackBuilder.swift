import Foundation

/// Pushes the stream picker for a title (or one episode of it).
struct StreamRoute: Hashable {
    var meta: MetaItem
    var video: Video?
    /// Start the best stream automatically when the setting allows it.
    var autoPlay: Bool = false
}

enum StreamResolveError: LocalizedError {
    case needsStreamingServer
    case external(URL)
    case unplayable

    static let needsTorrents = "These sources are torrents. Turn on “Play torrents on this \(CastHere.name)” in Settings, or link a debrid service or a streaming server."

    var errorDescription: String? {
        switch self {
        case .needsStreamingServer:
            "This is a torrent. Turn on “Play torrents on this \(CastHere.name)” in Settings, link a debrid service or a streaming server, or pick another stream."
        case .external: "This stream opens outside Pier."
        case .unplayable: "This stream has no playable address."
        }
    }
}

/// Turns ranked streams into `PlaybackRequest`s, including next-episode chaining.
@MainActor
enum PlaybackBuilder {
    static func isAnime(_ meta: MetaItem) -> Bool {
        meta.type == "anime" || ["kitsu:", "mal:", "anilist:", "anidb:"].contains { meta.id.hasPrefix($0) }
            || (meta.genres ?? []).contains { $0.caseInsensitiveCompare("Anime") == .orderedSame }
    }

    /// The (type, id) pair addons are asked about.
    static func streamTarget(meta: MetaItem, video: Video?) -> (type: String, id: String) {
        if let video { return (meta.type, video.id) }
        if let d = meta.defaultVideoId { return (meta.type, d) }
        if meta.isMovie || meta.videos?.isEmpty != false { return (meta.type, meta.id) }
        return (meta.type, meta.videos?.first?.id ?? meta.id)
    }

    static func context(meta: MetaItem, video: Video?) -> StreamContext {
        var c = StreamContext(kind: meta.isSeries ? "series" : "movie")
        c.title = meta.name
        c.year = meta.yearInt
        c.season = video?.season
        c.episode = video?.episode
        c.isAnime = isAnime(meta)
        if c.isAnime {
            // Releases use the English or romaji name, usually without the season wording.
            let names = [meta.name] + (meta.aliases ?? [])
            var seen = Set([meta.name])
            c.alternateTitles = (names + names.map(AnimeText.withoutSeason)).filter { $0.count > 3 && seen.insert($0).inserted }
        }
        c.releaseDate = video?.released ?? meta.released
        c.runtimeMinutes = meta.runtime.flatMap { Int($0.filter(\.isNumber)) }
        return c
    }

    static func mediaRef(meta: MetaItem, video: Video?) -> MediaRef {
        MediaRef(metaId: meta.id, type: meta.type, videoId: video?.id ?? streamTarget(meta: meta, video: nil).id,
                 name: meta.name, poster: meta.poster, background: meta.background ?? meta.heroBackgroundURL?.absoluteString,
                 season: video?.season, episode: video?.episode, episodeTitle: video?.title,
                 imdbId: meta.imdb, isAnime: isAnime(meta))
    }

    static func rank(_ streams: [AddonStream], meta: MetaItem, video: Video?) async -> RankedStreams {
        var ctx = context(meta: meta, video: video)
        let youTubeID = YouTubeVideo.id(inAddonID: streamTarget(meta: meta, video: video).id) ?? YouTubeVideo.id(inAddonID: meta.id)
        ctx.isExactVideo = youTubeID != nil
        let prefs = StreamPreferences.from(AppSettings.shared)
        StreamEngine.torrentsPlayable = canPlayTorrents
        let streams = YouTubeVideo.tidy(streams, videoID: youTubeID)
        return await Task.detached(priority: .userInitiated) { [ctx] in
            StreamEngine.rank(streams, context: ctx, preferences: prefs)
        }.value
    }

    /// Fetches from every addon and ranks; used for next-episode chaining where no UI is watching.
    static func loadRanked(meta: MetaItem, video: Video?) async -> RankedStreams {
        let meta = await TMDB.withIMDb(meta)
        let target = streamTarget(meta: meta, video: video)
        var all: [AddonStream] = embeddedStreams(meta: meta, video: video)
        for await batch in AddonStore.shared.streams(type: target.type, id: target.id, meta: meta, video: video) { all += batch.streams }
        return await rank(all, meta: meta, video: video)
    }

    /// Streams some addons embed directly in the meta's videos.
    static func embeddedStreams(meta: MetaItem, video: Video?) -> [AddonStream] {
        let list = video?.streams ?? (meta.videos?.count == 1 ? meta.videos?.first?.streams : nil) ?? []
        return list.enumerated().map { i, s in
            var s = s
            if s.addonName.isEmpty { s.addonName = "Included"; s.addonId = "embedded" }
            s.addonReturnIdx = i
            return s
        }
    }

    static func canPlay(_ stream: AddonStream) -> Bool {
        stream.url != nil || stream.ytId != nil || (stream.infoHash != nil && canPlayTorrents)
    }

    private static var canPlayTorrents: Bool {
        DebridStore.shared.hasLinked || AppSettings.shared.streamingServerBase != nil || TorrentEngine.shared.canPlay
    }

    /// Worth a tap. Torrents count on mobile data, too: the answer then says that they wait for Wi-Fi.
    static func canTry(_ stream: AddonStream) -> Bool {
        canPlay(stream) || (stream.infoHash != nil && TorrentEngine.isOn)
    }

    enum TorrentWay { case debrid, server, own }

    /// Who plays a torrent, in order. What debrid doesn't have only goes to the device's own engine when somebody
    /// picked that stream: for a pick of the app, the next source is quicker.
    nonisolated static func ways(debrid: Bool, server: Bool, own: Bool, byHand: Bool) -> [TorrentWay] {
        var ways: [TorrentWay] = debrid ? [.debrid] : []
        if server { ways.append(.server) } else if own, byHand || !debrid { ways.append(.own) }
        return ways
    }

    // MARK: Resolving

    private struct CreateResponse: Decodable { let guessedFileIdx: Int? }

    /// `byHand`: somebody chose this very stream.
    static func resolve(_ stream: AddonStream, video: Video? = nil,
                        byHand: Bool = false) async throws -> (url: URL, headers: [String: String]) {
        let headers = stream.behaviorHints?.requestHeaders ?? [:]
        // An addon's "download it on debrid" link only plays a notice, so the linked services are asked themselves.
        let onlyNotice = stream.infoHash != nil && DebridStore.shared.hasLinked && StreamEngine.hasUncachedMarker(stream)
        if let s = stream.url, !onlyNotice {
            if let u = URL(string: s) ?? s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed).flatMap(URL.init(string:)) {
                return (u, headers)
            }
            throw StreamResolveError.unplayable
        }
        if let hash = stream.infoHash?.lowercased() {
            let base = AppSettings.shared.streamingServerBase
            let order = Self.ways(debrid: DebridStore.shared.hasLinked, server: base != nil, own: TorrentEngine.isOn, byHand: byHand)
            if order.contains(.debrid) {
                let hint = DebridFileHint(fileIdx: stream.fileIdx, fileName: stream.behaviorHints?.filename,
                                          season: video?.season, episode: video?.episode)
                do {
                    let link = try await DebridStore.shared.resolve(hash: hash, hint: hint,
                                                                    preferring: StreamEngine.parse(stream).cachedSlugs)
                    return (link.url, [:])
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // A streaming server or the device itself can still play what debrid doesn't have.
                    if order.count == 1 { throw error }
                    if order.contains(.own), !TorrentEngine.isAllowed { 
                        let missing = DebridStore.shared.linked.count > 1 ? "Your debrid services don't have this one." : "Your debrid service doesn't have this one."
                        throw TorrentEngine.Problem.needsConsent(because: error as? DebridError == .notCached ? missing : error.localizedDescription)
                    }
                }
            }
            if order.contains(.own) {
                return (try await TorrentEngine.shared.open(stream, hash: hash, video: video), [:])
            }
            guard let base else { throw StreamResolveError.needsStreamingServer }
            let trackers = (stream.sources ?? []).filter { $0.hasPrefix("tracker:") }
            var idx = stream.fileIdx
            if let createURL = URL(string: "\(base)/\(hash)/create") {
                let body: [String: Any] = [
                    "torrent": ["infoHash": hash],
                    "peerSearch": ["sources": ["dht:\(hash)"] + trackers, "min": 40, "max": 200],
                    "guessFileIdx": [:] as [String: Any],
                ]
                if let r = try? await HTTP.postJSON(CreateResponse.self, createURL, body: body), idx == nil {
                    idx = r.guessedFileIdx
                }
            }
            var s = "\(base)/\(hash)/\(idx ?? 0)"
            if !trackers.isEmpty {
                s += "?" + trackers.map { "tr=" + $0.stremioPathEncoded }.joined(separator: "&")
            }
            guard let u = URL(string: s) else { throw StreamResolveError.unplayable }
            return (u, [:])
        }
        if let page = stream.ytId.flatMap(YouTubeVideo.page) { return (page, [:]) }
        if let e = stream.externalUrl, let u = URL(string: e) { throw StreamResolveError.external(u) }
        throw StreamResolveError.unplayable
    }

    // MARK: Requests

    /// `automatic` marks a pick the app made itself (auto-select, next episode): if it fails to
    /// resolve, the next few ranked sources are tried before giving up.
    static func request(meta: MetaItem, video: Video?, pick first: ScoredStream, ranked: RankedStreams,
                        subtitles: [SubtitleTrack], automatic: Bool = false, byHand: Bool = false,
                        startOver: Bool = false, from search: StreamPickerModel? = nil) async throws -> PlaybackRequest {
        var pick = first
        var resolvedPick: (url: URL, headers: [String: String])?
        do {
            resolvedPick = try await resolve(pick.stream, video: video, byHand: byHand)
        } catch let failure {
            if failure is CancellationError { throw failure }
            if case StreamResolveError.external = failure { throw failure }
            guard automatic, AppSettings.shared.tryNextSourceOnFail else { throw failure }
            let others = ranked.all.filter { $0.id != first.id && canPlay($0.stream) }.prefix(4)
            for candidate in others {
                if let r = try? await resolve(candidate.stream, video: video) {
                    pick = candidate
                    resolvedPick = r
                    break
                }
            }
            if resolvedPick == nil { throw failure }
        }
        guard let resolved = resolvedPick else { throw StreamResolveError.unplayable }
        let media = mediaRef(meta: meta, video: video)
        let resume = AppSettings.shared.resumePlayback && !startOver
            ? LibraryStore.shared.resumePoint(metaId: meta.id, videoId: media.videoId)?.position : nil

        var subs = pick.stream.subtitles ?? []
        let known = Set(subs.map(\.url))
        subs += subtitles.filter { !known.contains($0.url) }

        let current = pick.id
        func alternates(_ ranked: RankedStreams) -> [PlaybackSource] {
            ranked.all.filter { canPlay($0.stream) }.prefix(40).map { s in
                PlaybackSource(id: s.id, title: s.headline, detail: s.detailLine, isCurrent: s.id == current) { byHand in
                    try await resolve(s.stream, video: video, byHand: byHand)
                }
            }
        }

        var req = PlaybackRequest(url: resolved.url, headers: resolved.headers, title: meta.name)
        if let video {
            req.subtitle = [video.episodeTag, video.title].compactMap { $0 }.joined(separator: " — ").nilIfEmpty
        } else {
            req.subtitle = meta.year
        }
        req.artwork = meta.heroBackgroundURL ?? meta.posterURL
        req.resumeAt = resume
        req.media = media
        req.externalSubtitles = subs
        req.sources = alternates(ranked)
        if let search, !search.hasAllAnswers {
            req.laterSources = { (alternates(search.ranked), search.hasAllAnswers || !search.isLoading) }
        }
        if let video, let next = meta.video(after: video.id) {
            let previous = pick.stream
            req.nextEpisodeId = next.id
            req.nextEpisode = { await nextRequest(meta: meta, after: video, previous: previous) }
        }
        if let video, let all = meta.videos, all.count > 1 {
            let previous = pick.stream
            let art = [meta.heroBackgroundURL, meta.posterURL].compactMap { $0 }
            req.episodes = all.filter { $0.episode != nil }.map { episode in
                PlaybackEpisode(id: episode.id, season: episode.season ?? 1,
                                title: [episode.episode.map { "\($0)." }, episode.title ?? "Episode"].compactMap { $0 }.joined(separator: " "),
                                detail: episode.released.map { String($0.prefix(10)) }, isCurrent: episode.id == video.id,
                                video: episode, art: art) {
                    await self.request(meta: meta, episode: episode, previous: previous)
                }
            }
        }
        return req
    }

    /// Picks the stream for the next episode that best matches what was just playing.
    static func nextRequest(meta: MetaItem, after video: Video, previous: AddonStream) async -> PlaybackRequest? {
        guard let next = meta.video(after: video.id) else { return nil }
        return await request(meta: meta, episode: next, previous: previous)
    }

    /// Finds and prepares the stream for one episode, close to what was playing before.
    static func request(meta: MetaItem, episode next: Video, previous: AddonStream) async -> PlaybackRequest? {
        let model = StreamPickerModel(meta: meta, video: next)
        Task { await model.load() }
        let favorite = StreamPickerModel.Favorite(group: previous.behaviorHints?.bingeGroup, addon: previous.addonId)
        guard let pick = await model.autoPick(favorite: AppSettings.shared.keepSameSource ? favorite : nil) else { return nil }
        await model.waitForSubtitles()
        return try? await request(meta: meta, video: next, pick: pick, ranked: model.ranked, subtitles: model.subtitles, automatic: true, from: model)
    }

    /// The release a show was last watched in, else another one of the same addon.
    static func same(as favorite: StreamPickerModel.Favorite?, in playable: [ScoredStream]) -> ScoredStream? {
        guard let favorite else { return nil }
        return playable.first { favorite.group != nil && $0.stream.behaviorHints?.bingeGroup == favorite.group }
            ?? playable.first { $0.stream.addonId == favorite.addon && $0.isCached }
            ?? playable.first { $0.stream.addonId == favorite.addon }
    }

    /// The source the user picked for a show, while "Keep the same source" is on.
    static func favorite(of metaId: String) -> StreamPickerModel.Favorite? {
        guard AppSettings.shared.keepSameSource, let entry = LibraryStore.shared.entry(metaId), let addon = entry.preferredAddonId else { return nil }
        return StreamPickerModel.Favorite(group: entry.preferredBingeGroup, addon: addon)
    }
}
