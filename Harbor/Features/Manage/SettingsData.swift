import SwiftUI
import UniformTypeIdentifiers

// Data section of Settings: caches, history, reset and backups.

struct SettingsDataSection: View {
    private enum Confirm: String, Identifiable {
        case history, library, reset
        var id: String { rawValue }
    }

    @State private var cacheBytes: Int64?
    @State private var confirm: Confirm?
    @State private var showImporter = false
    @State private var pendingImport: HarborBackup?
    @State private var notice: StatusNotice?

    private struct StatusNotice: Equatable { var ok: Bool; var text: String }
    private var library: LibraryStore { LibraryStore.shared }

    var body: some View {
        Section {
            HStack {
                SettingLabel(title: "Image and data cache", detail: "Artwork and addon responses kept to load faster.")
                Spacer(minLength: 8)
                if let cacheBytes {
                    Text(ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file))
                        .foregroundStyle(Color.inkMuted).monospacedDigit()
                } else {
                    ProgressView()
                }
            }
            .task { cacheBytes = await HarborCaches.usage() }
            Button("Clear cache") {
                HarborCaches.clear()
                Haptics.success()
                cacheBytes = 0
                show(true, "Cache cleared. Artwork reloads as you browse.")
            }
            .disabled(cacheBytes == 0)

            Button("Clear watch history") { confirm = .history }
                .disabled(library.history.isEmpty)
            Button("Erase library") { confirm = .library }
                .disabled(library.entries.isEmpty)
            Button("Reset all settings", role: .destructive) { confirm = .reset }
                .foregroundStyle(Color.danger)
                .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                                    titleVisibility: .visible, presenting: confirm) { which in
                    switch which {
                    case .history:
                        Button("Clear history", role: .destructive) {
                            for entry in library.history { library.removeFromHistory(entry.id) }
                            show(true, "Watch history cleared.")
                        }
                    case .library:
                        Button("Erase library", role: .destructive) {
                            library.clearAll()
                            show(true, "Library erased.")
                        }
                    case .reset:
                        Button("Reset settings", role: .destructive) {
                            AppSettings.shared.resetToDefaults()
                            show(true, "Settings are back to their defaults.")
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: { which in
                    switch which {
                    case .history:
                        Text("Removes progress and watched marks for \(library.history.count) titles on this device. Your watchlist stays.")
                    case .library:
                        Text("Removes your watchlist, progress and history from this device. If you're signed in to Stremio with library sync on, the next sync brings your account's library back.")
                    case .reset:
                        Text("Every setting returns to its default, including your TMDB key and streaming server. Addons, your library and your Stremio sign-in are kept.")
                    }
                }
        } header: {
            SettingsHeader("Data")
        } footer: {
            Text("\(library.watchlist.count) in your watchlist · \(library.history.count) in history. These actions affect this device only.")
        }
        .harborRows()

        Section {
            ShareLink(item: HarborBackupFile(), preview: SharePreview("Pier backup", image: Image(systemName: "externaldrive"))) {
                Label("Export backup", systemImage: "square.and.arrow.up")
            }
            Button { showImporter = true } label: {
                Label("Import backup", systemImage: "square.and.arrow.down")
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
                switch result {
                case .success(let url): read(url)
                case .failure(let error): show(false, "The file couldn't be opened: \(error.localizedDescription)")
                }
            }
            .alert("Import this backup?", isPresented: Binding(get: { pendingImport != nil }, set: { if !$0 { pendingImport = nil } }),
                   presenting: pendingImport) { backup in
                Button("Import") {
                    backup.apply()
                    Haptics.success()
                    show(true, "Backup imported: \(backup.summary).")
                }
                Button("Cancel", role: .cancel) {}
            } message: { backup in
                Text("Contains \(backup.summary). Settings are replaced; addons and library are merged with what's already here.")
            }
            if let notice { StatusLine(kind: notice.ok ? .success : .failure, text: notice.text) }
        } header: {
            SettingsHeader("Backup")
        } footer: {
            Text("A backup is one JSON file with your settings, addons and library. It includes your TMDB key and addon addresses, which can contain personal service keys, so keep it private. Your Stremio sign-in is never included.")
        }
        .harborRows()
    }

    private var confirmTitle: String {
        switch confirm {
        case .history: "Clear watch history?"
        case .library: "Erase your library?"
        case .reset: "Reset all settings?"
        case nil: ""
        }
    }

    private func show(_ ok: Bool, _ text: String) {
        withAnimation(.harbor()) { notice = StatusNotice(ok: ok, text: text) }
    }

    private func read(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            pendingImport = try HarborBackup.decode(data)
        } catch {
            Haptics.warn()
            show(false, "That file isn't a Pier backup. Choose a .json file exported from Pier's Settings.")
        }
    }
}

// MARK: - Caches

enum HarborCaches {
    /// The image pipeline keeps its URLCache private; this opens the same on-disk store by path.
    private static let imageCache = URLCache(memoryCapacity: 0, diskCapacity: 400 << 20, diskPath: "harbor-images")

    static func usage() async -> Int64 {
        let http = Int64(HTTP.session.configuration.urlCache?.currentDiskUsage ?? 0)
        let shared = Int64(URLCache.shared.currentDiskUsage)
        let images = await Task.detached(priority: .utility) { imageDirectoryBytes() }.value
        return http + shared + (images > 0 ? images : Int64(imageCache.currentDiskUsage))
    }

    static func clear() {
        HTTP.session.configuration.urlCache?.removeAllCachedResponses()
        URLCache.shared.removeAllCachedResponses()
        imageCache.removeAllCachedResponses()
        let pictures = MangaChapterPictures.folder
        for file in (try? FileManager.default.contentsOfDirectory(at: pictures, includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: file) }
    }

    private static func imageDirectoryBytes() -> Int64 {
        let fm = FileManager.default
        guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return 0 }
        var roots = [caches.appendingPathComponent("harbor-images"), MangaChapterPictures.folder]
        if let bundle = Bundle.main.bundleIdentifier {
            roots.append(caches.appendingPathComponent(bundle).appendingPathComponent("harbor-images"))
        }
        var total: Int64 = 0
        for root in roots {
            guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { continue }
            for case let file as URL in walker {
                total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            }
        }
        return total
    }
}

// MARK: - Backup

/// Everything Harbor can restore on another device. Secrets held in the Keychain are never part of it.
struct HarborBackup: Codable {
    static let currentFormat = 1
    var app = "Harbor"
    var format = HarborBackup.currentFormat
    var exportedAt = Date()
    var settings: SettingsSnapshot?
    var addons: [Addon]?
    var library: [LibraryEntry]?

    @MainActor
    static func current() -> HarborBackup {
        HarborBackup(settings: SettingsSnapshot(AppSettings.shared),
                     addons: AddonStore.shared.addons,
                     library: Array(LibraryStore.shared.entries.values))
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    static func decode(_ data: Data) throws -> HarborBackup {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(HarborBackup.self, from: data)
        guard backup.app == "Harbor", backup.settings != nil || backup.addons != nil || backup.library != nil else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return backup
    }

    var summary: String {
        var parts: [String] = []
        if settings != nil { parts.append("settings") }
        if let addons { parts.append("\(addons.count) \(addons.count == 1 ? "addon" : "addons")") }
        if let library { parts.append("\(library.count) library \(library.count == 1 ? "title" : "titles")") }
        return ListFormatter.localizedString(byJoining: parts)
    }

    @MainActor
    func apply() {
        settings?.apply(to: AppSettings.shared)
        for addon in addons ?? [] where !addon.transportUrl.isEmpty && !addon.manifest.id.isEmpty {
            AddonStore.shared.add(addon)
        }
        if let library, !library.isEmpty { LibraryStore.shared.merge(remote: library) }
    }
}

/// Lazily-built export so the share sheet always gets the current state.
struct HarborBackupFile: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { _ in
            try await MainActor.run { try HarborBackup.current().encoded() }
        }
        .suggestedFileName("Pier-Backup-\(Date().formatted(.iso8601.year().month().day())).json")
    }
}

/// Codable mirror of `AppSettings`. Every field is optional so older and newer backups both load.
struct SettingsSnapshot: Codable {
    var accent: AccentPreset?
    var amoledBlack, showRatingsOnPosters, classicLibrary, studioCardLabels: Bool?
    var tmdbKey: String?
    var hideAdult: Bool?
    var streamingServerURL: String?
    var qualityCap: QualityCap?
    var maxSizeGB: Double?
    var hideCamRips, strictTrust, respectAddonOrder, autoPlayBestStream, preferHDR: Bool?
    var preferredLanguages: [String]?
    var seekStep: Int?
    var autoPlayNext, autoSkipIntro, showSkipButton: Bool?
    var audioLanguage, subtitleLanguage: String?
    var subtitleScale: Double?
    var subtitleBackground, hardwareDecoding, hdrPassthrough, gestureControls: Bool?
    var defaultSpeed: Double?
    var backgroundAudio: Bool?
    var autoSkipRecap: Bool?
    var autoSkipCredits: Bool?
    var seekBackStep: Int?
    var subtitleAssOverride: String?
    var preferSDH: Bool?
    var hideSDH: Bool?
    var stereoDownmix: Bool?
    var toneMapping: String?
    var bandwidthMbps: Double?
    var streamFilters: [StreamCustomFilter]?
    var activeStreamFilter: String?
    var resumePlayback: Bool?
    var nextEpisodeCountdown: Int?
    var keepSameSource: Bool?
    var tryNextSourceOnFail: Bool?
    var holdSpeed: Double?
    var startInLandscape: Bool?
    var autoNextOnStall: Bool?
    var stallSeconds: Int?
    var subtitleOutline: Double?
    var subtitlesOffByDefault: Bool?
    var secondSubtitleLanguage: String?

    @MainActor
    init(_ s: AppSettings) {
        accent = s.accent; amoledBlack = s.amoledBlack; showRatingsOnPosters = s.showRatingsOnPosters; classicLibrary = s.classicLibrary; studioCardLabels = s.studioCardLabels
        tmdbKey = s.tmdbKey; hideAdult = s.hideAdult
        streamingServerURL = s.streamingServerURL; qualityCap = s.qualityCap; maxSizeGB = s.maxSizeGB
        hideCamRips = s.hideCamRips; strictTrust = s.strictTrust; respectAddonOrder = s.respectAddonOrder
        autoPlayBestStream = s.autoPlayBestStream; preferHDR = s.preferHDR; preferredLanguages = s.preferredLanguages
        seekStep = s.seekStep; autoPlayNext = s.autoPlayNext; autoSkipIntro = s.autoSkipIntro
        showSkipButton = s.showSkipButton; audioLanguage = s.audioLanguage; subtitleLanguage = s.subtitleLanguage
        subtitleScale = s.subtitleScale; subtitleBackground = s.subtitleBackground
        hardwareDecoding = s.hardwareDecoding; hdrPassthrough = s.hdrPassthrough; gestureControls = s.gestureControls
        defaultSpeed = s.defaultSpeed; backgroundAudio = s.backgroundAudio
        autoSkipRecap = s.autoSkipRecap
        autoSkipCredits = s.autoSkipCredits
        seekBackStep = s.seekBackStep
        subtitleAssOverride = s.subtitleAssOverride
        preferSDH = s.preferSDH
        hideSDH = s.hideSDH
        stereoDownmix = s.stereoDownmix
        toneMapping = s.toneMapping
        bandwidthMbps = s.bandwidthMbps
        streamFilters = s.streamFilters
        activeStreamFilter = s.activeStreamFilter
        resumePlayback = s.resumePlayback
        nextEpisodeCountdown = s.nextEpisodeCountdown
        keepSameSource = s.keepSameSource
        tryNextSourceOnFail = s.tryNextSourceOnFail
        holdSpeed = s.holdSpeed
        startInLandscape = s.startInLandscape
        autoNextOnStall = s.autoNextOnStall
        stallSeconds = s.stallSeconds
        subtitleOutline = s.subtitleOutline
        subtitlesOffByDefault = s.subtitlesOffByDefault
        secondSubtitleLanguage = s.secondSubtitleLanguage
    }

    @MainActor
    func apply(to s: AppSettings) {
        if let accent { s.accent = accent }
        if let amoledBlack { s.amoledBlack = amoledBlack }
        if let showRatingsOnPosters { s.showRatingsOnPosters = showRatingsOnPosters }
        if let classicLibrary { s.classicLibrary = classicLibrary }
        if let studioCardLabels { s.studioCardLabels = studioCardLabels }
        if let tmdbKey { s.tmdbKey = tmdbKey }
        if let hideAdult { s.hideAdult = hideAdult }
        if let streamingServerURL { s.streamingServerURL = streamingServerURL }
        if let qualityCap { s.qualityCap = qualityCap }
        if let maxSizeGB { s.maxSizeGB = min(max(maxSizeGB, 0), 100) }
        if let hideCamRips { s.hideCamRips = hideCamRips }
        if let strictTrust { s.strictTrust = strictTrust }
        if let respectAddonOrder { s.respectAddonOrder = respectAddonOrder }
        if let autoPlayBestStream { s.autoPlayBestStream = autoPlayBestStream }
        if let preferHDR { s.preferHDR = preferHDR }
        if let preferredLanguages { s.preferredLanguages = preferredLanguages }
        if let seekStep, [5, 10, 15, 30].contains(seekStep) { s.seekStep = seekStep }
        if let autoPlayNext { s.autoPlayNext = autoPlayNext }
        if let autoSkipIntro { s.autoSkipIntro = autoSkipIntro }
        if let showSkipButton { s.showSkipButton = showSkipButton }
        if let audioLanguage { s.audioLanguage = audioLanguage }
        if let subtitleLanguage { s.subtitleLanguage = subtitleLanguage }
        if let subtitleScale { s.subtitleScale = min(max(subtitleScale, 0.6), 2.0) }
        if let subtitleBackground { s.subtitleBackground = subtitleBackground }
        if let hardwareDecoding { s.hardwareDecoding = hardwareDecoding }
        if let hdrPassthrough { s.hdrPassthrough = hdrPassthrough }
        if let gestureControls { s.gestureControls = gestureControls }
        if let defaultSpeed { s.defaultSpeed = min(max(defaultSpeed, 0.25), 4) }
        if let backgroundAudio { s.backgroundAudio = backgroundAudio }
        if let autoSkipRecap { s.autoSkipRecap = autoSkipRecap }
        if let autoSkipCredits { s.autoSkipCredits = autoSkipCredits }
        if let seekBackStep { s.seekBackStep = seekBackStep }
        if let subtitleAssOverride { s.subtitleAssOverride = subtitleAssOverride }
        if let preferSDH { s.preferSDH = preferSDH }
        if let hideSDH { s.hideSDH = hideSDH }
        if let stereoDownmix { s.stereoDownmix = stereoDownmix }
        if let toneMapping { s.toneMapping = toneMapping }
        if let bandwidthMbps { s.bandwidthMbps = bandwidthMbps }
        if let streamFilters { s.streamFilters = streamFilters }
        if let activeStreamFilter { s.activeStreamFilter = activeStreamFilter }
        if let resumePlayback { s.resumePlayback = resumePlayback }
        if let nextEpisodeCountdown { s.nextEpisodeCountdown = nextEpisodeCountdown }
        if let keepSameSource { s.keepSameSource = keepSameSource }
        if let tryNextSourceOnFail { s.tryNextSourceOnFail = tryNextSourceOnFail }
        if let holdSpeed { s.holdSpeed = min(max(holdSpeed, 1), 4) }
        if let startInLandscape { s.startInLandscape = startInLandscape }
        if let autoNextOnStall { s.autoNextOnStall = autoNextOnStall }
        if let stallSeconds { s.stallSeconds = stallSeconds }
        if let subtitleOutline { s.subtitleOutline = subtitleOutline }
        if let subtitlesOffByDefault { s.subtitlesOffByDefault = subtitlesOffByDefault }
        if let secondSubtitleLanguage { s.secondSubtitleLanguage = secondSubtitleLanguage }
    }
}

extension AppSettings {
    /// Restores every preference to its first-launch value. Onboarding state is left alone.
    func resetToDefaults() {
        let language = Locale.current.language.languageCode?.identifier ?? "en"
        Anime4K.reset()
        TorrentEngine.reset()
        accent = .amber; amoledBlack = false; showRatingsOnPosters = true; classicLibrary = false; studioCardLabels = false
        tmdbKey = ""; hideAdult = true
        streamingServerURL = ""; qualityCap = .any; maxSizeGB = 0
        hideCamRips = true; strictTrust = true; preferredLanguages = [language]
        respectAddonOrder = false; autoPlayBestStream = true; preferHDR = true
        seekStep = 10; autoPlayNext = true; autoSkipIntro = false; showSkipButton = true
        audioLanguage = language; subtitleLanguage = ""; subtitleScale = 1.0; subtitleBackground = false
        hardwareDecoding = true; hdrPassthrough = true; gestureControls = true
        defaultSpeed = 1.0; backgroundAudio = true
        autoNextOnStall = true; stallSeconds = 15; subtitleOutline = 3.0; subtitlesOffByDefault = false; secondSubtitleLanguage = ""
        sublingEnabled = false
        autoSkipRecap = false; autoSkipCredits = false; seekBackStep = 0; subtitleAssOverride = "scale"; preferSDH = false
        hideSDH = false; stereoDownmix = false; toneMapping = "auto"; bandwidthMbps = 0; streamFilters = []; activeStreamFilter = ""
        resumePlayback = true; nextEpisodeCountdown = 10; keepSameSource = true; tryNextSourceOnFail = true; holdSpeed = 2.0; startInLandscape = true; defaultAspect = "fit"; bufferSize = "normal"; subtitleColor = "white"; subtitleBold = false; subtitlePosition = 100.0; minQuality = "any"; requirePreferredLanguage = false; allowSeasonPacks = true; cachedOnly = false; addonTimeout = 25; blurUnwatchedEpisodes = false; showContinueWatching = true; startTab = "home"; haptics = true
    }
}
