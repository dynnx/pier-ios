import AVFoundation
import Foundation
import Observation
import UIKit

/// State and behaviour of one player session. Owns the mpv engine; views only read state and call
/// the action methods (see `PlayerViewModel+Actions.swift` and `PlayerViewModel+Flow.swift`).
@MainActor
@Observable
final class PlayerViewModel {
    enum Phase: Equatable {
        case loading
        case playing
        case failed(String)
    }

    enum Panel: String, Identifiable {
        case audio, subtitles, sources, speed, more, channels, picture, episodes, harbors
        var id: String { rawValue }
    }

    enum HUD: Equatable {
        case volume(Double)         // 0...1
        case brightness(Double)     // 0...1
    }

    struct SeekFeedback: Equatable {
        var forward: Bool
        var seconds: Int
        var token: Int
    }

    enum SleepTimer: Equatable {
        case off
        case minutes(Int)
        case endOfEpisode
    }

    struct UpNext: Equatable {
        /// Seconds left on the countdown ring; nil when it does not auto-play.
        var remaining: Double?
        static var countdown: Double { Double(max(3, UserDefaults.standard.object(forKey: "nextEpisodeCountdown") as? Int ?? 10)) }
    }

    struct PendingSwitch {
        var url: URL
        var headers: [String: String]
        var sourceID: String?
        var position: Double
    }

    /// The session currently on screen, if any. Lets the app shell feed it late data
    /// (`PlayerViewModel.current?.addSubtitles(...)`).
    static weak var current: PlayerViewModel?

    // MARK: What is playing

    var request: PlaybackRequest
    var title: String
    var subtitle: String?
    var artwork: URL?
    var isLive: Bool
    var sources: [PlaybackSource]
    var currentSourceID: String?
    var switchingSourceID: String?
    var externalSubtitles: [SubtitleTrack]
    var loadingExternalSubtitleID: String?
    var channels: [PlaybackChannel]
    var channelIndex: Int
    var hasNext: Bool
    var isLoadingNext = false

    // MARK: Playback state

    var phase: Phase = .loading
    var isReady = false
    var position = 0.0
    var duration = 0.0
    var isPaused = false
    var isBuffering = false
    var isSeeking = false
    var hasEnded = false
    var isSeekable = true
    var bufferPercent = 0
    var cachedUntil = 0.0
    var speed = 1.0
    var volume = 100.0
    var isMuted = false
    var audioDelay = 0.0
    var subtitleDelay = 0.0
    let soundSync = SubtitleSoundSync()
    var audioTracks: [PlayerTrack] = []
    var subtitleTracks: [PlayerTrack] = []
    var chapters: [PlayerChapter] = []
    var videoSize: CGSize = .zero
    @ObservationIgnored var videoAspect = 0.0
    var isHDR = false
    var aspect: AspectMode = .fit
    var subtitleScale: Double
    var subtitleBackground: Bool
    var subtitlePosition = 100.0
    var reconnectAttempt = 0
    /// The layer mpv draws into; set once the engine exists.
    var surfaceLayer: MPVVideoLayer?
    /// The layer picture in picture is attached to (nil where PiP is unsupported).
    var pipLayer: AVSampleBufferDisplayLayer?
    /// The picture is in the PiP window.
    var pipActive = false
    /// The PiP button was pressed and the window is about to open.
    var pipStarting = false
    var pipPossible = false
    /// The Metal surface is covered while software frames (PiP) are, or were just, on screen.
    var surfaceHidden = false
    /// Subling's overlay over the picture, while Subling is on (Harbor/Subling). Nil otherwise.
    var subling: SublingOverlay?

    // MARK: Segments / next episode

    var segments: [SkipSegment] = []
    var activeSegment: SkipSegment?
    var segmentShownAt = 0.0
    var upNext: UpNext?

    // MARK: UI state

    var controlsVisible = true
    var isLocked = false
    var rotationLocked = false
    var panel: Panel?
    /// The torrent picked in the list of sources that waits for an OK, and why debrid didn't play it.
    var asking: (source: String, because: String?)?
    var picture = PlayerPicture.saved
    /// The upscaling picked in the player. Goes back to what Settings says with another title.
    var anime4K = Anime4K.Choice.automatic
    @ObservationIgnored var shaderFiles: [String] = []
    @ObservationIgnored var shaderOptions = ""
    var deinterlace = false
    var isScrubbing = false
    var scrubPosition = 0.0
    /// Thumbnail for `scrubPosition` while scrubbing, when one is available.
    var scrubPreview: CGImage?
    var showsRemaining = true
    var hud: HUD?
    var seekFeedback: SeekFeedback?
    var isBoosting = false
    var toast: String?
    var sleepTimer: SleepTimer = .off
    var sleepDeadline: Date?
    var showStats = false
    var secondarySubtitleID: Int?
    var abLoopA: Double?
    var abLoopB: Double?
    @ObservationIgnored var didApplySecondaryDefault = false
    @ObservationIgnored var triedSourceIDs: Set<String> = []
    /// Why what was playing is gone, while another source is looked for.
    @ObservationIgnored var sourceDied: String?
    @ObservationIgnored var stallTask: Task<Void, Never>?
    var stats: [PlayerStat] = []

    // MARK: Internals (not observed)

    @ObservationIgnored var engine: MPVPlayerEngine?
    @ObservationIgnored var pip: PlayerPiPController?
    @ObservationIgnored var awaitingSurface = false
    @ObservationIgnored var pipReturnPending = false
    #if DEBUG
    @ObservationIgnored var debugScriptStarted = false
    #endif
    @ObservationIgnored var surfaceRevealTask: Task<Void, Never>?
    @ObservationIgnored var seekPreview: SeekPreviewGenerator?
    @ObservationIgnored var seekPreviewIdleTask: Task<Void, Never>?
    @ObservationIgnored let nowPlaying = NowPlayingController()
    @ObservationIgnored let settings = AppSettings.shared
    @ObservationIgnored var started = false
    @ObservationIgnored var closed = false
    @ObservationIgnored var awaitingStart = false
    @ObservationIgnored var requestedStart: Double?
    @ObservationIgnored var currentURL: URL
    @ObservationIgnored var currentHeaders: [String: String]
    @ObservationIgnored var pendingSwitch: PendingSwitch?
    @ObservationIgnored var providerSegments: [[SkipSegment]] = []
    @ObservationIgnored var chapterSegments: [SkipSegment] = []
    @ObservationIgnored var segmentsKey: String?
    @ObservationIgnored var autoSkipped: Set<String> = []
    @ObservationIgnored var upNextDismissed = false
    @ObservationIgnored var lastProgressReport = Date.distantPast
    @ObservationIgnored var lastNowPlayingUpdate = Date.distantPast
    @ObservationIgnored var lastRetryAt = Date.distantPast
    @ObservationIgnored var lastSeekAt = Date.distantPast
    @ObservationIgnored var liveRetries = 0
    @ObservationIgnored var speedBeforeBoost = 1.0
    @ObservationIgnored var originalBrightness: CGFloat?
    @ObservationIgnored var inBackground = false
    /// Where playback stood when the app went to the background, and when it came back.
    @ObservationIgnored var backgroundPosition: Double?
    @ObservationIgnored var returnedAt = Date.distantPast
    /// Paused when the app left (by the viewer or by the background policy) and not played since.
    @ObservationIgnored var pausedWhileAway = false
    /// Reloads after a stream broke off early, to stop a link that really is short from looping.
    @ObservationIgnored var earlyEndReloads = 0
    @ObservationIgnored var lastEarlyEnd = Date.distantPast
    @ObservationIgnored var autoSubtitleDone = false
    @ObservationIgnored var feedbackToken = 0
    @ObservationIgnored var lastChapterIndex: Int?
    @ObservationIgnored var observers: [NSObjectProtocol] = []
    @ObservationIgnored var hideTask: Task<Void, Never>?
    @ObservationIgnored var hudTask: Task<Void, Never>?
    @ObservationIgnored var feedbackTask: Task<Void, Never>?
    @ObservationIgnored var toastTask: Task<Void, Never>?
    @ObservationIgnored var sleepTask: Task<Void, Never>?
    @ObservationIgnored var statsTask: Task<Void, Never>?
    @ObservationIgnored var upNextTask: Task<Void, Never>?
    @ObservationIgnored var segmentTask: Task<Void, Never>?
    @ObservationIgnored var sourceTask: Task<Void, Never>?
    @ObservationIgnored var laterSourcesTask: Task<Void, Never>?
    @ObservationIgnored var retryTask: Task<Void, Never>?
    @ObservationIgnored var subtitleLoadTask: Task<Void, Never>?
    @ObservationIgnored private var openTask: Task<Void, Never>?

    /// Volume survives from one player session to the next while the app runs.
    static var sessionVolume = 100.0
    static var sessionSubtitlePosition = 100.0

    // Cheap on purpose: SwiftUI may build several of these before one is actually shown. mpv is
    // only created in `start()`.
    init(request: PlaybackRequest) {
        self.request = request
        title = request.title
        subtitle = request.subtitle
        artwork = request.artwork
        isLive = request.isLive
        sources = request.sources
        currentSourceID = request.sources.first(where: \.isCurrent)?.id
        externalSubtitles = request.externalSubtitles
        channels = request.channelNeighbors
        channelIndex = request.channelIndex
        hasNext = request.nextEpisode != nil
        currentURL = request.url
        currentHeaders = request.headers
        subtitleScale = AppSettings.shared.subtitleScale
        subtitleBackground = AppSettings.shared.subtitleBackground
    }

    // MARK: Derived

    var media: MediaRef? { request.media }
    var canSeek: Bool { !isLive && isSeekable && duration > 0 }
    var progress: Double { duration > 0 ? min(max(position / duration, 0), 1) : 0 }
    var displayPosition: Double { isScrubbing ? scrubPosition : position }
    var seekStep: Int { max(settings.seekStep, 1) }
    var seekBackStep: Int { settings.seekBackStep > 0 ? settings.seekBackStep : seekStep }
    var showSpinner: Bool {
        guard case .playing = phase else { return false }
        return !hasEnded && (isBuffering || (isSeeking && !isPaused))
    }
    var currentAudio: PlayerTrack? { audioTracks.first(where: \.isSelected) }
    var currentSubtitle: PlayerTrack? { subtitleTracks.first(where: \.isSelected) }
    var embeddedSubtitles: [PlayerTrack] { subtitleTracks.filter { !$0.isExternal } }
    var selectedExternalURL: String? { currentSubtitle.flatMap { $0.isExternal ? $0.externalFilename : nil } }
    var currentChannel: PlaybackChannel? { channels.indices.contains(channelIndex) ? channels[channelIndex] : nil }

    /// The credits / outro segment, if one is known.
    var outroSegment: SkipSegment? { segments.last { $0.kind == .outro } }

    /// Where the "Up next" card appears: the start of the credits when known, else the last 30 s
    /// (or the last 3 % of something short).
    var upNextTrigger: Double {
        guard duration > 0 else { return .infinity }
        if let outro = outroSegment { return outro.start }
        return max(duration * 0.97, duration - 30)
    }

    /// Watched far enough to count as finished: ≥ 92 %, or inside the credits.
    var isFinished: Bool {
        guard duration > 0 else { return false }
        if position / duration >= 0.92 { return true }
        if let outro = outroSegment, position >= outro.start { return true }
        return false
    }

    /// Preferred subtitle language first, the rest alphabetical by language name.
    var externalSubtitleGroups: [(lang: String, name: String, tracks: [SubtitleTrack])] {
        let preferred = LanguageNames.twoLetter(settings.subtitleLanguage.isEmpty
            ? (settings.preferredLanguages.first ?? settings.audioLanguage) : settings.subtitleLanguage)
        let grouped = Dictionary(grouping: externalSubtitles) { LanguageNames.twoLetter($0.lang) }
        return grouped
            .map { (lang: $0.key, name: LanguageNames.name(for: $0.key), tracks: $0.value) }
            .sorted { a, b in
                if (a.lang == preferred) != (b.lang == preferred) { return a.lang == preferred }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
    }

    // MARK: Lifecycle

    func start() {
        guard !started, !closed else { return }
        started = true
        if let other = Self.current, other !== self { other.close() }
        Self.current = self
        takeLaterSources()
        UIApplication.shared.isIdleTimerDisabled = true
        guard MPVPlayerEngine.closing > 0 else { return open() }
        // The sound of the last player is still being let go of; two at once leave the new one silent or stuck.
        // A stream that won't let go holds nothing up for long.
        openTask = Task { [weak self] in
            let limit = Date().addingTimeInterval(3)
            while MPVPlayerEngine.closing > 0, Date() < limit, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(40)) }
            guard let self, !self.closed else { return }
            self.open()
        }
    }

    /// A fresh player for a request whose last one was closed, from where that one had got to.
    func successor(for request: PlaybackRequest) -> PlayerViewModel {
        var request = request
        if !isLive, position > 1, self.request.media?.videoId == request.media?.videoId, currentURL == request.url { request.resumeAt = position }
        return PlayerViewModel(request: request)
    }

    var hasFailed: Bool { if case .failed = phase { true } else { false } }

    private func open() {
        var config = MPVPlayerEngine.Configuration()
        config.hardwareDecoding = settings.hardwareDecoding
        config.hdrPassthrough = settings.hdrPassthrough
        config.isLive = isLive
        config.audioLanguages = Self.languageCodes(settings.audioLanguage)
        config.subtitleLanguages = settings.subtitlesOffByDefault ? [] : Self.languageCodes(settings.subtitleLanguage)
        config.subtitleOutline = settings.subtitleOutline
        config.assOverride = settings.subtitleAssOverride
        config.hideSDH = settings.hideSDH
        config.stereoDownmix = settings.stereoDownmix
        config.toneMapping = settings.toneMapping
        config.subtitleScale = subtitleScale
        config.subtitleBackground = subtitleBackground
        config.subtitleColor = settings.subtitleColor == "yellow" ? "#FFE066" : "#FFFFFF"
        config.subtitleBold = settings.subtitleBold
        config.bufferLevel = ["small": 0, "large": 2][settings.bufferSize] ?? 1
        config.volume = Self.sessionVolume
        config.speed = isLive ? 1.0 : settings.defaultSpeed
        volume = config.volume
        speed = config.speed
        subtitlePosition = min(max(settings.subtitlePosition, 50), 100)

        #if DEBUG
        if UserDefaults.standard.bool(forKey: "mpvLog") { MPVPlayerEngine.verboseLogging = true }
        #endif
        guard let engine = MPVPlayerEngine(configuration: config) else {
            phase = .failed("The video engine could not start.")
            return
        }
        self.engine = engine
        surfaceLayer = engine.layer
        engine.onEvent = { [weak self] event in self?.handle(event) }
        setUpPiP()
        if !picture.isNeutral { engine.apply(picture) }
        updateShaders()
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "debugMuted") { engine.set("mute", true) }
        #endif
        if subtitlePosition < 100 { engine.set("sub-pos", subtitlePosition) }
        if let mode = AspectMode(rawValue: settings.defaultAspect), mode != .fit { setAspect(mode) }
        updateSubling()

        nowPlaying.activate(handlers: .init(
            play: { [weak self] in self?.play() },
            pause: { [weak self] in self?.pause() },
            toggle: { [weak self] in self?.togglePlay() },
            skip: { [weak self] in self?.seek(by: $0) },
            seek: { [weak self] in self?.seek(to: $0) },
            next: { [weak self] in self?.playNext() },
            interruptionBegan: { [weak self] in self?.pause() },
            interruptionEnded: { [weak self] resume in if resume { self?.play() } },
            outputLost: { [weak self] in self?.pause() }
        ), seekStep: seekStep, seekBackStep: seekBackStep, isLive: isLive)
        nowPlaying.setNextAvailable(hasNext)
        updateMetadata()

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.enteredBackground() }
        })
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil,
                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.enteringForeground() }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil,
                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.becameActive() }
        })

        beginLoad(url: request.url, headers: request.headers, start: isLive ? nil : request.resumeAt)
    }

    /// Reports the final position and tears everything down. Idempotent.
    func close() {
        guard !closed else { return }
        closed = true
        openTask?.cancel()
        soundSync.stop()
        TorrentEngine.shared.playerClosed(currentURL)
        if started { reportEnded(finished: isFinished) }
        for task in [hideTask, hudTask, feedbackTask, toastTask, sleepTask, statsTask, upNextTask,
                     segmentTask, sourceTask, retryTask, subtitleLoadTask, laterSourcesTask] { task?.cancel() }
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        surfaceRevealTask?.cancel()
        discardSeekPreview()
        pip?.invalidate()
        pip = nil
        pipLayer = nil
        nowPlaying.deactivate()
        if Self.current == nil || Self.current === self { UIApplication.shared.isIdleTimerDisabled = false }
        if let originalBrightness { Self.screen?.brightness = originalBrightness }
        if Self.current === self { Self.current = nil }
        if let overlay = subling {
            subling = nil
            overlay.tearDown()
            SublingRuntime.shutdownIfIdle()
        }
        let engine = engine
        self.engine = nil
        if let engine {
            engine.shutdown { NowPlayingController.releaseAudioSession() }
        }
    }

    /// The video layer changed size (rotation, split view).
    func surfaceResized() {
        engine?.outputSizeChanged(displayAspect: videoAspect)
        updateShaders()
    }

    func enteredBackground() {
        inBackground = true
        pipReturnPending = false
        pip?.log("entered background (pipActive=\(pipActive))")
        endScrub(commit: false)
        seekPreview?.suspend()
        backgroundPosition = isReady && !isLive && !hasEnded ? position : nil
        pausedWhileAway = isPaused
        updateNowPlaying(force: true)
        if pipActive { return }
        if PlayerPiPController.autoStartEnabled, canUsePiP, isReady, !isPaused {
            // The system opens picture in picture around this moment. Only fall back to the plain
            // background behaviour once it is clear that it did not.
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(900))
                self?.applyBackgroundPolicy()
            }
        } else {
            applyBackgroundPolicy()
        }
    }

    func enteringForeground() {
        inBackground = false
        returnedAt = Date()
        pip?.log("entering foreground (pipActive=\(pipActive))")
        if pipActive {
            // Back in Harbor: the picture returns to the full player once the app is active.
            pipReturnPending = true
        } else {
            engine?.setVideoEnabled(true)
        }
        showControls()
    }

    func becameActive() {
        guard pipReturnPending else { return }
        pipReturnPending = false
        pip?.log("active again, leaving picture in picture")
        if pipActive { pip?.stop() }
    }

    /// Starts (or restarts) loading a URL and puts the UI back into its loading state.
    func beginLoad(url: URL, headers: [String: String], start: Double?, paused: Bool = false) {
        retryTask?.cancel()
        if YouTubeVideo.id(ofPage: url) != nil { return goOnInYouTube(url, start: start) }
        currentURL = url
        currentHeaders = headers
        TorrentEngine.shared.playerOpens(url, keeping: pendingSwitch?.url)
        phase = .loading
        sourceDied = nil
        isReady = false
        hasEnded = false
        isBuffering = false
        isSeeking = false
        // mpv sends no change when the file starts paused and the last one was paused too.
        isPaused = paused
        bufferPercent = 0
        cachedUntil = 0
        awaitingStart = true
        autoSubtitleDone = false
        requestedStart = start
        if let start, start > 1 { position = start } else { position = 0 }
        if seekPreview?.url != url { discardSeekPreview() }
        engine?.load(url: url, sound: request.sounds[url], start: start, headers: headers, paused: paused)
        updateSubling()     // a channel after a film (or the other way round)
        showControls()
    }

    // MARK: Engine events

    func handle(_ event: MPVEvent) {
        guard !closed else { return }
        switch event {
        case .startFile:
            awaitingStart = false
        case .fileLoaded:
            break
        case .playbackRestart:
            isSeeking = false
            if !isReady { firstFrame() }
            updateNowPlaying(force: true)
        case .endFile:
            if !awaitingStart { playbackEnded() }
        case .endFileError(let message):
            // An error for the file a newer `loadfile` already replaced is not interesting.
            if !awaitingStart { loadFailed(message) }
        case .property(let name, let value):
            apply(name, value)
        }
        subling?.handle(event)
    }

    private func firstFrame() {
        isReady = true
        phase = .playing
        pendingSwitch = nil
        reconnectAttempt = 0
        if let notice = DebridStore.shared.takeNotice() { showToast(notice, for: 5) }
        lastProgressReport = Date()
        // A resume point past the end (a shorter cut of the same title) would finish instantly.
        if let start = requestedStart, duration > 0, start >= duration - 2 { seek(to: 0) }
        requestedStart = nil
        UIApplication.shared.isIdleTimerDisabled = !isPaused
        selectPreferredExternalSubtitle()
        applySDHPreference()
        loadSegmentsIfNeeded()
        syncPiP()
        scheduleHide()
        #if DEBUG
        runDebugScriptIfNeeded()
        #endif
    }

    private func apply(_ name: String, _ value: MPVValue) {
        switch name {
        case "time-pos":
            guard let v = value.double, isReady else { return }
            // While a seek is in flight the optimistic target stays on screen (with a timeout, in
            // case mpv dropped the seek).
            if isSeeking, Date().timeIntervalSince(lastSeekAt) > 6 { isSeeking = false }
            if !isSeeking { position = max(0, v) }
            syncPiP()
            tick()
        case "duration":
            duration = max(0, value.double ?? 0)
            loadSegmentsIfNeeded()
            pip?.playbackStateChanged()
        case "pause":
            guard let paused = value.bool, paused != isPaused || !isReady else { return }
            isPaused = paused
            pauseChanged()
        case "paused-for-cache":
            isBuffering = value.bool ?? false
            bufferingChanged()
        case "eof-reached":
            if value.bool == true, isReady, !hasEnded { playbackEnded() }
        case "seekable":
            isSeekable = value.bool ?? true
        case "demuxer-cache-time":
            cachedUntil = value.double ?? 0
        case "cache-buffering-state":
            bufferPercent = value.int ?? 0
        case "track-list":
            let all = (value.array ?? []).compactMap(PlayerTrack.init(node:))
            audioTracks = all.filter { $0.kind == .audio }
            subtitleTracks = all.filter { $0.kind == .sub }
            applySecondarySubtitleDefault()
            if let loading = loadingExternalSubtitleID,
               let track = externalSubtitles.first(where: { $0.id == loading }),
               selectedExternalURL == track.url {
                loadingExternalSubtitleID = nil
            }
        case "chapter-list":
            chapters = (value.array ?? []).enumerated().compactMap { index, node in
                guard let time = node["time"] as? Double else { return nil }
                let title = (node["title"] as? String)?.nilIfBlank ?? "Chapter \(index + 1)"
                return PlayerChapter(id: index, title: title, time: time)
            }
            rebuildSegments()
        case "speed":
            if let v = value.double { speed = v; updateNowPlaying(force: true) }
        case "volume":
            if let v = value.double { volume = v }
        case "mute":
            isMuted = value.bool ?? false
        case "sub-delay":
            subtitleDelay = value.double ?? 0
        case "audio-delay":
            audioDelay = value.double ?? 0
        case "video-params/sig-peak":
            isHDR = (value.double ?? 0) > 1
        case "video-params/w":
            videoSize.width = CGFloat(value.int ?? 0)
            updatePiPShape()
            if videoSize.width > 0 { updateShaders() }
        case "video-params/h":
            videoSize.height = CGFloat(value.int ?? 0)
            updatePiPShape()
        case "video-params/aspect":
            videoAspect = value.double ?? 0
            updatePiPShape()
        case "vo-configured":
            if value.bool == true { videoOutputConfigured() }
        default:
            break
        }
    }

    private func updatePiPShape() {
        guard videoSize.height > 1, videoSize.width > 1 else { return }
        let aspect = videoAspect > 0 ? videoAspect : Double(videoSize.width / videoSize.height)
        pip?.setVideoSize(CGSize(width: (Double(videoSize.height) * aspect).rounded(), height: Double(videoSize.height)))
        syncPiP()
    }

    private func pauseChanged() {
        UIApplication.shared.isIdleTimerDisabled = !isPaused
        syncPiP()
        pip?.playbackStateChanged()
        updateNowPlaying(force: true)
        if isPaused {
            if isReady { reportProgress(force: true) }
            showControls()
        } else {
            scheduleHide()
            if isLive, isBuffering { bufferingChanged() }
        }
    }

    /// Runs on every position update (a few times per second).
    private func tick() {
        guard isReady, !isLive else {
            if isLive, liveRetries > 0, !isPaused, Date().timeIntervalSince(lastRetryAt) > 20 { liveRetries = 0 }
            return
        }
        updateActiveSegment()
        updateUpNext()
        if !isPaused { reportProgress(force: false) }
        updateNowPlaying(force: false)
    }

    // MARK: Helpers

    static var screen: UIScreen? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.screen
            ?? UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
    }

    /// "en" → ["en", "eng"] so mpv matches either tag style.
    static func languageCodes(_ code: String) -> [String] {
        let two = LanguageNames.twoLetter(code.trimmingCharacters(in: .whitespaces))
        guard !two.isEmpty else { return [] }
        let three = LanguageNames.iso3to2.filter { $0.value == two }.keys.sorted()
        return [two] + three
    }

    func updateMetadata() {
        nowPlaying.setMetadata(title: title, subtitle: subtitle,
                               artwork: media?.poster.flatMap(URL.init(string:)) ?? artwork, isLive: isLive)
    }

    func updateNowPlaying(force: Bool) {
        let now = Date()
        guard force || now.timeIntervalSince(lastNowPlayingUpdate) > 15 else { return }
        lastNowPlayingUpdate = now
        nowPlaying.update(position: position, duration: isLive ? 0 : duration, rate: speed, paused: isPaused)
    }

    // MARK: Progress reporting

    private var canReport: Bool { media != nil && !isLive && duration > 0 }

    func reportProgress(force: Bool) {
        guard canReport, isReady, let media else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastProgressReport) >= 5 else { return }
        lastProgressReport = now
        PlayerPresenter.shared.reporter?.playbackProgress(media: media, position: position, duration: duration)
    }

    func reportEnded(finished: Bool) {
        guard canReport, let media else { return }
        PlayerPresenter.shared.reporter?.playbackEnded(media: media, position: position, duration: duration,
                                                       finished: finished)
    }
}
