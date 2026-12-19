import Foundation

// Debrid providers, ported from Harbor desktop's src/lib/debrid. Each client turns a torrent
// info hash into a direct https link when the provider already has the torrent cached.

enum DebridService: String, CaseIterable, Identifiable, Codable, Sendable {
    case realDebrid = "rd"
    case torBox = "tb"
    case allDebrid = "ad"
    case premiumize = "pm"
    case debridLink = "dl"

    var id: String { rawValue }

    var name: String {
        switch self {
        case .realDebrid: "Real-Debrid"
        case .torBox: "TorBox"
        case .allDebrid: "AllDebrid"
        case .premiumize: "Premiumize"
        case .debridLink: "Debrid-Link"
        }
    }

    /// Where the user copies their API key from.
    var keyPage: URL {
        switch self {
        case .realDebrid: URL(string: "https://real-debrid.com/apitoken")!
        case .torBox: URL(string: "https://torbox.app/settings")!
        case .allDebrid: URL(string: "https://alldebrid.com/apikeys")!
        case .premiumize: URL(string: "https://www.premiumize.me/account")!
        case .debridLink: URL(string: "https://debrid-link.com/webapp/apikey")!
        }
    }

    var keyName: String {
        switch self {
        case .realDebrid: "API token"
        default: "API key"
        }
    }
}

struct DebridAccount: Codable, Equatable, Sendable {
    var username: String?
    var email: String?
    var premium: Bool
    var premiumUntil: Date?

    var displayName: String? { username?.nilIfBlank ?? email?.nilIfBlank }
}

enum DebridError: LocalizedError, Equatable {
    case unauthorized
    case notPremium
    case rateLimited
    case notCached
    case noVideoFile
    case linkFailure
    case unavailable
    case network(String)
    case provider(String)

    var errorDescription: String? {
        switch self {
        case .unauthorized: "The key was rejected. Check that it was copied in full."
        case .notPremium: "This account has no active premium subscription."
        case .rateLimited: "The service is rate limiting requests. Try again in a moment."
        case .notCached: "This torrent isn't cached on your debrid service yet. Pick another stream."
        case .noVideoFile: "No matching video file was found in this torrent."
        case .linkFailure: "The service couldn't produce a download link for this file."
        case .unavailable: "The service is temporarily unavailable."
        case .network(let m): "Couldn't reach the service. \(m)"
        case .provider(let m): m
        }
    }
}

/// What the caller knows about the file it wants out of a torrent.
struct DebridFileHint: Sendable {
    var fileIdx: Int?
    var fileName: String?
    var season: Int?
    var episode: Int?
}

struct DebridLink: Sendable {
    var url: URL
    var filename: String?
}

#if DEBUG
/// Tests only: `PIER_PRETEND_DEBRID=http://127.0.0.1:5091` sends every debrid request to parity/pretend-debrid instead of
/// the real service, and `-debugDebrid rd=good,tb=good` links made-up keys there (`none` unlinks them).
enum DebridPretend {
    static let base = ProcessInfo.processInfo.environment["PIER_PRETEND_DEBRID"]?.nilIfBlank
    private static let hosts = [("https://api.real-debrid.com/rest/1.0", "rd"), ("https://api.torbox.app/v1/api", "tb"),
                                ("https://api.alldebrid.com", "ad"), ("https://www.premiumize.me/api", "pm"),
                                ("https://debrid-link.com/api/v2", "dl")]

    static func address(_ real: String) -> String {
        guard let base, let (host, slug) = hosts.first(where: { real.hasPrefix($0.0) }) else { return real }
        return "\(base)/\(slug)" + real.dropFirst(host.count)
    }

    @MainActor static func linkKeys() async {
        guard base != nil, let wanted = UserDefaults.standard.string(forKey: "debugDebrid") else { return }
        for service in DebridService.allCases { DebridStore.shared.unlink(service) }
        for part in wanted.split(separator: ",") {
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
            guard pair.count == 2, let service = DebridService(rawValue: pair[0]) else { continue }
            do { try await DebridStore.shared.link(service, key: pair[1]) } catch { print("[debrid] \(service.name): \(error.localizedDescription)") }
        }
        print("[debrid] linked", DebridStore.shared.linked.map(\.rawValue))
    }
}
#endif

struct DebridClient: Sendable {
    let service: DebridService
    let key: String

    /// Test seams: the session requests go through, and a multiplier for polling pauses.
    nonisolated(unsafe) static var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.httpCookieStorage = nil
        return URLSession(configuration: c)
    }()
    nonisolated(unsafe) static var pauseScale: Double = 1

    func account() async throws -> DebridAccount {
        switch service {
        case .realDebrid:
            let u = try await rd("GET", "/user")
            guard u["username"] != nil || u["premium"] != nil || u["id"] != nil else { throw Self.malformed("Real-Debrid") }
            return DebridAccount(username: u.str("username"), email: u.str("email"),
                                 premium: (u.int("premium") ?? 0) > 0, premiumUntil: u.str("expiration").flatMap(Self.isoDate))
        case .torBox:
            let body = try await tb("GET", "/user/me")
            guard body["data"] is [String: Any] else { throw Self.malformed("TorBox") }
            let d = body.dict("data")
            return DebridAccount(username: d.str("customer") ?? d.str("email"), email: d.str("email"),
                                 premium: (d.int("plan") ?? 0) > 0, premiumUntil: d.str("premium_expires_at").flatMap(Self.isoDate))
        case .allDebrid:
            let data = try await ad("GET", "/v4/user")
            guard data["user"] is [String: Any] else { throw Self.malformed("AllDebrid") }
            let u = data.dict("user")
            return DebridAccount(username: u.str("username"), email: u.str("email"), premium: u["isPremium"] as? Bool == true,
                                 premiumUntil: u.double("premiumUntil").flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil })
        case .premiumize:
            let u = try await pm("GET", "/account/info")
            guard u.str("status") == "success" || u["customer_id"] != nil else { throw Self.malformed("Premiumize") }
            // `premium_until` is null (or false) on free accounts.
            let until = u.double("premium_until").flatMap { $0 > 0 ? $0 : nil }
            return DebridAccount(username: u.str("customer_id") ?? u.int("customer_id").map(String.init), email: nil,
                                 premium: (until ?? 0) > Date().timeIntervalSince1970,
                                 premiumUntil: until.map { Date(timeIntervalSince1970: $0) })
        case .debridLink:
            let body = try await dl("GET", "/account/infos")
            guard body["value"] is [String: Any] else { throw Self.malformed("Debrid-Link") }
            let u = body.dict("value")
            let left = u.double("premiumLeft")
            return DebridAccount(username: u.str("username") ?? u.str("pseudo"), email: u.str("email"),
                                 premium: (u.int("accountType") ?? 0) > 0 || (left ?? 0) > 0,
                                 premiumUntil: left.flatMap { $0 > 0 ? Date().addingTimeInterval($0) : nil })
        }
    }

    /// A direct link for the wanted file, or `DebridError.notCached` when the provider would have to download it first.
    func link(hash: String, hint: DebridFileHint) async throws -> DebridLink {
        let hash = hash.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !hash.isEmpty else { throw DebridError.linkFailure }
        let magnet = "magnet:?xt=urn:btih:\(hash)"
        switch service {
        case .realDebrid: return try await rdLink(magnet, hint)
        case .torBox: return try await tbLink(magnet, hash, hint)
        case .allDebrid: return try await adLink(magnet, hint)
        case .premiumize: return try await pmLink(magnet, hint)
        case .debridLink: return try await dlLink(magnet, hint)
        }
    }

    // MARK: Real-Debrid

    private func rdLink(_ magnet: String, _ hint: DebridFileHint) async throws -> DebridLink {
        let id = try await rd("POST", "/torrents/addMagnet", form: ["magnet": magnet]).str("id").orThrow(.linkFailure)
        var chosenId: Int?
        var selected = false
        var info: [String: Any] = [:]
        do {
            for _ in 0..<18 {
                try Task.checkCancellation()
                info = try await rd("GET", "/torrents/info/\(id)")
                let status = info.str("status") ?? ""
                let files = info.list("files")
                if status == "magnet_error" { throw DebridError.provider("The magnet link was rejected by Real-Debrid.") }
                if (status == "magnet_conversion" || status == "waiting_files_selection"), !selected {
                    if files.isEmpty { try await Self.pause(600); continue }
                    let entries = files.map { DebridFilePicker.Entry(name: $0.str("path") ?? "", size: $0.int64("bytes") ?? 0) }
                    guard let at = DebridFilePicker.pick(entries, hint) else { throw DebridError.noVideoFile }
                    chosenId = files[at].int("id")
                    let videoIds = zip(files, entries).filter { DebridFilePicker.isVideo($0.1.name) }.compactMap { $0.0.int("id") }
                    let ids = videoIds.isEmpty ? files.compactMap { $0.int("id") } : videoIds
                    _ = try await rd("POST", "/torrents/selectFiles/\(id)", form: ["files": ids.map(String.init).joined(separator: ",")])
                    selected = true
                    try await Self.pause(600)
                    continue
                }
                if status == "downloaded" { break }
                if status == "downloading" || status == "queued" { throw DebridError.notCached }
                if ["error", "virus", "dead"].contains(status) { throw DebridError.provider("Real-Debrid reported this torrent as \(status).") }
                try await Self.pause(600)
            }
            guard info.str("status") == "downloaded" else { throw DebridError.notCached }

            let files = info.list("files")
            let links = (info["links"] as? [String]) ?? []
            guard !links.isEmpty else { throw DebridError.linkFailure }
            if chosenId == nil {
                let entries = files.map { DebridFilePicker.Entry(name: $0.str("path") ?? "", size: $0.int64("bytes") ?? 0) }
                guard let at = DebridFilePicker.pick(entries, hint) else { throw DebridError.noVideoFile }
                chosenId = files[at].int("id")
            }
            // Links line up with the selected files, in listing order. Never fall back to another file's link.
            let selectedFiles = files.filter { ($0.int("selected") ?? 0) == 1 }
            guard let offset = selectedFiles.firstIndex(where: { $0.int("id") == chosenId }),
                  links.count == selectedFiles.count, offset < links.count else {
                // Fewer links than files means Real-Debrid stored the selection as one archive.
                throw DebridError.linkFailure
            }
            let u = try await rd("POST", "/unrestrict/link", form: ["link": links[offset]])
            guard let url = u.str("download").flatMap(URL.init(string:)) else { throw DebridError.linkFailure }
            return DebridLink(url: url, filename: u.str("filename"))
        } catch {
            // Detached so the torrent is still removed when this task was cancelled.
            await Task.detached { _ = try? await rd("DELETE", "/torrents/delete/\(id)") }.value
            throw error
        }
    }

    private func rd(_ method: String, _ path: String, form: [String: String]? = nil) async throws -> [String: Any] {
        let (data, status) = try await send(method, "https://api.real-debrid.com/rest/1.0\(path)", bearer: true, form: form)
        let body = Self.object(data)
        let message = body.str("error") ?? ""
        let code = body.int("error_code")
        switch status {
        case 200..<300: return body
        case 401: throw DebridError.unauthorized
        case 403:
            // 8 bad token, 9 permission denied (free or locked account), 20 premium-only, 35 infringing file.
            if code == 35 { throw DebridError.provider("Real-Debrid refuses this torrent (infringing file).") }
            if code == 9 || code == 20 || message.range(of: "subscription|premium", options: [.regularExpression, .caseInsensitive]) != nil {
                throw DebridError.notPremium
            }
            throw DebridError.unauthorized
        case 402: throw DebridError.notPremium
        case 429: throw DebridError.rateLimited
        case 503, 504: throw DebridError.unavailable
        default:
            if code == 34 || code == 5 { throw DebridError.rateLimited }
            throw DebridError.provider(message.isEmpty ? "Real-Debrid returned an error (\(status))." : "Real-Debrid: \(message)")
        }
    }

    // MARK: TorBox

    private func tbLink(_ magnet: String, _ hash: String, _ hint: DebridFileHint) async throws -> DebridLink {
        func done(_ t: [String: Any]) -> Bool { t["download_finished"] as? Bool == true || t["download_present"] as? Bool == true }
        func failed(_ t: [String: Any]) -> Bool { ["error", "stalled"].contains(t.str("download_state") ?? "") }

        // Reuse a torrent already in the account before adding a duplicate; a finished copy wins.
        var torrentId: Int?
        var created = false
        var info: [String: Any] = [:]
        if let mine = try? await tb("GET", "/torrents/mylist?bypass_cache=true").list("data") {
            let matches = mine.filter { $0.str("hash")?.lowercased() == hash && !failed($0) }
            if let keep = matches.first(where: done) ?? matches.first, let id = keep.int("id") {
                // The user's own unfinished download: report it, never touch it.
                guard done(keep) else { throw DebridError.notCached }
                torrentId = id
            }
        }
        try Task.checkCancellation()
        if torrentId == nil {
            // `add_only_if_cached` makes TorBox answer DOWNLOAD_NOT_CACHED instead of starting a download.
            let data = try await tb("POST", "/torrents/createtorrent",
                                    form: ["magnet": magnet, "allow_zip": "false", "as_queued": "false",
                                           "add_only_if_cached": "true"]).dict("data")
            // A queued id means TorBox has to download it first.
            guard let id = data.int("torrent_id") else {
                if data["queued_id"] != nil { throw DebridError.notCached }
                throw DebridError.linkFailure
            }
            torrentId = id
            created = true
        }
        guard let id = torrentId else { throw DebridError.linkFailure }
        do {
            for _ in 0..<8 {
                try Task.checkCancellation()
                let got = try await tb("GET", "/torrents/mylist?id=\(id)&bypass_cache=true").dict("data")
                // Never resolve a different torrent than the one asked for.
                if let h = got.str("hash")?.lowercased(), h != hash { throw DebridError.linkFailure }
                info = got
                if done(info) { break }
                if failed(info) { throw DebridError.provider("TorBox reported this torrent as \(info.str("download_state") ?? "failed").") }
                try await Self.pause(900)
            }
            guard done(info) else { throw DebridError.notCached }
        } catch {
            // Only what this call added is removed again.
            if created {
                await Task.detached {
                    _ = try? await tb("POST", "/torrents/controltorrent", json: ["torrent_id": id, "operation": "delete"])
                }.value
            }
            throw error
        }
        let files = info.list("files")
        let entries = files.map { DebridFilePicker.Entry(name: $0.str("name") ?? $0.str("short_name") ?? "", size: $0.int64("size") ?? 0) }
        guard let at = DebridFilePicker.pick(entries, hint), let fileId = files[at].int("id") else { throw DebridError.noVideoFile }
        let token = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? key
        let dl = try await tb("GET", "/torrents/requestdl?token=\(token)&torrent_id=\(id)&file_id=\(fileId)&zip_link=false")
        guard let url = dl.str("data").flatMap(URL.init(string:)) else { throw DebridError.linkFailure }
        return DebridLink(url: url, filename: entries[at].name)
    }

    private func tb(_ method: String, _ path: String, form: [String: String]? = nil, json: [String: Any]? = nil) async throws -> [String: Any] {
        let (data, status) = try await send(method, "https://api.torbox.app/v1/api\(path)", bearer: true, form: form, json: json)
        let body = Self.object(data)
        let code = body.str("error") ?? ""
        let detail = body.str("detail") ?? (code.isEmpty ? nil : code)
        if (200..<300).contains(status), body["success"] as? Bool != false { return body }
        switch code {
        case "BAD_TOKEN", "NO_AUTH", "AUTH_ERROR": throw DebridError.unauthorized
        case "PLAN_RESTRICTED_FEATURE", "UPGRADE_REQUIRED": throw DebridError.notPremium
        case "DOWNLOAD_NOT_CACHED": throw DebridError.notCached
        case "RATE_LIMIT_EXCEEDED": throw DebridError.rateLimited
        // Account limits also answer 429, but waiting a moment does not lift them.
        case "ACTIVE_LIMIT", "MONTHLY_LIMIT", "COOLDOWN_LIMIT", "DOWNLOAD_LIMIT_REACHED", "DAILY_BANDWIDTH_LIMIT_EXCEEDED":
            throw DebridError.provider("TorBox: \(detail ?? code)")
        default: break
        }
        switch status {
        case 401, 403: throw DebridError.unauthorized
        case 402: throw DebridError.notPremium
        case 429: throw DebridError.rateLimited
        case 502, 503, 504: throw DebridError.unavailable
        default: throw DebridError.provider(detail.map { "TorBox: \($0)" } ?? "TorBox returned an error (\(status)).")
        }
    }

    // MARK: AllDebrid

    private func adLink(_ magnet: String, _ hint: DebridFileHint) async throws -> DebridLink {
        let added = try await ad("POST", "/v4/magnet/upload", form: ["magnets[]": magnet]).list("magnets").first.orThrow(.linkFailure)
        if let e = added["error"] as? [String: Any] {
            let code = e.str("code") ?? ""
            if code.contains("PREMIUM") { throw DebridError.notPremium }
            throw DebridError.provider("AllDebrid: \(e.str("message") ?? (code.isEmpty ? "magnet rejected" : code))")
        }
        let id = try added.int("id").orThrow(.linkFailure)
        let readyAtUpload = added["ready"] as? Bool ?? false
        var files: [[String: Any]] = []
        var ready = false
        var fresh = false
        do {
            for attempt in 0..<6 {
                try Task.checkCancellation()
                // v4 magnet/status is deprecated; v4.1 is POST and carries the file tree for a single id.
                let s = try await ad("POST", "/v4.1/magnet/status", form: ["id": String(id)])
                let all = s.list("magnets").isEmpty ? [s.dict("magnets")] : s.list("magnets")
                if let entry = all.first(where: { $0.int("id") == id }) {
                    let code = entry.int("statusCode") ?? -1
                    if code == 4 {
                        ready = true
                        files = Self.adFlatten(entry["files"])
                        // The deprecated v4 shape: a flat `links` list.
                        if files.isEmpty {
                            files = entry.list("links").map { ["path": $0.str("filename") ?? "", "size": $0["size"] ?? 0, "link": $0.str("link") ?? ""] }
                        }
                        break
                    }
                    if (5...15).contains(code) { throw DebridError.provider("AllDebrid couldn't process this torrent.") }
                    // Nothing downloaded yet: this call started it, so it can be removed again.
                    fresh = (entry.int64("downloaded") ?? 0) <= 0
                    if !readyAtUpload || attempt >= 3 { throw DebridError.notCached }
                }
                try await Self.pause(1500)
            }
            guard ready else { throw DebridError.notCached }
        } catch {
            if !readyAtUpload, fresh {
                await Task.detached { _ = try? await ad("POST", "/v4/magnet/delete", form: ["id": String(id)]) }.value
            }
            throw error
        }
        if files.isEmpty {
            let f = try await ad("POST", "/v4/magnet/files", form: ["id[]": String(id)])
            if let entry = f.list("magnets").first(where: { $0.int("id") == id }) { files = Self.adFlatten(entry["files"]) }
        }
        guard !files.isEmpty else { throw DebridError.noVideoFile }
        let entries = files.map { DebridFilePicker.Entry(name: $0.str("path") ?? "", size: $0.int64("size") ?? 0) }
        guard let at = DebridFilePicker.pick(entries, hint) else { throw DebridError.noVideoFile }
        guard let hosted = files[at].str("link")?.nilIfBlank else { throw DebridError.linkFailure }
        var unlocked = try await ad("POST", "/v4/link/unlock", form: ["link": hosted])
        if let delayed = unlocked.int("delayed"), delayed > 0 {
            for _ in 0..<12 {
                try await Self.pause(2500)
                let r = try await ad("POST", "/v4/link/delayed", form: ["id": String(delayed)])
                if r.int("status") == 2 { unlocked["link"] = r.str("link"); break }
                if r.int("status") == 3 { throw DebridError.linkFailure }
            }
        }
        guard let url = unlocked.str("link").flatMap(URL.init(string:)) else { throw DebridError.linkFailure }
        return DebridLink(url: url, filename: unlocked.str("filename") ?? (entries[at].name as NSString).lastPathComponent)
    }

    /// Flattens AllDebrid's file tree (`n` name, `s` size, `l` link, `e` children) into path/size/link rows.
    private static func adFlatten(_ tree: Any?, _ prefix: String = "") -> [[String: Any]] {
        guard let nodes = tree as? [[String: Any]] else { return [] }
        var out: [[String: Any]] = []
        for node in nodes {
            let path = prefix + (node.str("n") ?? "")
            if let children = node["e"] {
                out += adFlatten(children, path + "/")
            } else if let link = node.str("l") {
                out.append(["path": path, "size": node["s"] ?? 0, "link": link])
            }
        }
        return out
    }

    private func ad(_ method: String, _ path: String, form: [String: String]? = nil) async throws -> [String: Any] {
        let sep = path.contains("?") ? "&" : "?"
        let (data, status) = try await send(method, "https://api.alldebrid.com\(path)\(sep)agent=Harbor", bearer: true, form: form)
        if status == 429 { throw DebridError.rateLimited }
        let body = Self.object(data)
        guard body.str("status") == "success" else {
            let e = body.dict("error")
            let code = e.str("code") ?? ""
            if code.hasPrefix("AUTH") || status == 401 { throw DebridError.unauthorized }
            if code.contains("PREMIUM") || code.contains("SUBSCRIPTION") || code.contains("TRIAL") { throw DebridError.notPremium }
            if code.isEmpty, (500..<600).contains(status) { throw DebridError.unavailable }
            throw DebridError.provider(e.str("message").map { "AllDebrid: \($0)" } ?? "AllDebrid returned an unexpected answer (\(status)).")
        }
        return body.dict("data")
    }

    // MARK: Premiumize

    private func pmLink(_ magnet: String, _ hint: DebridFileHint) async throws -> DebridLink {
        let direct: [String: Any]
        do { direct = try await pm("POST", "/transfer/directdl", form: ["src": magnet]) }
        catch DebridError.provider { throw DebridError.notCached }
        let content = direct.list("content")
        guard !content.isEmpty else { throw DebridError.notCached }
        let entries = content.map { DebridFilePicker.Entry(name: $0.str("path") ?? "", size: $0.int64("size") ?? 0) }
        guard let at = DebridFilePicker.pick(entries, hint) else { throw DebridError.noVideoFile }
        let file = content[at]
        // The original file; `stream_link` is a deprecated, transcoded copy and only a last resort.
        let raw = file.str("link")?.nilIfBlank ?? file.str("stream_link")?.nilIfBlank
        guard let url = raw.flatMap(URL.init(string:)) else { throw DebridError.linkFailure }
        return DebridLink(url: url, filename: (entries[at].name as NSString).lastPathComponent)
    }

    private func pm(_ method: String, _ path: String, form: [String: String]? = nil) async throws -> [String: Any] {
        let sep = path.contains("?") ? "&" : "?"
        let k = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? key
        let (data, status) = try await send(method, "https://www.premiumize.me/api\(path)\(sep)apikey=\(k)", bearer: false, form: form)
        if status == 429 { throw DebridError.rateLimited }
        if status == 401 || status == 403 { throw DebridError.unauthorized }
        if status == 502 || status == 503 || status == 504 { throw DebridError.unavailable }
        let body = Self.object(data)
        if body.str("status") == "error" || !(200..<300).contains(status) {
            let message = body.str("message") ?? ""
            let lower = message.lowercased()
            let code = (body.str("code") ?? "").lowercased()
            if code.contains("auth") || lower.contains("not logged in") || lower.contains("not_logged_in")
                || lower.contains("apikey") || lower.contains("invalid api") || lower.contains("auth") { throw DebridError.unauthorized }
            if lower.contains("premium") || lower.contains("expired") || code.contains("premium") { throw DebridError.notPremium }
            if lower.contains("rate limit") || lower.contains("too many") { throw DebridError.rateLimited }
            throw DebridError.provider(message.isEmpty ? "Premiumize returned an error (\(status))." : "Premiumize: \(message)")
        }
        return body
    }

    // MARK: Debrid-Link

    private func dlLink(_ magnet: String, _ hint: DebridFileHint) async throws -> DebridLink {
        var info = try await dl("POST", "/seedbox/add", form: ["url": magnet, "async": "true"]).dict("value")
        let id = try info.str("id").orThrow(.linkFailure)
        func ready(_ i: [String: Any]) -> Bool { i.int("status") == 6 || i.int("downloadPercent") == 100 }
        do {
            var attempt = 0
            while !ready(info), attempt < 8 {
                attempt += 1
                try Task.checkCancellation()
                if info.int("status") == 100 { throw DebridError.provider("Debrid-Link couldn't process this torrent.") }
                try await Self.pause(900)
                let r = try await dl("GET", "/seedbox/list?ids=\(id)")
                if let next = r.list("value").first(where: { $0.str("id") == id }) ?? (r["value"] as? [String: Any]) { info = next }
            }
            guard ready(info) else { throw DebridError.notCached }
        } catch {
            await Task.detached { _ = try? await dl("DELETE", "/seedbox/\(id)/remove") }.value
            throw error
        }
        let files = info.list("files")
        let entries = files.map { DebridFilePicker.Entry(name: $0.str("name") ?? "", size: $0.int64("size") ?? 0) }
        guard let at = DebridFilePicker.pick(entries, hint) else { throw DebridError.noVideoFile }
        guard let url = files[at].str("downloadUrl").flatMap(URL.init(string:)) else { throw DebridError.linkFailure }
        return DebridLink(url: url, filename: (entries[at].name as NSString).lastPathComponent)
    }

    private func dl(_ method: String, _ path: String, form: [String: String]? = nil) async throws -> [String: Any] {
        let (data, status) = try await send(method, "https://debrid-link.com/api/v2\(path)", bearer: true, form: form)
        let body = Self.object(data)
        let code = body.str("error") ?? ""
        if (200..<300).contains(status), body["success"] as? Bool != false { return body }
        let text = "\(code) \(body.str("error_description") ?? "") \(body.str("message") ?? "")"
        let premium = text.range(of: "subscription|premium|notDebrid|freeServerOverload", options: [.regularExpression, .caseInsensitive]) != nil
        if code == "badToken" || code == "hiddenToken" || code == "expiredToken" { throw DebridError.unauthorized }
        if code == "floodDetected" { throw DebridError.rateLimited }
        switch status {
        case 401, 403: throw premium ? DebridError.notPremium : DebridError.unauthorized
        case 402: throw DebridError.notPremium
        case 429: throw DebridError.rateLimited
        case 502, 503, 504: throw DebridError.unavailable
        default:
            if premium { throw DebridError.notPremium }
            throw DebridError.provider(code.isEmpty ? "Debrid-Link returned an error (\(status))." : "Debrid-Link: \(body.str("error_description") ?? code)")
        }
    }

    // MARK: Transport

    private static func pause(_ ms: Int) async throws {
        try await Task.sleep(for: .milliseconds(Int(Double(ms) * pauseScale)))
    }

    private static func malformed(_ name: String) -> DebridError {
        .provider("\(name) sent an answer Pier couldn't read. Try again in a moment.")
    }

    private func send(_ method: String, _ string: String, bearer: Bool, form: [String: String]?,
                      json: [String: Any]? = nil) async throws -> (Data, Int) {
        var string = string
        #if DEBUG
        string = DebridPretend.address(string)
        #endif
        guard let url = URL(string: string) else { throw DebridError.linkFailure }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if bearer { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        if let form {
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-._~")
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.httpBody = form.sorted { $0.key < $1.key }.map { k, v in
                "\(k.addingPercentEncoding(withAllowedCharacters: allowed) ?? k)=\(v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v)"
            }.joined(separator: "&").data(using: .utf8)
        } else if let json {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: json)
        }
        do {
            let (data, response) = try await Self.session.data(for: req)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch is CancellationError {
            throw CancellationError()
        } catch let e as URLError where e.code == .cancelled {
            throw CancellationError()
        } catch {
            throw DebridError.network(error.localizedDescription)
        }
    }

    private static func object(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private static func isoDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}

/// Chooses the file to play out of a torrent's listing. Follows desktop's `pickEpisodeFile`:
/// an episode is matched by what the file names say, never by "largest file".
enum DebridFilePicker {
    struct Entry { var name: String; var size: Int64 }
    typealias Span = (season: Int, episode: Int, end: Int)

    private static let videoExtensions: Set<String> = ["mkv", "mp4", "avi", "m4v", "webm", "ts", "mov", "wmv", "m2ts", "mpg", "mpeg", "flv"]

    static func isVideo(_ name: String) -> Bool {
        videoExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    private static func segments(_ name: String) -> [String] {
        name.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init)
    }

    private static func base(_ name: String) -> String { segments(name).last ?? name }

    private static func rx(_ pattern: String) -> NSRegularExpression {
        (try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])) ?? NSRegularExpression()
    }

    private static func groups(_ r: NSRegularExpression, _ s: String) -> [Int]? {
        guard let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).flatMap { Int(s[$0]) } ?? 0 }
    }

    private static func test(_ r: NSRegularExpression, _ s: String) -> Bool {
        r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    // S01E01-S02E02 · S01E05E06 / S01E05-E06 · S01E05-06 · 1x05-06
    private static let ranges: [(NSRegularExpression, cross: Bool)] = [
        (rx(#"(?:^|[^a-z0-9])s(\d{1,3})[ ._-]*e(\d{1,4})\s*-\s*s(\d{1,3})[ ._-]*e(\d{1,4})(?!\d)"#), true),
        (rx(#"(?:^|[^a-z0-9])s(\d{1,3})[ ._-]*e(\d{1,4})[ ._-]*e(\d{1,4})(?!\d)"#), false),
        (rx(#"(?:^|[^a-z0-9])s(\d{1,3})[ ._-]*e(\d{1,4})-(\d{1,4})(?!\d|[a-z])"#), false),
        (rx(#"(?:^|[^a-z0-9])(\d{1,3})x(\d{1,4})-(\d{1,4})(?!\d|[a-z])"#), false),
    ]
    private static let singles = [
        rx(#"(?:^|[^a-z0-9])s(\d{1,3})[ ._-]*e(\d{1,4})(?!\d)"#),
        rx(#"(?:^|[^a-z0-9])(\d{1,3})x(\d{1,4})(?!\d)"#),
        rx(#"(?:^|[^a-z0-9])season[ ._-]*(\d{1,3})[ ._-]*(?:episode|ep)[ ._-]*(\d{1,4})(?!\d)"#),
    ]
    private static let explicit = rx(#"(?:^|[^a-z0-9])s(\d{1,3})[ ._-]*e(\d{1,4})(?!\d)"#)
    private static let seasonDir = rx(#"^(?:season|s)[ ._-]*0*(\d{1,3})$"#)
    private static let bareEpisode = rx(#"^(?:e|ep|episode)?[ ._-]*0*(\d{1,4})(?=$|[ ._-])"#)
    private static let extensionTail = rx(#"\.[a-z0-9]{2,4}$"#)

    /// The first range notation in the text, valid or not.
    private static func range(_ text: String) -> (span: Span, valid: Bool)? {
        for (r, cross) in ranges {
            guard let g = groups(r, text) else { continue }
            let season = g[0], episode = g[1], end = cross ? g[3] : g[2]
            let crossSeason = cross && g[0] != g[2]
            return ((season, episode, end), !crossSeason && season > 0 && episode > 0 && end > episode)
        }
        return nil
    }

    private static func parseSpan(_ text: String) -> Span? {
        if let r = range(text) { return r.valid ? r.span : nil }
        for r in singles {
            if let g = groups(r, text), g[0] > 0, g[1] > 0 { return (g[0], g[1], g[1]) }
        }
        return nil
    }

    /// A range that names no single trustworthy episode (cross-season, reversed, several SxxEyy tokens).
    private static func isRejected(_ name: String) -> Bool {
        let b = base(name)
        if parseSpan(b) != nil { return false }
        if let r = range(b), !r.valid { return true }
        return explicit.numberOfMatches(in: b, range: NSRange(b.startIndex..., in: b)) >= 2
    }

    /// Episodes a file covers, e.g. "S02E05", "2x05", "S01E01-E03", or a bare "03.mkv" inside "Season 2/".
    static func span(in name: String) -> Span? {
        var parts = segments(name)
        let b = parts.popLast() ?? name
        if let s = parseSpan(b) { return s }
        if isRejected(b) { return nil }
        let stem = extensionTail.stringByReplacingMatches(in: b, range: NSRange(b.startIndex..., in: b), withTemplate: "")
        guard let dir = parts.last?.trimmingCharacters(in: .whitespaces),
              let season = groups(seasonDir, dir)?.first, let episode = groups(bareEpisode, stem)?.first,
              season > 0, episode > 0 else { return nil }
        return (season, episode, episode)
    }

    private static func explicitEpisode(_ name: String) -> (Int, Int)? {
        groups(explicit, base(name)).map { ($0[0], $0[1]) }
    }

    private static func contains(_ s: Span, _ season: Int, _ episode: Int) -> Bool {
        s.season == season && episode >= s.episode && episode <= s.end
    }

    /// True when the file is named as the wanted episode.
    static func names(_ name: String, season: Int, episode: Int) -> Bool {
        if let s = span(in: name) { return contains(s, season, episode) }
        if isRejected(name) { return false }
        let ss = String(format: "%02d", season), ee = String(format: "%02d", episode)
        let loose = rx("s0*\(season)[^0-9]?e0*\(episode)(?![0-9])|(?<![A-Za-z0-9])\(ss)\(ee)(?![0-9])|\\b\(season)x0*\(episode)(?![0-9])")
        return test(loose, base(name))
    }

    private static func namesOther(_ name: String, _ season: Int, _ episode: Int) -> Bool {
        if let s = span(in: name) { return !contains(s, season, episode) }
        if isRejected(name) { return true }
        if let e = explicitEpisode(name) { return e.0 != season || e.1 != episode }
        return false
    }

    private static func hasEvidence(_ name: String) -> Bool {
        span(in: name) != nil || explicitEpisode(name) != nil || isRejected(name)
    }

    /// Same torrent file: equal paths, or one is the other's tail after a "/".
    static func sameFile(_ a: String, _ b: String) -> Bool {
        func norm(_ s: String) -> String {
            var t = s.precomposedStringWithCanonicalMapping.replacingOccurrences(of: "\\", with: "/").lowercased()
            while t.hasPrefix("/") { t.removeFirst() }
            return t
        }
        let x = norm(a), y = norm(b)
        if x.isEmpty || y.isEmpty { return false }
        return x == y || x.hasSuffix("/" + y) || y.hasSuffix("/" + x)
    }

    /// The short preview some releases bring along, by its name or its folder.
    private static func isSample(_ name: String) -> Bool {
        name.range(of: "(^|[^a-z])samples?([^a-z]|$)", options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func pick(_ files: [Entry], _ hint: DebridFileHint) -> Int? {
        let all = files.indices.filter { isVideo(files[$0].name) }
        guard !all.isEmpty else { return nil }
        // A sample only counts when there is nothing else.
        let features = all.filter { !isSample(files[$0].name) }, videos = features.isEmpty ? all : features
        // An episode with no season given is taken as season 1 (anime addons often omit it).
        let wanted: (season: Int, episode: Int)? = hint.episode.map { (hint.season ?? 1, $0) }

        // The addon's index counts the torrent's files; when it also named the file, the name decides.
        var idx = hint.fileIdx
        if let name = hint.fileName?.nilIfBlank {
            let hits = files.indices.filter { sameFile(files[$0].name, name) }
            idx = hits.count == 1 ? hits[0] : nil
            // A movie keeps the addon's index when the name gives no answer.
            if idx == nil, wanted == nil { idx = hint.fileIdx }
        }
        let indexed = idx.flatMap { videos.contains($0) ? $0 : nil }

        guard let wanted else {
            if let indexed { return indexed }
            // The main feature.
            return videos.max { files[$0].size < files[$1].size }
        }

        if let indexed, names(files[indexed].name, season: wanted.season, episode: wanted.episode) { return indexed }
        if let hit = videos.first(where: { names(files[$0].name, season: wanted.season, episode: wanted.episode) }) { return hit }

        // Absolute-numbered and single-episode releases name no season: a lone video, or the addon's
        // file in a release where nothing is numbered, still counts. Otherwise give up rather than
        // play the wrong episode.
        let unnumbered = videos.count == 1 || !videos.contains { hasEvidence(files[$0].name) }
        func plausible(_ i: Int) -> Bool {
            unnumbered && !isRejected(files[i].name) && !namesOther(files[i].name, wanted.season, wanted.episode)
        }
        if let indexed, plausible(indexed) { return indexed }
        if videos.count == 1, plausible(videos[0]) { return videos[0] }
        // An episode may have the word in its own title.
        return all.first { names(files[$0].name, season: wanted.season, episode: wanted.episode) }
    }
}

// MARK: Lenient JSON access

extension Dictionary where Key == String, Value == Any {
    func str(_ k: String) -> String? { self[k] as? String }
    func int(_ k: String) -> Int? {
        if let n = self[k] as? NSNumber { return n.intValue }
        return (self[k] as? String).flatMap(Int.init)
    }
    func int64(_ k: String) -> Int64? {
        if let n = self[k] as? NSNumber { return n.int64Value }
        return (self[k] as? String).flatMap(Int64.init)
    }
    func double(_ k: String) -> Double? {
        if let n = self[k] as? NSNumber { return n.doubleValue }
        return (self[k] as? String).flatMap(Double.init)
    }
    func dict(_ k: String) -> [String: Any] { self[k] as? [String: Any] ?? [:] }
    func list(_ k: String) -> [[String: Any]] { self[k] as? [[String: Any]] ?? [] }
}

private extension Optional {
    func orThrow(_ error: DebridError) throws -> Wrapped {
        guard let self else { throw error }
        return self
    }
}
