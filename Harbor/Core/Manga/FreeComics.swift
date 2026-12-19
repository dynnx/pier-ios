import Foundation

// Public domain comics of the 1940s and 50s from the Internet Archive, and the rule for which sources hold comics.
// The same file in the iPhone and Apple TV apps.

struct FreeComicsClient: Sendable {
    struct Title: Hashable, Identifiable, Sendable { let id: String, name: String; let year: Int?; let cover: URL }
    struct Issue: Hashable, Identifiable, Sendable { let id: String, name: String }
    struct Failure: LocalizedError, Sendable { let message: String; var errorDescription: String? { message } }

    static let sourceId = "free-comics"
    static let sourceName = "Free comics"
    static let about = "Public domain comics from the Internet Archive."
    static let pageSize = 50

    /// The most opened first; no words for everything. Pages count from one.
    func search(_ words: String, page: Int) async throws -> [Title] {
        guard let address = Self.searchAddress(words, page: page) else { return [] }
        return Self.titles(try await read(address))
    }

    func issues(of identifier: String) async throws -> [Issue] { Self.issues(try await item(identifier)) }

    func pages(identifier: String, issue: String) async throws -> [URL] {
        let pages: [URL]
        if Self.isArchive(issue) {
            guard let address = Self.file(identifier, issue, "") else { throw Failure(message: "This comic isn't there any more.") }
            pages = Self.pages(inListing: String(decoding: try await load(address), as: UTF8.self))
        } else {
            let item = try await item(identifier)
            if issue == Self.loosePictures {
                pages = Self.pictures(item).compactMap { Self.file(identifier, $0) }
            } else {
                guard let address = Self.pagesAddress(identifier, issue, item: item) else { throw Failure(message: "This comic isn't there any more.") }
                pages = Self.pages(try await read(address))
            }
        }
        guard !pages.isEmpty else { throw Failure(message: "The Internet Archive has no pages for this one.") }
        return pages
    }

    // MARK: Addresses

    /// Only these two collections: the general ones hold uploads nobody had the right to share. Nil when there is nothing to search for.
    static func searchAddress(_ words: String, page: Int) -> URL? {
        let plain = words.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
        guard !plain.isEmpty || words.allSatisfy(\.isWhitespace) else { return nil }
        var c = URLComponents(string: "https://archive.org/advancedsearch.php")!
        c.queryItems = [.init(name: "q", value: "collection:(fawcett-comics OR ace-comics) AND mediatype:texts" + (plain.isEmpty ? "" : " AND title:(\(plain))")),
                        .init(name: "fl[]", value: "identifier"), .init(name: "fl[]", value: "title"), .init(name: "fl[]", value: "year"),
                        .init(name: "sort[]", value: "downloads desc"), .init(name: "rows", value: String(pageSize)), .init(name: "page", value: String(max(1, page))),
                        .init(name: "output", value: "json")]
        return c.url
    }

    /// The server can change, so this is asked for anew each time a comic opens.
    static func pagesAddress(_ identifier: String, _ issue: String, item: [String: Any]) -> URL? {
        guard let server = item["server"] as? String, let dir = item["dir"] as? String, server.range(of: "^[a-z0-9.-]+\\.archive\\.org$", options: .regularExpression) != nil else { return nil }
        var c = URLComponents()
        (c.scheme, c.host, c.path) = ("https", server, "/BookReader/BookReaderJSIA.php")
        c.queryItems = [.init(name: "id", value: identifier), .init(name: "itemPath", value: dir), .init(name: "server", value: server),
                        .init(name: "format", value: "json"), .init(name: "subPrefix", value: issue)]
        // URLComponents leaves "+" alone, and the server reads it as a space.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url
    }

    // MARK: Answers

    static func titles(_ json: [String: Any]) -> [Title] {
        ((json["response"] as? [String: Any])?["docs"] as? [[String: Any]] ?? []).compactMap { d in
            guard let id = d["identifier"] as? String, let cover = cover(id) else { return nil }
            return Title(id: id, name: text(d["title"]) ?? id, year: text(d["year"]).flatMap { Int($0.prefix(4)) }, cover: cover)
        }
    }
    static func cover(_ identifier: String) -> URL? {
        identifier.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed).flatMap { URL(string: "https://archive.org/services/img/" + $0) }
    }

    /// The whole item is one comic, kept as a picture for each page.
    static let loosePictures = "*"
    /// A comic the archive's reader has no scan data for; the archive opens the file itself.
    static func isArchive(_ issue: String) -> Bool { [".cbz", ".cbr"].contains { issue.lowercased().hasSuffix($0) } }

    /// One item can hold a single comic or dozens. The archive's reader opens each that has scan data; where nothing has
    /// any, the comic files are opened instead, or the pictures when there are only those.
    static func issues(_ item: [String: Any]) -> [Issue] {
        let names = (item["files"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        let scans = Set(names.compactMap { name in ["_scandata.xml", "_page_numbers.json"].first(where: name.hasSuffix).map { String(name.dropLast($0.count)) } })
            .subtracting([""])
        var ids = inOrder(Array(scans))
        if ids.isEmpty { ids = inOrder(names.filter(isArchive)) }
        if ids.isEmpty, !pictures(item).isEmpty { ids = [loosePictures] }
        if ids.count == 1, let title = text((item["metadata"] as? [String: Any])?["title"]) { return [Issue(id: ids[0], name: title)] }
        return ids.map { id in
            let file = id.split(separator: "/").last.map(String.init) ?? id
            let name = (isArchive(id) ? String(file.dropLast(4)) : file).split { "_- ".contains($0) }.joined(separator: " ")
            return Issue(id: id, name: name)
        }
    }

    static func pages(_ json: [String: Any]) -> [URL] {
        let spreads = ((json["data"] as? [String: Any])?["brOptions"] as? [String: Any])?["data"] as? [[[String: Any]]] ?? []
        return spreads.joined().compactMap { p in
            guard let uri = p["uri"] as? String, uri.hasPrefix("https://") else { return nil }
            // The smallest picture that still is a thousand points wide.
            let width = (p["width"] as? NSNumber)?.intValue ?? 0
            let scale = [4, 2].first { width / $0 >= 1000 } ?? 1
            return URL(string: uri + "&scale=\(scale)&rotate=0")
        }
    }

    private static func inOrder(_ names: [String]) -> [String] {
        names.sorted { $0.compare($1, options: [.numeric, .caseInsensitive]) == .orderedAscending }
    }
    private static func isPicture(_ name: String) -> Bool {
        let name = name.lowercased()
        return [".jpg", ".jpeg", ".png", ".gif", ".webp"].contains(where: name.hasSuffix) && !name.contains("_thumb.") && !name.contains("__macosx")
    }
    static func pictures(_ item: [String: Any]) -> [String] {
        inOrder((item["files"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.filter(isPicture))
    }

    /// A file of an item; a last empty part lists what is inside a comic file.
    static func file(_ identifier: String, _ parts: String...) -> URL? {
        let path = ([identifier] + parts).map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? $0 }.joined(separator: "/")
        return URL(string: "https://archive.org/download/" + path)
    }
    static func pages(inListing html: String) -> [URL] {
        let links = html.components(separatedBy: "href=\"//archive.org/download/").dropFirst().compactMap { $0.split(separator: "\"").first.map { $0.replacingOccurrences(of: "&amp;", with: "&") } }
        return inOrder(links.filter { isPicture($0) }).compactMap { URL(string: "https://archive.org/download/" + $0) }
    }

    private static func text(_ v: Any?) -> String? {
        let s = (v as? String) ?? (v as? NSNumber)?.stringValue ?? (v as? [Any])?.first.flatMap { $0 as? String }
        return s.flatMap { $0.isEmpty ? nil : $0 }
    }

    private func item(_ identifier: String) async throws -> [String: Any] {
        guard let path = identifier.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed), let url = URL(string: "https://archive.org/metadata/" + path) else { throw Failure(message: "This comic isn't there any more.") }
        return try await read(url)
    }
    private func read(_ url: URL) async throws -> [String: Any] {
        let data = try await load(url)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Self.silent }
        return json
    }
    private static let silent = Failure(message: "The Internet Archive isn't answering right now.")
    private func load(_ url: URL) async throws -> Data {
        let (data, answer) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 40))
        guard (200..<300).contains((answer as? HTTPURLResponse)?.statusCode ?? 0) else { throw Self.silent }
        return data
    }
}

/// What a source holds, as far as its name and words say. The reader can set it by hand.
enum ComicSource {
    private static let known: Set<String> = ["batcave", "readcomiconline", "readcomicsonline"]

    /// Groups and webtoon sites with "comics" in their name are manga.
    static func isComic(name: String, site: String?, about: String?) -> Bool {
        let host = site.flatMap { URL(string: $0)?.host }?.lowercased().split(separator: ".").map(String.init) ?? []
        if known.contains(name.lowercased().filter { $0.isLetter || $0.isNumber }) || host.contains(where: known.contains) { return true }
        let words = Set((about ?? "").lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        return !words.isDisjoint(with: ["comic", "comics"]) && !words.isDisjoint(with: ["reader", "western", "american", "marvel", "dc"])
    }
}
