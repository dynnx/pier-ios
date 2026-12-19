import Foundation
import SQLite3

/// Reads the library out of another manga app's backup. The desktop app has the same readers, and both are held to the
/// files in its tests/fixtures/manga-import.
enum MangaBackupReader {
    private typealias V = ImportValue
    private typealias Row = ImportValue.Row

    /// What a backup may unpack to, so that a broken or hostile one can't fill the memory.
    static let maxUnpacked = 400 << 20

    /// Goes by what is in the file, since people rename them.
    static func read(_ data: Data) throws -> ImportedLibrary {
        guard data.count <= maxUnpacked else { throw ImportProblem.tooBig }
        let head = [UInt8](data.prefix(8))
        if Gzip.isGzipped(data) { return try mihon(unpacked(data)) }
        if head.starts(with: [0x50, 0x4B, 3, 4]) { return try zip(data) }
        if head.starts(with: Array("bplist".utf8)) {
            guard let value = try? PropertyListSerialization.propertyList(from: data, format: nil) else { throw ImportProblem.damaged }
            return try object(value)
        }
        if head.first == UInt8(ascii: "{") || head.first == 0xEF { return try object(V.json(data)) }
        // Mihon's first field, a list of titles.
        if head.first == 0x0A { return try mihon(data) }
        throw ImportProblem.unknown
    }

    private static func unpacked(_ data: Data) throws -> Data {
        guard data.count >= 18 else { throw ImportProblem.damaged }
        // The last four bytes say how long the content is.
        let size = data.suffix(4).reversed().reduce(0) { $0 << 8 | Int($1) }
        guard size <= maxUnpacked else { throw ImportProblem.tooBig }
        guard let out = try? Gzip.inflate(data, limit: size), out.count == size else { throw ImportProblem.damaged }
        return out
    }

    /// The files of a zip that are asked for, by their name without folders.
    private static func files(_ data: Data, _ isWanted: (String) -> Bool) throws -> [String: Data] {
        guard let archive = ZipArchive(data: data) else { throw ImportProblem.damaged }
        var out: [String: Data] = [:], total = 0
        for path in archive.names where !path.hasPrefix("__MACOSX/") {
            let name = String(path[(path.lastIndex(of: "/").map(path.index(after:)) ?? path.startIndex)...])
            guard isWanted(name) else { continue }
            guard let file = archive.data(path, limit: maxUnpacked - total) else { throw ImportProblem.damaged }
            total += file.count
            out[name] = file
        }
        return out
    }

    private static func zip(_ data: Data) throws -> ImportedLibrary {
        let files = try files(data) { $0 == "contents.zip" || kotatsuFiles.contains($0) || paperbackList($0) != nil || $0.hasSuffix(".db") }
        if let inner = files["contents.zip"] { return try tachimanga(inner) }
        if files["favourites"] != nil || files["history"] != nil { return try kotatsu(files) }
        if files.keys.contains(where: { paperbackList($0) != nil }) { return try paperback(files) }
        guard let database = files.first(where: { $0.key.hasSuffix(".db") })?.value else { throw ImportProblem.unknown }
        // Mangayomi can lock its backups with a password, and then this isn't JSON.
        guard database.first == UInt8(ascii: "{") else { throw ImportProblem.locked }
        return try object(V.json(database))
    }

    private static func object(_ value: Any?) throws -> ImportedLibrary {
        let row = V.row(value)
        if row["library"] is [Any], row["manga"] is [Any] { return aidoku(row) }
        if row["manga"] is [Any], row["chapters"] != nil, row["library"] == nil { return mangayomi(row) }
        throw ImportProblem.unknown
    }

    // MARK: Mihon

    /// Mihon's backup, which Komikku, TachiyomiSY, Yokai and Suwayomi write too.
    private static func mihon(_ data: Data) throws -> ImportedLibrary {
        let backup = try ProtobufMessage(data)
        // A manga points at its category by the category's place in the order, not by its id.
        let categories = Dictionary(try backup.messages(2).map { ($0.number(2) ?? 0, V.words($0.text(1))) }) { $1 }
        let titles = try backup.messages(1).compactMap { one -> ImportedManga? in
            let title = V.words(one.text(3))
            guard !title.isEmpty else { return nil }
            var out = ImportedManga(title: title)
            for row in try one.messages(16) where row.number(4) ?? 0 != 0 {
                // Newer backups say the number as text, older ones as a float. Below 0 is "not known".
                let told = row.text(15)
                out.chapter = V.higher(out.chapter, V.chapter(told.isEmpty ? row.number(9) ?? 0 : told))
            }
            for row in try one.messages(18) {
                // The numbers Mihon gives the sites it tracks on; its forks and Suwayomi use the same.
                guard let site = row.number(1), site == 1 || site == 2 else { continue }
                let held = row.number(3) ?? 0, id = V.wholeID(held != 0 ? held : row.number(100))
                if site == 2 { out.al = id ?? out.al } else { out.mal = id ?? out.mal }
                if id != nil, let read = V.chapter(row.number(6)), read > 0 { out.chapter = V.higher(out.chapter, read) }
            }
            out.altTitles = V.names(title, one.texts(114))
            out.cover = V.cover(one.text(9))
            out.readAt = try one.messages(104).map { V.moment($0.number(2)) }.max() ?? 0
            out.addedAt = V.moment(one.number(13))
            out.categories = V.names("", try one.numbers(17).map { categories[$0] })
            out.saved = one.number(100) != 0
            return out
        }
        guard !titles.isEmpty || !categories.isEmpty else { throw ImportProblem.unknown }
        return ImportedLibrary(app: "Mihon", titles: titles)
    }

    // MARK: Aidoku

    private static func aidoku(_ backup: Row) -> ImportedLibrary {
        func key(_ one: Row, _ id: String = "mangaId") -> String { V.id(one["sourceId"]) + "\n" + V.id(one[id]) }
        let shelves = Dictionary(V.rows(backup["library"]).map { (key($0), $0) }) { $1 }
        let chapters = Dictionary(V.rows(backup["chapters"]).map { (key($0) + "\n" + V.id($0["id"]), $0["chapter"]) }) { $1 }
        let history = V.grouped(V.rows(backup["history"])) { key($0) }
        let tracked = V.grouped(V.rows(backup["trackItems"])) { key($0) }
        let titles = V.rows(backup["manga"]).compactMap { one -> ImportedManga? in
            let name = key(one, "id"), title = V.words(one["title"]), shelf = shelves[name], read = history[name] ?? []
            guard !title.isEmpty, shelf != nil || !read.isEmpty else { return nil }
            func site(_ id: String) -> Int? { V.wholeID(tracked[name]?.first { $0["trackerId"] as? String == id }?["id"]) }
            var out = ImportedManga(title: title, cover: V.cover(one["cover"]), al: site("anilist"), mal: site("myanimelist"))
            for entry in read {
                if V.isOn(entry["completed"]) { out.chapter = V.higher(out.chapter, V.chapter(chapters[name + "\n" + V.id(entry["chapterId"])] ?? nil)) }
                out.readAt = max(out.readAt, V.moment(entry["dateRead"], seconds: true))
            }
            out.addedAt = V.moment(shelf?["dateAdded"], seconds: true)
            out.categories = V.names("", shelf?["categories"] as? [Any] ?? [])
            out.saved = shelf != nil
            return out
        }
        return ImportedLibrary(app: "Aidoku", titles: titles)
    }

    // MARK: Paperback

    /// Which list a file of the backup is part of. A long list goes on in files numbered -2, -3 and so on.
    private static func paperbackList(_ name: String) -> String? {
        ["LIBRARY_MANGA", "MANGA_INFO", "SOURCE_MANGA", "CHAPTER", "CHAPTER_PROGRESS_MARKER"].first { list in
            guard name.hasPrefix("__\(list)_V4") else { return false }
            let rest = name.dropFirst(list.count + 5)
            return rest.isEmpty || (rest.hasPrefix("-") && Int(rest.dropFirst()) ?? 0 > 0)
        }
    }

    private static func paperback(_ files: [String: Data]) throws -> ImportedLibrary {
        var lists: [String: [Row]] = [:]
        for (name, data) in files.sorted(by: { $0.key.localizedStandardCompare($1.key) == .orderedAscending }) {
            guard let list = paperbackList(name) else { continue }
            // These come without an order of their own.
            lists[list, default: []] += V.row(try V.json(data)).sorted { $0.key < $1.key }.map { V.row($0.value) }
        }
        guard let infos = lists["MANGA_INFO"], !infos.isEmpty else { throw ImportProblem.unknown }
        func seconds(_ value: Any?) -> Double { value is NSNumber ? V.moment(V.number(value).map { $0 + Date.timeIntervalBetween1970AndReferenceDate }, seconds: true) : 0 }
        let shelves = Dictionary((lists["LIBRARY_MANGA"] ?? []).map { (V.id($0["id"]), $0) }) { $1 }
        let copies = V.grouped(lists["SOURCE_MANGA"] ?? []) { V.id(V.row($0["mangaInfo"])["id"]) }
        let markers = Dictionary((lists["CHAPTER_PROGRESS_MARKER"] ?? []).map { (V.id(V.row($0["chapter"])["id"]), $0) }) { $1 }
        let chapters = V.grouped(lists["CHAPTER"] ?? []) { V.id(V.row($0["sourceManga"])["id"]) }
        let titles = infos.compactMap { info -> ImportedManga? in
            let id = V.id(info["id"]), all = info["titles"] as? [Any] ?? [], title = V.words(all.first), mine = copies[id] ?? []
            let shelf = shelves[id] ?? mine.lazy.compactMap { shelves[V.id($0["id"])] }.first
            var out = ImportedManga(title: title, altTitles: V.names(title, all), cover: V.cover(info["image"]))
            out.readAt = seconds(shelf?["lastRead"])
            for one in mine.flatMap({ chapters[V.id($0["id"])] ?? [] }) {
                guard let marker = markers[V.id(one["id"])] else { continue }
                out.readAt = max(out.readAt, seconds(marker["time"]))
                if V.isOn(marker["completed"]) { out.chapter = V.higher(out.chapter, V.chapter(one["chapNum"])) }
            }
            guard !title.isEmpty, shelf != nil || out.readAt > 0 || out.chapter != nil else { return nil }
            out.addedAt = seconds(shelf?["dateBookmarked"])
            out.categories = V.names("", V.rows(shelf?["libraryTabs"]).map { $0["name"] })
            out.saved = shelf != nil
            return out
        }
        return ImportedLibrary(app: "Paperback", titles: titles)
    }

    // MARK: Kotatsu

    private static let kotatsuFiles = ["favourites", "history", "categories", "scrobbling"]

    private static func kotatsu(_ files: [String: Data]) throws -> ImportedLibrary {
        func list(_ name: String) throws -> [Row] { V.rows(try V.json(files[name])) }
        let shelves = Dictionary(try list("categories").map { (V.id($0["category_id"]), V.words($0["title"])) }) { $1 }
        var order: [String] = [], titles: [String: ImportedManga] = [:]
        func meet(_ one: Row) -> String? {
            let manga = V.row(one["manga"]), own = V.id(one["manga_id"]), id = own.isEmpty ? V.id(manga["id"]) : own
            if titles[id] != nil { return id }
            let title = V.words(manga["title"])
            guard !id.isEmpty, !title.isEmpty else { return nil }
            titles[id] = ImportedManga(title: title, altTitles: V.names(title, [manga["alt_title"]]), cover: V.cover(manga["large_cover_url"]) ?? V.cover(manga["cover_url"]))
            order.append(id)
            return id
        }
        // A title is in the list once for every category it is in.
        for one in try list("favourites") {
            guard let id = meet(one), var manga = titles[id] else { continue }
            manga.saved = true
            let at = V.moment(one["created_at"])
            manga.addedAt = manga.addedAt > 0 && at > 0 ? min(manga.addedAt, at) : max(manga.addedAt, at)
            if let shelf = shelves[V.id(one["category_id"])], !shelf.isEmpty, !manga.categories.contains(shelf) { manga.categories.append(shelf) }
            titles[id] = manga
        }
        for one in try list("history") {
            guard let id = meet(one) else { continue }
            titles[id]!.readAt = max(titles[id]!.readAt, V.moment(one["updated_at"]))
            // Kotatsu keeps how far along the list of chapters someone was, not the chapter's number.
            if let part = V.number(one["percent"]), part > 0, part <= 1, let count = V.number(one["chapters"]), count > 0,
               let n = V.chapter((part * count + 1e-4).rounded(.down)), n > 0 { titles[id]!.chapter = n }
        }
        for one in try list("scrobbling") {
            let id = V.id(one["manga_id"])
            guard titles[id] != nil else { continue }
            let site = V.number(one["scrobbler"]), page = V.wholeID(one["target_id"])
            if site == 2 { titles[id]!.al = page ?? titles[id]!.al }
            if site == 3 { titles[id]!.mal = page ?? titles[id]!.mal }
            if let n = V.chapter(one["chapter"]), n > 0 { titles[id]!.chapter = V.higher(titles[id]!.chapter, n) }
        }
        return ImportedLibrary(app: "Kotatsu", titles: order.compactMap { titles[$0] })
    }

    // MARK: Mangayomi

    /// "Vol. 2 Chapter 10.5: The end" is 10.5; a name that says no chapter uses its last number.
    static func numberInName(_ name: String) -> Double? {
        func first(_ pattern: String, _ text: String, _ group: Int) -> String? {
            guard let match = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive).firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: group), in: text) else { return nil }
            return String(text[range])
        }
        if let told = first("(?:chapter|chap|ch|episode|ep|#)[\\s.:_-]*([0-9]+(?:\\.[0-9]+)?)", name, 1) { return V.chapter(told) }
        let plain = name.replacingOccurrences(of: "\\b(?:vol(?:ume)?|season|s)[\\s.]*[0-9]+(?:\\.[0-9]+)?", with: " ", options: [.regularExpression, .caseInsensitive])
        return V.chapter(first("[0-9]+(?:\\.[0-9]+)?", plain, 0))
    }

    private static func mangayomi(_ backup: Row) -> ImportedLibrary {
        func byManga(_ list: String) -> [String: [Row]] { V.grouped(V.rows(backup[list])) { V.id($0["mangaId"]) } }
        let shelves = Dictionary(V.rows(backup["categories"]).map { (V.id($0["id"]), $0["name"]) }) { $1 }
        let chapters = byManga("chapters"), history = byManga("history"), tracks = byManga("tracks")
        let titles = V.rows(backup["manga"]).compactMap { one -> ImportedManga? in
            let id = V.id(one["id"]), title = V.words(one["name"])
            // Anime and novels are in the same list.
            guard !title.isEmpty, V.number(one["itemType"]) ?? 0 == 0, !V.isOff(one["isManga"]) else { return nil }
            func site(_ number: Double) -> Int? { V.wholeID(tracks[id]?.first { V.number($0["syncId"]) == number }?["mediaId"]) }
            var out = ImportedManga(title: title, cover: V.cover(one["imageUrl"]), al: site(2), mal: site(1))
            for entry in chapters[id] ?? [] where V.isOn(entry["isRead"]) { out.chapter = V.higher(out.chapter, numberInName(V.words(entry["name"]))) }
            out.readAt = (history[id] ?? []).reduce(V.moment(one["lastRead"])) { max($0, V.moment($1["date"])) }
            out.saved = V.isOn(one["favorite"])
            guard out.saved || out.chapter != nil || out.readAt > 0 else { return nil }
            out.addedAt = V.moment(one["dateAdded"])
            let inside = (one["categories"] as? [Any])?.map { V.id($0) } ?? V.id(one["categories"]).split { !$0.isNumber }.map(String.init)
            out.categories = V.names("", inside.map { shelves[$0] ?? nil })
            return out
        }
        return ImportedLibrary(app: "Mangayomi", titles: titles)
    }

    // MARK: Tachimanga

    /// A zip in a zip, with Suwayomi's database in it. Its times are in seconds.
    private static func tachimanga(_ contents: Data) throws -> ImportedLibrary {
        guard let file = try files(contents, { $0 == "tachimanga.db" })["tachimanga.db"] else { throw ImportProblem.unknown }
        let tables = try tables(["Category", "CategoryManga", "Chapter", "TrackRecord", "Manga"], of: file)
        func byManga(_ table: String) -> [String: [Row]] { V.grouped(tables[table] ?? []) { V.id($0["manga_id"] ?? $0["manga"]) } }
        let shelfNames = Dictionary((tables["Category"] ?? []).map { (V.id($0["id"]), $0["name"]) }) { $1 }
        let shelves = byManga("CategoryManga"), chapters = byManga("Chapter"), tracks = byManga("TrackRecord")
        let titles = (tables["Manga"] ?? []).compactMap { one -> ImportedManga? in
            let id = V.id(one["id"]), title = V.words(one["title"])
            func site(_ number: Double) -> Int? { V.wholeID(tracks[id]?.first { V.number($0["sync_id"]) == number }?["remote_id"]) }
            var out = ImportedManga(title: title, cover: V.cover(one["thumbnail_url"]), al: site(2), mal: site(1))
            for entry in chapters[id] ?? [] {
                out.readAt = max(out.readAt, V.moment(entry["last_read_at"], seconds: true))
                if V.isOn(entry["read"]) { out.chapter = V.higher(out.chapter, V.chapter(entry["chapter_number"])) }
            }
            out.saved = V.isOn(one["in_library"])
            guard !title.isEmpty, out.saved || out.chapter != nil || out.readAt > 0 else { return nil }
            out.addedAt = V.moment(one["in_library_at"], seconds: true)
            out.categories = V.names("", (shelves[id] ?? []).map { shelfNames[V.id($0["category"])] ?? nil })
            return out
        }
        return ImportedLibrary(app: "Tachimanga", titles: titles)
    }

    /// The rows of the tables asked for. One the database doesn't have is left out.
    private static func tables(_ wanted: [String], of file: Data) throws -> [String: [Row]] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("import-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("library.db")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try file.write(to: path)
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open_v2(path.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { throw ImportProblem.damaged }
        sqlite3_exec(handle, "PRAGMA trusted_schema = OFF", nil, nil, nil)

        func rows(_ sql: String) throws -> [Row] {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw ImportProblem.damaged }
            var out: [Row] = []
            while true {
                let step = sqlite3_step(statement)
                if step == SQLITE_DONE { return out }
                guard step == SQLITE_ROW else { throw ImportProblem.damaged }
                var row: Row = [:]
                for column in 0..<sqlite3_column_count(statement) {
                    guard let name = sqlite3_column_name(statement, column) else { continue }
                    switch sqlite3_column_type(statement, column) {
                    case SQLITE_INTEGER: row[String(cString: name)] = NSNumber(value: sqlite3_column_int64(statement, column))
                    case SQLITE_FLOAT: row[String(cString: name)] = NSNumber(value: sqlite3_column_double(statement, column))
                    case SQLITE_TEXT: row[String(cString: name)] = sqlite3_column_text(statement, column).map { String(cString: $0) }
                    default: break
                    }
                }
                out.append(row)
            }
        }
        // Only real tables: a view could go on for ever.
        let known = Set(try rows("SELECT name FROM sqlite_master WHERE type = 'table' AND sql NOT LIKE 'CREATE VIRTUAL%'").compactMap { $0["name"] as? String })
        var out: [String: [Row]] = [:]
        for table in wanted where known.contains(table) { out[table] = try rows("SELECT * FROM \"\(table)\"") }
        return out
    }
}
