import Foundation
import Network
import Observation
import UIKit

/// Finds Harbor on an Apple TV, Google TV or Mac on the same Wi-Fi, pairs with it, follows what it plays and controls it.
/// Several can be paired; one at a time is the one the remote and "Play on" use. `LinkCenter` keeps all of them in sync.
///
/// Nothing touches the local network until the viewer opens the remote or has paired a TV: the first search makes
/// iOS ask for local network access.
@Observable
@MainActor
final class TVRemoteStore {
    static let shared = TVRemoteStore()
    static let bonjourType = "_harbor-link._tcp"

    struct Found: Identifiable, Equatable {
        var id: String
        var name: String
        var endpoint: NWEndpoint
        var kind: String?
    }

    enum Pairing: Equatable {
        case idle
        case contacting(String)
        case code(Found)
        case checking(Found)
    }

    /// Every paired screen, in the order they were paired.
    private(set) var targets: [TVRemoteTarget]
    private var selectedID: String?
    /// The screen the remote controls.
    var target: TVRemoteTarget? { targets.first { $0.id == selectedID } }
    /// A list of screens to pair is open in place of the remote.
    var isAdding = false
    private(set) var state: TVRemoteState?
    private(set) var connected = false
    private(set) var found: [Found] = []
    private(set) var searching = false
    private(set) var searchProblem: String?
    private(set) var pairing = Pairing.idle
    /// The last thing that went wrong, for the remote and the pairing screen.
    var errorMessage: String?

    var player: TVRemotePlayer? { connected ? state?.player : nil }
    var opening: TVRemoteState.Opening? { connected ? state?.opening : nil }
    /// The TV takes arrows, text and volume from here.
    var hasKeys: Bool { connected && state?.keys == true }
    var typing: TVRemoteState.Typing? { connected ? state?.typing : nil }

    private static let deviceKey = "tvRemoteDeviceId"

    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var viewers = 0
    @ObservationIgnored private var seeking: Task<Void, Never>?
    @ObservationIgnored private var active = false
    @ObservationIgnored private var follow: Task<Void, Never>?
    @ObservationIgnored private var pendingPair: (found: Found, host: String, port: Int)?
    @ObservationIgnored private var presses: [Press] = []
    @ObservationIgnored private var pressing = false

    private init() {
        targets = TVRemoteVault.loadAll()
        selectedID = TVRemoteVault.load()?.id ?? targets.first?.id
    }

    /// Changes what is remembered about a paired screen.
    func update(_ id: String, _ change: (inout TVRemoteTarget) -> Void) {
        guard let index = targets.firstIndex(where: { $0.id == id }) else { return }
        var next = targets[index]
        change(&next)
        guard next != targets[index] else { return }
        targets[index] = next
        save()
    }
    private func save() {
        TVRemoteVault.saveAll(targets)
        TVRemoteVault.save(target)
    }

    /// Who this iPhone is to the screens, and as a screen itself.
    var deviceId: String {
        if let id = UserDefaults.standard.string(forKey: Self.deviceKey) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: Self.deviceKey)
        return id
    }

    // MARK: App lifecycle

    func appDidBecomeActive() {
        active = true
        startFollowing()
        updateBrowser()
        LinkCenter.shared.appDidBecomeActive()
    }

    func appDidEnterBackground() {
        active = false
        LinkCenter.shared.appDidEnterBackground()
        follow?.cancel()
        follow = nil
        updateBrowser()
    }

    // MARK: Finding TVs

    /// Call from `.onAppear` / `.onDisappear` of a screen that lists TVs.
    func beginSearching() { viewers += 1; updateBrowser() }
    func endSearching() { viewers = max(0, viewers - 1); updateBrowser() }

    /// Looks for a short while after paired screens that didn't answer; their address may have changed.
    func lookForMissing() {
        guard active, seeking == nil else { return }
        seeking = Task {
            try? await Task.sleep(for: .seconds(12))
            seeking = nil
            updateBrowser()
        }
        updateBrowser()
    }

    /// Searches while a TV list is on screen, and while a paired TV can't be reached (its address may have changed).
    private func updateBrowser() {
        let wanted = active && (viewers > 0 || seeking != nil || (target != nil && !connected))
        if wanted, browser == nil {
            startBrowser()
        } else if !wanted, let running = browser {
            running.cancel()
            browser = nil
            searching = false
            found = []
        }
    }

    private func startBrowser() {
        searchProblem = nil
        HarborReceiver.shared.networkWasUsed()
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.bonjourType, domain: nil), using: .tcp)
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            MainActor.assumeIsolated {
                guard let self, let browser, self.browser === browser else { return }
                switch state {
                case .ready: self.searching = true
                case .waiting, .failed:
                    self.searching = false
                    self.searchProblem = "Pier can't search your network. Allow it in Settings, Privacy & Security, Local Network."
                    if case .failed = state { browser.cancel(); self.browser = nil }
                default: break
                }
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated { self?.take(results) }
        }
        self.browser = browser
        browser.start(queue: .main)
    }

    private func take(_ results: Set<NWBrowser.Result>) {
        found = results.compactMap { result in
            guard case .service(let service, _, _, _) = result.endpoint else { return nil }
            var id = service, name = service, kind: String?
            if case .bonjour(let record) = result.metadata {
                id = record["id"] ?? service
                name = record["name"] ?? service
                kind = record["kind"]
            }
            // Other iPhones take titles from the player, but have nothing to control. This one sees itself too.
            guard id != deviceId, kind != "iphone" else { return nil }
            return Found(id: id, name: name, endpoint: result.endpoint, kind: kind)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        // Paired screens may have a new address since last time.
        for screen in targets where screen.id != target?.id || !connected {
            guard let same = found.first(where: { $0.id == screen.id }) else { continue }
            Task {
                guard let address = await Self.resolve(same.endpoint), let current = targets.first(where: { $0.id == same.id }),
                      current.host != address.host || current.port != address.port else { return }
                update(same.id) {
                    $0.host = address.host
                    $0.port = address.port
                    $0.name = same.name
                }
                if same.id == target?.id { startFollowing() }
                LinkCenter.shared.cameBack(same.id)
            }
        }
    }

    /// Opens a connection just to learn which address and port a Bonjour service lives at.
    private static func resolve(_ endpoint: NWEndpoint) async -> (host: String, port: Int)? {
        let parameters = NWParameters.tcp
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        let connection = NWConnection(to: endpoint, using: parameters)
        return await withCheckedContinuation { continuation in
            var done = false
            func finish(_ value: (host: String, port: Int)?) {
                guard !done else { return }
                done = true
                connection.stateUpdateHandler = nil
                connection.cancel()
                continuation.resume(returning: value)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if case .hostPort(.ipv4(let address), let port)? = connection.currentPath?.remoteEndpoint {
                        let host = address.rawValue.map(String.init).joined(separator: ".")
                        finish((host, Int(port.rawValue)))
                    } else { finish(nil) }
                case .failed, .cancelled: finish(nil)
                default: break
                }
            }
            connection.start(queue: .main)
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { finish(nil) }
        }
    }

    // MARK: Pairing

    /// What "Add by address" holds, also filled in by the code Pier shows in a browser.
    var address = ""
    private static let byAddress = "address"
    var isLookingUpAddress: Bool { pairing == .contacting(Self.byAddress) }

    /// Pier in a browser often can't be found by itself: its server may run in a container, which nothing is announced from.
    func pair(address text: String) {
        errorMessage = nil
        guard let place = Self.homeAddress(text) else {
            errorMessage = "Type the address Pier shows in the browser, like 192.168.1.5:8787."
            return
        }
        guard let port = NWEndpoint.Port(rawValue: UInt16(place.port)) else { return }
        pairing = .contacting(Self.byAddress)
        Task {
            let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(place.host), port: port)
            var screen: Found?
            if let at = await Self.resolve(endpoint), let info = try? await TVRemoteAPI(host: at.host, port: at.port).info(), info.app == "HarborTV" {
                screen = Found(id: info.id, name: info.name, endpoint: endpoint, kind: info.kind)
            }
            guard isLookingUpAddress else { return }
            pairing = .idle
            if let screen { pair(with: screen) } else {
                errorMessage = "Pier isn't answering at \(place.host):\(place.port). Check the address, and that this \(CastHere.name) is on the same Wi-Fi."
            }
        }
    }

    /// Only an address at home: the remote's token goes there without encryption.
    static func homeAddress(_ text: String) -> (host: String, port: Int)? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.hasPrefix("http://") { text.removeFirst(7) }
        text = String(text.prefix { $0 != "/" })
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard let host = parts.first, !host.isEmpty, parts.count <= 2,
              host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }) else { return nil }
        guard let port = parts.count == 2 ? Int(parts[1]) : 8787, (1...65535).contains(port) else { return nil }
        let numbers = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        if host.allSatisfy({ $0.isNumber || $0 == "." }) {
            guard numbers.count == 4, let a = numbers[0], let b = numbers[1], numbers[2] != nil, numbers[3] != nil else { return nil }
            let isHome = a == 10 || a == 127 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) || (a == 169 && b == 254)
            return isHome ? (host, port) : nil
        }
        let isLocalName = !host.contains(".") || [".local", ".lan", ".home", ".home.arpa"].contains { host.hasSuffix($0) }
        return isLocalName ? (host, port) : nil
    }

    func pair(with tv: Found) {
        errorMessage = nil
        pairing = .contacting(tv.id)
        Task {
            do {
                guard let address = await Self.resolve(tv.endpoint) else { throw TVRemoteError.unreachable }
                try await TVRemoteAPI(host: address.host, port: address.port)
                    .startPairing(deviceId: deviceId, deviceName: UIDevice.current.name)
                guard pairing == .contacting(tv.id) else { return }
                pendingPair = (tv, address.host, address.port)
                pairing = .code(tv)
            } catch {
                guard pairing == .contacting(tv.id) else { return }
                pairing = .idle
                errorMessage = error.localizedDescription
            }
        }
    }

    func submit(code: String) {
        guard let pending = pendingPair, case .code = pairing else { return }
        errorMessage = nil
        pairing = .checking(pending.found)
        Task {
            do {
                let paired = try await TVRemoteAPI(host: pending.host, port: pending.port)
                    .finishPairing(deviceId: deviceId, code: code, key: LinkCenter.identityText)
                guard pairing == .checking(pending.found) else { return }
                let key = LinkVaultBox.publicKey(paired.key) == nil ? nil : paired.key
                let screen = TVRemoteTarget(id: pending.found.id, name: pending.found.name, host: pending.host, port: pending.port, token: paired.token,
                                            kind: pending.found.kind, key: key, profile: ProfileSpace.current.id)
                LinkCenter.shared.paired(screen)
                pendingPair = nil
                pairing = .idle
                adopt(screen)
                Haptics.success()
            } catch {
                guard pairing == .checking(pending.found) else { return }
                if error as? TVRemoteError == .codeExpired {
                    pendingPair = nil
                    pairing = .idle
                } else {
                    pairing = .code(pending.found)
                }
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Keeps a screen that was just paired, here or from the player, and makes it the one the remote controls.
    func adopt(_ screen: TVRemoteTarget) {
        if let index = targets.firstIndex(where: { $0.id == screen.id }) { targets[index] = screen } else { targets.append(screen) }
        selectedID = screen.id
        save()
        isAdding = false
        connected = false
        state = nil
        startFollowing()
    }

    #if DEBUG
    /// Development aid: `-debugPair "<name>=<code>,<name>=<code>"` pairs with those screens, for tests with simulators.
    func debugPair() {
        let wanted = (UserDefaults.standard.string(forKey: "debugPair") ?? "").split(separator: ",").map { $0.split(separator: "=").map(String.init) }.filter { $0.count == 2 }
        guard !wanted.isEmpty else { return }
        Task {
            beginSearching()
            for pair in wanted where !targets.contains(where: { $0.name == pair[0] }) {
                for _ in 0..<40 where !found.contains(where: { $0.name == pair[0] }) { try? await Task.sleep(for: .milliseconds(500)) }
                guard let tv = found.first(where: { $0.name == pair[0] }) else { print("debugPair: no \(pair[0])"); continue }
                self.pair(with: tv)
                for _ in 0..<40 { if case .code = pairing { break }; try? await Task.sleep(for: .milliseconds(250)) }
                submit(code: pair[1])
                for _ in 0..<40 where !targets.contains(where: { $0.id == tv.id }) { try? await Task.sleep(for: .milliseconds(250)) }
                print("debugPair: \(pair[0]) \(targets.contains { $0.id == tv.id })")
                if UserDefaults.standard.object(forKey: "debugShare") != nil { LinkCenter.shared.answerShare(UserDefaults.standard.bool(forKey: "debugShare")) }
            }
            endSearching()
        }
    }
    #endif

    func cancelPairing() {
        pendingPair = nil
        pairing = .idle
        errorMessage = nil
    }

    /// Makes this the screen the remote controls.
    func select(_ id: String) {
        isAdding = false
        guard id != selectedID, targets.contains(where: { $0.id == id }) else { return }
        selectedID = id
        save()
        letGo()
        startFollowing()
        updateBrowser()
    }

    /// Unpairs a screen. The others stay, and the next one takes its place in the remote.
    func forget(_ id: String) {
        LinkCenter.shared.forgot(id)
        targets.removeAll { $0.id == id }
        if selectedID == id {
            selectedID = targets.first?.id
            letGo()
        }
        save()
        startFollowing()
        updateBrowser()
    }

    /// Drops everything that was known about what the last screen plays.
    private func letGo() {
        follow?.cancel()
        follow = nil
        state = nil
        connected = false
        errorMessage = nil
        presses = []
    }

    // MARK: Following the TV

    private func startFollowing() {
        follow?.cancel()
        guard active, let target else { return }
        let api = TVRemoteAPI(target)
        follow = Task { [weak self] in
            var since: Int?
            var failures = 0
            while !Task.isCancelled {
                do {
                    let next = try await api.state(since: since)
                    guard !Task.isCancelled, let self else { return }
                    failures = 0
                    since = next.rev
                    self.take(next)
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    since = nil
                    failures += 1
                    self.connected = false
                    // The server of a browser answers also when no page is open, and says so.
                    if case .refused(let message) = error as? TVRemoteError { self.errorMessage = message }
                    self.updateBrowser()
                    if error as? TVRemoteError == .notPaired {
                        self.forgetRejected(target, error.localizedDescription)
                        return
                    }
                    try? await Task.sleep(for: .seconds(min(Double(failures) * 2, 15)))
                }
            }
        }
    }

    /// The screen no longer knows this phone: drop its token but keep the message on screen.
    func forgetRejected(_ screen: TVRemoteTarget, _ message: String) {
        guard targets.contains(where: { $0.id == screen.id && $0.token == screen.token }) else { return }
        let wasSelected = selectedID == screen.id
        forget(screen.id)
        if wasSelected { errorMessage = message }
    }

    /// A command's answer can arrive after newer news from the long poll, which then stands.
    private func takeAnswer(_ answer: TVRemoteState, from id: String) {
        guard target?.id == id else { return }
        if connected, let state, answer.rev < state.rev { return }
        take(answer)
    }

    private func take(_ next: TVRemoteState) {
        state = next
        if let target, target.kind != next.kind { update(target.id) { $0.kind = next.kind } }
        if !connected {
            connected = true
            errorMessage = nil
            updateBrowser()
            if let target { LinkCenter.shared.cameBack(target.id) }
        }
    }

    // MARK: Commands

    func send(_ command: String, value: Double? = nil, id: String? = nil) {
        guard let target else { return }
        errorMessage = nil
        // Move the controls right away; the TV's answer follows.
        if var now = state, var player = now.player {
            let position = now.position()
            switch command {
            case "toggle": player.paused.toggle()
            case "play": player.paused = false
            case "pause": player.paused = true
            default: break
            }
            player.position = position
            if command == "seek", let value { player.position = value }
            if command == "skip", let value { player.position = max(0, min(position + value, player.duration > 0 ? player.duration : .infinity)) }
            now.player = player
            now.sampled = .now
            state = now
        }
        Task {
            do {
                takeAnswer(try await TVRemoteAPI(target).command(command, value: value, id: id), from: target.id)
            } catch {
                guard self.target?.id == target.id else { return }
                errorMessage = error.localizedDescription
                startFollowing()
            }
        }
    }

    // MARK: Keys

    private struct Press { var command: String; var value: Double?; var id: String?; var text: String? }

    /// up, down, left, right, select or back.
    func press(_ key: String) { push(Press(command: "key", id: key)) }
    func openPage(_ page: String) { push(Press(command: "page", id: page)) }
    /// 1 louder, -1 quieter, 0 mutes or unmutes.
    func changeVolume(_ step: Int) { push(Press(command: "volume", value: Double(step))) }
    func type(_ text: String) { push(Press(command: "text", text: text)) }
    func finishTyping() { push(Press(command: "textDone")) }

    /// One at a time, so the TV gets them in the order they were pressed.
    private func push(_ press: Press) {
        errorMessage = nil
        // A held arrow stops on the TV when the finger lifts instead of running on.
        if press.command == "key", presses.count >= 3 { return }
        presses.append(press)
        guard !pressing else { return }
        pressing = true
        Task {
            defer { pressing = false }
            while !presses.isEmpty {
                let next = presses.removeFirst()
                guard let target else { presses = []; return }
                do {
                    takeAnswer(try await TVRemoteAPI(target).command(next.command, value: next.value, id: next.id, text: next.text), from: target.id)
                } catch {
                    guard self.target?.id == target.id else { continue }
                    presses = []
                    errorMessage = error.localizedDescription
                    startFollowing()
                }
            }
        }
    }

    /// Carries on with something from this phone's Continue Watching.
    func resume(_ entry: LibraryEntry) {
        Haptics.tap()
        let video = entry.progress?.videoId ?? entry.id
        let position = LibraryStore.shared.resumePoint(metaId: entry.id, videoId: video)?.position
        Task { await play(type: entry.type, id: entry.id, name: entry.name, poster: entry.poster, videoId: video, position: position) }
    }

    /// Opens a title on the TV and plays it there. True when the TV accepted it.
    @discardableResult
    func play(type: String, id: String, name: String, poster: String?, videoId: String?, position: Double?) async -> Bool {
        guard let target else { return false }
        errorMessage = nil
        TVRemoteCasting.shared.noteSent(type: type, id: id, name: name, poster: poster)
        do {
            try await TVRemoteAPI(target).open(type: type, id: id, name: name, poster: poster, videoId: videoId, position: position)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// Plays a movie or an episode on the TV, from where the phone's library left it.
    func play(meta: MetaItem, video: Video?) {
        Haptics.tap()
        let stream = PlaybackBuilder.streamTarget(meta: meta, video: video)
        let resume = LibraryStore.shared.resumePoint(metaId: meta.id, videoId: stream.id)
        Task {
            await play(type: meta.type, id: meta.id, name: meta.name, poster: meta.poster, videoId: stream.id, position: resume?.position)
        }
    }
}
