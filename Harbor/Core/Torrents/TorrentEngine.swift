import Foundation
import Network
import Observation
import UIKit

/// Plays a torrent on the device itself, for when no debrid service or streaming server does it.
/// TorrentKit does the work; this keeps the settings, asks once, shows what is going on, and closes
/// torrents nobody watches any more.
@MainActor
@Observable
final class TorrentEngine {
    static let shared = TorrentEngine()

    // Kept on this device, never synced (parity/shared/KEYS.md).
    nonisolated static let onKey = "streams.torrentEngine"
    nonisolated static let cacheKey = "streams.torrentCacheMB"
    nonisolated static let wifiOnlyKey = "streams.torrentWifiOnly"
    nonisolated static let noticeKey = "streams.torrentNoticeShown"
    nonisolated static let cacheSizes = [512, 1024, 2048, 4096]
    nonisolated static let notice = "Other people in a torrent can see your internet address."

    enum Problem: LocalizedError {
        /// `because`: why debrid didn't play it, when a service is linked.
        case needsConsent(because: String? = nil)
        case wifiOnly

        var errorDescription: String? {
            switch self {
            case .needsConsent: "Torrents need your OK once. Pick this one from the title's list of streams."
            case .wifiOnly: "Torrents only play on Wi-Fi. You can change that in Settings."
            }
        }
    }

    struct Item {
        let hash: String
        let stream: AddonStream
        let video: Video?
        var file: Int
        var url: URL
        var openedAt = Date()
    }

    /// What the torrent on screen is doing.
    private(set) var stats: TorrentKit.Stats?
    /// While a torrent is being found, before there is an address for the player.
    private(set) var finding: String?

    @ObservationIgnored private var items: [String: Item] = [:]
    @ObservationIgnored private var playing: String?
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var cutting: Task<Void, Never>?
    @ObservationIgnored private var startedWith: Int?
    @ObservationIgnored private var opening = 0
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var onMobileData = false

    private init() {
        monitor.pathUpdateHandler = { path in
            let mobile = path.status == .satisfied && path.usesInterfaceType(.cellular)
            Task { @MainActor in TorrentEngine.shared.networkChanged(mobile: mobile) }
        }
        monitor.start(queue: DispatchQueue(label: "harbor.torrents.network"))
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in await TorrentEngine.shared.cameBack() }
        }
    }

    // MARK: Settings

    nonisolated static var isOn: Bool { UserDefaults.standard.object(forKey: onKey) as? Bool ?? true }
    nonisolated static var wifiOnly: Bool { UserDefaults.standard.object(forKey: wifiOnlyKey) as? Bool ?? true }
    nonisolated static var isAllowed: Bool {
        get { UserDefaults.standard.bool(forKey: noticeKey) }
        set { UserDefaults.standard.set(newValue, forKey: noticeKey) }
    }
    nonisolated static var cacheMB: Int {
        let saved = UserDefaults.standard.integer(forKey: cacheKey)
        return saved > 0 ? saved : 1024
    }

    /// Turned on, and the network may be used for it.
    var canPlay: Bool { Self.isOn && !(Self.wifiOnly && onMobileData) }

    nonisolated static func reset() {
        for key in [onKey, cacheKey, wifiOnlyKey] { UserDefaults.standard.removeObject(forKey: key) }
    }

    /// After the setting for the space was changed.
    func applyCacheSize() {
        guard TorrentKit.shared.isRunning else { return }
        Task { _ = try? await TorrentKit.shared.sweep(maxBytes: Int64(Self.cacheMB) << 20) }
    }

    /// Deletes what isn't playing. Returns the bytes freed, or nil when it didn't work.
    func clearCache() async -> Int64? {
        do {
            try await start()
            let freed = try await TorrentKit.shared.sweep(maxBytes: 0).freedBytes
            await rest()
            return freed
        } catch { return nil }
    }

    // MARK: Opening

    private func start() async throws {
        let size = Self.cacheMB
        // The space is only read at the start.
        if TorrentKit.shared.isRunning, startedWith != size, playing == nil {
            await TorrentKit.shared.stop()
            items = [:]
        }
        guard !TorrentKit.shared.isRunning else { return }
        var options = TorrentKit.Options()
        options.maxCacheBytes = Int64(size) << 20
        _ = try await TorrentKit.shared.start(options)
        #if DEBUG
        print("[torrent] engine started")
        #endif
        startedWith = size
    }

    /// Finds the torrent and the right file in it, and returns the address for the player.
    func open(_ stream: AddonStream, hash: String, video: Video?) async throws -> URL {
        guard Self.isAllowed else { throw Problem.needsConsent() }
        guard !(Self.wifiOnly && onMobileData) else { throw Problem.wifiOnly }
        finding = "Looking for people who share it"
        let look = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let now = try? await TorrentKit.shared.stats(hash), !Task.isCancelled else { continue }
                if let line = Self.line(peers: now.peers, speed: now.downloadSpeed) { self?.finding = line }
            }
        }
        opening += 1
        defer { opening -= 1; look.cancel(); finding = nil }
        try await start()
        let torrent = try await TorrentKit.shared.add(
            hash, trackers: Self.trackers(stream.sources), fileIdx: stream.fileIdx,
            filename: stream.behaviorHints?.filename, season: video?.season, episode: video?.episode, timeoutSeconds: 30)
        items[hash] = Item(hash: hash, stream: stream, video: video, file: torrent.fileIdx, url: torrent.streamURL)
        return torrent.streamURL
    }

    nonisolated static func trackers(_ sources: [String]?) -> [String] {
        (sources ?? []).filter { $0.hasPrefix("tracker:") }.map { String($0.dropFirst("tracker:".count)) }
    }

    func owns(_ url: URL) -> Bool { item(url) != nil }

    private func item(_ url: URL) -> Item? { items.values.first { $0.url == url } }

    /// For "Try again": the torrent may have been closed since.
    func reopen(_ url: URL) async throws -> URL {
        guard let item = item(url) else { return url }
        return try await open(item.stream, hash: item.hash, video: item.video)
    }

    // MARK: The player

    /// The player opens `url`. Torrents that aren't needed any more are closed; `keeping` is what it may go back to.
    func playerOpens(_ url: URL, keeping: URL? = nil) {
        let now = item(url)
        let spare = keeping.flatMap { item($0)?.hash }
        playing = now?.hash
        stats = nil
        watch?.cancel()
        close { $0.hash != now?.hash && $0.hash != spare }
        guard let hash = now?.hash else { return }
        watch = Task { [weak self] in
            while !Task.isCancelled {
                if let now = try? await TorrentKit.shared.stats(hash), !Task.isCancelled { self?.stats = now }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// The player on `url` closed. Waits a little, as the next one may go on with the same torrent.
    func playerClosed(_ url: URL) {
        guard let item = item(url) else { return }
        if playing == item.hash { playing = nil; watch?.cancel(); stats = nil }
        Task {
            try? await Task.sleep(for: .seconds(3))
            guard playing == nil, items[item.hash]?.openedAt == item.openedAt else { return }
            // One that was opened a moment ago may be on its way to a player.
            close { $0.hash == item.hash || $0.openedAt.timeIntervalSinceNow < -60 }
            await rest()
        }
    }

    /// With nothing open, the engine stops, so it uses no network or battery.
    private func rest() async {
        guard items.isEmpty, opening == 0, playing == nil else { return }
        await TorrentKit.shared.stop()
    }

    private func close(_ unwanted: (Item) -> Bool) {
        for item in items.values.filter(unwanted) {
            items[item.hash] = nil
            Task { try? await TorrentKit.shared.remove(item.hash) }
        }
    }

    // MARK: Away and back

    private func cameBack() async {
        guard TorrentKit.shared.isRunning, let back = try? await TorrentKit.shared.revive(), back.restarted else { return }
        for item in Array(items.values) {
            guard let url = try? await TorrentKit.shared.streamURL(for: item.hash, fileIdx: item.file) else { continue }
            items[item.hash]?.url = url
            if item.hash == playing { PlayerViewModel.current?.torrentRevived(from: item.url, to: url) }
        }
    }

    private func networkChanged(mobile: Bool) {
        onMobileData = mobile
        cutting?.cancel()
        guard mobile, Self.wifiOnly, TorrentKit.shared.isRunning else { return }
        // A short gap in the Wi-Fi is no reason to stop.
        cutting = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            let url = playing.flatMap { items[$0]?.url }
            for hash in Array(items.keys) { try? await TorrentKit.shared.remove(hash) }
            watch?.cancel()
            stats = nil
            if let url { PlayerViewModel.current?.torrentStopped(url, because: "The Wi-Fi is gone, and torrents only play on Wi-Fi.") }
        }
    }

    // MARK: Words

    /// "12 people, 3.4 MB/s"; nil while nobody is connected.
    nonisolated static func line(peers: Int, speed: Int64) -> String? {
        guard peers > 0 else { return nil }
        let people = peers == 1 ? "1 person" : "\(peers) people"
        guard speed >= 1000 else { return "Connected to \(people)" }
        return "\(people), \(speed.formatted(.byteCount(style: .file)))/s"
    }

    /// For the player's loading screen.
    var status: String? {
        guard let stats else { return nil }
        return Self.line(peers: stats.peers, speed: stats.downloadSpeed) ?? "Looking for people who share it"
    }

    /// Why the torrent in the player stopped, in plain words.
    func reason(for url: URL) -> String? {
        guard owns(url) else { return nil }
        guard let stats else { return "This torrent couldn't be played." }
        if let error = stats.error?.nilIfEmpty { return error }
        if stats.peers == 0 { return "No one is sharing this right now. Pick another source." }
        return "The people sharing this are too slow. Pick another source."
    }
}

#if DEBUG
/// `-debugRoute torrenttest`
@MainActor
enum TorrentEngineSelfTest {
    static func run() {
        var passed = 0, failed = 0
        func check(_ name: String, _ ok: Bool) {
            if ok { passed += 1 } else { failed += 1; print("[TorrentTest] FAILED \(name)") }
        }
        check("nobody yet", TorrentEngine.line(peers: 0, speed: 5_000_000) == nil)
        check("one person", TorrentEngine.line(peers: 1, speed: 0) == "Connected to 1 person")
        check("speed", TorrentEngine.line(peers: 12, speed: 3_400_000)?.hasPrefix("12 people, 3") == true)
        check("trackers", TorrentEngine.trackers(["tracker:udp://a:1/announce", "dht:abc"]) == ["udp://a:1/announce"])
        check("no trackers", TorrentEngine.trackers(nil).isEmpty)
        func ways(_ debrid: Bool, _ server: Bool, _ own: Bool, byHand: Bool) -> [PlaybackBuilder.TorrentWay] {
            PlaybackBuilder.ways(debrid: debrid, server: server, own: own, byHand: byHand)
        }
        check("debrid, then the server", ways(true, true, true, byHand: true) == [.debrid, .server])
        check("server before the own engine", ways(false, true, true, byHand: true) == [.server])
        check("own engine alone", ways(false, false, true, byHand: false) == [.own])
        check("debrid misses, picked by hand", ways(true, false, true, byHand: true) == [.debrid, .own])
        check("debrid misses, picked by the app", ways(true, false, true, byHand: false) == [.debrid])
        check("turned off", ways(false, false, false, byHand: true).isEmpty)
        func file(_ names: [String], _ hint: DebridFileHint) -> Int? { DebridFilePicker.pick(names.map { .init(name: $0, size: 1) }, hint) }
        check("the episode, not its sample", file(["S/Sample/s.s01e01.sample.mp4", "S/S.S01E02.mp4", "S/S.S01E01.mp4"], .init(fileIdx: 0, season: 1, episode: 1)) == 2)
        check("an episode called Sample", file(["S.S01E05.Sample.Size.mkv", "S.S01E06.mkv"], .init(season: 1, episode: 5)) == 0)
        check("nothing but a sample", file(["m-sample.mkv"], .init()) == 0)
        print("[TorrentTest] \(passed) passed, \(failed) failed")
    }

    /// `-debugRoute sintel`: the open film Sintel as a torrent, with the OK already given.
    static func playSintel() {
        TorrentEngine.isAllowed = true
        var stream = AddonStream()
        stream.infoHash = "08ada5a7a6183aae1e09d831df6748d566095a10"
        stream.sources = ["tracker:udp://tracker.opentrackr.org:1337/announce", "tracker:udp://explodie.org:6969/announce"]
        Task {
            do {
                let found = try await PlaybackBuilder.resolve(stream, byHand: true)
                print("[Torrent] address ready")
                PlayerPresenter.shared.play(PlaybackRequest(url: found.url, title: "Sintel"))
            } catch { print("[Torrent] \(error.localizedDescription)") }
        }
    }
}
#endif
