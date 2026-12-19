import CommonCrypto
import CryptoKit
import Foundation

// Choices kept the same on an iPhone and its screens. Every value is held with the moment it changed, and whatever
// happened last wins, so it doesn't matter how often or in which order devices talk. Values nobody here understands are
// kept and passed on untouched.
//
// This file is the same in Harbor for iPhone and Harbor for Apple TV; on the Mac and Google TV it is
// src/lib/tv-link/sync.ts. What is kept in sync is listed in LinkSyncTable.swift.

// MARK: - Values

enum LinkValue: Codable, Hashable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([LinkValue]), object([String: LinkValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([LinkValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: LinkValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    init?(data: Data) {
        guard let value = try? JSONDecoder().decode(LinkValue.self, from: data) else { return nil }
        self = value
    }
    /// A value made of plain Codable things.
    init?(_ value: some Encodable) {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        self.init(data: data)
    }
    func decoded<T: Decodable>(_ type: T.Type = T.self) -> T? { try? JSONDecoder().decode(T.self, from: data) }

    /// The same bytes for the same value, however its fields were ordered.
    var data: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)) ?? Data("null".utf8)
    }

    subscript(_ name: String) -> LinkValue? { if case .object(let o) = self { o[name] } else { nil } }
    var isNull: Bool { self == .null }
    var bool: Bool? { if case .bool(let v) = self { v } else { nil } }
    var number: Double? { if case .number(let v) = self, v.isFinite { v } else { nil } }
    var string: String? { if case .string(let v) = self { v } else { nil } }
    var array: [LinkValue]? { if case .array(let v) = self { v } else { nil } }
    var object: [String: LinkValue]? { if case .object(let v) = self { v } else { nil } }

    /// One line of text that is safe to show, or nil.
    func text(_ limit: Int) -> String? {
        guard let string else { return nil }
        let clean = String(String.UnicodeScalarView(string.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : $0 }))
            .trimmingCharacters(in: .whitespaces)
        return clean.isEmpty ? nil : String(clean.prefix(limit))
    }
    /// A badge's address, as long as it holds no login.
    var badge: String {
        guard let text = text(400), let parts = URLComponents(string: text), parts.scheme == "https", parts.host?.contains(".") == true,
              parts.user == nil, parts.password == nil else { return "" }
        return text
    }
    /// A poster's address without its query, if it is on a well-known public image host. Rated posters and media servers
    /// put a key in the address, so nothing else passes.
    var poster: String? { string.flatMap(Self.poster) }
    static func poster(_ address: String?) -> String? {
        guard let address, let parts = URLComponents(string: address), parts.user == nil, parts.password == nil, parts.port == nil, let host = parts.host?.lowercased(),
              ["image.tmdb.org", "images.metahub.space", "episodes.metahub.space", "live.metahub.space", "cdn.myanimelist.net", "s4.anilist.co", "media.kitsu.app",
               "media.kitsu.io", "artworks.thetvdb.com", "assets.fanart.tv", "i.ytimg.com"].contains(host) else { return nil }
        return "https://" + host + parts.percentEncodedPath
    }
}

struct LinkItem: Hashable {
    /// Unix milliseconds.
    var at: Double
    /// `.null` means taken off, or back to how it started.
    var v: LinkValue
}

/// What is remembered between two syncs.
@MainActor
final class LinkBook {
    var items: [String: LinkItem] = [:]
    /// What this app's own stores held at the last look; only a difference from this is a change.
    var marks: [String: String] = [:]
    /// Lines that have been looked at before.
    var lines: Set<String> = []
    fileprivate(set) var isChanged = false

    init() {}
    init(data: Data?, now: Double) {
        guard let data, let raw = LinkValue(data: data) else { return }
        items = LinkSync.items(raw["items"], now: now)
        marks = (raw["marks"]?.object ?? [:]).compactMapValues(\.string)
        lines = Set((raw["lines"]?.array ?? []).compactMap(\.string))
    }

    /// The book as bytes to store, once after each change.
    func takeChanges() -> Data? {
        guard isChanged else { return nil }
        isChanged = false
        return LinkValue.object(["items": LinkSync.value(items), "marks": .object(marks.mapValues(LinkValue.string)),
                                 "lines": .array(lines.sorted().map(LinkValue.string))]).data
    }
}

// MARK: - The table

/// One kind of value that is kept in sync.
@MainActor
struct LinkLine {
    typealias Values = [String: LinkValue]
    /// A whole key, or the start of a family of keys when it ends with "|".
    var key: String
    /// Nil while the store can't answer yet.
    var read: () -> Values?
    var write: (Values) -> Void
    /// Not sent until it has been changed once.
    var start = LinkValue.null
    /// The part of a value that counts as a change; all of it when absent.
    var mark: ((LinkValue) -> LinkValue)?
    /// When a value that was there before the first sync last changed, if the store knows.
    var when: ((String) -> Double?)?
    /// Offer what couldn't be placed again, such as a channel of a list that is still loading.
    var retry = false
    /// True when what a value belongs to is gone from here, so its absence says nothing.
    var away: ((String) -> Bool)?
    /// For large or secret values: `read` gives a short stamp and this the value.
    var load: ((String) -> LinkValue?)?

    /// One value under its own key. `write` gets `.null` when it went back to how it started.
    static func one(_ key: String, start: LinkValue, read: @escaping () -> LinkValue?, write: @escaping (LinkValue) -> Void) -> LinkLine {
        LinkLine(key: key, read: { read().map { [key: $0] } }, write: { if let v = $0[key] { write(v) } }, start: start)
    }
    static func toggle(_ key: String, start: Bool, read: @escaping () -> Bool, write: @escaping (Bool) -> Void) -> LinkLine {
        one(key, start: .bool(start), read: { .bool(read()) }, write: { if let on = $0.isNull ? start : $0.bool { write(on) } })
    }
}

@MainActor
final class LinkTable {
    let lines: [LinkLine]
    private var owners: [String: Int] = [:]

    init(_ lines: [LinkLine]) { self.lines = lines }

    /// The line a key belongs to: its own, else the longest family it starts with.
    func owner(_ key: String) -> Int? {
        if let known = owners[key] { return known < 0 ? nil : known }
        let found = lines.firstIndex { $0.key == key }
            ?? lines.indices.filter { lines[$0].key.hasSuffix("|") && key.hasPrefix(lines[$0].key) }.max { lines[$0].key.count < lines[$1].key.count }
        if owners.count > 10_000 { owners = [:] }
        owners[key] = found ?? -1
        return found
    }
}

// MARK: - Looking, merging, picking

@MainActor
enum LinkSync {
    static let bodyMax = 512 * 1024
    nonisolated static let maxItems = 2000
    nonisolated private static let maxKey = 300, maxValue = 64 * 1024, maxBigValue = 420 * 1024, answerMax = 400 * 1024
    private static let removalsKept = 90 * 86_400_000.0
    /// Pictures: left out of ordinary answers, and only kept where there is a line for them.
    private static let big = ["theme.art|"]
    /// Stremio already carries these between two devices that are both signed in to it.
    private static let stremioCarries = ["watch|", "watchlist|"]

    nonisolated static var now: Double { (Date().timeIntervalSince1970 * 1000).rounded() }

    static func starts(_ key: String, _ list: [String]) -> Bool { list.contains { key == $0 || ($0.hasSuffix("|") && key.hasPrefix($0)) } }
    private static func isBig(_ key: String) -> Bool { starts(key, big) }
    private static func isValid(_ key: String) -> Bool {
        !key.isEmpty && key.utf16.count <= maxKey && !key.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f }
    }
    private static func fits(_ key: String, _ value: LinkValue) -> Bool {
        switch value {
        case .null, .bool, .number: true
        case .string(let s) where s.utf8.count < maxValue / 8: true
        default: value.data.count <= (isBig(key) ? maxBigValue : maxValue)
        }
    }

    /// Items as they came over the network or from disk; a clock ahead of this one is held back.
    static func items(_ raw: LinkValue?, now: Double, max: Int = maxItems) -> [String: LinkItem] {
        var out: [String: LinkItem] = [:]
        for (key, row) in raw?.object ?? [:] {
            guard out.count < max else { break }
            guard isValid(key), let at = row["at"]?.number, at >= 0, let v = row["v"], fits(key, v) else { continue }
            out[key] = LinkItem(at: min(at.rounded(.down), now), v: v)
        }
        return out
    }
    static func value(_ items: [String: LinkItem]) -> LinkValue { .object(items.mapValues { .object(["at": .number($0.at), "v": $0.v]) }) }

    /// Long values are compared by a digest, which only this device ever sees.
    private static func mark(_ line: LinkLine, _ value: LinkValue) -> String {
        let data = (line.mark?(value) ?? value).data
        return data.count <= 40 ? String(decoding: data, as: UTF8.self) : "#" + SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// Takes what the store holds now as known, without calling it a change.
    private static func settle(_ book: LinkBook, _ table: LinkTable, _ index: Int) {
        let line = table.lines[index]
        guard let held = line.read() else { return }
        func set(_ key: String, _ mark: String?) { if book.marks[key] != mark { book.marks[key] = mark; book.isChanged = true } }
        for key in Array(book.marks.keys) where held[key] == nil && table.owner(key) == index { set(key, nil) }
        for (key, value) in held where table.owner(key) == index { set(key, mark(line, value)) }
    }

    private static func hand(_ book: LinkBook, _ table: LinkTable, _ index: Int, _ changes: [String: LinkValue]) {
        guard !changes.isEmpty else { return }
        table.lines[index].write(changes)
        settle(book, table, index)
    }

    /// Notes what was changed in this app since the last look.
    static func look(_ book: LinkBook, _ table: LinkTable, now: Double) {
        for (index, line) in table.lines.enumerated() {
            guard let held = line.read() else { continue }
            let first = book.lines.insert(line.key).inserted
            if first { book.isChanged = true }
            for key in Array(book.marks.keys) where held[key] == nil && table.owner(key) == index {
                book.marks[key] = nil
                book.isChanged = true
                if line.away?(key) == true { continue }
                book.items[key] = LinkItem(at: max(now, (book.items[key]?.at ?? 0) + 1), v: .null)
            }
            for (key, value) in held {
                guard isValid(key), table.owner(key) == index, fits(key, value) else { continue }
                let mark = mark(line, value), known = book.marks[key], item = book.items[key]
                if known == mark { continue }
                if known == nil, item == nil, value == line.start { continue }
                // Passed on until now by a version that had no place for it.
                if first, item != nil { continue }
                book.marks[key] = mark
                // What was there before the first sync is older than anything anyone changed since.
                let at = first ? max(1, min(now, line.when?(key) ?? 1)) : max(now, (item?.at ?? 0) + 1)
                book.items[key] = LinkItem(at: at, v: value)
                book.isChanged = true
            }
            // Secret and large values aren't in the book, so there is nothing to offer again.
            guard first || line.retry, line.load == nil else { continue }
            var waiting: [String: LinkValue] = [:]
            for (key, item) in book.items where book.marks[key] == nil && table.owner(key) == index {
                if !item.v.isNull || (first && held[key] != nil) { waiting[key] = item.v }
            }
            hand(book, table, index, waiting)
        }
    }

    private static func trim(_ book: LinkBook, _ table: LinkTable, now: Double) {
        for (key, item) in book.items where item.v.isNull && now - item.at > removalsKept { book.items[key] = nil }
        let over = book.items.count - maxItems
        guard over > 0 else { return }
        func weight(_ key: String, _ item: LinkItem) -> Int { item.v.isNull ? 0 : book.marks[key] != nil ? 2 : 1 }
        for (key, _) in book.items.sorted(by: { (weight($0.key, $0.value), $0.value.at) < (weight($1.key, $1.value), $1.value.at) }).prefix(over) {
            book.items[key] = nil
        }
    }

    /// Takes in what is newer than what is held, and hands it to the stores.
    static func merge(_ book: LinkBook, _ table: LinkTable, _ incoming: [String: LinkItem], now: Double) {
        var taken: [Int: [String: LinkValue]] = [:]
        for (key, item) in incoming {
            if let held = book.items[key], held.at >= item.at { continue }
            let index = table.owner(key), line = index.map { table.lines[$0] }
            if isBig(key), line == nil { continue }
            book.items[key] = LinkItem(at: item.at, v: line?.load != nil && !item.v.isNull ? .string("") : item.v)
            book.isChanged = true
            guard let index, let line else { continue }
            // The store already holds this; writing it again would only wake up whoever listens.
            if line.load == nil, !item.v.isNull, book.marks[key] == mark(line, item.v) { continue }
            taken[index, default: [:]][key] = item.v
        }
        for index in taken.keys.sorted() { hand(book, table, index, taken[index]!) }
        trim(book, table, now: now)
    }

    /// Everything newer here than what the other side has, as far as it fits. Small values go first.
    static func pick(_ book: LinkBook, _ table: LinkTable, theirs: [String: Double], allowed: (String) -> Bool) -> (items: [String: LinkItem], more: Bool) {
        var out: [String: LinkItem] = [:], size = 0
        let keys = book.items.filter { allowed($0.key) && $0.value.at > (theirs[$0.key] ?? 0) }.keys
            .sorted { (isBig($0) ? 1 : 0, $0) < (isBig($1) ? 1 : 0, $1) }
        for key in keys {
            guard let item = book.items[key], let value = loaded(table, key, item) else { continue }
            let length = key.utf8.count + value.data.count + 40
            if size > 0, size + length > answerMax { return (out, true) }
            out[key] = LinkItem(at: item.at, v: value)
            size += length
        }
        return (out, false)
    }

    private static func loaded(_ table: LinkTable, _ key: String, _ item: LinkItem) -> LinkValue? {
        guard !item.v.isNull, let index = table.owner(key), let load = table.lines[index].load else { return item.v }
        return load(key)
    }

    // MARK: The screen's side

    struct Host {
        var book: LinkBook
        var table: LinkTable
        /// Signed in to Stremio here, which then carries progress and the watchlist itself.
        var stremio = false
        /// Keys and channel lists: what is unknown is dropped, and the first exchange replaces nothing.
        var secret = false
        /// The first sealed exchange with this phone.
        var first = false
        /// False when nothing may be given out, only taken in.
        var gives = true
    }

    /// Answers one request of a paired phone.
    static func answer(_ host: Host, _ body: LinkValue, now: Double = LinkSync.now) -> (status: Int, body: LinkValue) {
        func refuse(_ error: String) -> (Int, LinkValue) { (400, .object(["error": .string(error)])) }
        guard body["v"]?.number == 1, let raw = body["items"]?.object else { return refuse("invalid") }
        guard raw.count <= maxItems else { return refuse("too-many") }
        let only = body["only"]?.array.map { Array($0.compactMap(\.string).prefix(50)) }
        let carried = host.stremio && body["stremio"]?.bool == true
        func allowed(_ key: String) -> Bool { (only.map { starts(key, $0) } ?? true) && !(carried && starts(key, stremioCarries)) }

        let seen = host.book.lines
        look(host.book, host.table, now: now)
        let sent = items(body["items"], now: now)
        var theirs = sent.mapValues(\.at), want: [String] = []
        for (key, at) in body["have"]?.object ?? [:] where want.count < maxItems {
            guard let at = at.number, isValid(key), sent[key] == nil else { continue }
            theirs[key] = min(at, now)
            if theirs[key]! > (host.book.items[key]?.at ?? 0), allowed(key), !isBig(key) || host.table.owner(key) != nil { want.append(key) }
        }
        var incoming = sent.filter { allowed($0.key) }
        if host.secret {
            for (key, item) in incoming {
                guard let index = host.table.owner(key) else { incoming[key] = nil; continue }
                // Both sides had their own before they met. Each keeps it until someone changes one.
                if host.first || !seen.contains(host.table.lines[index].key), host.book.marks[key] != nil {
                    if let own = host.book.items[key], own.at < item.at { host.book.items[key]?.at = item.at; host.book.isChanged = true }
                    incoming[key] = nil
                }
            }
        }
        merge(host.book, host.table, incoming, now: now)
        let given = host.gives ? pick(host.book, host.table, theirs: theirs, allowed: allowed) : ([:], false)
        var reply: [String: LinkValue] = ["v": .number(1), "items": value(given.0), "more": .bool(given.1), "want": .array(want.map(LinkValue.string)),
                                          "stremio": .bool(host.stremio)]
        if !host.gives { reply["closed"] = .bool(true) }
        return (200, .object(reply))
    }

    // MARK: The phone's side

    /// Exchanges everything with one screen. `send` does one request; whatever it throws ends the exchange.
    /// Says whether the screen kept its own things to itself.
    @discardableResult
    static func exchange(_ book: LinkBook, _ table: LinkTable, stremio: Bool = false, only: [String]? = nil, secret: Bool = false, now: () -> Double = { LinkSync.now },
                         send: (LinkValue) async throws -> LinkValue) async throws -> Bool {
        func allowed(_ key: String) -> Bool { only.map { starts(key, $0) } ?? true }
        var wanted: Set<String>?, closed = false
        for _ in 0..<14 {
            look(book, table, now: now())
            var items: [String: LinkItem] = [:], have: [String: LinkValue] = [:], size = 0
            let mine = book.items.filter { allowed($0.key) }
            for key in mine.keys.sorted(by: { (isBig($0) ? 1 : 0, $0) < (isBig($1) ? 1 : 0, $1) }) {
                guard let item = mine[key] else { continue }
                // Everything small goes along the first time; after that only what the screen asks for.
                if wanted.map({ $0.contains(key) }) ?? !isBig(key), let value = loaded(table, key, item) {
                    let length = key.utf8.count + value.data.count + 40
                    if size == 0 || size + length <= answerMax {
                        items[key] = LinkItem(at: item.at, v: value)
                        size += length
                        continue
                    }
                }
                have[key] = .number(item.at)
            }
            var body: [String: LinkValue] = ["v": .number(1), "items": value(items), "have": .object(have), "stremio": .bool(stremio)]
            if let only { body["only"] = .array(only.map(LinkValue.string)) }
            let reply = try await send(.object(body))
            // Someone else may be using this device by now.
            try Task.checkCancellation()
            guard reply["v"]?.number == 1, reply["items"]?.object != nil else { throw LinkSyncError.unreadable }
            // Nothing outside what was asked for, and nothing the phone changed while it waited.
            let moment = now()
            look(book, table, now: moment)
            merge(book, table, Self.items(reply["items"], now: moment)
                .filter { allowed($0.key) && (!secret || table.owner($0.key) != nil) }, now: moment)
            closed = reply["closed"]?.bool == true
            let asked = Set((reply["want"]?.array ?? []).compactMap(\.string)).intersection(have.keys)
            let more = reply["more"]?.bool == true
            // A value that can't be read here any more would be asked for for ever.
            if !more, asked.isEmpty || asked == wanted { break }
            wanted = asked
        }
        return closed
    }
}

enum LinkSyncError: LocalizedError {
    /// The screen's own reason, in words.
    case refused(String, String?)
    case unreadable

    var errorDescription: String? {
        switch self {
        case .refused(_, let message): message ?? "It couldn't be kept in sync."
        case .unreadable: "It sent something this version of Pier can't read."
        }
    }
}

// MARK: - The same channel list on two devices

enum LinkPlaylist {
    /// The address without any login but the user name.
    static func identity(address: String, user: String? = nil) -> String? {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let parts = URLComponents(string: text.contains("://") ? text : "http://" + text),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https", let host = parts.host?.lowercased(), !host.isEmpty else { return nil }
        let port = parts.port.flatMap { $0 == (scheme == "http" ? 80 : 443) ? nil : ":\($0)" } ?? ""
        let named = (parts.percentEncodedQueryItems ?? []).first { $0.name == "username" }?.value?
            .replacingOccurrences(of: "+", with: " ").removingPercentEncoding
        let path = parts.percentEncodedPath
        let who = [user, named, path].compactMap { $0 }.first { !$0.isEmpty } ?? "/"
        return host + port + "\n" + who
    }

    /// Slow on purpose: some addresses carry a login in their path, which a plain digest would let anyone who sees the
    /// key guess at.
    static func key(_ identity: String) -> String {
        var out = [UInt8](repeating: 0, count: 12)
        let password = Array(identity.utf8).map { CChar(bitPattern: $0) }, salt = Array("harbor-playlist-1".utf8)
        CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password, password.count, salt, salt.count,
                             CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 100_000, &out, out.count)
        return out.map { String(format: "%02x", $0) }.joined()
    }
}

/// Keys of the channel lists here, worked out off the main thread and kept.
@MainActor
final class LinkPlaylistKeys {
    private var known: [String: String] = [:]
    private var working: Set<String> = []
    private let ready: () -> Void

    /// `ready` is called when keys that were asked for have been worked out.
    init(ready: @escaping () -> Void) { self.ready = ready }

    /// Keys by list id, or nil until all of them are known.
    func keys(_ lists: [(id: String, identity: String?)]) -> [String: String]? {
        let missing = Set(lists.compactMap(\.identity)).subtracting(known.keys)
        guard missing.isEmpty else {
            let new = missing.subtracting(working)
            if !new.isEmpty {
                working.formUnion(new)
                Task {
                    let made = await Task.detached(priority: .utility) { Dictionary(uniqueKeysWithValues: new.map { ($0, LinkPlaylist.key($0)) }) }.value
                    known.merge(made) { $1 }
                    working.subtract(new)
                    ready()
                }
            }
            return nil
        }
        return Dictionary(uniqueKeysWithValues: lists.compactMap { list in list.identity.flatMap { known[$0] }.map { (list.id, $0) } })
    }

    /// The same, waiting for them.
    func prepare(_ lists: [(id: String, identity: String?)]) async {
        let missing = Set(lists.compactMap(\.identity)).subtracting(known.keys)
        guard !missing.isEmpty else { return }
        let made = await Task.detached(priority: .userInitiated) { Dictionary(uniqueKeysWithValues: missing.map { ($0, LinkPlaylist.key($0)) }) }.value
        known.merge(made) { $1 }
    }
}

// MARK: - Sealed exchange

/// Channel lists and keys between a paired iPhone and its screen. The link itself is plain http on the home network,
/// where the token can be overheard, so the token alone must not open anything: both sides also prove the key they showed
/// each other while pairing. One-time keys on top make every exchange its own, so a recorded one can't be repeated.
struct LinkVaultBox {
    typealias Private = P256.KeyAgreement.PrivateKey
    typealias Public = P256.KeyAgreement.PublicKey
    enum Way: String { case request, answer }
    private static let info = "harbor-vault-1"

    private let key: SymmetricKey
    private let about: String

    /// Both sides arrive at the same box; `phoneOnce` and `screenOnce` are sealed along, so neither can be swapped.
    init?(once: Private, own: Private, theirOnce: Public, their: Public, token: String, phoneOnce: String, screenOnce: String) {
        guard let a = try? once.sharedSecretFromKeyAgreement(with: theirOnce), let b = try? own.sharedSecretFromKeyAgreement(with: their) else { return nil }
        let secret = a.withUnsafeBytes { Data($0) } + b.withUnsafeBytes { Data($0) }
        key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: Data(token.utf8), info: Data(Self.info.utf8), outputByteCount: 32)
        about = "|\(phoneOnce)|\(screenOnce)"
    }

    /// An uncompressed P-256 point, checked to be on the curve.
    static func publicKey(_ text: String?) -> Public? {
        guard let text, text.count < 200, let data = Data(base64Encoded: text), data.count == 65 else { return nil }
        return try? Public(x963Representation: data)
    }
    static func text(_ key: Private) -> String { key.publicKey.x963Representation.base64EncodedString() }

    private func data(_ way: Way) -> Data { Data("\(Self.info)|\(way.rawValue)\(about)".utf8) }

    func seal(_ way: Way, _ text: Data) -> [String: LinkValue] {
        guard let sealed = try? AES.GCM.seal(text, using: key, authenticating: data(way)) else { return [:] }
        return ["nonce": .string(Data(sealed.nonce).base64EncodedString()), "box": .string((sealed.ciphertext + sealed.tag).base64EncodedString())]
    }

    func open(_ way: Way, _ body: LinkValue) -> Data? {
        guard let nonce = body["nonce"]?.string.flatMap({ Data(base64Encoded: $0) }), nonce.count == 12, let text = body["box"]?.string, text.utf8.count <= 700_000,
              let box = Data(base64Encoded: text), box.count >= 16, let given = try? AES.GCM.Nonce(data: nonce),
              let sealed = try? AES.GCM.SealedBox(nonce: given, ciphertext: box.dropLast(16), tag: box.suffix(16)) else { return nil }
        return try? AES.GCM.open(sealed, using: key, authenticating: data(way))
    }
}

/// The screen's half: a one-time key for each phone that asks, good for one request.
@MainActor
final class LinkVaultDesk {
    private var offers: [String: (key: LinkVaultBox.Private, until: Date)] = [:]
    private let own: () -> LinkVaultBox.Private
    private let now: () -> Date

    init(own: @escaping () -> LinkVaultBox.Private, now: @escaping () -> Date = Date.init) { self.own = own; self.now = now }

    func offer(_ device: String) -> String {
        let key = LinkVaultBox.Private()
        offers[device] = (key, now().addingTimeInterval(120))
        return LinkVaultBox.text(key)
    }

    /// Opens what the phone sent, and gives back what to seal the answer with.
    func take(_ device: String, phoneKey: String?, token: String, body: LinkValue) -> (text: LinkValue, box: LinkVaultBox)? {
        // Used up by the first try, whether or not it opens.
        guard let offer = offers.removeValue(forKey: device), offer.until > now(), let pub = body["pub"]?.string,
              let theirOnce = LinkVaultBox.publicKey(pub), let their = LinkVaultBox.publicKey(phoneKey),
              let box = LinkVaultBox(once: offer.key, own: own(), theirOnce: theirOnce, their: their, token: token, phoneOnce: pub,
                                     screenOnce: LinkVaultBox.text(offer.key)),
              let text = box.open(.request, body).flatMap(LinkValue.init(data:)) else { return nil }
        return (text, box)
    }
}

// MARK: - Storing

extension Data {
    /// Smaller, for stores with little room. `unpacked` gives it back.
    var packed: Data { (try? (self as NSData).compressed(using: .zlib) as Data) ?? self }
    var unpacked: Data? { try? (self as NSData).decompressed(using: .zlib) as Data }
}
