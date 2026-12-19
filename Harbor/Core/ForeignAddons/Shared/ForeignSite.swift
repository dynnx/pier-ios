import CryptoKit
import Foundation
import Security

// Video sites made for the Grayjay app. Like the rest of this folder it knows nothing of the app around it: the app keeps
// the list of sites and their files, and draws what comes back.

/// One added video site.
struct ForeignSite: Codable, Hashable, Identifiable, Sendable {
    /// What its file says, without the long parts only running it needs. Those are in `File`.
    var config: ForeignJSON
    /// Where that file is.
    var address: String
    var isSigned: Bool
    /// As the site wants them: "true", "0" for the first choice, or plain text. Only those that were changed.
    var settings: [String: String] = [:]
    var isOn = true
    /// The version its address offers, when that is newer.
    var update: String?

    var id: String { config["id"]?.text ?? address }
    var name: String { config["name"]?.text ?? "Video site" }
    var author: String? { config["author"]?.text }
    var about: String? { config["description"]?.text }
    var icon: String? { config["icon"]?.text }
    var website: String? { config["platformUrl"]?.text }
    var version: String { config["version"]?.text ?? "" }
    var usesSignIn: Bool { config["usesSignIn"]?.isTrue == true }
    var usesCaptcha: Bool { config["usesCaptcha"]?.isTrue == true }
    /// The addresses it may contact, in words.
    var reaches: [String] { (config["allowUrls"]?.array ?? []).compactMap(\.text).map(Self.words) }

    static func words(_ rule: String) -> String {
        rule.lowercased() == "everywhere" ? "Any address on the internet" : rule.hasPrefix(".") ? "\(rule.dropFirst()) and everything under it" : rule
    }
    /// For file names. Two sites never share one, whatever they call themselves.
    static func fileName(_ id: String) -> String { SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined() }

    /// What running it takes. It can be downloaded again, as long as it still comes from the same author.
    struct File: Codable, Sendable {
        var config: ForeignJSON
        var script: String
        var fields: [Field] { (config["settings"]?.array ?? []).compactMap(Field.init) }
    }

    /// One of the site's own settings.
    struct Field: Hashable, Identifiable, Sendable {
        enum Kind: String, Sendable { case toggle, choice, text, heading }
        var key: String, name: String, about: String?, kind: Kind, fallback: String, options: [String]
        /// Only shown while this other setting is on.
        var needs: String?
        var warning: String?
        var id: String { kind == .heading ? "#" + name : key }

        init?(_ json: ForeignJSON) {
            guard let kind = json["kind"]?.text.flatMap(Kind.init(rawValue:)) else { return nil }
            self.kind = kind
            key = json["key"]?.text ?? ""
            name = json["name"]?.text ?? key
            about = json["description"]?.text
            fallback = json["fallback"]?.text ?? ""
            options = (json["options"]?.array ?? []).compactMap(\.text)
            needs = json["needs"]?.text
            warning = json["warning"]?.text
        }
    }

    /// A site that could be added, or a newer version of one that is there. Nothing of it has run.
    struct Offer: Identifiable, Sendable {
        var site: ForeignSite
        var file: File
        /// It can load more code from its addresses and run that too.
        var runsFetchedCode: Bool
        /// Addresses the version that is there didn't name.
        var newAddresses: [String]
        /// Nil when it isn't added yet.
        var installedVersion: String?
        var isNewer: Bool
        var id: String { site.id + site.version }
    }
    struct Entry: Hashable, Identifiable, Sendable {
        var name: String, address: String, about: String?, icon: String?
        var id: String { address }
    }
    enum Found: Sendable { case offer(Offer), list([Entry]) }
}

/// Reads links to video sites and checks what they lead to.
struct ForeignSites: Sendable {
    let formats: ForeignFormats
    let web: ForeignWeb

    /// What `look` says when an address has nothing to do with video sites.
    static let notOne = "That address is not a video site or a list of them."

    private func ask(_ name: String, _ arguments: String...) async throws -> ForeignJSON {
        ForeignJSON.parse(Data(try await formats.call(name, arguments).utf8)) ?? .null
    }

    /// What is at an address. `text` is what came from there, if it was downloaded already. A list leads to more addresses.
    func look(_ link: String, text: String? = nil, installed: [ForeignSite]) async throws -> ForeignSite.Found {
        // Only https, whatever the link said.
        guard let address = try await formats.call("grayjayLink", [link]).nonEmpty else { throw ForeignError(message: "That is not a web address.") }
        let held: String
        if let text, address == link { held = text } else { held = try await download(address).text }
        let found: ForeignJSON
        do { found = try await ask("grayjayRead", held, address) } catch let e as ForeignError where e.message.contains("not-a-config") {
            throw ForeignError(message: Self.notOne)
        }
        if found["kind"]?.text == "list" {
            return .list((found["entries"]?.array ?? []).compactMap { e in
                e["configUrl"]?.text.map { ForeignSite.Entry(name: e["name"]?.text ?? $0, address: $0, about: e["description"]?.text, icon: e["icon"]?.text) }
            })
        }
        guard let config = found["config"], let scriptUrl = config["scriptUrl"]?.text else { throw ForeignError(message: Self.notOne) }
        let missing = (found["missingPackages"]?.array ?? []).compactMap(\.text)
        guard missing.isEmpty else { throw ForeignError(message: "This site needs something Pier does not have: \(missing.joined(separator: ", ")).") }
        let answer = try await download(scriptUrl)
        let isSigned = try await checkSignature(of: answer.body, config)
        let file = ForeignSite.File(config: config, script: ForeignWeb.text(answer.body, type: nil))
        var short = config.object
        for key in ["raw", "changelog", "settings"] { short[key] = nil }
        var site = ForeignSite(config: .object(short), address: address, isSigned: isSigned)
        var offer = ForeignSite.Offer(site: site, file: file, runsFetchedCode: try await formats.call("grayjayRunsFetchedCode", [config.json, file.script]) == "true",
                                      newAddresses: [], isNewer: false)
        if let old = installed.first(where: { $0.id == site.id }) {
            let change = try await ask("grayjayCompare", old.config.json, old.address, site.config.json, address)
            guard change["sameAuthor"]?.isTrue == true else {
                throw ForeignError(message: "\(old.name) is already added from someone else. Remove it first if you want this one.")
            }
            site.settings = old.settings
            site.isOn = old.isOn
            offer.site = site
            offer.newAddresses = (change["newAddresses"]?.array ?? []).compactMap(\.text).map(ForeignSite.words)
            offer.installedVersion = old.version
            offer.isNewer = change["newer"]?.isTrue == true
        }
        return .offer(offer)
    }

    /// The newer version at a site's own address, when there is one.
    func update(_ site: ForeignSite) async throws -> ForeignSite.Offer? {
        guard case .offer(let offer) = try await look(site.address, installed: [site]), offer.installedVersion != nil, offer.isNewer else { return nil }
        return offer
    }
    /// The version number alone, without downloading the script.
    func newerVersion(of site: ForeignSite) async -> String? {
        guard let text = try? await download(site.address).text, let config = try? await ask("grayjayRead", text, site.address)["config"], config["id"]?.text == site.id,
              let change = try? await ask("grayjayCompare", site.config.json, site.address, config.json, site.address), change["newer"]?.isTrue == true else { return nil }
        return config["version"]?.text
    }
    /// Its files once more, when the app lost them. Anything the viewer hasn't agreed to is refused.
    func files(of site: ForeignSite) async throws -> ForeignSite.Offer {
        guard case .offer(let offer) = try await look(site.address, installed: [site]), offer.installedVersion != nil, offer.newAddresses.isEmpty else {
            throw ForeignError(message: "\(site.name) has changed since you added it. Update it to go on.")
        }
        return offer
    }

    private func download(_ address: String) async throws -> ForeignWeb.Answer {
        let answer = try await web.send(.init(url: address, headers: ["Cache-Control": "no-cache"], timeout: 40))
        guard answer.isOK else { throw ForeignError(message: "That address answered with an error (\(answer.status)).") }
        return answer
    }

    /// False without a signature. Throws when there is one and it doesn't fit.
    private func checkSignature(of script: Data, _ config: ForeignJSON) async throws -> Bool {
        let mark = try await ask("grayjaySignature", config.json)
        if mark["state"]?.text == "unsigned" { return false }
        var bare = script
        while bare.last == 10 { bare.removeLast() }
        guard mark["state"]?.text == "check", let key = mark["publicKey"]?.text.flatMap({ Data(base64Encoded: $0) }), let signature = mark["signature"]?.text.flatMap({ Data(base64Encoded: $0) }),
              let made = SecKeyCreateWithData(key as CFData, [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary, nil),
              [script, bare].contains(where: { SecKeyVerifySignature(made, .rsaSignatureMessagePKCS1v15SHA512, $0 as CFData, signature as CFData, nil) }) else {
            throw ForeignError(message: "The site's code does not match its signature. Someone may have changed it, so Pier did not add it.")
        }
        return true
    }

    /// Runs a site. `file` gives its files, `state` what it asked to have kept, and `keep` is told when that changes.
    /// What is kept can hold visitor keys, so it belongs in a private file, never in a log.
    func runner(_ site: ForeignSite, file: @escaping @Sendable () async throws -> ForeignSite.File, state: @escaping @Sendable () -> String?,
                keep: @escaping @Sendable (String) -> Void) -> ForeignSiteRunner {
        let (formats, web, allowed) = (formats, web, (site.config["allowUrls"] ?? .array([])).json)
        let plugin = ForeignPlugin(patience: 75, idle: 900) {
            let file = try await file()
            let meta = ForeignJSON.object(["config": file.config, "settings": .object(site.settings.mapValues(ForeignJSON.string)), "savedState": .text(state())])
            return try await ForeignScript(name: site.name, script: formats.call("grayjayCompose", [file.script, meta.json]), web: web,
                                           rules: .init(allows: { (try? await formats.call("grayjayAllowed", [$0, allowed])) == "true" }))
        }
        return ForeignSiteRunner(plugin: plugin, keep: keep)
    }
}

// MARK: What a site shows

struct ForeignSitePerson: Hashable, Sendable {
    var name: String, url: String?, icon: String?, followers: Int?
    init?(_ json: ForeignJSON?) {
        guard let json, let name = json["name"]?.text else { return nil }
        (self.name, url, icon, followers) = (name, json["url"]?.text, json["icon"]?.text, json["subscribers"]?.count)
    }
    /// Their channel, as far as it is known before it is opened.
    var channel: ForeignSiteItem? {
        url.flatMap { ForeignSiteItem(.object(["type": .string("channel"), "url": .string($0), "name": .string(name), "icon": .text(icon)])) }
    }
}

/// A video, a channel, a playlist, or something Harbor can only name.
struct ForeignSiteItem: Hashable, Identifiable, Sendable {
    enum Kind: String, Sendable { case video, post, article, playlist, web, nested, locked, channel }
    var kind: Kind, url: String, name: String, picture: String?, banner: String?, person: ForeignSitePerson?, date: Date?
    /// Seconds.
    var duration: Double?
    var views: Int?, isLive: Bool, count: Int?, followers: Int?, about: String?
    var id: String { kind.rawValue + url }
    /// Whether choosing it leads anywhere in Harbor.
    var opens: Bool { [.video, .playlist, .channel].contains(kind) }

    init?(_ json: ForeignJSON) {
        guard let kind = json["type"]?.text.flatMap(Kind.init(rawValue:)), let url = json["url"]?.text ?? json["id"]?.text else { return nil }
        (self.kind, self.url) = (kind, url)
        name = json["name"]?.text ?? "Untitled"
        // The smallest that is sharp enough on a card, or else the largest.
        let pictures = (json["pictures"]?.array ?? []).compactMap { p in p["url"]?.text.map { (url: $0, quality: p["quality"]?.number ?? 0) } }.sorted { $0.quality < $1.quality }
        picture = json["icon"]?.text ?? (pictures.first { $0.quality >= 360 } ?? pictures.last)?.url
        banner = json["banner"]?.text
        person = ForeignSitePerson(json["author"])
        date = json["date"]?.number.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
        duration = json["duration"]?.number.flatMap { $0 > 0 ? $0 : nil }
        views = json["views"]?.count
        isLive = json["live"]?.isTrue == true
        count = json["count"]?.count
        followers = json["subscribers"]?.count
        about = json["description"]?.text
    }
}

struct ForeignSitePage: Sendable {
    var items: [ForeignSiteItem] = []
    /// What `next` wants for the following page. Nil at the end.
    var pager: String?
    init() {}
    init(_ json: ForeignJSON?) {
        var seen: Set<String> = []
        items = (json?["items"]?.array ?? []).compactMap(ForeignSiteItem.init).filter { seen.insert($0.id).inserted }
        pager = json?["more"]?.isTrue == true ? json?["pager"]?.text : nil
    }
    /// Adds the following page. A site that keeps answering with the same things has come to its end.
    mutating func add(_ next: ForeignSitePage) {
        let held = Set(items.map(\.id)), new = next.items.filter { !held.contains($0.id) }
        items += new
        pager = new.isEmpty ? nil : next.pager
    }
}

struct ForeignSiteAbilities: Sendable {
    var home = false, search = false, channels = false, channel = false, playlist = false, related = false
    init() {}
    init(_ json: ForeignJSON) {
        func has(_ name: String) -> Bool { json[name]?.isTrue == true }
        (home, search, channels, channel, playlist, related) = (has("home"), has("search"), has("searchChannels"), has("channel"), has("playlist"), has("related"))
    }
}

struct ForeignSiteStream: Hashable, Sendable {
    enum Kind: String, Sendable { case hls, dash, video, audio, raw, protected }
    var kind: Kind, url: URL?, name: String, height: Int, bitrate: Double, isMP4: Bool, first: Bool, original: Bool, headers: [String: String]
    var throughPlugin: Bool, needsBrowser: Bool, isLive: Bool

    init?(_ json: ForeignJSON) {
        guard let kind = json["kind"]?.text.flatMap(Kind.init(rawValue:)) else { return nil }
        self.kind = kind
        let address = json["url"]?.text ?? ""
        url = ForeignWeb.address(address)
        name = json["name"]?.text ?? ""
        height = json["height"]?.count ?? 0
        bitrate = json["bitrate"]?.number ?? 0
        let form = "\(json["container"]?.text ?? "") \(json["codec"]?.text ?? "")".lowercased()
        isMP4 = ["mp4", "m4a", "aac"].contains(where: form.contains) || ["mp4", "m4a"].contains(url?.pathExtension.lowercased())
        first = json["priority"]?.isTrue == true
        original = json["original"]?.isTrue == true
        headers = (json["headers"]?.object ?? [:]).compactMapValues(\.text).filter { !$0.key.contains { $0.isNewline } && !$0.value.contains { $0.isNewline } }
        throughPlugin = json["throughPlugin"]?.isTrue == true
        needsBrowser = json["needsBrowser"]?.isTrue == true
        isLive = json["live"]?.isTrue == true
    }
    /// The player opens streams itself, and only on the public web.
    var plays: Bool {
        ![.raw, .protected].contains(kind) && !throughPlugin && !needsBrowser && url?.host.map { ForeignWeb.isPublic(host: $0) } == true
    }
}

struct ForeignSiteSubtitle: Hashable, Identifiable, Sendable {
    var id: Int, name: String, url: String?, language: String?, format: String
    /// What a file of it is called. WebVTT unless it says otherwise.
    var fileType: String { format.contains("ttml") ? "ttml" : format.contains("srt") || format.contains("subrip") ? "srt" : format.contains("ass") || format.contains("ssa") ? "ass" : "vtt" }
}

/// Everything about one video.
struct ForeignSiteVideo: Sendable {
    /// Something the player can open, with its sound beside it when the site splits them.
    struct Choice: Hashable, Identifiable, Sendable {
        var label: String, url: URL, sound: URL?, headers: [String: String], isLive: Bool, isSound = false
        var id: String { label }
    }
    var item: ForeignSiteItem
    var likes: Int?
    var subtitles: [ForeignSiteSubtitle]
    /// For `subtitle`.
    var session: String
    /// Best first.
    var choices: [Choice]
    /// Why there is nothing to play, when there isn't.
    var problem: String?

    init?(_ json: ForeignJSON) {
        guard let item = ForeignSiteItem(json) else { return nil }
        self.item = item
        likes = json["rating"]?["likes"]?.count
        session = json["session"]?.text ?? ""
        subtitles = (json["subtitles"]?.array ?? []).compactMap { s in
            s["index"]?.count.map { ForeignSiteSubtitle(id: $0, name: s["name"]?.text ?? s["language"]?.text ?? "Subtitles", url: s["inside"]?.isTrue == true ? nil : s["url"]?.text,
                                                         language: s["language"]?.text, format: (s["format"]?.text ?? "").lowercased()) }
        }
        let streams = (json["streams"]?.array ?? []).compactMap(ForeignSiteStream.init), sounds = (json["audio"]?.array ?? []).compactMap(ForeignSiteStream.init)
        choices = Self.choices(streams, sounds)
        if choices.isEmpty {
            let all = streams + sounds
            problem = all.contains(where: \.needsBrowser) ? "This site only plays in a real web browser, so Pier can't play it."
                : all.contains { $0.kind == .protected } ? "This video is copy protected, so Pier can't play it."
                : all.isEmpty ? "The site gave no video to play here." : "This video comes in a form Pier's player can't open yet."
        }
    }

    private static func choices(_ streams: [ForeignSiteStream], _ sounds: [ForeignSiteStream]) -> [Choice] {
        /// An HLS or DASH address holds every quality at once, so it counts as 1080 unless it says.
        func height(_ s: ForeignSiteStream) -> Int { s.height > 0 ? s.height : s.kind == .hls || s.kind == .dash ? 1080 : 0 }
        func rank(_ s: ForeignSiteStream) -> [Double] {
            [s.isLive ? 1 : 0, s.first ? 1 : 0, Double(height(s)), s.kind == .hls ? 2 : s.kind == .dash ? 1 : 0, s.isMP4 ? 1 : 0, s.bitrate]
        }
        func sound(_ list: [ForeignSiteStream], beside video: ForeignSiteStream?) -> ForeignSiteStream? {
            func rank(_ s: ForeignSiteStream) -> [Double] { [s.original ? 1 : 0, s.first ? 1 : 0, video.map { $0.isMP4 == s.isMP4 ? 1 : 0 } ?? 0, s.bitrate] }
            return list.filter(\.plays).max { rank($0).lexicographicallyPrecedes(rank($1)) }
        }
        var out: [Choice] = []
        for s in streams.filter({ $0.plays && $0.kind != .audio }).sorted(by: { rank($1).lexicographicallyPrecedes(rank($0)) }) {
            let label = s.height > 0 ? "\(s.height)p" : s.kind == .video ? s.name.nonEmpty ?? "Auto" : "Auto"
            guard let url = s.url, !out.contains(where: { $0.label == label }) else { continue }
            let beside = s.kind == .video ? sound(sounds, beside: s) : nil
            out.append(Choice(label: label, url: url, sound: beside?.url, headers: s.headers.merging(beside?.headers ?? [:]) { mine, _ in mine }, isLive: s.isLive))
        }
        if out.isEmpty, let s = sound(sounds + streams.filter { $0.kind == .audio }, beside: nil), let url = s.url {
            out.append(Choice(label: "Sound", url: url, sound: nil, headers: s.headers, isLive: s.isLive, isSound: true))
        }
        return out
    }
}

/// One site, running.
final class ForeignSiteRunner: Sendable {
    private let plugin: ForeignPlugin
    private let keep: @Sendable (String) -> Void
    fileprivate init(plugin: ForeignPlugin, keep: @escaping @Sendable (String) -> Void) { self.plugin = plugin; self.keep = keep }

    private func ask(_ method: String, _ question: [String: ForeignJSON] = [:]) async throws -> ForeignJSON {
        let answer: ForeignJSON
        do { answer = try await plugin.ask(method, limit: plugin.patience) { _ in [.object(question)] } } catch let e as ForeignError where e.timedOut {
            throw ForeignError(message: "The site took too long, so Pier stopped it.", timedOut: true)
        }
        if let state = answer["state"]?.text { keep(state) }
        if answer["ok"]?.isTrue == true { return answer["value"] ?? .null }
        throw Self.problem(answer["error"])
    }

    /// The site's reason in plain words. Its own are in English at best and often code.
    private static func problem(_ error: ForeignJSON?) -> ForeignError {
        let type = error?["type"]?.text ?? "", said = error?["message"]?.text ?? ""
        switch type {
        case "ScriptLoginRequiredException", "LoginRequiredException": return ForeignError(message: "The site wants you to sign in for this. Pier can't sign in to video sites.")
        case "CaptchaRequiredException", "ScriptCaptchaRequiredException": return ForeignError(message: "The site wants to check that you are a person. Pier can't do that check.")
        case "AgeException", "ScriptAgeException": return ForeignError(message: "The site has an age limit on this and wants you to sign in.")
        case "UnavailableException", "ScriptUnavailableException": return ForeignError(message: "The site says this is not available.")
        case "NotSupported": return ForeignError(message: "This site can't do that.")
        case "Expired": return ForeignError(message: "This list has been open for a while. Load it again to go on.")
        default:
            #if DEBUG
            print("[Site] \(type): \(said.prefix(300))")
            #endif
            if said.contains("not-allowed") { return ForeignError(message: "The site's code tried to reach an address it did not list, so Pier stopped it.") }
            return ForeignError(message: "Pier could not read the site. It may have changed, or it may not answer right now.")
        }
    }

    func abilities() async throws -> ForeignSiteAbilities { ForeignSiteAbilities(try await ask("info")) }
    func home() async throws -> ForeignSitePage { ForeignSitePage(try await ask("home")) }
    func search(_ text: String) async throws -> ForeignSitePage { ForeignSitePage(try await ask("search", ["query": .string(text)])) }
    func channels(_ text: String) async throws -> ForeignSitePage { ForeignSitePage(try await ask("searchChannels", ["query": .string(text)])) }
    func channel(_ url: String) async throws -> ForeignSiteItem? { ForeignSiteItem(try await ask("channel", ["url": .string(url)])) }
    func channelVideos(_ url: String) async throws -> ForeignSitePage { ForeignSitePage(try await ask("channelContents", ["url": .string(url)])) }
    func playlist(_ url: String) async throws -> ForeignSitePage { ForeignSitePage(try await ask("playlist", ["url": .string(url)])["page"]) }
    func related(_ url: String) async throws -> ForeignSitePage { ForeignSitePage(try await ask("related", ["url": .string(url)])) }
    func next(_ pager: String) async throws -> ForeignSitePage { ForeignSitePage(try await ask("next", ["pager": .string(pager)])) }
    func video(_ url: String) async throws -> ForeignSiteVideo {
        guard let video = ForeignSiteVideo(try await ask("details", ["url": .string(url)])) else { throw ForeignError(message: "Pier could not read the site. It may have changed, or it may not answer right now.") }
        return video
    }
    /// The text of a subtitle the site doesn't have an address for.
    func subtitle(_ id: Int, of video: ForeignSiteVideo) async throws -> String { try await ask("subtitle", ["session": .string(video.session), "index": .number(id)]).text ?? "" }
}

private extension String { var nonEmpty: String? { isEmpty ? nil : self } }
private extension ForeignJSON {
    var count: Int? { number.flatMap { $0.isFinite && $0 >= 0 && $0 < 1e15 ? Int($0) : nil } }
}
