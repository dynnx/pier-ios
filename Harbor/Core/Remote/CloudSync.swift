import CommonCrypto
import CryptoKit
import Foundation
import Observation
import Security
import UIKit

// The person's own Harbor account: GitHub. Settings, themes and profiles are kept in a secret gist of theirs, as one more
// device of the link in LinkSync.swift: the same values with the moment they changed, the same merge, the same book for each
// profile. Keys, passwords, PINs, sign-ins, addons and channel lists only go there sealed, in a box the person's sync
// passphrase opens (`CloudSeal`); without it a device gets everything else.
//
// This file is the same in Harbor for iPhone and Harbor for Apple TV. What differs between them is in CloudHome.swift.

// MARK: - The person

struct CloudAccount: Codable, Equatable, Sendable {
    var login: String
    var name: String?
    var picture: String?

    /// Only from GitHub's own picture hosts.
    var pictureURL: URL? {
        guard let url = picture.flatMap(URL.init(string:)), url.scheme == "https", url.host?.hasSuffix(".githubusercontent.com") == true else { return nil }
        return url
    }
}

/// What to type at GitHub while signing in.
struct CloudCode: Equatable, Sendable {
    var device: String
    var user: String
    var address: URL
    var interval: Double
    var expires: Date
}

enum CloudError: LocalizedError, Equatable {
    case offline, signedOut, unreadable, gone, denied, expired
    case wait(Date)
    case refused(Int)

    var errorDescription: String? {
        switch self {
        case .offline: "GitHub can't be reached right now."
        case .signedOut: "GitHub has signed this device out. Sign in again; everything here stays as it is."
        case .unreadable: "The sync file on GitHub can't be read. Nothing was changed there."
        case .gone: "The sync file on GitHub is gone."
        case .denied: "GitHub didn't get your permission. Try again."
        case .expired: "That code has run out. Try again."
        case .wait(let until): "GitHub asks Pier to wait until \(until.formatted(date: .omitted, time: .shortened))."
        case .refused(let status): "GitHub answered with an error (\(status)). Pier tries again later."
        }
    }
}

// MARK: - Talking to GitHub

struct CloudGitHub: Sendable {
    /// The app registered at GitHub. Public by design; to use another one, change it here.
    static let clientID = "Ov23liXl4XM0sgAVHMhk"
    static let signInPage = URL(string: "https://github.com/login/device")!

    private static let pageMax = 32 * 1024 * 1024, fileMax = 16 * 1024 * 1024, smallMax = 64 * 1024

    var web = "https://github.com", api = "https://api.github.com", files = "https://gist.githubusercontent.com/"
    var isPretend = false

    #if DEBUG
    /// `-debugGitHub http://127.0.0.1:8787` talks to a pretend GitHub on this Mac instead of the real one.
    static let standard: CloudGitHub = UserDefaults.standard.string(forKey: "debugGitHub").flatMap(CloudGitHub.init(pretend:)) ?? CloudGitHub()

    init?(pretend base: String) {
        guard let url = URL(string: base), url.scheme == "http", ["127.0.0.1", "localhost"].contains(url.host) else { return nil }
        let root = "http://\(url.host!):\(url.port ?? 80)"
        (web, api, files, isPretend) = (root, root, root + "/raw/", true)
    }
    #else
    static let standard = CloudGitHub()
    #endif

    init() {}

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    /// The token is for one host; nothing is followed to another.
    private final class StaysHere: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    private func send(_ address: String, method: String = "GET", body: Data? = nil, form: Bool = false, token: String? = nil, limit: Int) async throws -> (status: Int, data: Data) {
        guard let url = URL(string: address) else { throw CloudError.unreadable }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("Harbor", forHTTPHeaderField: "User-Agent")
        request.setValue(address.hasPrefix(api + "/") && !form ? "application/vnd.github+json" : "application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue(form ? "application/x-www-form-urlencoded" : "application/json", forHTTPHeaderField: "Content-Type") }
        if let token, address.hasPrefix(api + "/") {
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        }
        do {
            let (bytes, response) = try await Self.session.bytes(for: request, delegate: StaysHere())
            guard let http = response as? HTTPURLResponse else { throw CloudError.offline }
            if http.statusCode == 401, token != nil { throw CloudError.signedOut }
            if http.statusCode == 403 || http.statusCode == 429, let until = Self.waiting(http) { throw CloudError.wait(until) }
            guard http.expectedContentLength <= Int64(limit) else { throw CloudError.unreadable }
            var data = Data()
            data.reserveCapacity(max(0, Int(http.expectedContentLength)))
            for try await byte in bytes {
                data.append(byte)
                if data.count > limit { throw CloudError.unreadable }
            }
            return (http.statusCode, data)
        } catch let error as CloudError {
            throw error
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw CloudError.offline
        }
    }

    private static func waiting(_ http: HTTPURLResponse) -> Date? {
        func number(_ name: String) -> Double? { http.value(forHTTPHeaderField: name).flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil } }
        let until = number("retry-after").map { Date().addingTimeInterval($0) } ?? number("x-ratelimit-reset").map { Date(timeIntervalSince1970: $0) }
        // A clock that is wrong must not stop this for days.
        return until.map { min(max($0, Date().addingTimeInterval(5)), Date().addingTimeInterval(2 * 3600)) }
    }

    private static func json(_ answer: (status: Int, data: Data)) throws -> [String: Any] {
        guard (200..<300).contains(answer.status) else { throw answer.status == 404 ? CloudError.gone : CloudError.refused(answer.status) }
        guard let json = try? JSONSerialization.jsonObject(with: answer.data) as? [String: Any] else { throw CloudError.refused(answer.status) }
        return json
    }
    private static func form(_ fields: KeyValuePairs<String, String>) -> Data {
        var parts = URLComponents()
        parts.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
        return Data((parts.percentEncodedQuery ?? "").utf8)
    }

    // MARK: Signing in

    func startSignIn() async throws -> CloudCode {
        let json = try Self.json(await send(web + "/login/device/code", method: "POST", body: Self.form(["client_id": Self.clientID, "scope": "gist"]), form: true, limit: Self.smallMax))
        guard let device = json["device_code"] as? String, let user = json["user_code"] as? String, !device.isEmpty, (4...20).contains(user.count) else { throw CloudError.refused(200) }
        let address = (json["verification_uri"] as? String).flatMap { $0.hasPrefix("https://github.com/") ? URL(string: $0) : nil }
        let interval = (json["interval"] as? NSNumber)?.doubleValue ?? 5, expires = (json["expires_in"] as? NSNumber)?.doubleValue ?? 900
        return CloudCode(device: device, user: user, address: address ?? Self.signInPage, interval: min(max(interval, 1), 60),
                         expires: Date().addingTimeInterval(min(max(expires, 30), 3600)))
    }

    enum Answer: Equatable { case token(String), notYet, slower }

    func askForToken(_ code: CloudCode) async throws -> Answer {
        let json = try Self.json(await send(web + "/login/oauth/access_token", method: "POST", body: Self.form([
            "client_id": Self.clientID, "device_code": code.device, "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
        ]), form: true, limit: Self.smallMax))
        if let token = json["access_token"] as? String, !token.isEmpty { return .token(token) }
        switch json["error"] as? String {
        case "authorization_pending": return .notYet
        case "slow_down": return .slower
        case "expired_token", "incorrect_device_code": throw CloudError.expired
        case "access_denied": throw CloudError.denied
        default: throw CloudError.refused(200)
        }
    }

    func account(_ token: String) async throws -> CloudAccount {
        let json = try Self.json(await send(api + "/user", token: token, limit: 256 * 1024))
        guard let login = json["login"] as? String, !login.isEmpty else { throw CloudError.refused(200) }
        return CloudAccount(login: String(login.prefix(60)), name: (json["name"] as? String).map { String($0.prefix(80)) }, picture: json["avatar_url"] as? String)
    }

    // MARK: The gist

    /// The gist's files as GitHub lists them. Long ones are cut off there and have to be fetched on their own.
    struct Gist: Sendable {
        struct File: Sendable { var text: String?; var raw: String? }
        var id: String
        var files: [String: File]
        /// GitHub didn't list every file.
        var isPartial = false
    }

    private static func isID(_ id: String) -> Bool { (1...64).contains(id.utf8.count) && id.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) || (65...90).contains($0) } }

    /// The newest gist that holds Harbor's file.
    func find(_ token: String) async throws -> String? {
        var best: (made: String, id: String)?
        for page in 1...30 {
            let answer = try await send(api + "/gists?per_page=100&page=\(page)", token: token, limit: Self.pageMax)
            guard answer.status == 200, let list = try? JSONSerialization.jsonObject(with: answer.data) as? [[String: Any]] else { throw CloudError.refused(answer.status) }
            for gist in list {
                guard let id = gist["id"] as? String, Self.isID(id), (gist["files"] as? [String: Any])?[CloudFile.rosterName] != nil else { continue }
                let made = gist["created_at"] as? String ?? ""
                if best == nil || (made, id) > best! { best = (made, id) }
            }
            if list.count < 100 { break }
        }
        return best?.id
    }

    func read(_ id: String, _ token: String) async throws -> Gist { try Self.gist(Self.json(await send(api + "/gists/" + id, token: token, limit: Self.pageMax))) }

    private static func gist(_ json: [String: Any]) throws -> Gist {
        guard let id = json["id"] as? String, isID(id) else { throw CloudError.unreadable }
        let files = (json["files"] as? [String: Any] ?? [:]).compactMapValues { row -> Gist.File? in
            guard let row = row as? [String: Any] else { return nil }
            return Gist.File(text: row["truncated"] as? Bool == true ? nil : row["content"] as? String, raw: row["raw_url"] as? String)
        }
        return Gist(id: id, files: files, isPartial: json["truncated"] as? Bool == true)
    }

    /// One of the files, read whole. One that isn't there yet is empty; one that can't be understood stops everything.
    func file(_ name: String, in gist: Gist?) async throws -> CloudFile {
        guard let text = try await text(name, in: gist) else { return CloudFile() }
        return try CloudFile(Data(text.utf8))
    }

    /// A file as it is, nil when it isn't there.
    func text(_ name: String, in gist: Gist?) async throws -> String? {
        guard let held = gist?.files[name] else {
            if gist?.isPartial == true { throw CloudError.unreadable }
            return nil
        }
        if let text = held.text { return text }
        // Its address already lets whoever has it read the file, so the token stays here.
        guard let raw = held.raw, raw.hasPrefix(files) else { throw CloudError.unreadable }
        let answer = try await send(raw, limit: Self.fileMax)
        guard answer.status == 200 else { throw CloudError.refused(answer.status) }
        return String(decoding: answer.data, as: UTF8.self)
    }

    private static func body(_ files: [String: String], more: [String: LinkValue] = [:]) -> Data {
        LinkValue.object(more.merging(["files": .object(files.mapValues { .object(["content": .string($0)]) })]) { $1 }).data
    }
    /// The id of the new gist.
    func create(_ files: [String: String], _ token: String) async throws -> String {
        let body = Self.body(files, more: ["description": .string("Harbor sync"), "public": .bool(false)])
        return try Self.gist(Self.json(await send(api + "/gists", method: "POST", body: body, token: token, limit: Self.pageMax))).id
    }
    func write(_ id: String, _ files: [String: String], _ token: String) async throws {
        _ = try Self.json(await send(api + "/gists/" + id, method: "PATCH", body: Self.body(files), token: token, limit: Self.pageMax))
    }
}

// MARK: - A file

/// One file of the gist. Whatever is in it that this version doesn't know is kept as it is.
struct CloudFile: Equatable, Sendable {
    static let rosterName = "harbor-sync.json"
    static func profileName(_ id: String) -> String { "profile.\(id).json" }
    static func artName(_ id: String) -> String { "art.\(id).json" }

    private static let removalsKept = 90 * 86_400_000.0

    private var head: [String: LinkValue] = ["format": .string("harbor-sync"), "v": .number(1)]
    private(set) var items: [String: LinkValue] = [:]
    /// What is inside a sealed file: only there may keys be.
    private(set) var isSealed = false

    init(sealed: Bool = false) { isSealed = sealed }
    init(_ data: Data, sealed: Bool = false) throws {
        isSealed = sealed
        guard var object = LinkValue(data: data)?.object, object["format"]?.string == "harbor-sync",
              let version = object["v"]?.number, version <= 1, let items = object["items"]?.object else { throw CloudError.unreadable }
        object["items"] = nil
        head = object
        self.items = items
    }

    var text: String { String(decoding: LinkValue.object(head.merging(["items": .object(items)]) { $1 }).data, as: UTF8.self) }

    /// Nothing that belongs to the sealed part of the link, whatever happens elsewhere.
    static func mayLeave(_ key: String) -> Bool { !key.hasPrefix("key|") && !key.hasPrefix("live.list|") && key != "together" }
    private func holds(_ key: String) -> Bool { isSealed || Self.mayLeave(key) }

    private static func at(_ row: LinkValue) -> Double { row["at"]?.number ?? 0 }
    /// When each value last changed, also of those that can't be used here.
    var times: [String: Double] { items.mapValues(Self.at) }

    /// What can be merged here; the newest when there is more than a device keeps.
    @MainActor func readable(now: Double, max: Int = LinkSync.maxItems) -> [String: LinkItem] {
        var rows = items.filter { holds($0.key) }
        if rows.count > max {
            rows = Dictionary(uniqueKeysWithValues: rows.sorted { (Self.weight($0), $0.key) > (Self.weight($1), $1.key) }.prefix(max).map { ($0.key, $0.value) })
        }
        return LinkSync.items(.object(rows), now: now, max: max)
    }

    /// What is given up first when there are too many: old removals, then what was watched, read or followed longest ago.
    private static func weight(_ row: (key: String, value: LinkValue)) -> Double {
        row.value["v"]?.isNull == true ? 0 : ["watch|", "f|", "r|"].contains { row.key.hasPrefix($0) } ? max(1, at(row.value)) : 1e15
    }

    @MainActor mutating func take(_ new: [String: LinkItem], now: Double, max: Int = LinkSync.maxItems) {
        for (key, item) in new where holds(key) && item.at > (items[key].map(Self.at) ?? 0) {
            items[key] = .object(["at": .number(item.at), "v": item.v])
        }
        for (key, row) in items where row["v"]?.isNull == true && now - Self.at(row) > Self.removalsKept { items[key] = nil }
        let over = items.count - max
        if over > 0 {
            for (key, _) in items.sorted(by: { (Self.weight($0), $0.key) < (Self.weight($1), $1.key) }).prefix(over) { items[key] = nil }
        }
    }
}

// MARK: - The sealed files

/// Keys, sign-ins, PINs, addons and channel lists go to GitHub only inside a box the person's sync passphrase opens. The gist
/// is secret, not private: whoever has its address can read it, so nothing in these files may be readable without the
/// passphrase. The same in every Harbor (src/lib/cloud/seal.ts in the desktop app):
/// - the key: PBKDF2-HMAC-SHA256 of the passphrase (trimmed, NFC), `rounds` times, with a random salt, 32 bytes;
/// - a file: `{"format":"harbor-sealed","v":1,"kdf":"pbkdf2-sha256","rounds":…,"salt":…,"nonce":…,"box":…}`, base64,
///   `box` the AES-256-GCM ciphertext with its 16-byte tag after it, and `harbor-sealed|1|<file name>` as additional data,
///   so that one box can't pass for another; inside is an ordinary sync file;
/// - `sealed-key.json` holds the salt everyone uses, and a box of `harbor-sealed-check` that tells a right passphrase from a
///   wrong one. A device whose key doesn't open it any more (the passphrase was changed elsewhere) forgets its key.
/// Only the key is kept on a device, in the Keychain, never the passphrase.
struct CloudSeal: @unchecked Sendable {
    static let checkName = "sealed-key.json"
    static func fileName(_ id: String) -> String { "sealed.\(id).json" }
    static let standardRounds = 600_000
    static let shortest = 8
    private static let check = Data("harbor-sealed-check".utf8)

    let salt: Data
    let rounds: Int
    let key: SymmetricKey

    struct Envelope { var salt: Data; var rounds: Int; var nonce: Data; var box: Data }

    static func envelope(_ text: String) -> Envelope? {
        guard let v = LinkValue(data: Data(text.utf8)), v["format"]?.string == "harbor-sealed", v["v"]?.number == 1, v["kdf"]?.string == "pbkdf2-sha256",
              let rounds = v["rounds"]?.number, (100_000...10_000_000).contains(rounds), rounds == rounds.rounded(),
              let salt = v["salt"]?.string.flatMap({ Data(base64Encoded: $0) }), (16...64).contains(salt.count),
              let nonce = v["nonce"]?.string.flatMap({ Data(base64Encoded: $0) }), nonce.count == 12,
              let box = v["box"]?.string.flatMap({ Data(base64Encoded: $0) }), box.count >= 16 else { return nil }
        return Envelope(salt: salt, rounds: Int(rounds), nonce: nonce, box: box)
    }

    static func normalized(_ passphrase: String) -> String { passphrase.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping }

    /// Slow on purpose: never on the main thread.
    init?(passphrase: String, salt: Data, rounds: Int) {
        let words = Data(Self.normalized(passphrase).utf8)
        guard !words.isEmpty else { return nil }
        var out = [UInt8](repeating: 0, count: 32)
        let status = words.withUnsafeBytes { p in
            salt.withUnsafeBytes { s in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), p.baseAddress!.assumingMemoryBound(to: CChar.self), words.count,
                                     s.baseAddress!.assumingMemoryBound(to: UInt8.self), salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                                     UInt32(rounds), &out, out.count)
            }
        }
        guard status == kCCSuccess else { return nil }
        (self.salt, self.rounds, key) = (salt, rounds, SymmetricKey(data: out))
    }

    static func newSalt() -> Data {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes)
    }

    private static func about(_ name: String) -> Data { Data("harbor-sealed|1|\(name)".utf8) }

    func seal(_ plain: Data, name: String) -> String? {
        guard let box = try? AES.GCM.seal(plain, using: key, authenticating: Self.about(name)) else { return nil }
        return String(decoding: LinkValue.object([
            "format": .string("harbor-sealed"), "v": .number(1), "kdf": .string("pbkdf2-sha256"), "rounds": .number(Double(rounds)),
            "salt": .string(salt.base64EncodedString()), "nonce": .string(Data(box.nonce).base64EncodedString()),
            "box": .string((box.ciphertext + box.tag).base64EncodedString()),
        ]).data, as: UTF8.self) + "\n"
    }
    func open(_ text: String, name: String) -> Data? {
        guard let e = Self.envelope(text), e.salt == salt, e.rounds == rounds, let nonce = try? AES.GCM.Nonce(data: e.nonce),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: e.box.dropLast(16), tag: e.box.suffix(16)) else { return nil }
        return try? AES.GCM.open(box, using: key, authenticating: Self.about(name))
    }
    var checkText: String? { seal(Self.check, name: Self.checkName) }
    func opensCheck(_ text: String) -> Bool { open(text, name: Self.checkName) == Self.check }

    /// What this device keeps.
    var kept: Data {
        LinkValue.object(["salt": .string(salt.base64EncodedString()), "rounds": .number(Double(rounds)),
                          "key": .string(key.withUnsafeBytes { Data($0) }.base64EncodedString())]).data
    }
    init?(kept: Data) {
        guard let v = LinkValue(data: kept), let salt = v["salt"]?.string.flatMap({ Data(base64Encoded: $0) }), let rounds = v["rounds"]?.number,
              let key = v["key"]?.string.flatMap({ Data(base64Encoded: $0) }), key.count == 32 else { return nil }
        (self.salt, self.rounds, self.key) = (salt, Int(rounds), SymmetricKey(data: key))
    }
}

// MARK: - What an app gives

/// A profile as both apps know it.
struct CloudProfile: Equatable {
    /// Only known on this device.
    var id: String
    var name: String
    /// Index into the eight colours both apps offer.
    var color: Int
    /// An SF Symbol name or an emoji.
    var avatar: String
    /// A kid's age, nil for a grown-up.
    var age: Int?

    static let plainAvatar = "person.fill"
    static let colors = ["#f08033", "#5c9ef5", "#7ac775", "#bd94fa", "#f26b85", "#f5cc5c", "#59cccc", "#b8b8c2"]

    /// The nearest of the eight.
    static func color(_ hex: String?) -> Int? {
        func parts(_ hex: String) -> [Int]? {
            guard hex.hasPrefix("#"), hex.count == 7, let n = Int(hex.dropFirst(), radix: 16) else { return nil }
            return [n >> 16, n >> 8 & 255, n & 255]
        }
        guard let wanted = hex.flatMap(parts) else { return nil }
        func distance(_ i: Int) -> Int { zip(parts(colors[i])!, wanted).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) } }
        return colors.indices.min { distance($0) < distance($1) }
    }

    /// What this app shows for the avatar of another one: its own default when it has no such symbol, or it is a picture.
    @MainActor
    static func avatar(_ shared: String?) -> String {
        guard let shared, !shared.isEmpty else { return plainAvatar }
        if shared.hasPrefix("sf:") {
            let name = String(shared.dropFirst(3))
            return name.count <= 60 && UIImage(systemName: name) != nil ? name : plainAvatar
        }
        return shared.count <= 2 && shared.unicodeScalars.allSatisfy { !$0.isASCII } ? shared : plainAvatar
    }
    static func shared(_ avatar: String) -> LinkValue {
        avatar == plainAvatar ? .null : .string(avatar.unicodeScalars.allSatisfy(\.isASCII) ? "sf:" + avatar : avatar)
    }
}

/// Home rows that can be shared. An addon's row is named after its address, and that can hold a key, so those stay here.
enum CloudRows {
    static func isShared(_ id: String) -> Bool { !id.hasPrefix("addon") && !id.contains("://") && id.count <= 80 }
    /// The order that came in, with this device's own rows after the ones they followed.
    static func joined(_ new: [String], _ held: [String]) -> [String] {
        var out = new.filter(isShared)
        for (index, id) in held.enumerated() where !isShared(id) {
            let before = held[..<index].last { out.contains($0) }
            out.insert(id, at: before.flatMap { out.firstIndex(of: $0) }.map { $0 + 1 } ?? (index == 0 ? 0 : out.count))
        }
        return out
    }
    static func joined<V>(_ new: [String: V], _ held: [String: V]) -> [String: V] {
        new.filter { isShared($0.key) }.merging(held.filter { !isShared($0.key) }) { $1 }
    }
}

extension LinkValue {
    /// A key, token or PIN that came sealed: printable, no spaces, not absurdly long.
    var token: String? {
        guard let string, (1...8000).contains(string.utf8.count), string.unicodeScalars.allSatisfy({ (0x21...0x7e).contains($0.value) }) else { return nil }
        return string
    }
    /// Unix milliseconds as a date.
    var moment: Date? { number.flatMap { $0 > 0 && $0 < 1e14 ? Date(timeIntervalSince1970: $0 / 1000) : nil } }
}

/// Installed addons as `key|addon|<id>` in the sealed file: `{"url", "n": place, "off": true}`. The same in every app.
/// An addon's address can hold a key, so they only travel sealed. The addons every app has built in are left out.
enum CloudAddons {
    static let family = "key|addon|"

    struct Entry: Equatable {
        var url: String
        var off = false
    }

    /// Two 32-bit FNV-style hashes over the address's UTF-16 code units, as 16 hex characters.
    static func id(_ url: String) -> String {
        var a: UInt32 = 0x811c_9dc5, b: UInt32 = 0x1b87_3593
        for unit in url.utf16 {
            a = (a ^ UInt32(unit)) &* 16_777_619
            b = (b ^ UInt32(unit)) &* 2_246_822_507
        }
        return String(format: "%08x%08x", a, b)
    }

    /// The same addon, whichever way its address was written.
    static func same(_ a: String, _ b: String) -> Bool { plain(a) == plain(b) }
    private static func plain(_ url: String) -> String {
        var text = url.trimmingCharacters(in: .whitespaces).lowercased()
        if text.hasPrefix("stremio://") { text = "https://" + text.dropFirst(10) }
        if text.hasSuffix("/manifest.json") { text.removeLast(14) }
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    static func isAddress(_ url: String) -> Bool {
        guard url.count <= 4000, let parts = URLComponents(string: url), let scheme = parts.scheme?.lowercased() else { return false }
        return ["http", "https", "stremio"].contains(scheme) && parts.host?.isEmpty == false
    }

    /// What the list says, built-ins left out. `n` counts only the addons that are sent.
    static func values(_ list: [Entry], builtIn: (String) -> Bool) -> [String: LinkValue] {
        var out: [String: LinkValue] = [:]
        for (place, entry) in list.filter({ !builtIn($0.url) && isAddress($0.url) }).enumerated() {
            var value: [String: LinkValue] = ["url": .string(entry.url), "n": .number(Double(place))]
            if entry.off { value["off"] = .bool(true) }
            out[family + id(entry.url)] = .object(value)
        }
        return out
    }

    /// The list after what came in, and the addons to install first. Built-ins keep their places and are never touched.
    static func applied(_ changes: [String: LinkValue], to list: [Entry], builtIn: (String) -> Bool) -> (list: [Entry], missing: [Entry]) {
        var list = list, places: [String: Double] = [:], missing: [Entry] = []
        for (key, value) in changes where key.hasPrefix(family) {
            let id = String(key.dropFirst(family.count))
            if value.isNull {
                list.removeAll { !builtIn($0.url) && Self.id($0.url) == id }
                continue
            }
            guard let url = value["url"]?.string, isAddress(url), Self.id(url) == id, !builtIn(url) else { continue }
            let off = value["off"]?.bool == true
            if let n = value["n"]?.number, n >= 0, n < 10_000 { places[url] = n }
            if let i = list.firstIndex(where: { Self.id($0.url) == id || same($0.url, url) }) {
                list[i].off = off
                if let n = places[url] { places[list[i].url] = n }
            } else {
                missing.append(Entry(url: url, off: off))
            }
        }
        // The addons that are sent go back into their own slots, in the order that came in.
        let slots = list.indices.filter { !builtIn(list[$0].url) }
        let sorted = slots.enumerated().sorted { a, b in
            let (x, y) = (places[list[a.element].url] ?? Double(a.offset), places[list[b.element].url] ?? Double(b.offset))
            return x != y ? x < y : (places[list[a.element].url] != nil) != (places[list[b.element].url] != nil) ? places[list[a.element].url] != nil : a.offset < b.offset
        }.map { list[$0.element] }
        for (slot, entry) in zip(slots, sorted) { list[slot] = entry }
        return (list, missing)
    }
}

/// How Home is arranged, the same in every app, as keys under `key|home|` in the sealed file. Each app names its rows its own way,
/// so these name them one way for all: the desktop's names for Harbor's own rows, `addon:<manifest id>:<type>:<catalog id>` for an
/// addon's. Every row's switches are keys of their own (`key|home|hidden|<row>`, `name|`, `top|`, `shown|`) and the order is one
/// more (`key|home|order`), so two devices that change different rows at the same moment both keep their change.
/// The desktop's `src/lib/cloud/home-layout.ts` does exactly the same, down to the order of every list: the same value must come
/// out of every app, or two of them would pass it back and forth forever.
enum CloudLayout {
    static let family = "key|home|", orderKey = "key|home|order"
    private static let hiddenKind = "hidden|", nameKind = "name|", shownKind = "shown|"
    /// `true` for a numbered Top 10, `false` for a Top 10 turned back into an ordinary row.
    private static let topKind = "top|"
    private static let maxRows = 500, maxKnown = 1000, maxID = 200, maxName = 200

    /// Rows by their shared names. The lists other than `order` are sets, kept sorted.
    struct Shared: Equatable {
        var order: [String] = []
        var hidden: [String] = []
        var names: [String: String] = [:]
        /// Shown as a numbered Top 10.
        var ranked: [String] = []
        /// A Top 10 turned back into an ordinary row.
        var plain: [String] = []
        /// Rows that wait switched off until someone switches them on.
        var shown: [String] = []
    }

    /// UTF-16 code units, as JavaScript sorts.
    private static func before(_ a: String, _ b: String) -> Bool { a.utf16.lexicographicallyPrecedes(b.utf16) }
    /// An address can hold a key, so nothing that looks like one leaves.
    private static func sendable(_ id: String) -> Bool { !id.isEmpty && id.utf16.count <= maxID && !id.contains("://") }
    private static func unique(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }
    private static func asSet(_ ids: [String]) -> [String] { Array(unique(ids.filter(sendable)).sorted(by: before).prefix(maxRows)) }
    /// The order's rows first, then the others heard of before, as long as there is room.
    static func knownOf(_ order: [String], _ more: [String]) -> [String] {
        let now = unique(order.filter(sendable)).sorted(by: before), held = Set(now)
        let rest = unique(more.filter(sendable)).filter { !held.contains($0) }.sorted(by: before)
        return Array((now + rest).prefix(maxKnown)).sorted(by: before)
    }
    private static func names(_ entries: [(String, String)]) -> [String: String] {
        var out: [String: String] = [:]
        for (id, name) in entries.sorted(by: { before($0.0, $1.0) }) {
            if out.count >= maxRows { break }
            guard sendable(id), out[id] == nil, !name.isEmpty, name.utf16.count <= maxName else { continue }
            out[id] = name
        }
        return out
    }

    private static func esc(_ part: String) -> String { part.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: ":", with: "%3A") }
    /// An addon catalog's row, by what it is rather than where it is fetched from.
    static func addonRow(_ manifest: String, _ type: String, _ catalog: String) -> String { "addon:\(esc(manifest)):\(esc(type)):\(esc(catalog))" }

    /// This device's rows under their shared names. `name` gives nil for a row that can't leave.
    static func share(_ local: Shared, name: (String) -> String?) -> Shared {
        func ids(_ list: [String]) -> [String] { list.compactMap(name).filter(sendable) }
        var named: [(String, String)] = [], seen = Set<String>()
        for id in local.names.keys.sorted(by: before) {
            if let shared = name(id), seen.insert(shared).inserted, let title = local.names[id] { named.append((shared, title)) }
        }
        return Shared(order: Array(unique(ids(local.order)).prefix(maxRows)), hidden: asSet(ids(local.hidden)), names: names(named),
                      ranked: asSet(ids(local.ranked)), plain: asSet(ids(local.plain)), shown: asSet(ids(local.shown)))
    }

    /// The keys for a Home. `known` goes with the order: the rows the order has ever held here.
    static func items(_ home: Shared, known: [String]) -> [String: LinkValue] {
        func list(_ ids: [String]) -> LinkValue { .array(ids.map(LinkValue.string)) }
        var out: [String: LinkValue] = [:]
        if !home.order.isEmpty || !known.isEmpty { out[orderKey] = .object(["order": list(home.order), "known": list(known)]) }
        for id in home.hidden { out[family + hiddenKind + id] = .bool(true) }
        for (id, title) in home.names { out[family + nameKind + id] = .string(title) }
        for id in home.plain { out[family + topKind + id] = .bool(false) }
        for id in home.ranked { out[family + topKind + id] = .bool(true) }
        for id in home.shown { out[family + shownKind + id] = .bool(true) }
        return out
    }

    /// The row a key is about, and which of its switches.
    private static func row(_ key: String) -> (kind: String, id: String)? {
        guard key.hasPrefix(family) else { return nil }
        let rest = key.dropFirst(family.count)
        guard let cut = rest.firstIndex(of: "|") else { return nil }
        let id = String(rest[rest.index(after: cut)...])
        return sendable(id) ? (String(rest[...cut]), id) : nil
    }

    private static func list(_ value: LinkValue?) -> [String] { (value?.array ?? []).compactMap(\.string).filter(sendable) }

    /// `next`, with the rows of `held` it never heard of after the ones they followed.
    private static func joined(_ next: [String], _ held: [String], keep: (String) -> Bool) -> [String] {
        var out = unique(next)
        for (index, id) in held.enumerated() where keep(id) && !out.contains(id) {
            let before = held[..<index].last { out.contains($0) }
            out.insert(id, at: before.flatMap { out.firstIndex(of: $0) }.map { $0 + 1 } ?? (index == 0 ? 0 : out.count))
        }
        return Array(out.prefix(maxRows))
    }

    /// `held` with what changed elsewhere, and the rows the order has now heard of.
    static func take(_ changes: [String: LinkValue], held: Shared, known: [String]) -> (home: Shared, known: [String]) {
        var order = held.order, heardOf = known
        var hidden = Set(held.hidden), ranked = Set(held.ranked), plain = Set(held.plain), shown = Set(held.shown), names = held.names
        func flag(_ set: inout Set<String>, _ id: String, _ value: LinkValue) {
            if value == .bool(true) { set.insert(id) } else if value.isNull { set.remove(id) }
        }
        for key in changes.keys.sorted(by: before) {
            guard let value = changes[key] else { continue }
            if key == orderKey {
                let came = value.object ?? [:]
                let next = Array(unique(list(came["order"])).prefix(maxRows)), theirs = list(came["known"])
                // A row the other device never heard of keeps its place here.
                let heard = Set(theirs + next)
                order = joined(next, order) { !heard.contains($0) }
                heardOf = theirs + heardOf
                continue
            }
            guard let (kind, id) = row(key) else { continue }
            switch kind {
            case hiddenKind: flag(&hidden, id, value)
            case shownKind: flag(&shown, id, value)
            case nameKind:
                if value.isNull { names[id] = nil } else if let title = value.string, !title.isEmpty, title.utf16.count <= maxName { names[id] = title }
            case topKind:
                if value.bool != nil || value.isNull {
                    ranked.remove(id)
                    plain.remove(id)
                }
                if value == .bool(true) { ranked.insert(id) }
                if value == .bool(false) { plain.insert(id) }
            default: break
            }
        }
        let home = Shared(order: order, hidden: asSet(Array(hidden)), names: Self.names(names.map { ($0.key, $0.value) }), ranked: asSet(Array(ranked)),
                          plain: asSet(plain.filter { !ranked.contains($0) }), shown: asSet(Array(shown)))
        return (home, knownOf(order, heardOf))
    }

    /// Shared rows under this device's names. `name` gives nil for a row that has no place here.
    static func local(_ home: Shared, name: (String) -> String?) -> Shared {
        func ids(_ list: [String]) -> [String] { unique(list.compactMap(name)) }
        var names: [String: String] = [:]
        for id in home.names.keys.sorted(by: before) {
            if let own = name(id), names[own] == nil, let title = home.names[id] { names[own] = title }
        }
        return Shared(order: ids(home.order), hidden: ids(home.hidden), names: names, ranked: ids(home.ranked), plain: ids(home.plain), shown: ids(home.shown))
    }

    /// An installed addon, as far as its rows go.
    struct Addon {
        var url: String
        var manifest: String
        var catalogs: [(type: String, id: String)]
    }

    /// The names one app gives its rows, both ways.
    struct Names {
        var out: [String: String] = [:]
        var back: [String: String] = [:]
        /// This app's own name for a row of Harbor's own, to the shared one.
        var aliases: [String: String] = [:]
        private var reverse: [String: String] { Dictionary(aliases.map { ($1, $0) }) { a, _ in a } }

        init(_ addons: [Addon], aliases: [String: String], own: (Addon, String, String) -> String) {
            self.aliases = aliases
            for addon in addons {
                for catalog in addon.catalogs {
                    let mine = own(addon, catalog.type, catalog.id), shared = CloudLayout.addonRow(addon.manifest, catalog.type, catalog.id)
                    if out[mine] == nil { out[mine] = shared }
                    if back[shared] == nil { back[shared] = mine }
                }
            }
        }
        func shared(_ id: String) -> String? { out[id] ?? aliases[id] ?? (id.contains("://") ? nil : id) }
        /// A shared name that is this app's own name for another row is no row at all here.
        func own(_ id: String) -> String? { back[id] ?? reverse[id] ?? (aliases[id] != nil ? nil : id) }
    }

    /// The iPhone's rows: Harbor's own under some names of their own, an addon's as `addon-<address>|<type>/<catalog id>`.
    static func phone(_ addons: [Addon]) -> Names {
        Names(addons, aliases: ["tmdb-trending": "top10", "tmdb-top-movies": "tmdb-top-rated-movies", "tmdb-top-tv": "tmdb-top-rated-tv",
                                "cm-popular-movies": "cm-popular", "cm-popular-series": "cm-trending-tv", "cm-s-drama": "cm-drama-tv",
                                "cm-s-comedy": "cm-comedy-tv", "cm-s-crime": "cm-crime-tv"].merging(animeAliases) { a, _ in a }) { addon, type, id in
            "addon-\(addon.url)|\(type)/\(id)"
        }
    }
    /// The Apple TV's rows: the desktop's names, an addon's as `addon:<address without /manifest.json>|<type>|<catalog id>`.
    static func tv(_ addons: [Addon]) -> Names {
        Names(addons, aliases: animeAliases) { addon, type, id in
            let base = addon.url.hasSuffix("/manifest.json") ? String(addon.url.dropLast("/manifest.json".count)) : addon.url
            return "addon:\(base)|\(type)|\(id)"
        }
    }
    private static let animeAliases = ["a-tmdb-crunchyroll": "tmdb-anime-crunchyroll", "a-tmdb-netflix": "tmdb-anime-netflix",
                                       "a-tmdb-manga": "tmdb-anime-manga", "a-tmdb-long": "tmdb-anime-long"]

    /// What a device keeps for the shared Home: the rows its order has heard of, and the parts it has no use for itself.
    struct Carry: Codable, Equatable {
        var known: [String] = []
        var shown: [String] = []
        var plain: [String] = []
        init(known: [String] = [], shown: [String] = [], plain: [String] = []) { (self.known, self.shown, self.plain) = (known, shown, plain) }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func list(_ key: CodingKeys) -> [String] { (try? c.decodeIfPresent([String].self, forKey: key)) ?? [] }
            self.init(known: list(.known), shown: list(.shown), plain: list(.plain))
        }
    }

    /// The line for one app. `rows` gives its own rows, with what it has no use for taken from `carry`; `apply` takes them back.
    /// An empty Home gives no keys at all.
    @MainActor
    static func line(names: @escaping () -> Names?, rows: @escaping (Carry) -> Shared, apply: @escaping (Shared) -> Void,
                     carry: @escaping () -> Carry, keep: @escaping (Carry) -> Void) -> LinkLine {
        var line = LinkLine(key: family, read: {
            guard let names = names() else { return nil }
            let carry = carry(), home = share(rows(carry), name: names.shared)
            // Rows taken out of the order are still rows this device has heard of.
            let known = knownOf(home.order, carry.known)
            if known != carry.known { keep(Carry(known: known, shown: carry.shown, plain: carry.plain)) }
            return items(home, known: known)
        }, write: { changes in
            guard let names = names() else { return }
            let carry = carry(), home = share(rows(carry), name: names.shared)
            let next = take(changes, held: home, known: knownOf(home.order, carry.known))
            let kept = Carry(known: next.known, shown: next.home.shown, plain: next.home.plain)
            if kept != carry { keep(kept) }
            apply(local(next.home, name: names.own))
        })
        // An addon row whose addon isn't installed here can't be read back, which says nothing.
        line.away = { key in
            guard let (_, id) = row(key), id.hasPrefix("addon:") else { return false }
            return names()?.back[id] == nil
        }
        return line
    }
}

@MainActor
protocol CloudHome: AnyObject {
    var profiles: [CloudProfile] { get }
    /// The profile that was there first. It is the same person on every device.
    var firstID: String { get }
    var activeID: String { get }
    /// The ages a kids profile can have here.
    var ages: [Int] { get }
    var firstCanBeKid: Bool { get }
    /// Whether this device asks who's watching when Pier opens.
    var asksWho: Bool { get set }
    /// A new profile with the settings a new one starts with. Its id, or nil when it can't be made.
    func add(_ profile: CloudProfile) -> String?
    func update(_ profile: CloudProfile)
    func remove(_ id: String)

    /// Nobody has been chosen yet, or the stores are still on their way to the next person.
    var isSettling: Bool { get }
    /// The open profile's choices, after a fresh look at the stores. Nil for a kid.
    func openChoices() -> (book: LinkBook, table: LinkTable, allowed: (String) -> Bool)?
    /// Writes the book down. `news` when something came in.
    func closeChoices(news: Bool)
    /// The open profile's keys, sign-ins, PINs, addons and channel lists, for the sealed file. Nil for a kid.
    func openSealed() -> (book: LinkBook, table: LinkTable)?
    func closeSealed(news: Bool)
    /// The open profile's manga. Nil for a kid, and wherever it isn't shared.
    func openLibrary() -> (any LibraryShelf)?
}
extension CloudHome {
    func openLibrary() -> (any LibraryShelf)? { nil }
}

/// Where this device remembers things: the token in the Keychain, the rest in the settings. Neither is in a backup.
struct CloudKeeper {
    var load: () -> Data?
    var save: (Data) -> Void
    var token: () -> String?
    var setToken: (String?) -> Void
    /// The key that opens the sealed files, never the passphrase.
    var sealKey: () -> Data? = { nil }
    var setSealKey: (Data?) -> Void = { _ in }

    static func device(_ github: CloudGitHub) -> CloudKeeper {
        // A pretend GitHub never gets the real token, nor the other way round.
        let name = github.isPretend ? "harbor.cloud.pretend" : "harbor.cloud"
        func item(_ account: String) -> [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: "io.github.dynnx.harbor.github", kSecAttrAccount: account] }
        func get(_ account: String) -> Data? {
            var query = item(account)
            query[kSecReturnData] = true
            query[kSecMatchLimit] = kSecMatchLimitOne
            var found: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess else { return nil }
            return found as? Data
        }
        func set(_ account: String, _ data: Data?) {
            SecItemDelete(item(account) as CFDictionary)
            guard let data else { return }
            var new = item(account)
            new[kSecValueData] = data
            new[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(new as CFDictionary, nil)
        }
        return CloudKeeper(load: { UserDefaults.standard.data(forKey: name) }, save: { UserDefaults.standard.set($0, forKey: name) },
                           token: { get(name).flatMap { String(data: $0, encoding: .utf8) } }, setToken: { set(name, $0.map { Data($0.utf8) }) },
                           sealKey: { get(name + ".seal") }, setSealKey: { set(name + ".seal", $0) })
    }
}

// MARK: - Keeping in sync

@Observable
@MainActor
final class CloudSync {
    private(set) var account: CloudAccount?
    /// The code to enter at GitHub, while that is awaited.
    private(set) var code: CloudCode?
    private(set) var isStarting = false
    private(set) var isSyncing = false
    private(set) var syncedAt: Date?
    /// GitHub no longer takes the token.
    private(set) var needsSignIn = false
    /// One sentence on what went wrong, if it is worth saying.
    private(set) var problem: String?

    var isSignedIn: Bool { account != nil && !needsSignIn }

    /// The sync passphrase on this device.
    enum SealState: Equatable {
        /// Not entered here: keys, sign-ins, PINs and addons stay on this device.
        case locked
        /// The one entered doesn't open what is on GitHub.
        case wrong
        /// It was changed on another device; this one needs the new one.
        case changed
        case ready
    }
    private(set) var sealState: SealState = .locked
    private(set) var isUnlocking = false
    var isSealReady: Bool { seal != nil }

    /// What is remembered on this device. No token, and nobody's choices.
    private struct State: Codable {
        var account: CloudAccount?
        /// Who was signed in last, also after signing out, so that nobody is made twice when they come back.
        var lastLogin: String?
        var gist: String?
        /// This device's profile ids and the shared ones.
        var map: [String: String] = [:]
        /// Deleted here and not told yet.
        var removed: [String] = []
        /// The first profile was deleted on this device. The others keep it.
        var leftMain = false
        var roster: Data?
        /// The newest "use on all my devices" this device gave or followed.
        var asked: Double?
        var syncedAt: Date?
        var wait: Date?
    }

    @ObservationIgnored private let github: CloudGitHub
    @ObservationIgnored private let keeper: CloudKeeper
    @ObservationIgnored private unowned let home: CloudHome
    @ObservationIgnored private var state: State
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var roster: LinkBook
    @ObservationIgnored private var table = LinkTable([])
    @ObservationIgnored private var mainIsOurs = false
    @ObservationIgnored private var signingIn: Task<Void, Never>?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var planned: (task: Task<Void, Never>, at: Date)?
    @ObservationIgnored private var rounds: Task<Void, Never>?
    @ObservationIgnored private var again = false
    @ObservationIgnored private var active = false
    @ObservationIgnored private var watched = false
    @ObservationIgnored private var lookedAt: Date?
    @ObservationIgnored private var seal: CloudSeal?

    private static let family = "profile|", main = "main", maxProfiles = 20
    private static let askKey = "device|askWho"

    init(_ home: CloudHome, github: CloudGitHub = .standard, keeper: CloudKeeper? = nil) {
        self.home = home
        self.github = github
        self.keeper = keeper ?? .device(github)
        state = self.keeper.load().flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
        roster = LinkBook(data: state.roster, now: LinkSync.now)
        token = state.account == nil ? nil : self.keeper.token()
        // The Keychain outlives the app; a fresh install starts signed out.
        if state.account == nil { self.keeper.setToken(nil) }
        account = state.account
        syncedAt = state.syncedAt
        needsSignIn = state.account != nil && token == nil
        seal = state.account == nil ? nil : self.keeper.sealKey().flatMap(CloudSeal.init(kept:))
        if state.account == nil { self.keeper.setSealKey(nil) }
        sealState = seal == nil ? .locked : .ready
        table = LinkTable([LinkLine(key: Self.family, read: { [unowned self] in cards() }, write: { [unowned self] in place($0) },
                                    when: { [unowned self] in $0 == Self.family + Self.main && mainIsOurs ? LinkSync.now : nil },
                                    retry: true, away: { [unowned self] in !state.removed.contains(String($0.dropFirst(Self.family.count))) })])
    }

    private func save() {
        state.roster = LinkValue.object(["items": LinkSync.value(roster.items), "marks": .object(roster.marks.mapValues(LinkValue.string)),
                                         "lines": .array(roster.lines.sorted().map(LinkValue.string))]).data
        if let data = try? JSONEncoder().encode(state) { keeper.save(data) }
    }

    // MARK: Who's watching, on every device

    /// The other devices ask who's watching, or don't, as this one does. Each follows it once;
    /// a change made on a device afterwards stays there.
    func askEverywhere() {
        guard isSignedIn else { return }
        let at = max(LinkSync.now, max(roster.items[Self.askKey]?.at ?? 0, state.asked ?? 0) + 1)
        roster.items[Self.askKey] = LinkItem(at: at, v: .bool(home.asksWho))
        state.asked = at
        save()
        sync(asked: true)
    }
    private func followAskEverywhere() {
        guard let told = roster.items[Self.askKey], told.at > state.asked ?? 0 else { return }
        state.asked = told.at
        if let asks = told.v.bool, asks != home.asksWho { home.asksWho = asks }
    }

    // MARK: Signing in and out

    func signIn() {
        guard signingIn == nil else { return }
        problem = nil
        isStarting = true
        signingIn = Task {
            do {
                var code = try await github.startSignIn()
                try Task.checkCancellation()
                self.code = code
                isStarting = false
                var token: String?
                while token == nil {
                    try await Task.sleep(for: .seconds(code.interval))
                    guard code.expires > Date() else { throw CloudError.expired }
                    do {
                        switch try await github.askForToken(code) {
                        case .token(let given): token = given
                        case .notYet: break
                        case .slower: code.interval += 5
                        }
                    } catch let error as CloudError where Self.passes(error) {
                        // The phone was in GitHub's page, or the Wi-Fi blinked. The code is still good.
                        try await Task.sleep(for: .seconds(5))
                    }
                }
                let account = try await person(token!)
                try Task.checkCancellation()
                take(account, token!)
                signingIn = nil
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                problem = error.localizedDescription
                (code, isStarting, signingIn) = (nil, false, nil)
            }
        }
    }

    private static func passes(_ error: CloudError) -> Bool {
        switch error {
        case .offline, .refused(500...599), .refused(429), .wait: true
        default: false
        }
    }
    /// Whose token it is. The code is used up by now, so this is worth more than one try.
    private func person(_ token: String) async throws -> CloudAccount {
        for _ in 1...3 {
            do { return try await github.account(token) } catch let error as CloudError where Self.passes(error) {
                try await Task.sleep(for: .seconds(2))
            }
        }
        return try await github.account(token)
    }

    func cancelSignIn() {
        signingIn?.cancel()
        (code, isStarting, signingIn) = (nil, false, nil)
    }

    private func take(_ new: CloudAccount, _ token: String) {
        // Someone else's profiles are not these.
        if let last = state.lastLogin, last != new.login.lowercased() { forgetPlaces() }
        keeper.setToken(token)
        self.token = token
        state.account = new
        state.lastLogin = new.login.lowercased()
        state.wait = nil
        (account, needsSignIn, code, isStarting) = (new, false, nil, false)
        lookedAt = nil
        save()
        watch()
        plan(after: 3)
    }

    /// Everything stays on this device, and on GitHub.
    func signOut() {
        cancelSignIn()
        running?.cancel()
        planned?.task.cancel()
        (running, planned) = (nil, nil)
        keeper.setToken(nil)
        token = nil
        forgetSeal(.locked)
        state.account = nil
        state.syncedAt = nil
        (account, syncedAt, problem, needsSignIn, isSyncing) = (nil, nil, nil, false, false)
        save()
    }

    private func forgetPlaces() {
        (state.gist, state.map, state.removed, state.leftMain) = (nil, [:], [], false)
        roster = LinkBook()
        forgetSeal(.locked)
    }

    // MARK: The sync passphrase

    /// Checks the passphrase against what is on GitHub, or makes it the one when there is none yet.
    func unlock(_ passphrase: String) {
        let words = CloudSeal.normalized(passphrase)
        guard isSignedIn, !isUnlocking, words.count >= CloudSeal.shortest else { return }
        isUnlocking = true
        problem = nil
        Task {
            defer { isUnlocking = false }
            do {
                guard let token, let login = state.account?.login else { throw CloudError.signedOut }
                var gist = try await open(token)
                if gist == nil {
                    // The first round makes the gist.
                    try await round()
                    gist = try await open(token)
                }
                guard let gist, state.account?.login == login else { throw CloudError.unreadable }
                if let held = try await github.text(CloudSeal.checkName, in: gist) {
                    guard let envelope = CloudSeal.envelope(held) else { throw CloudError.unreadable }
                    let salt = envelope.salt, rounds = envelope.rounds
                    let made = await Task.detached { CloudSeal(passphrase: words, salt: salt, rounds: rounds) }.value
                    guard let made, made.opensCheck(held) else { sealState = .wrong; return }
                    take(made)
                } else {
                    let made = await Task.detached { CloudSeal(passphrase: words, salt: CloudSeal.newSalt(), rounds: CloudSeal.standardRounds) }.value
                    guard let made, let text = made.checkText else { throw CloudError.unreadable }
                    try await github.write(gist.id, [CloudSeal.checkName: text], token)
                    take(made)
                }
            } catch is CancellationError {
            } catch {
                failed(error as? CloudError ?? .offline, asked: true)
            }
        }
    }
    /// A new passphrase for the account. Other devices forget the old key and ask for the new one; what only the old
    /// passphrase could open is written over with what this device has.
    func startOver(_ passphrase: String) {
        let words = CloudSeal.normalized(passphrase)
        guard isSignedIn, !isUnlocking, words.count >= CloudSeal.shortest else { return }
        isUnlocking = true
        problem = nil
        Task {
            defer { isUnlocking = false }
            do {
                guard let token, let login = state.account?.login else { throw CloudError.signedOut }
                var gist = try await open(token)
                if gist == nil {
                    try await round()
                    gist = try await open(token)
                }
                guard let gist, state.account?.login == login else { throw CloudError.unreadable }
                let made = await Task.detached { CloudSeal(passphrase: words, salt: CloudSeal.newSalt(), rounds: CloudSeal.standardRounds) }.value
                guard let made, let text = made.checkText else { throw CloudError.unreadable }
                try await github.write(gist.id, [CloudSeal.checkName: text], token)
                take(made)
            } catch is CancellationError {
            } catch {
                failed(error as? CloudError ?? .offline, asked: true)
            }
        }
    }
    private func take(_ made: CloudSeal) {
        seal = made
        keeper.setSealKey(made.kept)
        sealState = .ready
        plan(after: 0.5)
    }
    /// Keys, sign-ins and the rest stay on this device from now on, and keep going nowhere.
    func lock() { forgetSeal(.locked) }
    private func forgetSeal(_ why: SealState) {
        seal = nil
        keeper.setSealKey(nil)
        sealState = why
    }

    // MARK: When

    func appDidBecomeActive() {
        active = true
        guard account != nil else { return }
        watch()
        plan(after: 3)
        rounds?.cancel()
        rounds = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15 * 60))
                if !Task.isCancelled { plan(after: 0) }
            }
        }
    }

    /// What was changed last is sent before the system stops the app.
    func appDidEnterBackground() {
        active = false
        rounds?.cancel()
        planned?.task.cancel()
        planned = nil
        guard isSignedIn, !isWaiting else { return }
        var id = UIBackgroundTaskIdentifier.invalid
        func end() { if id != .invalid { UIApplication.shared.endBackgroundTask(id); id = .invalid } }
        id = UIApplication.shared.beginBackgroundTask { end() }
        sync()
        Task {
            await running?.value
            end()
        }
    }

    /// A choice was changed here.
    func changed() { if !isReading { plan(after: 20) } }
    /// Something that can wait a little: a page read is a change too, and the whole library goes along with it.
    func changedLibrary() { if !isReading { plan(after: 180) } }
    /// What a round finds itself goes along with it.
    @ObservationIgnored private var isReading = false
    private func openChoices() -> (book: LinkBook, table: LinkTable, allowed: (String) -> Bool)? {
        isReading = true
        defer { isReading = false }
        return home.openChoices()
    }

    /// Someone else is watching.
    func profileChanged() {
        tied = [:]
        guard account != nil else { return }
        sweep()
        save()
        planned?.task.cancel()
        planned = nil
        plan(after: 3)
    }

    /// A profile was deleted here, by hand. Only then it goes everywhere; one that is merely missing comes back.
    func profileDeleted(_ id: String) {
        guard let shared = state.map.removeValue(forKey: id) else { return }
        if shared == Self.main { state.leftMain = true } else { state.removed.append(shared) }
        save()
        noteProfiles()
    }

    private var isWaiting: Bool { state.wait.map { $0 > Date() } ?? false }

    private func plan(after seconds: Double) {
        guard active, isSignedIn else { return }
        let at = max(Date().addingTimeInterval(seconds), state.wait ?? .distantPast)
        if let planned, planned.at <= at { return }
        planned?.task.cancel()
        planned = (Task {
            try? await Task.sleep(for: .seconds(max(0, at.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            planned = nil
            sync()
        }, at)
    }

    private func watch() {
        guard !watched else { return }
        watched = true
        withObservationTracking { _ = home.profiles } onChange: {
            Task { @MainActor [weak self] in
                guard let self else { return }
                watched = false
                watch()
                noteProfiles()
            }
        }
    }

    /// Notes the moment a profile was changed. The first time waits for what GitHub has.
    private func noteProfiles() {
        guard account != nil, roster.lines.contains(Self.family) else { return }
        let before = roster.items
        LinkSync.look(roster, table, now: LinkSync.now)
        state.removed = []
        if roster.items != before || home.profiles.contains(where: { state.map[$0.id] == nil }) { changed() }
        save()
    }

    /// `asked`: by hand, so also say when GitHub can't be reached.
    func sync(asked: Bool = false) {
        guard isSignedIn else { return }
        if running != nil { again = true; return }
        isSyncing = true
        if asked { problem = nil }
        running = Task {
            var pass = 0
            repeat {
                again = false
                pass += 1
                do {
                    try await round()
                    problem = nil
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    failed(error as? CloudError ?? .offline, asked: asked)
                }
            } while again && pass < 3 && isSignedIn && !isWaiting && !Task.isCancelled
            guard !Task.isCancelled else { return }
            running = nil
            isSyncing = false
            if again { again = false; plan(after: 5) }
            if isWaiting { plan(after: 0) }
            if owes { waitForPerson() }
        }
    }

    private func failed(_ error: CloudError, asked: Bool) {
        switch error {
        case .signedOut:
            needsSignIn = true
            token = nil
            keeper.setToken(nil)
            problem = nil
        case .wait(let until):
            state.wait = until
            save()
            problem = asked ? error.localizedDescription : nil
        case .offline, .gone: problem = asked ? error.localizedDescription : nil
        default: problem = error.localizedDescription
        }
    }

    /// The choices of whoever is about to be picked are still to be fetched.
    @ObservationIgnored private var owes = false
    private func waitForPerson() {
        Task {
            while owes, active, isSignedIn, running == nil {
                try? await Task.sleep(for: .seconds(2))
                if !home.isSettling { plan(after: 0.5); return }
            }
        }
    }

    /// Two devices may have changed something at the same moment, or before the first sync: then GitHub's value counts, so
    /// that everyone ends up with the same one.
    private func yield(_ book: LinkBook, _ table: LinkTable, to incoming: [String: LinkItem]) {
        for (key, item) in incoming {
            guard let held = book.items[key], held.at == item.at else { continue }
            if !item.v.isNull, !held.v.isNull, let index = table.owner(key), let load = table.lines[index].load {
                // Pictures are only compared once.
                guard tied[key] != item.v.hashValue else { continue }
                tied[key] = item.v.hashValue
                if load(key) == item.v { continue }
            } else if held.v == item.v { continue }
            book.items[key] = LinkItem(at: item.at - 1, v: held.v)
        }
    }
    @ObservationIgnored private var tied: [String: Int] = [:]

    // MARK: One round

    func round() async throws {
        guard let token, let login = state.account?.login else { throw CloudError.signedOut }
        if let until = state.wait, until > Date() { throw CloudError.wait(until) }
        func check() throws { if Task.isCancelled || state.account?.login != login || self.token != token { throw CancellationError() } }

        var gist = try await open(token)
        try check()
        if let id = gist?.id, gist?.files[CloudFile.rosterName] == nil {
            // Not Harbor's any more.
            state.gist = nil
            gist = try await find(token)
            try check()
            if gist?.id == id { throw CloudError.unreadable }
        }

        // Who there is
        let people = try await github.file(CloudFile.rosterName, in: gist)
        try check()
        var changes: [String: String] = [:]
        let now = LinkSync.now
        mergeProfiles(people.readable(now: now), now: now)
        followAskEverywhere()
        var newPeople = people
        newPeople.take(roster.items, now: now)
        if newPeople != people || gist == nil { changes[CloudFile.rosterName] = newPeople.text }
        save()

        // What the one who is watching chose
        let person = home.activeID
        owes = home.isSettling
        if !owes, let shared = state.map[person], Self.isSharedID(shared), home.profiles.first(where: { $0.id == person })?.age == nil {
            let name = CloudFile.profileName(shared), artName = CloudFile.artName(shared)
            let mine = try await github.file(name, in: gist), art = try await github.file(artName, in: gist)
            var library: [LibraryTitle.List: CloudFile] = [:]
            for list in LibraryTitle.List.allCases { library[list] = try await github.file(CloudLibrary.name(list, shared), in: gist) }
            try check()
            if home.activeID != person || home.isSettling {
                again = true
            } else if let choices = openChoices() {
                let now = LinkSync.now, before = choices.book.items
                let incoming = mine.readable(now: now).merging(art.readable(now: now)) { a, b in a.at >= b.at ? a : b }.filter { choices.allowed($0.key) }
                yield(choices.book, choices.table, to: incoming)
                LinkSync.merge(choices.book, choices.table, incoming, now: now)
                var theirs = mine.times.merging(art.times, uniquingKeysWith: max)
                var newMine = mine, newArt = art, more = true
                while more {
                    let picked = LinkSync.pick(choices.book, choices.table, theirs: theirs) { CloudFile.mayLeave($0) && choices.allowed($0) }
                    newMine.take(picked.items.filter { !$0.key.hasPrefix("theme.art|") }, now: now)
                    newArt.take(picked.items.filter { $0.key.hasPrefix("theme.art|") }, now: now)
                    for (key, item) in picked.items { theirs[key] = item.at }
                    more = picked.more && !picked.items.isEmpty
                }
                home.closeChoices(news: choices.book.items != before)
                if newMine != mine { changes[name] = newMine.text }
                if newArt != art { changes[artName] = newArt.text }
                if let shelf = home.openLibrary() {
                    let held = library
                    isReading = true
                    CloudLibrary.merge(shelf, &library, now: now)
                    isReading = false
                    for (list, file) in library where file != held[list] { changes[CloudLibrary.name(list, shared)] = file.text }
                }
            }
        }

        // Keys, sign-ins, PINs and addons, sealed
        if let seal, !owes, home.activeID == person, !home.isSettling, let shared = state.map[person], Self.isSharedID(shared) {
            try await sealedRound(seal, shared, gist, into: &changes)
            try check()
        }

        if let id = gist?.id {
            if !changes.isEmpty { try await github.write(id, changes, token) }
        } else {
            let id = try await github.create(changes, token)
            try check()
            state.gist = id
            // Another device may have made one at the same moment; the next round looks and everyone takes the newest.
            lookedAt = nil
            changed()
        }
        try check()
        state.syncedAt = Date()
        state.wait = nil
        syncedAt = state.syncedAt
        save()
    }

    /// The open profile's sealed file. Nothing is written over that this key can't open.
    private func sealedRound(_ seal: CloudSeal, _ shared: String, _ gist: CloudGitHub.Gist?, into changes: inout [String: String]) async throws {
        if let held = try await github.text(CloudSeal.checkName, in: gist) {
            guard seal.opensCheck(held) else {
                forgetSeal(.changed)
                return
            }
        } else if let text = seal.checkText {
            // Nobody has one yet, or it was taken away: this one counts.
            changes[CloudSeal.checkName] = text
        }
        let name = CloudSeal.fileName(shared)
        var file = CloudFile(sealed: true)
        // A box from before the passphrase was changed can't be opened by anyone with the new one: it is written over.
        if let text = try await github.text(name, in: gist), CloudSeal.envelope(text).map({ $0.salt == seal.salt && $0.rounds == seal.rounds }) ?? true {
            guard let plain = seal.open(text, name: name), let opened = try? CloudFile(plain, sealed: true) else {
                problem = "A sealed file on GitHub can't be opened with this passphrase, so it was left alone."
                return
            }
            file = opened
        }
        guard let sealed = home.openSealed() else { return }
        let now = LinkSync.now, before = sealed.book.items
        let incoming = file.readable(now: now).filter { sealed.table.owner($0.key) != nil }
        yield(sealed.book, sealed.table, to: incoming)
        LinkSync.merge(sealed.book, sealed.table, incoming, now: now)
        var theirs = file.times, next = file, more = true
        while more {
            let picked = LinkSync.pick(sealed.book, sealed.table, theirs: theirs) { sealed.table.owner($0) != nil }
            next.take(picked.items, now: now)
            for (key, item) in picked.items { theirs[key] = item.at }
            more = picked.more && !picked.items.isEmpty
        }
        home.closeSealed(news: sealed.book.items != before)
        if next != file, let text = seal.seal(Data(next.text.utf8), name: name) { changes[name] = text }
    }

    private func open(_ token: String) async throws -> CloudGitHub.Gist? {
        guard let id = state.gist, let lookedAt, Date().timeIntervalSince(lookedAt) < 6 * 3600 else { return try await find(token) }
        do { return try await github.read(id, token) } catch CloudError.gone { return try await find(token) }
    }
    private func find(_ token: String) async throws -> CloudGitHub.Gist? {
        let id = try await github.find(token)
        lookedAt = Date()
        state.gist = id
        guard let id else { return nil }
        return try await github.read(id, token)
    }

    // MARK: Profiles

    static func isSharedID(_ id: String) -> Bool { (1...64).contains(id.utf8.count) && id.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 } }

    /// Names that only say nobody has chosen one.
    private static func isPlaceholder(_ name: String?) -> Bool {
        let name = plain(name)
        return ["", "me", "primary", "profile 1", "guest"].contains(name) || name.hasPrefix("guest ")
    }
    private static func plain(_ name: String?) -> String { (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    /// How a shared profile looks in this app.
    private func shown(_ value: LinkValue, _ shared: String) -> CloudProfile {
        let age = value["kid"]?["age"]?.number.map { wanted in home.ages.last { Double($0) <= wanted } ?? home.ages[0] } ?? (value["kid"]?.object != nil ? home.ages[0] : nil)
        return CloudProfile(id: "", name: value["name"]?.text(40) ?? "Profile", color: CloudProfile.color(value["color"]?.string) ?? 0,
                            avatar: CloudProfile.avatar(value["avatar"]?.string), age: shared == Self.main && !home.firstCanBeKid ? nil : age)
    }

    /// The profiles here as they are shared. What this app can't show of one is left as it was.
    private func cards() -> LinkLine.Values {
        var out: LinkLine.Values = [:]
        for (place, profile) in home.profiles.enumerated() {
            guard let shared = state.map[profile.id] else { continue }
            let key = Self.family + shared, held = roster.items[key]?.v
            var card = held?.object ?? [:]
            let shown = held?.object == nil ? nil : shown(held!, shared)
            if shown?.name != profile.name { card["name"] = .string(String(profile.name.prefix(40))) }
            if shown?.color != profile.color { card["color"] = .string(CloudProfile.colors[profile.color]) }
            if shown?.avatar != profile.avatar { card["avatar"] = CloudProfile.shared(profile.avatar) }
            if shown == nil || shown?.age != profile.age {
                card["kid"] = profile.age.map { .object((card["kid"]?.object ?? [:]).merging(["age": .number(Double($0))]) { $1 }) } ?? .null
            }
            if card["main"] == nil { card["main"] = .bool(shared == Self.main) }
            if card["n"] == nil { card["n"] = .number(Double(place)) }
            out[key] = .object(card)
        }
        return out
    }

    private func mergeProfiles(_ incoming: [String: LinkItem], now: Double) {
        // Nobody can take the first profile away.
        let incoming = incoming.filter { !($0.key == Self.family + Self.main && $0.value.v.isNull) }
        let locals = home.profiles, first = !roster.lines.contains(Self.family)
        state.map = state.map.filter { row in locals.contains { $0.id == row.key } }
        mainIsOurs = false
        for profile in locals where state.map[profile.id] == nil {
            let taken = Set(state.map.values)
            var shared = UUID().uuidString.lowercased()
            if profile.id == home.firstID, !state.leftMain, !taken.contains(Self.main) {
                shared = Self.main
                let theirs = incoming[Self.family + Self.main]?.v
                mainIsOurs = theirs != nil && Self.isPlaceholder(theirs?["name"]?.string) && !Self.isPlaceholder(profile.name)
            } else if let match = incoming.filter({ key, item in
                let id = String(key.dropFirst(Self.family.count))
                return key.hasPrefix(Self.family) && id != Self.main && !taken.contains(id) && Self.plain(item.v["name"]?.string) == Self.plain(profile.name)
                    && (item.v["kid"]?.object != nil) == (profile.age != nil) && Self.isSharedID(id)
            }).min(by: { $0.key < $1.key }) {
                shared = String(match.key.dropFirst(Self.family.count))
            }
            // What is there already is how this profile looks from now on.
            if first, !(shared == Self.main && mainIsOurs), let theirs = incoming[Self.family + shared] { roster.items[Self.family + shared] = theirs }
            state.map[profile.id] = shared
        }
        LinkSync.look(roster, table, now: now)
        state.removed = []
        yield(roster, table, to: incoming)
        LinkSync.merge(roster, table, incoming, now: now)
        sweep()
    }

    /// Puts profiles that came in, or changed, into the app.
    private func place(_ changes: LinkLine.Values) {
        for (key, value) in changes.sorted(by: { ($0.value["n"]?.number ?? 0, $0.key) < ($1.value["n"]?.number ?? 0, $1.key) }) {
            let shared = String(key.dropFirst(Self.family.count))
            let id = state.map.first { $0.value == shared }?.key
            guard value.object != nil else {
                if value.isNull, let id { take(away: id, shared) }
                continue
            }
            var profile = shown(value, shared)
            if let id {
                profile.id = id
                if home.profiles.first(where: { $0.id == id }) != profile { home.update(profile) }
            } else if Self.isSharedID(shared), !(shared == Self.main && state.leftMain), home.profiles.count < Self.maxProfiles, let id = home.add(profile) {
                state.map[id] = shared
            }
        }
    }

    /// Removed on another device. The one that is open goes at the next switch.
    private func take(away id: String, _ shared: String) {
        guard shared != Self.main, id != home.activeID, home.profiles.count > 1 else { return }
        state.map[id] = nil
        roster.marks[Self.family + shared] = nil
        home.remove(id)
    }
    private func sweep() {
        for (id, shared) in state.map where roster.items[Self.family + shared]?.v.isNull == true { take(away: id, shared) }
    }
}
