import Foundation
import Observation

/// The active profile's extensions from other apps: Nuvio, Seanime streams, Sora, Mangayomi, Aidoku and LNReader.
/// What runs them is in `Shared`, which is the same file for file in the Apple TV app and knows nothing of this one.
@Observable @MainActor
final class ForeignAddons {
    nonisolated static let mangaPrefix = "fx-manga:", novelPrefix = "fx-novel:"
    private(set) static var shared = ForeignAddons()
    static func useActiveProfile() {
        shared = ForeignAddons()
        shared.syncNovels()
    }

    private(set) var installed: [ForeignAddon]
    @ObservationIgnored private let space = ProfileSpace.current
    @ObservationIgnored private var running: [String: (state: Int, plugin: ForeignPlugin)] = [:]
    @ObservationIgnored private var mangaClients: [String: (plugin: ForeignPlugin, client: ForeignMangaClient)] = [:]
    @ObservationIgnored private var novels: [String: ForeignPlugin] = [:]
    @ObservationIgnored private var heldSecrets: [String: [String: String]] = [:]
    nonisolated private static let file = "foreign-addons.json", checkedKey = "foreign.addons.checked"

    private init() { installed = Storage.load([ForeignAddon].self, from: ProfileSpace.current.file(Self.file)) ?? [] }

    /// Harbor can't tell what an extension will show. A kid gets none; a locked adult filter also keeps out the ones with
    /// titles of their own. The others are only asked about a title the filter has already let through.
    func isBlocked(_ kind: ForeignKind) -> Bool { KidsGate.isActive || kind != .streams && ParentalStore.shared.locksAdult }

    func usable(_ kind: ForeignKind) -> [ForeignAddon] {
        if isBlocked(kind) { return [] }
        let adult = ParentalStore.shared.allowsAdult
        return installed.filter { $0.kind == kind && $0.isOn && !$0.isPaused && (adult || !$0.entry.nsfw) && !needsSetup($0) }
    }
    func addon(_ id: String) -> ForeignAddon? { installed.first { $0.id == id } }
    func needsSetup(_ a: ForeignAddon) -> Bool { a.entry.requiresConfig == true && a.needsSetup(secrets: secrets(a)) }

    // MARK: Running

    nonisolated static let web = ForeignWeb(gate: SiteChecks.shared)
    nonisolated private static let novelWeb = ForeignWeb(limit: ForeignWeb.limit("lnreader"), gate: SiteChecks.shared)
    nonisolated private static let aidokuWeb = ForeignWeb(limit: ForeignWeb.limit("aidoku"), gate: SiteChecks.shared)
    nonisolated static func web(_ e: ForeignEntry) -> ForeignWeb { e.format == "lnreader" || e.format == "harbor-ebook" ? novelWeb : e.format == "aidoku" ? aidokuWeb : web }
    /// A link can lead straight to an Aidoku source, which is larger than a list.
    nonisolated static var webForLinks: ForeignWeb { aidokuWeb }
    nonisolated static let formats = ForeignFormats(source: { script("addon-formats", in: "AddonFormats") }, aidoku: { script("aidoku-host", in: "AddonFormats") })
    /// Harbor's page reader, for extensions that ask Harbor to take a page apart.
    nonisolated static let reader: @Sendable () -> String? = { script("runtime", in: "MangaExtensions") }

    nonisolated private static func script(_ name: String, in folder: String) -> String? {
        (Bundle.main.url(forResource: name, withExtension: "js", subdirectory: folder) ?? Bundle.main.url(forResource: name, withExtension: "js"))
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    /// The running extension. Another version or other settings make a new one.
    func plugin(_ a: ForeignAddon) -> ForeignPlugin {
        let secrets = secrets(a)
        var h = Hasher()
        h.combine(a.entry.version)
        h.combine(a.values)
        h.combine(secrets)
        let state = h.finalize()
        if let hit = running[a.id], hit.state == state { return hit.plugin }
        let file = codeFile(a.entry)
        let made = ForeignPlugin(patience: a.entry.format == "aidoku" ? ForeignAidoku.patience : 45) {
            let source = try await Self.code(of: a, in: file)
            return try await ForeignScript(name: a.entry.name, script: Self.formats.compose(a, code: source, secrets: secrets), web: Self.web(a.entry),
                                           rules: .of(a.entry.format), reader: Self.reader)
        }
        running[a.id] = (state, made)
        return made
    }

    private func codeFile(_ e: ForeignEntry) -> String { space.file("foreign-addon-\(e.key).js") }

    /// The code as it was added. If the file is gone, the same version is downloaded again.
    nonisolated private static func code(of a: ForeignAddon, in file: String) async throws -> String {
        if let data = try? Data(contentsOf: Storage.url(file)) { return String(decoding: data, as: UTF8.self) }
        var listed = a.entry
        if listed.codeUrl == nil, listed.manifestUrl == nil, let list = a.listUrl,
           let there = try await formats.lookUp(list, web: web(a.entry)).entries.first(where: { $0.key == a.id }) { listed = there }
        let (_, code) = try await formats.fetch(listed, web: web(a.entry))
        try? Data(code.utf8).write(to: Storage.url(file), options: .atomic)
        return code
    }

    /// Three failures in a row pause a stream extension until the person says "Try again".
    func record(_ id: String, _ error: Error?) {
        guard !(error is CancellationError), (error as? ForeignError)?.isOffline != true, !OfflineMode.shared.isOn || error == nil,
              let i = installed.firstIndex(where: { $0.id == id }), error != nil || installed[i].failures > 0 else { return }
        installed[i].failures = error == nil ? 0 : installed[i].failures + 1
        installed[i].lastProblem = error?.localizedDescription
        Storage.save(installed, to: space.file(Self.file))
    }

    // MARK: Adding and changing

    /// Downloads the extension's current code, checks that it runs here, and adds it or replaces the older copy.
    func add(_ listed: ForeignEntry, from list: String?) async throws {
        let (entry, code) = try await Self.formats.fetch(listed, web: Self.web(listed))
        try await keep(entry, code: code, from: list)
    }
    func keep(_ entry: ForeignEntry, code: String, from list: String?) async throws {
        let old = addon(entry.key)
        var next = ForeignAddon(entry: entry, listUrl: list ?? old?.listUrl, fields: [], values: old?.values ?? [:], isOn: old?.isOn ?? true)
        next.fields = try await Self.formats.tryOut(next, code: code, secrets: old.map(secrets) ?? [:], web: Self.web(entry), reader: Self.reader)
        // Another person may be watching by now.
        guard Self.shared === self else { return }
        guard (try? Data(code.utf8).write(to: Storage.url(codeFile(entry)), options: .atomic)) != nil else { throw ForeignError(message: "There isn't enough space on this \(CastHere.name).") }
        // A version can be published again with other code under the same number.
        running[next.id] = nil
        if let i = installed.firstIndex(where: { $0.id == next.id }) { installed[i] = next } else { installed.append(next) }
        save()
    }

    func remove(_ id: String) {
        guard let held = addon(id) else { return }
        setSecrets([:], for: id)
        Storage.remove(codeFile(held.entry))
        running[id] = nil
        mangaClients[id] = nil
        installed.removeAll { $0.id == id }
        save()
    }
    func setOn(_ id: String, _ on: Bool) { change(id) { $0.isOn = on } }
    func tryAgain(_ id: String) { change(id) { $0.failures = 0; $0.lastProblem = nil } }

    /// What was typed on the settings page. Passwords go to the Keychain, the rest is saved with the extension.
    func setValues(_ id: String, _ values: [String: ForeignJSON]) {
        guard let held = addon(id) else { return }
        let hidden = Set(held.fields.filter(\.isSecret).map(\.key))
        setSecrets(values.filter { hidden.contains($0.key) }.compactMapValues { $0.text?.nilIfEmpty }, for: id)
        change(id) { $0.values = values.filter { !hidden.contains($0.key) }; $0.failures = 0; $0.lastProblem = nil }
    }
    func values(_ a: ForeignAddon) -> [String: ForeignJSON] {
        let secrets = secrets(a)
        return Dictionary(a.fields.map { ($0.key, a.value($0, secrets: secrets)) }, uniquingKeysWith: { x, _ in x })
    }

    private func change(_ id: String, _ edit: (inout ForeignAddon) -> Void) {
        guard let i = installed.firstIndex(where: { $0.id == id }) else { return }
        edit(&installed[i])
        save()
    }
    private func save() {
        Storage.save(installed, to: space.file(Self.file))
        syncNovels()
        MangaStore.shared.sourcesChanged()
    }

    // MARK: Passwords

    private func account(_ id: String) -> String { space.vault("foreign." + id) }
    private func secrets(_ a: ForeignAddon) -> [String: String] {
        if let hit = heldSecrets[a.id] { return hit }
        guard a.fields.contains(where: \.isSecret),
              let saved = MediaServerKeychain.get(account(a.id)).flatMap({ try? JSONDecoder().decode([String: String].self, from: Data($0.utf8)) }) else { return [:] }
        heldSecrets[a.id] = saved
        return saved
    }
    private func setSecrets(_ secrets: [String: String], for id: String) {
        heldSecrets[id] = secrets.isEmpty ? nil : secrets
        if secrets.isEmpty { MediaServerKeychain.remove(account(id)) } else if let data = try? JSONEncoder().encode(secrets) {
            MediaServerKeychain.set(String(decoding: data, as: UTF8.self), for: account(id))
        }
    }
    /// Before a profile's files are deleted: the Keychain keeps what nobody removes.
    static func forgetSecrets(of space: ProfileSpace) {
        for a in Storage.load([ForeignAddon].self, from: space.file(file)) ?? [] { MediaServerKeychain.remove(space.vault("foreign." + a.id)) }
    }

    // MARK: Manga and novels

    var mangaServers: [MangaServer] {
        usable(.manga).map { a in
            MangaServer(id: Self.mangaPrefix + a.id, name: a.entry.name == MangaDexClient.server.name ? a.entry.name + " (extension)" : a.entry.name,
                        baseUrl: "Extension · v" + a.entry.version, username: nil)
        }
    }

    func mangaClient(_ serverId: String) -> ForeignMangaClient? {
        let id = String(serverId.dropFirst(Self.mangaPrefix.count))
        guard let a = usable(.manga).first(where: { $0.id == id }) else { return nil }
        let plugin = plugin(a)
        if let c = mangaClients[id], c.plugin === plugin { return c.client }
        let made = ForeignMangaClient(a, plugin)
        mangaClients[id] = (plugin, made)
        return made
    }

    /// Gives the Books screens the profile's LNReader sources.
    func syncNovels() {
        let usable = usable(.novels), sources = NovelSources.shared
        for s in sources.all where s.id.hasPrefix(Self.novelPrefix) && !usable.contains(where: { Self.novelPrefix + $0.id == s.id }) {
            sources.remove(s.id)
            novels[s.id] = nil
        }
        for a in usable {
            let id = Self.novelPrefix + a.id, plugin = plugin(a)
            if novels[id] === plugin, sources.source(id) != nil { continue }
            novels[id] = plugin
            sources.register(ForeignNovelSource(id: id, name: a.entry.name, plugin: plugin, web: Self.web(a.entry)))
        }
    }

    // MARK: Updates

    /// Looks for newer versions, at most once a day unless asked. They are added only when the person says so.
    func checkForUpdates(force: Bool = false) async {
        guard !installed.isEmpty, !OfflineMode.shared.isOn else { return }
        if !force, let last = space.defaults.object(forKey: Self.checkedKey) as? Date, Date().timeIntervalSince(last) < 86_400 { return }
        let offers = await Self.formats.updates(for: installed, web: Self.webForLinks)
        space.defaults.set(Date(), forKey: Self.checkedKey)
        for i in installed.indices { if let offer = offers[installed[i].id] { installed[i].update = offer.version } }
        Storage.save(installed, to: space.file(Self.file))
    }
    func update(_ id: String) async throws {
        guard let held = addon(id) else { return }
        guard let entry = await Self.formats.updates(for: [held], web: Self.webForLinks)[id] else { throw ForeignError(message: "Couldn't reach the list this came from.") }
        try await add(entry, from: held.listUrl)
    }
}
