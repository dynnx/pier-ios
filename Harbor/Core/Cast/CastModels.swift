import Foundation
import Network

// Casting: send the stream that is playing to a TV on the local network. Ported from desktop Harbor's
// `src-tauri/src/cast.rs`, `dlna.rs` and `roku.rs`. Desktop runs a local proxy that converts and re-serves
// every stream; iOS has no such server, so the receiver fetches the stream's own URL directly.
//
// The files in this folder are the same in Harbor for iOS (Harbor/Core/Cast) and HarborTV (HarborTV/Services/Cast).
// Keep them byte-identical; what differs between the two is behind `#if os(...)`.

/// What this device is called in messages.
enum CastHere {
    #if os(tvOS)
    static let name = "Apple TV"
    #else
    static let name: String = {
        var info = utsname()
        uname(&info)
        let own = withUnsafeBytes(of: &info.machine) { String(decoding: Array($0.prefix(while: { $0 != 0 })), as: UTF8.self) }
        let machine: String = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? own
        return machine.hasPrefix("iPad") ? "iPad" : "iPhone"
    }()
    #endif
}

enum CastKind: String, Sendable {
    case chromecast, roku, dlna

    var label: String {
        switch self {
        case .chromecast: "Chromecast · Google TV"
        case .roku: "Roku"
        case .dlna: "DLNA"
        }
    }

    var symbol: String {
        switch self {
        case .chromecast: "tv.badge.wifi"
        case .roku: "tv"
        case .dlna: "tv.and.mediabox"
        }
    }

    /// Desktop's `kind_priority`: when one host answers as several kinds, the lower one is kept.
    var priority: Int {
        switch self {
        case .chromecast: 0
        case .roku: 2
        case .dlna: 3
        }
    }
}

/// Desktop's `DlnaVendor`. Decides the DIDL-Lite profile and the load timing quirks.
enum DLNAVendor: String, Sendable {
    case samsung, lgWebOS, sonyBravia, panasonic, hisenseVidaa, other

    /// Desktop's `classify_vendor`.
    static func classify(name: String, model: String, manufacturer: String) -> DLNAVendor {
        let n = name.lowercased(), mo = model.lowercased(), mf = manufacturer.lowercased()
        if mf.contains("samsung") || n.contains("samsung") || mo.contains("samsung") { return .samsung }
        if mf.contains("lg") || mo.contains("webos") || n.contains("[lg]") || n.hasPrefix("lg ") || mo.hasPrefix("lg ") {
            return .lgWebOS
        }
        if mf.contains("sony") || n.contains("bravia") || mo.contains("bravia")
            || mo.hasPrefix("kdl-") || mo.hasPrefix("kd-") || mo.hasPrefix("xbr-") {
            return .sonyBravia
        }
        if mf.contains("panasonic") || n.contains("viera") || mo.contains("viera") { return .panasonic }
        if mf.contains("hisense") || mo.contains("vidaa") || n.contains("vidaa") || n.contains("hisense") {
            return .hisenseVidaa
        }
        return .other
    }
}

struct CastDevice: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var model: String?
    var kind: CastKind
    /// IP (and port) the device answered from. Empty for a Chromecast, which is reached through its Bonjour name.
    var host: String = ""
    /// DLNA: the AVTransport control URL. Roku: the ECP base ("http://ip:8060/").
    var controlURL: String?
    var vendor: DLNAVendor = .other
    /// Chromecast: the Bonjour service to connect to.
    var endpoint: NWEndpoint?
    /// Desktop's `detect_audio_only`: a speaker cannot show video.
    var audioOnly = false

    static func == (a: CastDevice, b: CastDevice) -> Bool {
        a.id == b.id && a.name == b.name && a.controlURL == b.controlURL && a.kind == b.kind
    }

    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// Desktop's `detect_audio_only`.
    static func looksAudioOnly(name: String, model: String?, kind: CastKind) -> Bool {
        let m = (model ?? "").lowercased()
        let blob = "\(name.lowercased()) \(m)"
        if ["nest hub", "echo show", "tv ", " tv", "display"].contains(where: blob.contains) { return false }
        let speakers = ["sonos", "echo dot", "echo studio", "homepod", "home pod", "google home mini", "google nest mini",
                        "nest audio", "speaker", "soundbar", "playbar", "play:1", "play:3", "play:5", "era 100",
                        "era 300", "five "]
        if speakers.contains(where: blob.contains) { return true }
        if kind == .chromecast {
            return ["chromecast audio", "nest audio", "google home mini", "nest mini"].contains(where: m.contains)
        }
        return false
    }
}

/// What gets sent to the receiver.
struct CastMedia: Sendable {
    var url: URL
    var headers: [String: String] = [:]
    var title: String
    var poster: URL?
    /// Seconds to start from.
    var position: Double = 0
    var isLive = false
}

enum CastPlayerState: String, Sendable {
    case idle, buffering, playing, paused

    /// Desktop's `normalize_player_state`, over the state names of all three protocols.
    static func normalize(_ raw: String) -> CastPlayerState? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "PLAY", "PLAYING": .playing
        case "PAUSE", "PAUSED", "PAUSED_PLAYBACK", "PAUSED_RECORDING": .paused
        case "BUFFER", "BUFFERING", "TRANSITIONING", "STARTUP": .buffering
        case "STOP", "STOPPED", "IDLE", "NO_MEDIA_PRESENT", "CLOSE", "NONE", "ERROR": .idle
        default: nil
        }
    }
}

/// One poll of a receiver.
struct CastStatus: Sendable {
    var state: CastPlayerState?
    var position: Double?
    var duration: Double?
    /// The receiver reported a playback error of its own.
    var failed = false
    /// The receiver played the stream to its end.
    var finished = false
}

struct CastError: LocalizedError, Sendable {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }

    /// Turns a transport failure into something a viewer can act on (desktop's `humanize_cast_error`).
    static func humanized(_ error: Error) -> CastError {
        if let cast = error as? CastError { return cast }
        if error is CancellationError { return CastError("Cancelled.") }
        if let net = error as? NWError {
            switch net {
            case .posix(let code):
                switch code {
                case .ECONNREFUSED: return CastError("Device refused the connection. Try restarting it.")
                case .ETIMEDOUT, .EHOSTUNREACH, .ENETUNREACH, .EHOSTDOWN, .ENETDOWN:
                    return CastError("Couldn't reach the device. Check it's on the same Wi-Fi as this \(CastHere.name).")
                case .ECONNRESET, .ENOTCONN, .EPIPE, .ECONNABORTED:
                    return CastError("Device dropped the connection. It may be busy with another app, asleep, or another phone is already casting to it. Wake the screen, stop other casts, and try again.")
                default: break
                }
            case .tls:
                return CastError("Secure handshake failed. Make sure the TV is on the same network, and update its firmware if this keeps happening.")
            case .dns:
                return CastError("Couldn't find the device on the network any more. Refresh the list and try again.")
            default: break
            }
        }
        if let url = error as? URLError {
            switch url.code {
            case .timedOut, .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet:
                return CastError("Couldn't reach the device. Check it's on the same Wi-Fi as this \(CastHere.name).")
            default: break
            }
        }
        return CastError(error.localizedDescription)
    }
}

// MARK: - What can be cast

/// Whether a stream can be handed to a receiver. The TV fetches the URL by itself, so the stream has to be a
/// plain http(s) address that another device on the network can open with no extra request headers.
enum CastAbility: Equatable, Sendable {
    case ok
    /// The stream is played with request headers that a TV will not send. It may still work.
    case needsHeaders([String])
    case notCastable(String)

    /// Headers every client sends anyway, or that only shape the request. They are not credentials.
    private static let harmlessHeaders: Set<String> = [
        "user-agent", "accept", "accept-language", "accept-encoding", "connection", "range", "icy-metadata",
    ]

    static func check(url: URL, headers: [String: String]) -> CastAbility {
        let scheme = (url.scheme ?? "").lowercased()
        if url.isFileURL || scheme == "file" {
            return .notCastable("This is a file on this \(CastHere.name). A TV can only play streams it can fetch from the internet by itself, so downloads cannot be cast.")
        }
        guard scheme == "http" || scheme == "https" else {
            return .notCastable("Only direct http or https streams can be cast. This one is a \(scheme.isEmpty ? "local" : scheme) source that only this \(CastHere.name) can open.")
        }
        let host = (url.host ?? "").lowercased()
        if host.isEmpty || host == "localhost" || host == "::1" || host.hasPrefix("127.") || host == "0.0.0.0" {
            return .notCastable("This stream is served by Pier on this \(CastHere.name) (a torrent without a debrid link, or a local file), so a TV cannot fetch it. Pick a direct or debrid source to cast.")
        }
        let needed = headers.keys.filter { !harmlessHeaders.contains($0.lowercased()) }.sorted()
        return needed.isEmpty ? .ok : .needsHeaders(needed)
    }

    var headerExplanation: String? {
        guard case .needsHeaders(let names) = self else { return nil }
        return "This stream is played with extra request headers (\(names.joined(separator: ", "))). A TV fetches the stream by itself and cannot send them, so the source may refuse it. You can try anyway, or pick another source."
    }
}

// MARK: - Content types

enum CastMIME {
    /// MIME type by file extension, or nil when the URL does not name one.
    static func byExtension(_ url: URL) -> String? {
        switch url.pathExtension.lowercased() {
        case "mp4", "m4v": "video/mp4"
        case "mov": "video/quicktime"
        case "mkv", "mks": "video/x-matroska"
        case "webm": "video/webm"
        case "avi": "video/x-msvideo"
        case "wmv": "video/x-ms-wmv"
        case "flv": "video/x-flv"
        case "mpg", "mpeg": "video/mpeg"
        case "ts", "m2ts", "mts": "video/mp2t"
        case "3gp": "video/3gpp"
        case "m3u8", "m3u": "application/x-mpegURL"
        case "mpd": "application/dash+xml"
        case "mp3": "audio/mpeg"
        case "m4a", "m4b": "audio/mp4"
        case "aac": "audio/aac"
        case "flac": "audio/flac"
        case "wav": "audio/wav"
        case "ogg", "oga", "opus": "audio/ogg"
        default: nil
        }
    }

    /// A served `Content-Type` worth trusting: a real media type, not a generic download type.
    static func usable(_ served: String?) -> String? {
        guard let base = served?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased(),
              !base.isEmpty else { return nil }
        if base.hasPrefix("video/") || base.hasPrefix("audio/") || base.contains("mpegurl") || base.contains("dash+xml") {
            return base
        }
        return nil
    }

    static func isAudio(_ mime: String?) -> Bool {
        mime?.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("audio/") ?? false
    }

    static func isHLS(_ mime: String?, url: URL) -> Bool {
        if let mime, mime.lowercased().contains("mpegurl") { return true }
        return url.pathExtension.lowercased() == "m3u8"
    }

    /// DLNA `protocolInfo` MIME. Desktop: default `video/mp4` (`video/mpeg` when live), and MPEG-TS is always
    /// `video/mpeg` because a 2014 Samsung refuses `video/mp2t` as an illegal MIME type (`dlna_mime`).
    static func dlna(url: URL, served: String?, isLive: Bool) -> String {
        let mime = usable(served) ?? byExtension(url) ?? (isLive ? "video/mpeg" : "video/mp4")
        switch mime.lowercased() {
        case "video/mp2t", "video/mp2ts", "video/vnd.dlna.mpeg-tts": return "video/mpeg"
        case "application/x-mpegurl": return "application/vnd.apple.mpegurl"
        default: return mime
        }
    }

    /// Chromecast `contentType`. Desktop's `chromecast_content_type`: playlists and MPEG-TS are named, audio keeps
    /// its own type, and every other video container is announced as `video/mp4` (the Default Media Receiver
    /// refuses to try `video/x-matroska`, but plays a compatible MKV when it is announced as MP4).
    static func chromecast(url: URL, served: String?) -> String {
        let mime = usable(served) ?? byExtension(url)
        if isAudio(mime), let mime { return mime }
        if isHLS(mime, url: url) { return "application/x-mpegURL" }
        if let mime, mime.contains("dash+xml") { return "application/dash+xml" }
        if mime == "video/mp2t" { return "video/mp2t" }
        if mime == "video/webm" { return "video/webm" }
        return "video/mp4"
    }

    /// Roku Media Assistant `videoFormat` / `streamformat`. Desktop's `guess_format`.
    static func rokuFormat(url: URL, served: String?) -> String {
        if let lower = served?.lowercased() {
            if lower.contains("dash+xml") { return "dash" }
            if lower.contains("mpegurl") { return "hls" }
            if lower.contains("matroska") { return "mkv" }
            if lower.contains("video/mp4") || lower.contains("video/quicktime") || lower.contains("m4v") { return "mp4" }
            if lower.contains("application/vnd.ms-sstr+xml") || lower.contains("smoothstreaming") { return "ism" }
        }
        let path = url.path.lowercased()
        if path.hasSuffix(".m3u8") { return "hls" }
        if path.hasSuffix(".mpd") || path.hasSuffix(".dash") { return "dash" }
        if path.hasSuffix(".mkv") || path.hasSuffix(".mks") { return "mkv" }
        if path.hasSuffix(".m4v") || path.hasSuffix(".mov") { return "mp4" }
        if path.hasSuffix(".ism") || path.contains("/manifest") { return "ism" }
        return "mp4"
    }
}

/// Asks the stream's server, the way a TV would (no extra headers), what it serves.
enum CastProbe {
    struct Result: Sendable {
        var contentType: String?
        /// HTTP status of a header-less request, when the server answered.
        var status: Int?
    }

    static func run(_ url: URL) async -> Result {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        guard let (_, response) = try? await session.bytes(for: request), let http = response as? HTTPURLResponse else {
            return Result()
        }
        return Result(contentType: http.value(forHTTPHeaderField: "Content-Type"), status: http.statusCode)
    }
}

// MARK: - Small XML helpers (desktop's `extract_xml_tag`, `xml_escape`)

enum CastXML {
    /// Text of the first `<tag>…</tag>`.
    static func tag(_ xml: String, _ name: String) -> String? {
        guard let open = xml.range(of: "<\(name)>"),
              let close = xml.range(of: "</\(name)>", range: open.upperBound..<xml.endIndex) else { return nil }
        return xml[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Value of `attr` on the first `<tag …>`.
    static func attribute(_ xml: String, tag: String, _ attr: String) -> String? {
        guard let open = xml.range(of: "<\(tag)"),
              let end = xml.range(of: ">", range: open.upperBound..<xml.endIndex) else { return nil }
        let header = xml[open.upperBound..<end.lowerBound]
        guard let start = header.range(of: "\(attr)=\""),
              let stop = header.range(of: "\"", range: start.upperBound..<header.endIndex) else { return nil }
        return String(header[start.upperBound..<stop.lowerBound])
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}

enum CastClock {
    /// `HH:MM:SS`, the UPnP `REL_TIME` format (desktop's `format_hms`).
    static func hms(_ seconds: Double) -> String {
        let total = Int(max(0, seconds))
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }

    /// Desktop's `parse_hms`. `NOT_IMPLEMENTED` and other non-times give nil.
    static func parse(_ text: String) -> Double? {
        let parts = text.split(separator: ":").map { Double($0) }
        guard parts.count == 3, let h = parts[0], let m = parts[1], let s = parts[2] else { return nil }
        return h * 3600 + m * 60 + s
    }

    /// `1:02:03` / `2:03` for the remote.
    static func display(_ seconds: Double) -> String {
        let total = Int(max(0, seconds.isFinite ? seconds : 0))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}
