import Foundation
import Observation

/// What a connection form was filled in with.
struct OwnServerForm: Equatable {
    var kind: OwnServerKind = .komga
    var name = ""
    var address = ""
    var username = ""
    var password = ""
    var usesKey = false
    var key = ""

    var isReady: Bool {
        guard !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if kind == .opds { return true }
        return usesKey ? !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : !username.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

/// A connection that was tried and works, ready to be kept.
struct OwnServerCheck { var server: OwnServer; var secret: OwnServerSecret; var message: String }

/// The person's Komga, Kavita, OPDS and Audiobookshelf servers.
@Observable @MainActor
final class OwnServerStore {
    private(set) static var shared = OwnServerStore()
    static func useActiveProfile() {
        shared = OwnServerStore()
        shared.shareFiles()
    }
    @ObservationIgnored private let space = ProfileSpace.current
    private static let file = "own-servers.json"

    private(set) var servers: [OwnServer]
    /// Counts up when a sign-in changes too, which the list itself doesn't show.
    private var changes = 0
    @ObservationIgnored private var clients: [String: any OwnServerFiles] = [:]

    private init() {
        servers = Storage.load([OwnServer].self, from: ProfileSpace.current.file(Self.file)) ?? []
        shareFiles()
    }

    func server(_ id: String) -> OwnServer? { servers.first { $0.id == id } }
    var mangaServers: [MangaServer] { servers.filter(\.kind.hasManga).map(\.mangaServer) }
    var bookServers: [OwnServer] { servers.filter(\.kind.hasBooks) }
    var audioServers: [OwnServer] { servers.filter { $0.kind == .audiobookshelf } }

    // MARK: Clients

    private func client(_ id: String) -> (any OwnServerFiles)? {
        if let c = clients[id] { return c }
        guard let s = server(id), let base = URL(string: s.base) else { return nil }
        let account = account(id)
        let c = Self.make(s, base: base, secret: secret(id)) { fresh in Self.keep(fresh, account: account) }
        clients[id] = c
        return c
    }

    func mangaClient(_ id: String) -> (any MangaSourceClient)? { client(id) as? any MangaSourceClient }
    /// A server's books, or a free library's: both are read the same way.
    func books(_ id: String) -> (any BookCatalog)? { FreeLibrary(serverId: id)?.catalog ?? client(id) as? any BookCatalog }
    func audio(_ id: String) -> AudiobookshelfClient? { client(id) as? AudiobookshelfClient }

    private static func make(_ s: OwnServer, base: URL, secret: OwnServerSecret, onTokens: @escaping @Sendable (OwnServerSecret) -> Void) -> any OwnServerFiles {
        switch s.kind {
        case .komga: return KomgaClient(serverId: s.id, base: base, username: s.username, secret: secret)
        case .kavita: return KavitaClient(serverId: s.id, base: base, username: s.username, secret: secret)
        case .opds:
            let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("OwnComics", isDirectory: true)
            return OPDSClient(serverId: s.id, feed: secret.feed.flatMap { URL(string: $0) } ?? base, username: s.username, secret: secret, cache: cache)
        case .audiobookshelf: return AudiobookshelfClient(serverId: s.id, base: base, username: s.username, secret: secret, onTokens: onTokens)
        }
    }

    /// Covers and pages are asked for by server id from anywhere in the app.
    private func shareFiles() {
        OwnServerFileHub.shared.set(Dictionary(servers.compactMap { s in client(s.id).map { (s.id, $0) } }) { a, _ in a })
    }

    // MARK: Secrets

    private func account(_ id: String) -> String { space.vault("own." + id) }
    private func secret(_ id: String) -> OwnServerSecret { readSecret(id) ?? OwnServerSecret() }
    private func readSecret(_ id: String) -> OwnServerSecret? {
        MediaServerKeychain.get(account(id)).flatMap { try? JSONDecoder().decode(OwnServerSecret.self, from: Data($0.utf8)) }
    }
    @discardableResult
    nonisolated private static func keep(_ secret: OwnServerSecret, account: String) -> Bool {
        guard let data = try? JSONEncoder().encode(secret), let text = String(data: data, encoding: .utf8) else { return false }
        return MediaServerKeychain.set(text, for: account)
    }

    // MARK: Adding, changing, removing

    /// Tries the address and the sign-in without keeping anything.
    /// `editing` fills in a password or key that was left empty because it hasn't changed.
    func check(_ form: OwnServerForm, editing: OwnServer? = nil) async throws -> OwnServerCheck {
        var form = form
        if let editing {
            let old = secret(editing.id)
            if form.usesKey, form.key.isEmpty { form.key = old.key ?? "" }
            if !form.usesKey, form.password.isEmpty { form.password = old.password ?? "" }
            if form.kind == .opds, form.address == editing.base, let feed = old.feed { form.address = feed }
        }
        return try await Self.check(form, keeping: editing)
    }

    static func check(_ form: OwnServerForm, keeping: OwnServer? = nil) async throws -> OwnServerCheck {
        guard let parsed = OwnServerAddress.parse(form.address, kind: form.kind) else { throw OwnServerError.address }
        let user = form.username.trimmingCharacters(in: .whitespaces).nilIfEmpty ?? parsed.user
        let password = form.username.trimmingCharacters(in: .whitespaces).isEmpty ? parsed.password ?? form.password : form.password
        let key = form.usesKey ? form.key.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty : nil
        let base = try await reach(parsed.candidates, kind: form.kind)

        // A feed address can hold the reader's key, so only its front part is kept in the open.
        let shown = form.kind == .opds ? OwnServerHTTP.origin(base) : base.absoluteString
        var server = OwnServer(id: keeping?.id ?? OwnServer.makeId(form.kind, base, user: user, key: key), kind: form.kind,
                               name: form.name.trimmingCharacters(in: .whitespaces), base: shown, username: form.usesKey ? nil : user, usesKey: form.usesKey)
        var secret = OwnServerSecret()
        var found: (name: String?, summary: String)
        switch form.kind {
        case .komga:
            secret = form.usesKey ? OwnServerSecret(key: key) : OwnServerSecret(password: password)
            found = try await KomgaClient(serverId: server.id, base: base, username: server.username, secret: secret).test()
        case .kavita:
            secret = form.usesKey ? OwnServerSecret(key: key) : OwnServerSecret(password: password)
            if !form.usesKey, password.isEmpty, let keeping, keeping.username == user, let old = keptSecret(keeping.id) { secret = old }
            let r = try await KavitaClient(serverId: server.id, base: base, username: server.username, secret: secret).test()
            found = (r.name, r.summary)
            // Once there is a key the password isn't needed again.
            if let key = r.key { secret = OwnServerSecret(key: key) }
        case .opds:
            secret = OwnServerSecret(password: user == nil ? nil : password, feed: base.absoluteString)
            found = try await OPDSClient(serverId: server.id, feed: base, username: user, secret: secret, cache: FileManager.default.temporaryDirectory).test()
            if server.name.isEmpty { server.name = found.name ?? "" }
        case .audiobookshelf:
            if let key { secret = OwnServerSecret(key: key) }
            else if password.isEmpty, let keeping, keeping.username == user, let old = keptSecret(keeping.id) { secret = old }
            else { secret = try await AudiobookshelfClient.signIn(base: base, username: user ?? "", password: password) }
            let box = TokenBox(secret)
            found = try await AudiobookshelfClient(serverId: server.id, base: base, username: user, secret: secret, onTokens: { box.value = $0 }).test()
            secret = box.value
        }
        if server.name.isEmpty { server.name = form.kind == .opds ? server.host : form.kind.name }
        if server.username == nil, form.kind != .opds { server.username = found.name }
        return OwnServerCheck(server: server, secret: secret, message: "Connected. " + found.summary + ".")
    }

    private static func keptSecret(_ id: String) -> OwnServerSecret? { let s = shared.secret(id); return s.key == nil ? nil : s }

    private final class TokenBox: @unchecked Sendable {
        private let lock = NSLock()
        private var secret: OwnServerSecret
        init(_ s: OwnServerSecret) { secret = s }
        var value: OwnServerSecret { get { lock.withLock { secret } } set { lock.withLock { secret = newValue } } }
    }

    /// The first address the right kind of server answers at. Nothing secret is sent while looking.
    private static func reach(_ candidates: [URL], kind: OwnServerKind) async throws -> URL {
        var answered: URL?, problem: Error = OwnServerError.unreachable
        for base in candidates {
            let right: Bool
            switch kind {
            case .komga: right = await KomgaClient.answers(at: base)
            case .kavita: right = await KavitaClient.answers(at: base)
            case .audiobookshelf: right = await AudiobookshelfClient.answers(at: base)
            case .opds: right = false
            }
            if right { return base }
            do {
                let http = OwnServerHTTP(base: base)
                let r = try await http.send(kind == .opds ? base : http.url("/"), timeout: 8)
                if answered == nil { answered = kind == .opds ? r.http.url.flatMap(http.own) ?? base : base }
                if kind == .opds { break }
            } catch is CancellationError { throw CancellationError() } catch { problem = error }
        }
        // Something is there: let the sign-in say what is wrong.
        guard let answered else { throw problem }
        return answered
    }

    /// Keeps a connection that passed `check`.
    func save(_ check: OwnServerCheck) throws {
        guard Self.keep(check.secret, account: account(check.server.id)) else {
            throw OwnServerError(kind: .odd, message: "The sign-in couldn't be saved in this \(CastHere.name)'s Keychain.")
        }
        if let i = servers.firstIndex(where: { $0.id == check.server.id }) { servers[i] = check.server } else { servers.append(check.server) }
        clients[check.server.id] = nil
        changed()
    }

    func remove(_ id: String) {
        servers.removeAll { $0.id == id }
        clients[id] = nil
        MediaServerKeychain.remove(account(id))
        changed()
    }

    // MARK: The person's other devices

    /// Only for the sealed link. A sign-in the Keychain doesn't give out right now is nil.
    var shared: [OwnServerLink.Held] {
        _ = changes
        return servers.map { ($0, readSecret($0.id)) }
    }

    func adopt(_ changes: [String: LinkValue]) {
        let plan = OwnServerLink.plan(changes, held: shared)
        plan.remove.forEach(remove)
        for s in plan.save { try? save(OwnServerCheck(server: s.server, secret: s.secret, message: "")) }
    }

    private func changed() {
        changes += 1
        Storage.save(servers, to: space.file(Self.file))
        shareFiles()
        MangaStore.shared.sourcesChanged()
    }
}
