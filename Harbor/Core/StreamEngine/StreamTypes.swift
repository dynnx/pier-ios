import Foundation

// Swift port of Harbor's `harbor-core` stream engine (MIT). Types mirror `harbor-core/src/types.rs`.

enum Resolution: Int, Comparable, CaseIterable, Hashable, Sendable {
    case sd, p480, p720, p1080, uhd

    static func < (a: Resolution, b: Resolution) -> Bool { a.rawValue < b.rawValue }

    var label: String {
        switch self {
        case .uhd: "4K"
        case .p1080: "1080p"
        case .p720: "720p"
        case .p480: "480p"
        case .sd: "SD"
        }
    }
}

enum HdrFormat: Hashable, Sendable {
    case hdr10, hdr10Plus, dv, dvHdr10, hlg

    var label: String {
        switch self {
        case .hdr10: "HDR10"
        case .hdr10Plus: "HDR10+"
        case .dv: "DV"
        case .dvHdr10: "DV+HDR10"
        case .hlg: "HLG"
        }
    }
    var isDolbyVision: Bool { self == .dv || self == .dvHdr10 }
}

enum VideoCodec: Hashable, Sendable {
    case hevc, avc, av1, vp9, mpeg2, other

    var label: String {
        switch self {
        case .hevc: "HEVC"
        case .avc: "AVC"
        case .av1: "AV1"
        case .vp9: "VP9"
        case .mpeg2: "MPEG2"
        case .other: "Other"
        }
    }
}

enum AudioCodec: Hashable, Sendable {
    case atmos, trueHd, dtsHdMa, dts, ddPlus, ac3, aac, opus, flac, other

    var label: String {
        switch self {
        case .atmos: "Atmos"
        case .trueHd: "TrueHD"
        case .dtsHdMa: "DTS-HD MA"
        case .dts: "DTS"
        case .ddPlus: "DD+"
        case .ac3: "AC3"
        case .aac: "AAC"
        case .opus: "Opus"
        case .flac: "FLAC"
        case .other: "Other"
        }
    }
}

enum ReleaseSource: Hashable, Sendable {
    case bluRay, remux, webDl, webRip, bdRip, hdRip, dvdRip, hdtv, cam, ts, hdts, tc, scr, other

    var label: String {
        switch self {
        case .bluRay: "BluRay"
        case .remux: "REMUX"
        case .webDl: "WEB-DL"
        case .webRip: "WEBRip"
        case .bdRip: "BDRip"
        case .hdRip: "HDRip"
        case .dvdRip: "DVDRip"
        case .hdtv: "HDTV"
        case .cam: "CAM"
        case .ts: "TS"
        case .hdts: "HDTS"
        case .tc: "TC"
        case .scr: "SCR"
        case .other: "Other"
        }
    }

    /// Sources that land in the "Rough" tier (theater captures and screeners).
    var isRough: Bool {
        switch self {
        case .cam, .ts, .hdts, .tc, .scr: true
        default: false
        }
    }
    /// Rust `is_theater_source`: CAM / TS / HDTS / TC (screeners excluded).
    var isTheater: Bool {
        switch self {
        case .cam, .ts, .hdts, .tc: true
        default: false
        }
    }
    /// Rust `is_webish_source`.
    var isWebish: Bool {
        switch self {
        case .webDl, .webRip, .bluRay, .bdRip: true
        default: false
        }
    }
}

enum StreamTier: Int, Comparable, CaseIterable, Hashable, Sendable {
    case uhdDv, uhdHdr, uhd, p1080Hdr, p1080, p720, sd, rough

    static func < (a: StreamTier, b: StreamTier) -> Bool { a.rawValue < b.rawValue }

    var label: String {
        switch self {
        case .uhdDv: "4K DV"
        case .uhdHdr: "4K HDR"
        case .uhd: "4K"
        case .p1080Hdr: "1080p HDR"
        case .p1080: "1080p"
        case .p720: "720p"
        case .sd: "SD"
        case .rough: "Rough"
        }
    }
}

/// Mirror of Rust `ParsedStream`. `audioCodec`/`audioChannels`/`bitDepth` flatten Rust's `AudioInfo`.
struct ParsedStream {
    let stream: AddonStream
    var parsedTitle: String
    var episodeTitle: String?
    var resolution: Resolution
    var hdr: HdrFormat?
    var codec: VideoCodec
    var source: ReleaseSource
    var audioCodec: AudioCodec
    /// Speaker count as in Rust: 8 = 7.1, 7 = 6.1, 6 = 5.1, 3 = 2.1, 2 = stereo / unknown.
    var audioChannels: Int
    var bitDepth: Int?
    /// Language names as the parser emits them ("English", "Spanish", ..., "Multi").
    var audioLanguages: [String]
    var size: Int64?
    var seeders: Int?
    /// Debrid slug ("rd","tb","ad","pm","dl") -> cached. `false` means the addon explicitly marked it uncached.
    var cached: [String: Bool]
    var inLibrary: [String: Bool]
    /// Lowercase extension: "mkv","mp4","m4v","avi","webm","mov","ts","wmv".
    var container: String?
    var releaseGroup: String?
    var releaseGroupNormalized: String?
    var remux: Bool
    var edition: String?
    var year: Int?
    var yearRange: (Int, Int)?
    var season: Int?
    var episode: Int?
    var episodeEnd: Int?
    var seasonPack: Bool
    var discIndex: Int?
    var repackIteration: Int
    var proper: Bool
    var hardcoded: Bool
    var animeHash: String?
    var scamScore: Int

    /// "7.1" / "6.1" / "5.1" / "2.1"; nil for plain stereo or unknown.
    var channelsLabel: String? {
        switch audioChannels {
        case 8: "7.1"
        case 7: "6.1"
        case 6: "5.1"
        case 3: "2.1"
        default: nil
        }
    }

    /// Debrid slugs the addon reports this stream as cached on, in a stable order.
    var cachedSlugs: [String] {
        StreamEngine.debridSlugs.filter { cached[$0] == true }
    }
}

struct ScoreReason: Hashable, Sendable {
    let signal: String
    let delta: Double
}

struct ScoredStream: Identifiable {
    let parsed: ParsedStream
    let score: Double
    let reasons: [ScoreReason]
    let tier: StreamTier

    var id: String { parsed.stream.id }
    var stream: AddonStream { parsed.stream }

    /// Short chips in display order, e.g. ["4K","DV","HEVC","Atmos","7.1","REMUX"].
    var badges: [String] {
        var out: [String] = [parsed.resolution.label]
        if let h = parsed.hdr { out.append(h.label) }
        if parsed.codec != .other { out.append(parsed.codec.label) }
        if parsed.audioCodec != .other { out.append(parsed.audioCodec.label) }
        if let ch = parsed.channelsLabel { out.append(ch) }
        if parsed.remux {
            out.append("REMUX")
        } else if parsed.source != .other {
            out.append(parsed.source.label)
        }
        if let e = parsed.edition { out.append(e) }
        if parsed.proper {
            out.append("PROPER")
        } else if parsed.repackIteration > 0 {
            out.append("REPACK")
        }
        if parsed.hardcoded { out.append("HC") }
        return out
    }

    /// One-line title, e.g. "4K · DV · REMUX".
    var headline: String {
        var parts: [String] = [parsed.resolution.label]
        if let h = parsed.hdr { parts.append(h.label) }
        if parsed.remux {
            parts.append("REMUX")
        } else if parsed.source != .other {
            parts.append(parsed.source.label)
        }
        return parts.joined(separator: " · ")
    }

    /// e.g. "Torrentio · 54 GB · 120 seeders · RD+ · English".
    var detailLine: String {
        var parts: [String] = []
        let addon = parsed.stream.addonName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !addon.isEmpty { parts.append(addon) }
        if let size = parsed.size, size > 0 { parts.append(size.byteString) }
        if let seeders = parsed.seeders, parsed.stream.url == nil || seeders > 0 {
            parts.append(seeders == 1 ? "1 seeder" : "\(seeders) seeders")
        }
        let slugs = parsed.cachedSlugs
        if !slugs.isEmpty {
            parts.append(slugs.map { $0.uppercased() + "+" }.joined(separator: " "))
        }
        if !parsed.audioLanguages.isEmpty {
            let shown = parsed.audioLanguages.prefix(4).joined(separator: ", ")
            parts.append(parsed.audioLanguages.count > 4 ? shown + ", …" : shown)
        }
        return parts.joined(separator: " · ")
    }

    /// Cached on any debrid, or a direct http(s) url the addon did not mark as "needs download".
    var isCached: Bool { StreamEngine.isCached(parsed) }

    /// Direct http(s) url, or a torrent when a debrid service or streaming server can turn it into one.
    var isPlayableOnDevice: Bool {
        StreamEngine.isHTTP(parsed.stream.url) || (StreamEngine.torrentsPlayable && parsed.stream.infoHash != nil)
    }
}

struct RejectedStream: Identifiable {
    let parsed: ParsedStream
    let reason: String
    var id: String { parsed.stream.id }
    var stream: AddonStream { parsed.stream }
}

/// What we are looking for.
struct StreamContext {
    var kind: String                     // "movie" | "series"
    var title: String?
    var alternateTitles: [String] = []
    var year: Int?
    var season: Int?
    var episode: Int?
    var isAnime: Bool = false
    var releaseDate: String?             // ISO date ("2024-03-01" or full timestamp)
    var runtimeMinutes: Int?
    /// The id asked for is one very video, not a title that releases can be mistaken for.
    var isExactVideo = false

    init(kind: String, title: String? = nil, alternateTitles: [String] = [], year: Int? = nil,
         season: Int? = nil, episode: Int? = nil, isAnime: Bool = false, releaseDate: String? = nil,
         runtimeMinutes: Int? = nil) {
        self.kind = kind; self.title = title; self.alternateTitles = alternateTitles; self.year = year
        self.season = season; self.episode = episode; self.isAnime = isAnime
        self.releaseDate = releaseDate; self.runtimeMinutes = runtimeMinutes
    }
}

/// Maps onto Rust `TrustOptions` + `ScoreOptions`, plus the app-level filters.
struct StreamPreferences {
    var preferredLanguages: [String] = []      // ISO 639-1 codes (language names also accepted)
    var strict: Bool = true                    // strict trust filtering (title/year/season/episode/cinema checks)
    var allowCam: Bool = false
    var maxResolution: Resolution? = nil       // streams above it are dropped (kept if nothing else remains)
    var maxSizeBytes: Int64? = nil
    var respectAddonOrder: Bool = false
    var preferHDR: Bool = true
    var allowSeasonPacks: Bool = true
    var minResolution: Resolution? = nil       // streams below it are dropped (kept if nothing else remains)
    var requirePreferredLanguage: Bool = false // drop streams that name other languages only
    var cachedOnly: Bool = false               // drop torrents no debrid service reports as cached
    var bandwidthMbps: Double? = nil           // streams needing more rank lower
    var customFilter: StreamCustomFilter? = nil // the user's own filter (kept if nothing else remains)

    init(preferredLanguages: [String] = [], strict: Bool = true, allowCam: Bool = false,
         maxResolution: Resolution? = nil, maxSizeBytes: Int64? = nil, respectAddonOrder: Bool = false,
         preferHDR: Bool = true, allowSeasonPacks: Bool = true) {
        self.preferredLanguages = preferredLanguages; self.strict = strict; self.allowCam = allowCam
        self.maxResolution = maxResolution; self.maxSizeBytes = maxSizeBytes
        self.respectAddonOrder = respectAddonOrder; self.preferHDR = preferHDR
        self.allowSeasonPacks = allowSeasonPacks
    }
}

struct RankedStreams {
    /// Best pick that is playable on device if one exists, else best overall.
    var primary: ScoredStream?
    /// Sorted best first (cached / direct streams ahead of uncached torrents, then by score).
    var all: [ScoredStream]
    /// Non-empty tiers in tier order; streams keep the order of `all`.
    var byTier: [(tier: StreamTier, streams: [ScoredStream])]
    var rejected: [RejectedStream]

    static let empty = RankedStreams(primary: nil, all: [], byTier: [], rejected: [])
}

// MARK: - Rust option structs (internal mirrors of TrustOptions / ScoreOptions)

struct TrustOptions {
    var kind: String?
    var expectedTitle: String?
    var expectedYear: Int?
    var expectedSeason: Int?
    var expectedEpisode: Int?
    var releaseDate: String?
    var allowSeasonPacks = false
    var allowCam = false
    var strict = true
    var disabled = false
    var isAnime = false
    /// Anime: every known title (romaji / english / native). Non-anime: optional alternates (see PORT NOTE in trust).
    var expectedTitles: [String] = []
}

struct ScoreOptions {
    var activeDebrids: [String] = []
    /// Language names or prefixes, compared the way Rust does (`lang == p || lang.hasPrefix(p)`, lowercased).
    var preferredLanguages: [String] = []
    var releaseDate: String?
    var mediaKind: String?
    var runtimeMinutes: Int?
    var respectAddonOrder = false
    var preferredReleaseGroup: String?
    var bandwidthMbps: Double?
    var preferSingleAudioTrack = false
    var preferAddonId: String?
    /// App-level (not in Rust): when false the HDR bonus is withheld.
    var preferHDR = true
}
