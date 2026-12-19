import Foundation

/// Entry point of the stream ranking engine: parse -> trust -> score -> rank.
/// Pure Foundation, no actor isolation; safe to call from any background task.
enum StreamEngine {
    static let debridSlugs = ["rd", "tb", "ad", "pm", "dl"]

    // From `src/lib/streams/cached.ts`: an addon url that still needs a debrid download is not "cached".
    static let uncachedMarkerRx = Rx(#"(?i)\b(?:rd|ad|pm|dl|tb|oc)\s*download\b|\buncached\b|[\x{2B07}\x{23F3}\x{231B}\x{23EC}\x{1F53D}\x{2601}]"#)

    static func isHTTP(_ url: String?) -> Bool {
        guard let u = url?.lowercased() else { return false }
        return u.hasPrefix("http://") || u.hasPrefix("https://")
    }

    static func hasUncachedMarker(_ s: AddonStream) -> Bool {
        uncachedMarkerRx.test(Txt("\(s.name ?? "") \(s.title ?? "") \(s.description ?? "")"))
    }

    /// Set by the app before ranking: true when torrents can be played (debrid linked or streaming server set).
    nonisolated(unsafe) static var torrentsPlayable = false

    /// Cached on any debrid, or a direct http(s) url that is not flagged as "needs download".
    static func isCached(_ p: ParsedStream) -> Bool {
        if debridSlugs.contains(where: { p.cached[$0] == true }) { return true }
        return isHTTP(p.stream.url) && !hasUncachedMarker(p.stream)
    }

    // MARK: Parse

    static func parse(_ stream: AddonStream) -> ParsedStream {
        StreamParser.parse(stream)
    }

    /// Parses every stream, fanning out across cores for large batches (parsing is pure).
    static func parseAll(_ streams: [AddonStream]) -> [ParsedStream] {
        let n = streams.count
        if n < 24 { return streams.map(StreamParser.parse) }
        return [ParsedStream](unsafeUninitializedCapacity: n) { buffer, initialized in
            let base = SendablePointer(buffer.baseAddress!)
            let chunk = 8
            DispatchQueue.concurrentPerform(iterations: (n + chunk - 1) / chunk) { c in
                let lo = c * chunk
                let hi = min(lo + chunk, n)
                for i in lo..<hi {
                    (base.pointer + i).initialize(to: StreamParser.parse(streams[i]))
                }
            }
            initialized = n
        }
    }

    private struct SendablePointer: @unchecked Sendable {
        let pointer: UnsafeMutablePointer<ParsedStream>
        init(_ p: UnsafeMutablePointer<ParsedStream>) { pointer = p }
    }

    // MARK: Rank

    static func rank(_ streams: [AddonStream], context: StreamContext, preferences: StreamPreferences) -> RankedStreams {
        rank(streams, context: context, preferences: preferences, now: Date())
    }

    static func rank(_ streams: [AddonStream], context: StreamContext, preferences: StreamPreferences,
                     now: Date) -> RankedStreams {
        if streams.isEmpty { return .empty }

        // Identical ids would collide in SwiftUI lists; keep the first occurrence.
        var seenIds = Set<String>()
        seenIds.reserveCapacity(streams.count)
        let unique = streams.filter { seenIds.insert($0.id).inserted }

        let parsed = parseAll(unique)
        let trustOpts = trustOptions(context, preferences)
        let scoreOpts = scoreOptions(context, preferences)
        let nowMs = StreamDates.nowMs(now)

        var (keep, rejected) = StreamTrust.applyTrust(parsed, trustOpts, now: now)

        // `pipeline.ts` rescueCorroboratedLeaks: early high-res leaks that several independent
        // releases agree on are restored after the cinema-window rules rejected them.
        let rescuedIds = rescueCorroboratedLeaks(rejected, releaseDate: trustOpts.releaseDate, nowMs: nowMs)
        if !rescuedIds.isEmpty {
            keep.append(contentsOf: rejected.filter { rescuedIds.contains($0.id) }.map(\.parsed))
            rejected.removeAll { rescuedIds.contains($0.id) }
        }

        // Corpus stats come from everything trust kept, before the app-level filters, so hiding
        // CAMs does not blind the "theater dominated" detection that penalises fake WEB rips.
        let corpus = StreamScoring.computeCorpusStats(keep, scoreOpts, nowMs: nowMs)

        // App-level filters (not part of harbor-core).
        if !preferences.allowCam {
            keep = keep.filter { p in
                if p.source.isRough {
                    rejected.append(RejectedStream(parsed: p, reason: "cam-hidden"))
                    return false
                }
                return true
            }
        }
        if let maxSize = preferences.maxSizeBytes, maxSize > 0 {
            keep = keep.filter { p in
                if let sz = p.size, sz > maxSize {
                    rejected.append(RejectedStream(parsed: p, reason: "over-size-limit"))
                    return false
                }
                return true
            }
        }
        if let cap = preferences.maxResolution {
            let within = keep.filter { $0.resolution <= cap }
            // Keep the over-cap streams when they are all there is.
            if !within.isEmpty && within.count != keep.count {
                for p in keep where p.resolution > cap {
                    rejected.append(RejectedStream(parsed: p, reason: "over-quality-cap"))
                }
                keep = within
            }
        }

        // Each of these keeps everything when it would otherwise leave nothing to play.
        func narrow(_ reason: String, _ pass: (ParsedStream) -> Bool) {
            let within = keep.filter(pass)
            guard !within.isEmpty, within.count != keep.count else { return }
            for p in keep where !pass(p) { rejected.append(RejectedStream(parsed: p, reason: reason)) }
            keep = within
        }
        if let floor = preferences.minResolution {
            narrow("under-quality-floor") { $0.resolution >= floor }
        }
        if preferences.requirePreferredLanguage, !preferences.preferredLanguages.isEmpty {
            let wanted = Set(preferences.preferredLanguages.map { languageName(for: $0).lowercased() })
            narrow("other-language") { p in
                let langs = p.audioLanguages.map { $0.lowercased() }
                // No language named usually means the original audio; "Multi" may include the wanted one.
                return langs.isEmpty || langs.contains("multi") || langs.contains { wanted.contains($0) }
            }
        }
        if preferences.cachedOnly {
            narrow("not-cached") { isCached($0) }
        }
        if let filter = preferences.customFilter {
            narrow("custom-filter") { filter.matches($0) && (!filter.cachedOnly || isCached($0)) }
        }

        let run = StreamScoring.RunContext(scoreOpts, nowMs: nowMs)
        let scored = keep.map { StreamScoring.scoreStream($0, scoreOpts, corpus, run: run) }
        return rankAndPick(scored, respectAddonOrder: preferences.respectAddonOrder, rejected: rejected)
    }

    /// Port of `rank_and_pick` (ordering follows the TypeScript twin: score first, then cached first).
    static func rankAndPick(_ scored: [ScoredStream], respectAddonOrder: Bool,
                            rejected: [RejectedStream] = []) -> RankedStreams {
        struct Keyed {
            let s: ScoredStream
            let cached: Bool
            let index: Int
        }
        var keyed = scored.enumerated().map { Keyed(s: $0.element, cached: isCached($0.element.parsed), index: $0.offset) }
        keyed.sort { a, b in
            if a.cached != b.cached { return a.cached }
            if respectAddonOrder {
                let pa = a.s.parsed.stream.addonPriority, pb = b.s.parsed.stream.addonPriority
                if pa != pb { return pa < pb }
                let ra = a.s.parsed.stream.addonReturnIdx, rb = b.s.parsed.stream.addonReturnIdx
                if ra != rb { return ra < rb }
            }
            if a.s.score != b.s.score { return a.s.score > b.s.score }
            return a.index < b.index
        }
        let all = keyed.map(\.s)

        // Rust: best cached non-theater -> first non-theater -> first. Run it over the streams that
        // can play on this device first (direct http), then over everything.
        func pick(_ list: [Keyed]) -> ScoredStream? {
            list.first(where: { $0.cached && !$0.s.parsed.source.isTheater })?.s
                ?? list.first(where: { !$0.s.parsed.source.isTheater })?.s
                ?? list.first?.s
        }
        let primary = pick(keyed.filter { $0.s.isPlayableOnDevice }) ?? pick(keyed)

        var buckets: [StreamTier: [ScoredStream]] = [:]
        for s in all { buckets[s.tier, default: []].append(s) }
        let byTier: [(tier: StreamTier, streams: [ScoredStream])] = StreamTier.allCases.compactMap { tier in
            guard let list = buckets[tier], !list.isEmpty else { return nil }
            return (tier: tier, streams: list)
        }

        return RankedStreams(primary: primary, all: all, byTier: byTier, rejected: rejected)
    }

    // MARK: Option mapping

    static func trustOptions(_ c: StreamContext, _ p: StreamPreferences) -> TrustOptions {
        var o = TrustOptions()
        o.kind = c.kind
        o.expectedTitle = c.title.flatMap { $0.isEmpty ? nil : $0 }
        o.expectedYear = c.year
        o.expectedSeason = c.season
        o.expectedEpisode = c.episode
        o.releaseDate = c.releaseDate
        o.allowSeasonPacks = p.allowSeasonPacks
        o.allowCam = p.allowCam
        o.strict = p.strict
        o.isAnime = c.isAnime
        o.disabled = c.isExactVideo
        var titles: [String] = []
        if c.isAnime, let t = o.expectedTitle { titles.append(t) }
        titles.append(contentsOf: c.alternateTitles.filter { !$0.isEmpty })
        o.expectedTitles = titles
        return o
    }

    static func scoreOptions(_ c: StreamContext, _ p: StreamPreferences) -> ScoreOptions {
        var o = ScoreOptions()
        // No debrid account model on iOS yet: a cache flag from any service counts.
        o.activeDebrids = debridSlugs
        o.preferredLanguages = p.preferredLanguages.map(languageName(for:))
        o.releaseDate = c.releaseDate
        o.mediaKind = (c.kind == "series" || c.episode != nil) ? "series" : "movie"
        o.runtimeMinutes = c.runtimeMinutes.flatMap { $0 > 0 ? $0 : nil }
        o.respectAddonOrder = p.respectAddonOrder
        o.preferHDR = p.preferHDR
        o.bandwidthMbps = p.bandwidthMbps
        return o
    }

    /// The parser emits English language names; preferences arrive as ISO 639-1 codes.
    static let isoLanguageNames: [String: String] = [
        "en": "English", "es": "Spanish", "it": "Italian", "de": "German", "fr": "French",
        "pt": "Portuguese", "ru": "Russian", "ja": "Japanese", "ko": "Korean", "zh": "Chinese",
        "hi": "Hindi", "ar": "Arabic", "tr": "Turkish", "nl": "Dutch", "pl": "Polish",
        "ro": "Romanian", "sv": "Swedish", "da": "Danish", "fi": "Finnish", "cs": "Czech",
        "hu": "Hungarian", "th": "Thai", "uk": "Ukrainian", "vi": "Vietnamese", "he": "Hebrew",
        "iw": "Hebrew", "el": "Greek", "id": "Indonesian", "ms": "Malay", "tl": "Tagalog",
        "fil": "Tagalog", "fa": "Persian", "ta": "Tamil", "te": "Telugu", "no": "Norwegian",
        "nb": "Norwegian", "nn": "Norwegian",
    ]

    static func languageName(for code: String) -> String {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { $0.lowercased() } ?? ""
        if let name = isoLanguageNames[base] { return name }
        if base.count <= 3, let name = Locale(identifier: "en_US").localizedString(forLanguageCode: base) {
            return name
        }
        return trimmed   // already a language name ("English")
    }

    // MARK: Early-leak rescue (pipeline.ts)

    static func rescueCorroboratedLeaks(_ rejected: [RejectedStream], releaseDate: String?, nowMs: Double) -> Set<String> {
        guard !rejected.isEmpty, let rd = releaseDate, let t = StreamDates.timestampMs(rd) else { return [] }
        let days = (nowMs - t) / 86_400_000
        guard days > -90 && days < 60 else { return [] }
        let gib = 1_073_741_824.0
        var clusters: [String: [ParsedStream]] = [:]
        for r in rejected {
            guard r.reason.hasPrefix("fresh-cinema-fake") || r.reason.hasPrefix("new-release-stub") else { continue }
            let p = r.parsed
            guard p.resolution == .p1080 || p.resolution == .uhd, let size = p.size else { continue }
            let minSize = p.resolution == .uhd ? 2.5 * gib : gib
            guard Double(size) >= minSize else { continue }
            let bucket = (Double(size) / gib * 4).rounded() / 4
            clusters["\(p.resolution.label)|\(bucket)", default: []].append(p)
        }
        var rescued = Set<String>()
        for list in clusters.values {
            let groups = Set(list.compactMap { $0.releaseGroupNormalized }.filter { !$0.isEmpty })
            if list.count >= 3 || groups.count >= 2 {
                for p in list { rescued.insert(p.stream.id) }
            }
        }
        return rescued
    }
}
