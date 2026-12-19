import Foundation
import Observation

// Public lists of add-ons that other people made, for every app Pier can run add-ons of. Read live when a page opens.
// The same file in the iPhone and Apple TV apps. Adding one, and whether it was added, is up to each app.

enum CommunityKind: String, CaseIterable, Sendable { case video, anime, manga, comics, books, sites }

/// One add-on in one of the lists.
struct CommunityAddon: Identifiable, Hashable, Sendable {
    /// "<list id>|<entry id>"
    let id: String
    let entryId: String, name: String, family: String
    let icon: URL?
    let kinds: [CommunityKind]
    /// Lower-case codes. "multi" for many, nothing when the list doesn't say.
    let languages: [String]
    let author: String?, site: String?, summary: String?
    let adult: Bool
    let listAddress: String
    /// What adding by link takes for just this one, where there is such a link. Else the list's.
    let address: String
    /// "seanime-manga", "grayjay", or the format of its `ForeignEntry`.
    let format: String
}

@MainActor @Observable
final class CommunityLists {
    static let shared = CommunityLists()
    /// For `search`: the device's language, English, and add-ons in many languages.
    nonisolated static let mine = "mine"

    private(set) var addons: [CommunityAddon] = []
    private(set) var loading = false
    /// The names of the lists that did not answer.
    private(set) var failed: [String] = []

    @ObservationIgnored private var held: [String: Held] = [:]
    @ObservationIgnored private var missing: Set<String> = []
    @ObservationIgnored private var entries: [String: ForeignEntry] = [:]
    @ObservationIgnored private var words: [String: String] = [:]
    @ObservationIgnored private var running: [String: Task<Void, Never>] = [:]

    private init() {}

    // MARK: Asking

    /// Reads the lists that can hold these kinds, or all of them. What is less than a day old is kept, unless forced.
    /// After a failure, `force` asks only the lists that did not answer.
    func load(force: Bool = false, kinds: [CommunityKind]? = nil) async {
        let wanted = List.all.filter { l in l.canRun && (kinds.map { k in l.kinds.contains { k.contains($0) } } ?? true) }
        let again = wanted.filter { missing.contains($0.id) }
        let due = force ? (again.isEmpty ? wanted : again) : wanted.filter { l in
            held[l.id].map { Date().timeIntervalSince($0.date) >= Self.day } ?? true
        }
        for list in due where running[list.id] == nil {
            running[list.id] = Task {
                let found = await Self.read(list, force: force)
                if let found { held[list.id] = found; missing.remove(list.id) } else { missing.insert(list.id) }
                running[list.id] = nil
                rebuild()
            }
        }
        loading = !running.isEmpty
        // The page that asked may close; the next one finds the answer.
        for list in wanted { await running[list.id]?.value }
    }

    /// The lists that did not answer and could hold these kinds.
    func failed(for kinds: [CommunityKind]) -> [String] {
        List.all.filter { l in failed.contains(l.name) && l.kinds.contains { kinds.contains($0) } }.map(\.name)
    }

    /// `language` is a code from `languages(kind:)`, `CommunityLists.mine`, or nil for every language.
    func search(_ text: String, kind: CommunityKind?, language: String?, adult: Bool) -> [CommunityAddon] {
        let asked = Self.fold(text).split(whereSeparator: \.isWhitespace)
        let codes: Set<String>? = language == Self.mine ? [Self.base(Locale.preferredLanguages.first ?? "en"), "en"] : language.map { [Self.base($0)] }
        return addons.filter { a in
            guard adult || !a.adult, kind.map(a.kinds.contains) ?? true else { return false }
            if let codes, !a.languages.isEmpty, !a.languages.contains("multi"), !a.languages.contains(where: { codes.contains(Self.base($0)) }) { return false }
            guard !asked.isEmpty else { return true }
            let words = words[a.id] ?? ""
            return asked.allSatisfy { words.contains($0) }
        }
    }

    /// The languages there are to choose from, without their regions: "pt" stands for "pt-br" too.
    func languages(kind: CommunityKind?) -> [String] {
        var found: Set<String> = []
        for a in addons where kind.map(a.kinds.contains) ?? true { for l in a.languages where l != "multi" { found.insert(Self.base(l)) } }
        return found.sorted()
    }

    /// The list's own entry, ready for `ForeignAddons.add(_:from:)` with `listAddress`. Its `key` is the added add-on's id.
    /// Nil for "seanime-manga" and "grayjay", which are added by their `address`.
    func entry(_ addon: CommunityAddon) -> ForeignEntry? { entries[addon.id] }

    // MARK: Putting together

    private func rebuild() {
        var all: [CommunityAddon] = [], known: Set<String> = [], kept: [String: ForeignEntry] = [:]
        for list in List.all {
            for row in held[list.id]?.rows ?? [] where !row.marks.contains(where: known.contains) {
                known.formUnion(row.marks)
                all.append(row.addon)
                kept[row.addon.id] = row.entry
            }
        }
        words = Dictionary(all.map { a in
            (a.id, Self.fold(([a.name, a.family, a.author ?? "", a.site ?? ""] + a.languages.flatMap(Self.names)).joined(separator: " ")))
        }, uniquingKeysWith: { x, _ in x })
        entries = kept
        addons = all
        failed = List.all.filter { missing.contains($0.id) }.map(\.name)
        loading = !running.isEmpty
    }

    private struct Row: Sendable { var addon: CommunityAddon; var entry: ForeignEntry?; var marks: [String] }
    private struct Held: Sendable { var date: Date; var rows: [Row] }

    nonisolated private static let day: TimeInterval = 86_400

    nonisolated private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
    nonisolated private static func base(_ code: String) -> String { code.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { $0.lowercased() } ?? code }
    nonisolated private static func names(_ code: String) -> [String] {
        if code == "multi" { return ["multi", "multiple languages"] }
        let plain = base(code)
        return [code] + [Locale(identifier: "en"), Locale.current, Locale(identifier: plain)].compactMap { $0.localizedString(forLanguageCode: plain) }
    }

    // MARK: The lists

    private struct List: Sendable {
        enum Shape: Sendable { case seanime, aidoku, other, grayjay }
        var id: String, name: String, family: String, address: String, shape: Shape, kinds: [CommunityKind]

        /// Not every system can run Aidoku's sources.
        var canRun: Bool { shape != .aidoku || ForeignAidoku.canRun }

        static let all: [List] = [
            .init(id: "seanime-contributions", name: "Seanime Contributions", family: "Seanime", address: "https://raw.githubusercontent.com/Seanime-contributions/Seanime-Providers/HEAD/marketplace/main.json", shape: .seanime, kinds: [.manga, .comics, .anime]),
            .init(id: "seanime-marketplace", name: "Seanime Marketplace", family: "Seanime", address: "https://raw.githubusercontent.com/Bas1874/Seanime-Marketplace/HEAD/Marketplace/Main.json", shape: .seanime, kinds: [.manga, .comics, .anime]),
            .init(id: "seanime-official", name: "Seanime", family: "Seanime", address: "https://raw.githubusercontent.com/5rahim/seanime-extensions/main/marketplace.json", shape: .seanime, kinds: [.manga, .comics, .anime]),
            .init(id: "aidoku", name: "Aidoku", family: "Aidoku", address: "https://aidoku-community.github.io/sources/index.min.json", shape: .aidoku, kinds: [.manga, .comics]),
            .init(id: "mangayomi", name: "Mangayomi", family: "Mangayomi", address: "https://raw.githubusercontent.com/mangayomi-forked/mangayomi-extensions/HEAD/index.json", shape: .other, kinds: [.manga, .comics]),
            .init(id: "mangayomi-swak", name: "Mangayomi Swak", family: "Mangayomi", address: "https://raw.githubusercontent.com/Swakshan/mangayomi-swak-extensions/HEAD/index.json", shape: .other, kinds: [.manga, .comics]),
            .init(id: "lnreader", name: "LNReader", family: "LNReader", address: "https://raw.githubusercontent.com/LNReader/lnreader-plugins/plugins/v3.0.0/.dist/plugins.min.json", shape: .other, kinds: [.books]),
            .init(id: "nuvio", name: "Nuvio", family: "Nuvio", address: "https://raw.githubusercontent.com/tapframe/nuvio-providers/main/manifest.json", shape: .other, kinds: [.video, .anime]),
            .init(id: "nuvio-yoru", name: "Nuvio Yoru", family: "Nuvio", address: "https://raw.githubusercontent.com/yoruix/nuvio-providers/main/manifest.json", shape: .other, kinds: [.video, .anime]),
            .init(id: "grayjay", name: "Grayjay", family: "Grayjay", address: "https://plugins.grayjay.app/", shape: .grayjay, kinds: [.sites]),
        ]
    }

    // MARK: Reading one

    nonisolated private static let web = ForeignWeb(limit: ForeignWeb.limit("lnreader"))
    nonisolated private static let formats = ForeignFormats(source: { script("addon-formats") }, aidoku: { script("aidoku-host") })
    nonisolated private static func script(_ name: String) -> String? {
        (Bundle.main.url(forResource: name, withExtension: "js", subdirectory: "AddonFormats") ?? Bundle.main.url(forResource: name, withExtension: "js"))
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    nonisolated private static func file(_ list: List) -> URL? {
        guard let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("community-lists", isDirectory: true) else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(list.id + ".json")
    }

    /// Nil when it did not answer and there is no older copy either.
    nonisolated private static func read(_ list: List, force: Bool) async -> Held? {
        let file = file(list)
        let date = file.flatMap { (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date }
        let kept = file.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        if !force, let date, let kept, (0..<day).contains(Date().timeIntervalSince(date)), let rows = await rows(kept, list) { return Held(date: date, rows: rows) }
        if let text = try? await fetch(list), let rows = await rows(text, list) {
            if let file { try? Data(text.utf8).write(to: file, options: .atomic) }
            return Held(date: Date(), rows: rows)
        }
        // An old copy is better than none. It is asked for again the next time a page opens.
        if let kept, let rows = await rows(kept, list) { return Held(date: .distantPast, rows: rows) }
        return nil
    }

    nonisolated private static func fetch(_ list: List) async throws -> String {
        let text = try await download(list.address)
        return list.shape == .grayjay ? try await sites(in: text) : text
    }
    nonisolated private static func download(_ address: String) async throws -> String {
        let answer = try await web.send(.init(url: address, headers: ["Cache-Control": "no-cache"], timeout: 20))
        guard answer.isOK else { throw ForeignError(message: "That link answered with an error (\(answer.status)).") }
        return answer.text
    }

    nonisolated private static func rows(_ text: String, _ list: List) async -> [Row]? {
        guard let json = ForeignJSON.parse(Data(text.utf8)) else { return nil }
        var rows: [Row] = []
        switch list.shape {
        case .grayjay:
            rows = json.array.compactMap { site($0, list) }
        case .seanime:
            guard !json.array.isEmpty, let found = try? await formats.entries(in: text, at: list.address) else { return nil }
            let streams = Dictionary(found.map { ("\($0.format)|\($0.id)", $0) }, uniquingKeysWith: { x, _ in x })
            rows = json.array.compactMap { raw in
                guard raw["brokenTag"]?.isTrue != true, raw["deprecatedTag"]?.isTrue != true, let id = raw["id"]?.text else { return nil }
                switch raw["type"]?.text {
                case "manga-provider": return manga(raw, list)
                case "onlinestream-provider": return streams["seanime-stream|" + id].flatMap { row($0, raw, list) }
                case "anime-torrent-provider": return streams["seanime-torrent|" + id].flatMap { row($0, raw, list) }
                default: return nil
                }
            }
        case .aidoku, .other:
            guard let found = try? await formats.entries(in: text, at: list.address), !found.isEmpty else { return nil }
            // Sources for Aidoku before 0.7 are built in a way Pier can't run.
            let old = list.shape == .aidoku ? Set((json["sources"]?.array ?? json.array).filter {
                $0["minAppVersion"]?.text?.compare("0.7", options: .numeric) == .orderedAscending
            }.compactMap { $0["id"]?.text }) : []
            rows = found.compactMap { old.contains($0.id) ? nil : row($0, nil, list) }
        }
        // Two kinds of add-on in one list can share an id.
        var seen: Set<String> = []
        return rows.compactMap { r in
            if seen.insert(r.addon.id).inserted { return r }
            var r = r
            r.addon = copy(r.addon, id: r.addon.id + "|" + r.addon.format)
            return seen.insert(r.addon.id).inserted ? r : nil
        }
    }

    /// One that the app's own reader of other apps' lists understood.
    nonisolated private static func row(_ e: ForeignEntry, _ raw: ForeignJSON?, _ list: List) -> Row? {
        guard e.problem == nil, let kind = e.kind else { return nil }
        let about = e.description ?? "", isSite = about.hasPrefix("http")
        let site = raw?["website"]?.text ?? e.module?["baseUrl"]?.text ?? (isSite ? about : nil)
        let kinds: [CommunityKind] = switch kind {
        case .manga: [ComicSource.isComic(name: e.name, site: site, about: about) ? .comics : .manga]
        case .novels: [.books]
        case .streams: e.animeOnly ? [.anime] : fold(e.name + " " + about).contains("anime") ? [.video, .anime] : [.video]
        }
        let own = e.format == "aidoku" ? e.codeUrl : list.shape == .seanime ? e.manifestUrl : nil
        let addon = CommunityAddon(id: list.id + "|" + e.id, entryId: e.id, name: e.name, family: list.family, icon: picture(e.icon), kinds: kinds,
                                   languages: codes(e.lang), author: e.author, site: site, summary: isSite || about.isEmpty ? nil : about,
                                   adult: e.nsfw || isAdult(e.name + " " + about),
                                   listAddress: list.address, address: own ?? list.address, format: e.format)
        // Mangayomi's ids start with a mark of the list they are in.
        let id = e.format == "mangayomi" && e.id.hasPrefix("my-") ? String(e.id.dropFirst(12)) : e.id
        return Row(addon: addon, entry: e, marks: marks(e.format, id, own))
    }

    /// Manga made for Seanime is read by each app's own store, so it has no entry.
    nonisolated private static func manga(_ raw: ForeignJSON, _ list: List) -> Row? {
        guard let id = raw["id"]?.text, let name = raw["name"]?.text, let address = raw["manifestURI"]?.text, address.hasPrefix("https://"),
              ["javascript", "typescript"].contains(raw["language"]?.text?.lowercased() ?? "javascript"),
              id.range(of: "^[A-Za-z][A-Za-z0-9-]{1,38}[A-Za-z0-9]$", options: .regularExpression) != nil else { return nil }
        let about = raw["description"]?.text, site = raw["website"]?.text
        let addon = CommunityAddon(id: list.id + "|" + id, entryId: id, name: name, family: list.family, icon: picture(raw["icon"]?.text),
                                   kinds: [ComicSource.isComic(name: name, site: site, about: about) ? .comics : .manga],
                                   languages: codes([raw["lang"]?.text].compactMap { $0 }), author: raw["author"]?.text, site: site, summary: about,
                                   adult: raw["nsfw"]?.isTrue == true || isAdult(name + " " + id + " " + (about ?? "")),
                                   listAddress: list.address, address: address, format: "seanime-manga")
        return Row(addon: addon, entry: nil, marks: marks("seanime-manga", id, address))
    }

    nonisolated private static func marks(_ format: String, _ id: String, _ address: String?) -> [String] {
        [format + "|" + id.lowercased()] + (address.map { [format + "@" + $0.lowercased().replacingOccurrences(of: "/refs/heads/", with: "/")] } ?? [])
    }
    nonisolated private static func copy(_ a: CommunityAddon, id: String) -> CommunityAddon {
        CommunityAddon(id: id, entryId: a.entryId, name: a.name, family: a.family, icon: a.icon, kinds: a.kinds, languages: a.languages, author: a.author,
                       site: a.site, summary: a.summary, adult: a.adult, listAddress: a.listAddress, address: a.address, format: a.format)
    }
    nonisolated private static func isAdult(_ text: String) -> Bool { text.range(of: "hentai|sukebei|nsfw|porn|18\\+", options: [.regularExpression, .caseInsensitive]) != nil }
    nonisolated private static func picture(_ address: String?) -> URL? { address.flatMap { $0.hasPrefix("http") ? URL(string: $0) : nil } }

    nonisolated private static let codesByName: [String: String] = {
        let english = Locale(identifier: "en")
        return Dictionary(Locale.LanguageCode.isoLanguageCodes.compactMap { c in english.localizedString(forLanguageCode: c.identifier).map { ($0.lowercased(), c.identifier) } },
                          uniquingKeysWith: { x, y in x.count <= y.count ? x : y })
    }()
    /// Lists give codes, regions and now and then a language's English name.
    nonisolated private static func codes(_ raw: [String]) -> [String] {
        var seen: Set<String> = []
        return raw.map { l in
            let code = l.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "_", with: "-")
            return ["all", "multi", "multiple", "various"].contains(code) ? "multi" : codesByName[code] ?? code
        }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    // MARK: Grayjay

    /// Grayjay has a page instead of a list. This makes a list of it: what each site's own file says about it.
    nonisolated private static func sites(in page: String) async throws -> String {
        let pattern = try NSRegularExpression(pattern: "grayjay://plugin/(https://[^\"'<>\\s]+Config\\.json)")
        var links: [String] = []
        for m in pattern.matches(in: page, range: NSRange(page.startIndex..., in: page)) {
            if let r = Range(m.range(at: 1), in: page), !links.contains(String(page[r])) { links.append(String(page[r])) }
        }
        guard !links.isEmpty else { throw ForeignError(message: "There is nothing on that page.") }
        let rows = await withTaskGroup(of: (Int, ForeignJSON?).self) { group in
            for (i, link) in links.prefix(100).enumerated() { group.addTask { (i, await describe(link)) } }
            var found: [(Int, ForeignJSON?)] = []
            for await one in group { found.append(one) }
            return found.sorted { $0.0 < $1.0 }.compactMap(\.1)
        }
        return ForeignJSON.array(rows).json
    }
    /// Nil when Pier lacks something the site needs.
    nonisolated private static func describe(_ link: String) async -> ForeignJSON? {
        // "…/Youtube/YoutubeConfig.json", for when its own file can't be read now.
        let name = link.split(separator: "/").last.map { String($0.dropLast("Config.json".count)) } ?? link
        guard let text = try? await download(link), let found = try? await formats.call("grayjayRead", [text, link]),
              let json = ForeignJSON.parse(Data(found.utf8)), let config = json["config"] else {
            return .object(["address": .string(link), "name": .string(name)])
        }
        guard json["missingPackages"]?.array.isEmpty != false else { return nil }
        return .object(["address": .string(link), "name": .text(config["name"]?.text ?? name), "author": .text(config["author"]?.text),
                        "about": .text(config["description"]?.text), "icon": .text(config["icon"]?.text), "site": .text(config["platformUrl"]?.text)])
    }
    nonisolated private static func site(_ json: ForeignJSON, _ list: List) -> Row? {
        guard let address = json["address"]?.text, let name = json["name"]?.text else { return nil }
        let addon = CommunityAddon(id: list.id + "|" + address, entryId: address, name: name, family: list.family, icon: picture(json["icon"]?.text), kinds: [.sites],
                                   languages: [], author: json["author"]?.text, site: json["site"]?.text, summary: json["about"]?.text, adult: false,
                                   listAddress: list.address, address: address, format: "grayjay")
        return Row(addon: addon, entry: nil, marks: marks("grayjay", address, nil))
    }
}
