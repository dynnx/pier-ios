import CryptoKit
import Foundation
import Observation
import SwiftUI
import UIKit

/// Lets Harbor on an Apple TV, Google TV, computer or other iPhone play a title here. The same link those screens offer the
/// remote: `_harbor-link._tcp`, /remote/v1, a four digit code once, then a token of which only a digest is kept.
///
/// It runs while Harbor is open. Only titles come in, never addresses: this iPhone finds its own source.
@Observable
@MainActor
final class HarborReceiver {
    static let shared = HarborReceiver()

    struct Device: Codable, Equatable, Identifiable {
        var id: String
        var name: String
        var tokenDigest: String
        var lastSeen: Date
    }

    private(set) var devices: [Device]
    private(set) var isListening = false

    @ObservationIgnored private var listener: PhoneLinkListener?
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var active = false
    @ObservationIgnored private var restart: Task<Void, Never>?
    @ObservationIgnored private var name = UIDevice.current.name

    @ObservationIgnored private var revision = 1
    @ObservationIgnored private var opening: (title: String, poster: String?)?
    @ObservationIgnored private var openError: String?
    @ObservationIgnored private var openTask: Task<Void, Never>?

    private struct Pairing {
        var deviceID: String
        var deviceName: String
        var code: String
        var expires: Date
        var failures = 0
    }
    @ObservationIgnored private var pairing: Pairing?
    @ObservationIgnored private var starts: [Date] = []
    @ObservationIgnored private var pairingTask: Task<Void, Never>?

    private static let devicesKey = "harborReceiver.devices"
    private static let enabledKey = "harborReceiver.enabled"
    private static let usedKey = "harborReceiver.networkUsed"
    private static let portKey = "harborReceiver.port"
    private static let lifetime: TimeInterval = 120
    private static let maxFailures = 5
    /// Codes shown per ten minutes. With five guesses each, a four digit code stays out of reach.
    private static let maxStarts = 6
    private static let maxDevices = 10

    private init() {
        let data = UserDefaults.standard.data(forKey: Self.devicesKey)
        devices = data.flatMap { try? JSONDecoder().decode([Device].self, from: $0) } ?? []
    }

    // MARK: When it runs

    /// On, once the viewer has used something that needs the network at home: being found makes iOS ask for that permission,
    /// and nobody should be asked at the first start. The switch says yes or no for good.
    var isEnabled: Bool {
        get {
            let d = UserDefaults.standard
            return d.object(forKey: Self.enabledKey) as? Bool ?? (d.bool(forKey: Self.usedKey) || TVRemoteStore.shared.target != nil)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.enabledKey)
            refresh()
        }
    }

    /// Something else needed the local network, so being found asks for nothing new.
    func networkWasUsed() {
        guard !UserDefaults.standard.bool(forKey: Self.usedKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.usedKey)
        refresh()
    }

    func appDidBecomeActive() { active = true; refresh() }
    func appDidEnterBackground() { active = false; refresh() }

    private func refresh() {
        let wanted = active && isEnabled
        if wanted, listener == nil { start() }
        if !wanted, listener != nil { stop() }
    }

    private var record: [String: String] {
        ["id": TVRemoteStore.shared.deviceId, "name": name, "api": "1", "kind": "iphone"]
    }

    private func start() {
        run += 1
        let run = run
        let created = PhoneLinkListener(
            txtRecord: record, maxConnections: 16,
            responder: { [weak self] request in await self?.respond(to: request, run: run) ?? .json(503, ["error": "off"]) },
            onEvent: { [weak self] event in Task { @MainActor in self?.handle(event, run: run) } })
        listener = created
        created.start(preferredPort: UInt16(exactly: UserDefaults.standard.integer(forKey: Self.portKey)).flatMap { $0 == 0 ? nil : $0 })
    }

    private func stop() {
        restart?.cancel()
        restart = nil
        listener?.stop()
        listener = nil
        isListening = false
        run += 1
        endPairing()
    }

    private func handle(_ event: PhoneLinkListener.Event, run: Int) {
        guard run == self.run, listener != nil else { return }
        switch event {
        case .ready(let port):
            isListening = true
            UserDefaults.standard.set(Int(port), forKey: Self.portKey)
        case .registered(let found):
            // Bonjour knows the name the viewer gave the phone; UIDevice only says "iPhone".
            guard !found.isEmpty, found != name else { return }
            name = found
            listener?.updateTXTRecord(record)
        case .failed:
            stop()
            restart = Task { [weak self] in
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { return }
                self?.refresh()
            }
        }
    }

    // MARK: Requests

    private static let wrongMethod = PhoneLinkHTTPResponse.json(405, ["error": "method"])

    private func respond(to request: PhoneLinkHTTPRequest, run: Int) async -> PhoneLinkHTTPResponse {
        guard run == self.run else { return .json(503, ["error": "off"]) }
        // Browsers send Origin with anything a page can make them post; Harbor never does.
        guard request.header("origin") == nil else { return .json(403, ["error": "forbidden"]) }
        let prefix = "/remote/v1"
        guard request.path.hasPrefix(prefix + "/") else { return .json(404, ["error": "not-found"]) }
        let route = String(request.path.dropFirst(prefix.count))
        if route == "/info" {
            guard request.method == .get else { return Self.wrongMethod }
            return .json(["app": "Harbor", "api": 1, "id": TVRemoteStore.shared.deviceId, "name": name, "kind": "iphone"])
        }
        var body: [String: Any] = [:]
        if request.method == .post {
            guard (request.header("content-type") ?? "").lowercased().hasPrefix("application/json") else { return .json(415, ["error": "send-json"]) }
            guard let object = request.jsonObject else { return .json(400, ["error": "bad-json"]) }
            body = object
        }
        switch route {
        case "/pair/start": return request.method == .post ? startPairing(body) : Self.wrongMethod
        case "/pair/finish": return request.method == .post ? finishPairing(body) : Self.wrongMethod
        default: break
        }
        guard isKnown(request) else { return .json(401, ["error": "pair"]) }
        switch route {
        case "/state":
            guard request.method == .get else { return Self.wrongMethod }
            let deadline = Date().addingTimeInterval(min(25, max(0, request.query["wait"].flatMap(Double.init) ?? 0)))
            while request.query["since"].flatMap(Int.init) == revision, Date() < deadline {
                try? await Task.sleep(for: .milliseconds(200))
                guard run == self.run else { return .json(503, ["error": "off"]) }
            }
            return isKnown(request) ? .json(state) : .json(401, ["error": "pair"])
        case "/command":
            guard request.method == .post else { return Self.wrongMethod }
            guard body["command"] as? String == "cancel" else { return .json(409, ["error": "nothing-playing"]) }
            cancelOpening()
            return .json(state)
        case "/open":
            return request.method == .post ? open(body) : Self.wrongMethod
        default:
            return .json(404, ["error": "not-found"])
        }
    }

    private var state: [String: Any] {
        var out: [String: Any] = ["rev": revision, "player": NSNull(), "kind": "iphone", "can": ["cancel"]]
        if let opening { out["opening"] = ["title": opening.title, "poster": opening.poster ?? NSNull()] as [String: Any] }
        if let openError { out["openError"] = openError }
        return out
    }

    private func isKnown(_ request: PhoneLinkHTTPRequest) -> Bool {
        guard let header = request.header("authorization"), header.lowercased().hasPrefix("bearer ") else { return false }
        let token = header.dropFirst(7).trimmingCharacters(in: .whitespaces)
        guard !token.isEmpty, token.count <= 256 else { return false }
        let offered = Self.digest(token)
        var match: Int?
        for (index, device) in devices.enumerated() where PhoneLinkSecurity.constantTimeEquals(offered, device.tokenDigest) { match = index }
        guard let match else { return false }
        if Date().timeIntervalSince(devices[match].lastSeen) > 600 { devices[match].lastSeen = Date(); save() }
        return true
    }

    private static func digest(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(devices), forKey: Self.devicesKey) }

    func forget(_ id: String) {
        devices.removeAll { $0.id == id }
        save()
    }

    private static func text(_ value: Any?, max: Int) -> String? {
        guard let raw = value as? String else { return nil }
        let visible = String(String.UnicodeScalarView(raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
        return String(visible.trimmingCharacters(in: .whitespacesAndNewlines).prefix(max)).nilIfEmpty
    }

    // MARK: Pairing

    private func startPairing(_ body: [String: Any]) -> PhoneLinkHTTPResponse {
        guard let id = body["deviceId"] as? String, (8...100).contains(id.count) else { return .json(400, ["error": "deviceId"]) }
        let now = Date()
        starts.removeAll { now.timeIntervalSince($0) > 600 }
        // One device at a time: another may not replace the code someone is typing.
        if let pairing, pairing.expires > now, pairing.deviceID != id { return .json(429, ["error": "busy"]) }
        if let last = starts.last, now.timeIntervalSince(last) < 2 { return .json(429, ["error": "slow-down"]) }
        guard starts.count < Self.maxStarts else { return .json(429, ["error": "slow-down"]) }
        starts.append(now)
        let name = Self.text(body["deviceName"], max: 40) ?? "Another Pier device"
        var code = PhoneLinkSecurity.randomPairingCode()
        #if DEBUG
        // Development aid: `-debugPairCode <four digits>` is the code every time, for tests with simulators.
        if let fixed = UserDefaults.standard.string(forKey: "debugPairCode") { code = fixed }
        #endif
        pairing = Pairing(deviceID: id, deviceName: name, code: code, expires: now.addingTimeInterval(Self.lifetime))
        HarborReceiverOverlay.shared.pairing = .init(code: code, device: name)
        pairingTask?.cancel()
        pairingTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.lifetime))
            guard !Task.isCancelled else { return }
            self?.endPairing()
        }
        return .json(["expiresIn": Int(Self.lifetime)])
    }

    private func finishPairing(_ body: [String: Any]) -> PhoneLinkHTTPResponse {
        guard let id = body["deviceId"] as? String, let code = body["code"] as? String else { return .json(400, ["error": "code"]) }
        guard var current = pairing, current.expires > Date(), current.deviceID == id else { return .json(403, ["error": "expired"]) }
        guard PhoneLinkSecurity.constantTimeEquals(code.trimmingCharacters(in: .whitespaces), current.code) else {
            current.failures += 1
            guard current.failures < Self.maxFailures else {
                endPairing()
                return .json(403, ["error": "expired"])
            }
            pairing = current
            return .json(403, ["error": "wrong-code", "triesLeft": Self.maxFailures - current.failures])
        }
        endPairing()
        starts = []
        let token = PhoneLinkSecurity.randomToken() + PhoneLinkSecurity.randomToken()
        devices.removeAll { $0.id == id }
        devices.append(Device(id: id, name: current.deviceName, tokenDigest: Self.digest(token), lastSeen: Date()))
        if devices.count > Self.maxDevices {
            devices.sort { $0.lastSeen < $1.lastSeen }
            devices.removeFirst(devices.count - Self.maxDevices)
        }
        save()
        HarborReceiverOverlay.shared.show(notice: "\(current.deviceName) can now play things here")
        return .json(["token": token])
    }

    private func endPairing() {
        pairingTask?.cancel()
        pairingTask = nil
        pairing = nil
        HarborReceiverOverlay.shared.pairing = nil
    }

    // MARK: Opening a title

    private static var isPastGates: Bool {
        AppSettings.shared.hasOnboarded && !ProfileStore.shared.isPicking && !ParentalStore.shared.isAppLocked
    }

    private func open(_ body: [String: Any]) -> PhoneLinkHTTPResponse {
        guard body["show"] as? Bool != true, let id = Self.text(body["id"], max: 200), let type = body["type"] as? String,
              ["movie", "series", "anime"].contains(type) else {
            return .json(400, ["error": "invalid", "message": "Only films and shows can be opened."])
        }
        guard Self.isPastGates else {
            return .json(409, ["error": "profile", "message": "Unlock Pier on the iPhone or choose a profile there first."])
        }
        // Nobody can tell whether a title sent from elsewhere suits a child.
        guard !KidsGate.isActive else {
            return .json(403, ["error": "kids", "message": "The iPhone is on a kids profile, which doesn't take titles from other devices."])
        }
        let position = (body["position"] as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? nil : $0.doubleValue }
        let title = Self.text(body["name"], max: 200) ?? "Loading…"
        let poster = HarborCastTitle.publicPicture(Self.text(body["poster"], max: 1000))
        begin(type: type, id: id, title: title, poster: poster, videoId: Self.text(body["videoId"], max: 300),
              position: position.flatMap { $0.isFinite && $0 > 0 ? $0 : nil })
        return .json(202, ["accepted": true])
    }

    private func begin(type: String, id: String, title: String, poster: String?, videoId: String?, position: Double?) {
        openTask?.cancel()
        opening = (title, poster)
        openError = nil
        revision += 1
        HarborReceiverOverlay.shared.opening = .init(title: title, poster: poster.flatMap(URL.init(string:)))
        openTask = Task { [weak self] in
            let outcome = await HarborReceiverTitle.request(type: type, id: id, title: title, poster: poster, videoId: videoId, position: position)
            guard let self, !Task.isCancelled else { return }
            self.openTask = nil
            self.opening = nil
            self.revision += 1
            HarborReceiverOverlay.shared.opening = nil
            // The phone may have been locked or handed to a child while the source was being found.
            guard Self.isPastGates, !KidsGate.isActive else { return }
            switch outcome {
            case .success(let request): await HarborReceiverTitle.play(request)
            case .failure(let reason):
                self.openError = reason.message
                HarborReceiverOverlay.shared.show(notice: reason.message)
            }
        }
    }

    func cancelOpening() {
        openTask?.cancel()
        openTask = nil
        guard opening != nil else { return }
        opening = nil
        revision += 1
        HarborReceiverOverlay.shared.opening = nil
    }
}

/// Finds a title another Harbor named with this iPhone's own addons and profile, and starts it.
@MainActor
enum HarborReceiverTitle {
    struct Reason: Error { var message: String }

    static func request(type: String, id: String, title: String, poster: String?, videoId: String?,
                        position: Double?) async -> Result<PlaybackRequest, Reason> {
        let profile = ProfileStore.shared.activeID
        // Anime has "series" and "movie" here too; its id tells it apart.
        let kind = type == "anime" ? (videoId == nil ? "movie" : "series") : type
        let model = DetailModel(meta: MetaItem(id: TogetherWire.localId(id), type: kind, name: title, poster: poster))
        // Ratings, cast and the like go on loading; only the episodes matter here.
        let loading = Task { await model.load() }
        defer { loading.cancel() }
        for _ in 0..<400 where model.isLoading {
            try? await Task.sleep(for: .milliseconds(50))
            if Task.isCancelled { return .failure(Reason(message: "Cancelled")) }
        }
        let meta = model.meta
        if ParentalStore.shared.hidesAnime, PlaybackBuilder.isAnime(meta) {
            return .failure(Reason(message: "“\(title)” is hidden on this \(CastHere.name)."))
        }
        var video: Video?
        if !meta.isMovie {
            video = videoId.map { episode(TogetherWire.localId($0), in: meta) } ?? model.nextUp(library: LibraryStore.shared)
            guard video != nil else { return .failure(Reason(message: "No episodes were found for “\(title)”.")) }
        }
        var found: PlaybackRequest?
        if let saved = DownloadStore.shared.saved(for: StreamRoute(meta: meta, video: video)) {
            found = try? DownloadStore.shared.playbackRequest(for: saved)
        }
        if found == nil {
            let target = PlaybackBuilder.streamTarget(meta: meta, video: video)
            async let rankedTask = PlaybackBuilder.loadRanked(meta: meta, video: video)
            async let subtitlesTask = AddonStore.shared.subtitles(type: target.type, id: target.id)
            let (ranked, subtitles) = await (rankedTask, subtitlesTask)
            if let pick = ranked.primary.flatMap({ PlaybackBuilder.canPlay($0.stream) ? $0 : nil })
                ?? ranked.all.first(where: { PlaybackBuilder.canPlay($0.stream) }) {
                found = try? await PlaybackBuilder.request(meta: meta, video: video, pick: pick, ranked: ranked, subtitles: subtitles, automatic: true)
            }
        }
        guard var found else { return .failure(Reason(message: "No source for “\(title)” could be started on this \(CastHere.name).")) }
        guard ProfileStore.shared.activeID == profile else { return .failure(Reason(message: "The profile changed.")) }
        if let position { found.resumeAt = position }
        return .success(found)
    }

    /// The episode with that id, or the one with its season and number: lists from other sources use other ids.
    static func episode(_ id: String, in meta: MetaItem) -> Video? {
        let all = meta.videos ?? []
        if let same = all.first(where: { $0.id == id }) { return same }
        let parts = id.split(separator: ":").map(String.init)
        guard parts.count >= 3, let number = Int(parts[parts.count - 1]) else { return nil }
        if AddonStore.isAnimeId(id), parts.count == 3 {
            return all.first { $0.episode == number } ?? Video(id: "\(meta.id):\(number)", season: 1, episode: number)
        }
        guard let season = Int(parts[parts.count - 2]) else { return nil }
        return all.first { $0.season == season && $0.episode == number }
            ?? (all.isEmpty ? Video(id: "\(meta.id):\(season):\(number)", season: season, episode: number) : nil)
    }

    /// The player is presented by the root view, which can't do that while a sheet is up.
    static func play(_ request: PlaybackRequest) async {
        // The player that is up goes on with it.
        if PlayerPresenter.shared.current != nil { PlayerPresenter.shared.play(request); return }
        let root = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            .first { $0.windowLevel == .normal }?.rootViewController
        for step in 0..<30 {
            guard let root, root.presentedViewController != nil else { break }
            if step == 6 { root.dismiss(animated: true) }
            try? await Task.sleep(for: .milliseconds(100))
        }
        PlayerPresenter.shared.play(request)
    }
}
