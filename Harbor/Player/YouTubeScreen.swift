import SwiftUI

// YouTube videos that addons point at. YouTube only lets its own player show them, so they play in that player on a
// screen of Pier's, and their place is kept like that of any other title.

enum YouTubeVideo {
    static let refusal = "YouTube won't play this one outside its own app."
    static let silence = "YouTube didn't answer. Check your connection."

    static func page(_ id: String) -> URL? { URL(string: "https://www.youtube.com/watch?v=\(id)") }

    /// The video of a `page`, for telling such a request from a file.
    static func id(ofPage url: URL) -> String? {
        guard url.host == "www.youtube.com", url.path == "/watch" else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value
    }

    /// The video a link from a video site leads to, in any of the forms YouTube's links come in.
    static func id(ofLink link: String) -> String? {
        guard let parts = URLComponents(string: link), let host = parts.host?.lowercased() else { return nil }
        let path = parts.path.split(separator: "/").map(String.init)
        let id: String? = if host == "youtu.be" || host == "www.youtu.be" { path.first }
            else if host != "youtube.com" && !host.hasSuffix(".youtube.com") { nil }
            else if path.first == "watch" { parts.queryItems?.first { $0.name == "v" }?.value }
            else if path.count == 2, ["shorts", "live", "embed"].contains(path[0]) { path[1] } else { nil }
        return id.flatMap { $0.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) == nil ? nil : $0 }
    }

    /// The video in an addon's own id, `yt_id:<video>` with or without `:season:episode`. Channels and searches have none.
    static func id(inAddonID id: String?) -> String? {
        guard let id, id.hasPrefix("yt_id:") else { return nil }
        let part = String(id.dropFirst(6).prefix { $0 != ":" })
        return part.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) == nil ? nil : part
    }

    /// A YouTube file that holds nothing but sound. Addons that list every format offer these as videos.
    static func isSoundOnly(_ address: String?) -> Bool {
        guard let address, let parts = URLComponents(string: address),
              parts.host?.lowercased().hasSuffix("googlevideo.com") == true else { return false }
        if let mime = parts.queryItems?.first(where: { $0.name == "mime" })?.value { return mime.lowercased().hasPrefix("audio/") }
        return parts.path.contains("/mime/audio/")
    }

    /// What an addon lists for a YouTube video, as Pier offers it: no files with only sound, and one row that plays
    /// the video itself where such a file was all that pointed at it.
    static func tidy(_ streams: [AddonStream], videoID: String?) -> [AddonStream] {
        var offered = Set(streams.filter { $0.url == nil }.compactMap(\.ytId))
        // Such an addon sends its rows twice: with the video's details and as streams.
        var rows = Set<String>()
        return streams.compactMap { stream in
            var stream = stream
            if isSoundOnly(stream.url) {
                guard let id = stream.ytId ?? videoID, offered.insert(id).inserted else { return nil }
                var row = AddonStream(name: "YouTube", description: "Plays in Pier")
                row.ytId = id
                row.subtitles = stream.subtitles
                row.addonId = stream.addonId
                row.addonName = stream.addonName
                row.addonPriority = stream.addonPriority
                row.addonReturnIdx = stream.addonReturnIdx
                return row
            }
            if videoID != nil, stream.url == nil, let target = stream.ytId ?? stream.externalUrl, !rows.insert(target).inserted { return nil }
            if stream.ytId != nil, stream.description?.contains("built-in YouTube Player") == true { stream.description = "Plays in Pier" }
            return stream
        }
    }
}

extension PlaybackRequest {
    /// Set when this is a YouTube video instead of a file.
    var youTubeID: String? { YouTubeVideo.id(ofPage: url) }
}

/// What YouTube's player last said about itself.
struct YouTubeReport {
    /// -1 not started, 0 ended, 1 playing, 2 paused, 3 loading, 5 ready to start.
    var state: Int?
    var time: Double?
    var duration: Double?
    var error: Int?

    init(_ body: [String: Any]) {
        func number(_ key: String) -> Double? { (body[key] as? NSNumber)?.doubleValue }
        state = number("state").map { Int($0) }
        time = number("time")
        duration = number("duration")
        error = number("error").map { Int($0) }
    }
}

/// YouTube's player over the whole screen, with the title above it when the phone is upright.
struct YouTubeScreen: View {
    let request: PlaybackRequest
    let videoID: String
    @State private var problem: String?
    @State private var answered = false
    @State private var isPlaying = false
    @State private var hasEnded = false
    @State private var position = 0.0
    @State private var duration = 0.0
    @State private var lastReport = Date.distantPast
    @State private var attempt = 0
    @State private var nextTask: Task<Void, Never>?
    /// What the player last said it was doing. Nothing yet for a new one.
    @State private var lastState: Int?
    /// YouTube's player now and then stays on its loading circle for good, so one that hangs is asked to play, then made again.
    @State private var retries = 0
    @State private var nudges = 0
    /// Where a player that is made again goes on from.
    @State private var goOnAt: Int?

    private var start: Int { goOnAt ?? request.resumeAt.map { max(Int($0), 0) } ?? 0 }

    var body: some View {
        GeometryReader { geo in
            // A phone on its side. An iPad has room for the title either way.
            let wide = geo.size.width > geo.size.height && geo.size.height < 500
            VStack(spacing: 0) {
                if !wide { bar }
                Group {
                    if let problem { failure(problem) } else {
                        SportsEmbedView(page: .player(.youtube(id: videoID, start: start)), onYouTube: heard, nudges: nudges)
                            .id(attempt)
                            .aspectRatio(wide ? geo.size.width / max(geo.size.height, 1) : 16 / 9, contentMode: .fit)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay(alignment: .topLeading) {
                // Beside the picture, where YouTube's own buttons aren't.
                if wide { closeButton(onArt: true).padding(.leading, 12).padding(.top, 12).offset(x: -min(geo.safeAreaInsets.leading, 50)) }
            }
            .statusBarHidden(wide)
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear { PlayerOrientation.enter() }
        .task(id: attempt) { await watch() }
        .onDisappear {
            nextTask?.cancel()
            if !hasEnded { save(ended: true) }
            if PlayerPresenter.shared.current == nil { PlayerOrientation.leave() }
        }
    }

    private var bar: some View {
        HStack(spacing: 12) {
            closeButton(onArt: false)
            VStack(alignment: .leading, spacing: 2) {
                Text(request.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.ink).lineLimit(1)
                if let subtitle = request.subtitle {
                    Text(subtitle).font(.system(size: 12.5)).foregroundStyle(Color.inkMuted).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Spacing.page).padding(.vertical, 8)
    }

    /// Looks after one player for as long as it is there.
    private func watch() async {
        var waited = 0, stuck = 0, stuckOn: Int?, played = 0
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, problem == nil else { return }
            waited += 1
            if !answered {
                if waited >= 25 { problem = YouTubeVideo.silence; return }
                continue
            }
            switch lastState {
            case 1, 2, 0:
                stuck = 0
                // Good again, so a later hang gets its own tries.
                if lastState == 1 { played += 1; if played >= 30 { retries = 0 } }
                continue
            default: break
            }
            if lastState != stuckOn { (stuckOn, stuck) = (lastState, 0) }
            stuck += 1
            if stuck == 5 { nudges += 1 }
            // It also says "not started" while an ad runs, and a slow connection may load for a while further in.
            guard stuck >= (lastState == 3 ? position > 0 ? 20 : 10 : 35) else { continue }
            #if DEBUG
            print("youtube: stuck in state \(lastState ?? -9) at \(Int(position)), \(retries) new starts so far")
            #endif
            guard retries < 2 else { problem = YouTubeVideo.silence; return }
            retries += 1
            startAgain()
            return
        }
    }

    private func startAgain() {
        if position > 0 { goOnAt = Int(position) }
        (answered, isPlaying, lastState) = (false, false, nil)
        attempt += 1
    }

    private func closeButton(onArt: Bool) -> some View {
        Button(action: close) {
            if Studio.on { StudioIcon(symbol: "xmark", size: 38, onArt: onArt) } else {
                Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 38, height: 38).background(.black.opacity(0.55), in: Circle())
            }
        }
        .accessibilityLabel("Close")
    }

    private func failure(_ text: String) -> some View {
        VStack(spacing: 18) {
            Text(text).font(.subheadline).foregroundStyle(Color.ink).multilineTextAlignment(.center).frame(maxWidth: 400)
            if Studio.on {
                HStack(spacing: 10) { failureButtons }.buttonStyle(.studio())
            } else {
                HStack(spacing: 10) { failureButtons }.buttonStyle(GlassPillStyle())
            }
        }
        .padding(28)
    }

    @ViewBuilder private var failureButtons: some View {
        if problem != YouTubeVideo.refusal {
            Button("Retry") { problem = nil; retries = 0; startAgain() }
        }
        Button("Open in YouTube") { if let page = YouTubeVideo.page(videoID) { UIApplication.shared.open(page) } }
    }

    private func heard(_ report: YouTubeReport) {
        answered = true
        if let error = report.error {
            #if DEBUG
            print("youtube: error \(error)")
            #endif
            save(ended: false)
            isPlaying = false
            problem = YouTubeVideo.refusal
            return
        }
        if let length = report.duration, length > 0 { duration = length }
        if let state = report.state {
            #if DEBUG
            if state != lastState { print("youtube: state \(state)") }
            #endif
            lastState = state
            let was = isPlaying
            isPlaying = state == 1
            if isPlaying { hasEnded = false }
            if was, state == 2 { save(ended: false) }
            if state == 0, !hasEnded, position > 0 { ended() }
        }
        // Until it plays, it reports 0 even when it is about to start further in.
        guard isPlaying, let time = report.time else { return }
        position = time
        if Date().timeIntervalSince(lastReport) >= 5 { save(ended: false) }
    }

    private func save(ended: Bool, finished: Bool = false) {
        guard let media = request.media, duration > 0, position > 0 else { return }
        lastReport = Date()
        #if DEBUG
        print("youtube: at \(Int(position)) of \(Int(duration))\(ended ? ", closed" : "")\(finished ? ", finished" : "")")
        #endif
        if ended {
            PlayerPresenter.shared.reporter?.playbackEnded(media: media, position: position, duration: duration, finished: finished)
        } else {
            PlayerPresenter.shared.reporter?.playbackProgress(media: media, position: position, duration: duration)
        }
    }

    private func ended() {
        hasEnded = true
        position = duration
        save(ended: true, finished: true)
        guard let build = request.nextEpisode, AppSettings.shared.autoPlayNext else { return }
        nextTask = Task {
            guard var next = await build(), !Task.isCancelled, hasEnded,
                  PlayerPresenter.shared.current?.id == request.id else { return }
            next.id = request.id
            PlayerPresenter.shared.current = next
        }
    }

    private func close() {
        if problem != nil { PlayerPresenter.shared.lastFailed = true }
        PlayerOrientation.leave()
        PlayerPresenter.shared.dismiss()
    }
}

#if DEBUG
/// `-debugRoute youtubetest`: what Pier makes of YouTube rows, without a network.
enum YouTubeSelfTest {
    static func run() {
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            print("\(ok ? "PASS" : "FAIL") youtube: \(what)")
            if !ok { failures += 1 }
        }
        let file = "https://rr3---sn-test.googlevideo.com/videoplayback?expire=1&itag="
        func row(_ name: String, _ url: String) -> AddonStream { AddonStream(name: name, url: url) }
        let sound = row("YT-DLP Player audio only", file + "773&mime=audio%2Fmp4&rqh=1")
        let picture = row("YT-DLP Player 1080p", file + "299&mime=video%2Fmp4")
        var own = AddonStream(name: "Stremio Player", description: "Click to watch using Stremio's built-in YouTube Player")
        own.ytId = "aqz-KE-bpKQ"

        check(YouTubeVideo.isSoundOnly(sound.url) && !YouTubeVideo.isSoundOnly(picture.url), "a sound file is told from a video")
        check(!YouTubeVideo.isSoundOnly("https://example.com/a.mp4?mime=audio%2Fmp4"), "other sites are left alone")
        let one = YouTubeVideo.tidy([picture, sound, sound], videoID: "aqz-KE-bpKQ")
        check(one.count == 2 && one[0] == picture && one[1].ytId == "aqz-KE-bpKQ" && one[1].url == nil, "sound files become one YouTube row")
        check(YouTubeVideo.tidy([picture, sound], videoID: nil) == [picture], "without a known video the sound file is hidden")
        let both = YouTubeVideo.tidy([sound, own], videoID: "aqz-KE-bpKQ")
        check(both.count == 1 && both[0].name == "Stremio Player" && both[0].description == "Plays in Pier", "the addon's own YouTube row stays, with Pier's words")
        check(YouTubeVideo.tidy([own, own], videoID: "aqz-KE-bpKQ").count == 1, "a row sent twice is offered once")
        check(YouTubeVideo.id(inAddonID: "yt_id:aqz-KE-bpKQ:1:1") == "aqz-KE-bpKQ"
            && YouTubeVideo.id(inAddonID: "yt_id:UCSMOQeBJ2RAnuFungnQOxLg") == nil
            && YouTubeVideo.id(inAddonID: "tt1254207") == nil, "the video is read from the addon's id")
        check(YouTubeVideo.page("aqz-KE-bpKQ").flatMap(YouTubeVideo.id(ofPage:)) == "aqz-KE-bpKQ", "a YouTube page is told from a file")
        check(["https://www.youtube.com/watch?v=aqz-KE-bpKQ&t=4", "https://youtu.be/aqz-KE-bpKQ", "https://m.youtube.com/shorts/aqz-KE-bpKQ"].allSatisfy { YouTubeVideo.id(ofLink: $0) == "aqz-KE-bpKQ" }
            && YouTubeVideo.id(ofLink: "https://www.youtube.com/@Blender") == nil && YouTubeVideo.id(ofLink: "https://notyoutube.com/watch?v=aqz-KE-bpKQ") == nil,
              "the video is read from a video site's link")
        print("youtube self test: \(failures == 0 ? "all passed" : "\(failures) failed")")
    }
}
#endif
