#if DEBUG
import Foundation

/// `-debugRoute importtest -importFixtures <folder>` runs the cases of the desktop app's tests/manga-import*.test.ts on the
/// same files. Nothing here touches the library or the network.
enum ImportSelfTest {
    private actor Asked { var all: [String] = []; func add(_ one: String) { all.append(one) } }

    static func run() async {
        var passed = 0, failed = 0
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            if ok { passed += 1 } else { failed += 1; print("[Import] FAILED \(name) \(detail())") }
        }
        func read(_ data: Data) -> Result<ImportedLibrary, ImportProblem> {
            do { return .success(try MangaBackupReader.read(data)) } catch { return .failure(error as? ImportProblem ?? .unknown) }
        }
        let folder = URL(fileURLWithPath: UserDefaults.standard.string(forKey: "importFixtures") ?? "/")
        let expected = (try? JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("expected.json")))) as? [String: [String: Any]] ?? [:]
        check("fixtures found", !expected.isEmpty)
        for (name, wanted) in expected.sorted(by: { $0.key < $1.key }) {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)) else { check(name, false, "missing"); continue }
            let found = read(data)
            if let problem = wanted["problem"] as? String { check(name, found == .failure(ImportProblem(rawValue: problem) ?? .unknown), "\(found)") }
            else {
                let titles = (wanted["titles"] as? [[String: Any]] ?? []).map { one in
                    ImportedManga(title: one["title"] as? String ?? "", altTitles: one["altTitles"] as? [String] ?? [], cover: one["cover"] as? String,
                                  al: one["al"] as? Int, mal: one["mal"] as? Int, chapter: one["chapter"] as? Double, readAt: one["readAt"] as? Double ?? 0,
                                  addedAt: one["addedAt"] as? Double ?? 0, categories: one["categories"] as? [String] ?? [], saved: one["saved"] as? Bool ?? false)
                }
                check(name, found == .success(ImportedLibrary(app: wanted["app"] as? String ?? "", titles: titles)), "\(found)")
            }
            // Cut short or with a byte changed, it is a problem to tell or a library, never a crash.
            for part in [0.1, 0.5, 0.9, 0.99] { _ = read(data.prefix(Int(Double(data.count) * part))) }
            for at in stride(from: 0, to: data.count, by: max(1, data.count / 300)) { var bad = data; bad[at] ^= 0x5A; _ = read(bad) }
            passed += 1
        }
        for junk in [Data(), Data("hello".utf8), Data("{}".utf8), Data("{\"manga\":1}".utf8), Data("PK\u{3}\u{4}".utf8), Data([0x1F, 0x8B])] {
            if case .success(let library) = read(junk) { check("junk", false, "\(library)") } else { check("junk", true) }
        }
        for (name, number) in [("Vol. 3 Ch. 21.5 - 100 Days", 21.5), ("Volume 3 - 22", 22), ("Prologue", nil)] as [(String, Double?)] {
            check(name, MangaBackupReader.numberInName(name) == number, "\(String(describing: MangaBackupReader.numberInName(name)))")
        }
        for (name, key) in [("Solo Leveling!", "sololeveling"), ("One Piece (Official Colored)", "onepiece"), ("Bleach - Digital Colored Comics", "bleach"),
                            ("The Color of Magic (Red)", "thecolorofmagicred"), ("(Colored)", "colored"), ("ワンピース", "ワンピース")] {
            check("key of \(name)", MangaTitleKey.of(name) == key, MangaTitleKey.of(name))
        }

        func entry(_ id: Int, _ title: String, mal: Int? = nil, alt: [String] = [], popularity: Int? = nil, adult: Bool = false, novel: Bool = false) -> ImportMatch {
            ImportMatch(id: id, malID: mal, title: title, altTitles: alt, popularity: popularity ?? id, isAdult: adult, isNovel: novel)
        }
        let shelf = [entry(1, "Tracked"), entry(2, "By MyAnimeList", mal: 20), entry(3, "Monster", popularity: 900), entry(4, "Monster", popularity: 5),
                     entry(5, "Only AniList", alt: ["Its other name"]), entry(6, "Grown up", adult: true), entry(7, "Monster", popularity: 9000, novel: true)]
        let asked = Asked()
        let lookups = ImportLookups(
            byID: { kind, ids in
                await asked.add("\(kind == .anilist ? "al" : "mal"):\(ids.count)")
                return shelf.filter { ids.contains(kind == .anilist ? $0.id : $0.malID ?? -1) }
            },
            idsByName: { $0 == "Monster" ? [4, 3, 7] : $0 == "Grown up" ? [6] : [] },
            search: { await asked.add("search:\($0)"); return shelf.filter { $0.title.hasPrefix("Only") } })
        let found = try? await MangaImportMatcher.match(
            [ImportedManga(title: "Called something else", al: 1), ImportedManga(title: "x", mal: 20), ImportedManga(title: "Monster"),
             ImportedManga(title: "its OTHER name!"), ImportedManga(title: "Grown up"), ImportedManga(title: "Unheard of")], lookups)
        check("matched", found?.matched.map(\.to.id) == [1, 2, 3, 5], "\(String(describing: found?.matched.map(\.to.id)))")
        check("missing", found?.missing.map(\.title) == ["Unheard of"])
        check("hidden", found?.hidden.map(\.title) == ["Grown up"])
        let searches = await asked.all.filter { $0.hasPrefix("search") }
        check("searched", searches == ["search:its OTHER name!", "search:Unheard of"], "\(searches)")
        let before = await asked.all.count
        _ = try? await MangaImportMatcher.match((0..<120).map { ImportedManga(title: "t\($0)", al: 1000 + $0) }, lookups)
        let batches = await Array(asked.all[before..<(before + 3)])
        check("fifty at a time", batches == ["al:50", "al:50", "al:20"], "\(batches)")
        let stopped = Task { try? await Task.sleep(for: .seconds(5)); return try await MangaImportMatcher.match([ImportedManga(title: "Monster")], lookups) }
        stopped.cancel()
        if case .success = await stopped.result { check("stops", false) } else { check("stops", true) }

        func dex(_ name: String, _ al: String?, alt: String = "") -> [String: Any] {
            ["attributes": ["title": ["en": name], "altTitles": [["ja": alt]], "links": al.map { ["al": $0] } ?? [:]] as [String: Any]]
        }
        let ids = MangaDexClient.anilistIDs(named: MangaTitleKey.of("Solo Leveling"), in: ["data": [
            dex("Solo Leveling", "1"), dex("Solo Leveling: Ragnarok", "2"), dex("Na Honjaman", "3", alt: "SOLO LEVELING"), dex("Solo Leveling", nil)]])
        check("only that name", ids == [1, 3], "\(ids)")
        print("[Import] done: \(passed) passed, \(failed) failed")
    }
}
#endif
