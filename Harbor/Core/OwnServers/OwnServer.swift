import Foundation

/// The kinds of server a person can run for their own comics, books and audiobooks.
enum OwnServerKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case komga, kavita, opds, audiobookshelf
    var id: String { rawValue }

    var name: String {
        switch self {
        case .komga: "Komga"
        case .kavita: "Kavita"
        case .opds: "OPDS feed"
        case .audiobookshelf: "Audiobookshelf"
        }
    }
    var about: String {
        switch self {
        case .komga: "Manga, comics and books"
        case .kavita: "Manga, comics and books"
        case .opds: "Books and comics from a feed address"
        case .audiobookshelf: "Audiobooks and podcasts"
        }
    }
    var symbol: String {
        switch self {
        case .komga, .kavita: "books.vertical"
        case .opds: "dot.radiowaves.up.forward"
        case .audiobookshelf: "headphones"
        }
    }
    var example: String {
        switch self {
        case .komga: "http://192.168.1.20:25600"
        case .kavita: "http://192.168.1.20:5000"
        case .opds: "https://example.com/opds"
        case .audiobookshelf: "http://192.168.1.20:13378"
        }
    }
    var defaultPort: Int? {
        switch self {
        case .komga: 25600
        case .kavita: 5000
        case .opds: nil
        case .audiobookshelf: 13378
        }
    }
    var hasManga: Bool { self != .audiobookshelf }
    var hasBooks: Bool { self != .audiobookshelf }
    /// What the key is called on the server; nil where only a name and password work.
    var keyName: String? { self == .opds ? nil : (self == .audiobookshelf ? "API token" : "API key") }
}

/// One server, as it is kept on disk. Everything secret is in the Keychain.
struct OwnServer: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var kind: OwnServerKind
    var name: String
    /// "http://192.168.1.20:25600", with any sub-path, without a slash at the end.
    var base: String
    /// Who is signed in; nil when a key is used or nobody has to.
    var username: String?
    var usesKey = false

    var host: String { URL(string: base)?.host ?? base }
    var mangaServer: MangaServer { MangaServer(id: id, name: name, baseUrl: base, username: username) }

    static func makeId(_ kind: OwnServerKind, _ base: String, _ who: String) -> String {
        let slug = "\(base)-\(who)".lowercased().replacingOccurrences(of: "^https?://", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return "\(kind.rawValue)-\(slug.prefix(60))"
    }

    /// A feed address can hold the reader's key, so the id only holds its front part and a short name made from the rest.
    static func makeId(_ kind: OwnServerKind, _ address: URL, user: String?, key: String?) -> String {
        let seed = kind == .opds ? address.absoluteString + (user ?? "") : (user ?? key.map { ZipArchive.stableName($0) } ?? "")
        return makeId(kind, kind == .opds ? OwnServerHTTP.origin(address) : address.absoluteString, String(ZipArchive.stableName(seed).prefix(8)))
    }
}

/// Kept as one Keychain item per server.
struct OwnServerSecret: Codable, Equatable, Sendable {
    var password: String?
    /// An API key or access token.
    var key: String?
    var refresh: String?
    /// The whole feed address: some servers put the reader's key in it.
    var feed: String?
}

struct OwnServerError: LocalizedError, Equatable {
    enum Kind: Equatable { case address, unreachable, wrongServer, signIn, forbidden, elsewhere, missing, server(Int), odd, unsupported }
    var kind: Kind
    var message: String
    var errorDescription: String? { message }

    static let address = OwnServerError(kind: .address, message: "That address isn't valid.")
    static let unreachable = OwnServerError(kind: .unreachable, message: "Can't reach the server. Check the address, that the server is on, and that this \(CastHere.name) is on the same network.")
    static let certificate = OwnServerError(kind: .unreachable, message: "The server's security certificate isn't trusted by this \(CastHere.name). Use an address with a valid certificate.")
    static let signIn = OwnServerError(kind: .signIn, message: "The server didn't accept the sign-in. Check the name and password, or the key.")
    static let forbidden = OwnServerError(kind: .forbidden, message: "This account isn't allowed to open that. Change its permissions on the server.")
    static let elsewhere = OwnServerError(kind: .elsewhere, message: "The server pointed to another address, so Pier stopped. Only your own server is contacted.")
    static let missing = OwnServerError(kind: .missing, message: "The server doesn't have that any more.")
    static let odd = OwnServerError(kind: .odd, message: "The server sent an answer Pier doesn't understand.")
    static func wrongServer(_ kind: OwnServerKind) -> OwnServerError {
        OwnServerError(kind: .wrongServer, message: kind == .opds ? "Something answered at this address, but it isn't an OPDS feed."
            : "Something answered at this address, but it isn't \(kind.name).")
    }
    static func status(_ code: Int) -> OwnServerError {
        switch code {
        case 401: signIn
        case 403: forbidden
        case 404, 410: missing
        default: OwnServerError(kind: .server(code), message: "The server had a problem (\(code)). Try again in a moment.")
        }
    }
}
