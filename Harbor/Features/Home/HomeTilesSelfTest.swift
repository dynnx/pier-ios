#if DEBUG
import Foundation

/// `-debugRoute hometest` checks tiles, added sources, the banner's lists and how they travel, and prints what doesn't hold.
/// It puts the person's own Home back when it is done.
@MainActor
enum HomeTilesSelfTest {
    static func run() async {
        var passed = 0, failed = 0
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            if ok { passed += 1 } else { failed += 1; print("[Home] FAILED \(name) \(detail())") }
        }

        // Reading tiles
        let raw = LinkValue(data: Data("""
        [{"id":"a","kind":"banner","size":"full","source":"mix"},{"id":"b","kind":"row","size":"half","source":"addon:x:movie:top","look":"wide","name":"Mine"},
         {"id":"c","kind":"row"},{"id":"d","kind":"nonsense"},{"id":"a","kind":"continue"},{"id":"e","kind":"page","size":"third","source":"music"}]
        """.utf8))
        let tiles = HomeTiles.read(raw)
        check("bad tiles are left out", tiles.filter { $0.kind == .row }.count == 1 && tiles.contains { $0.source == "music" }, "\(tiles)")
        check("ids stay apart", Set(tiles.map(\.id)).count == tiles.count)
        check("written as read", HomeTiles.read(HomeTiles.value(tiles)) == tiles)
        check("first banner leads", HomeTiles.leadBanner(tiles)?.id == "a")
        let added = HomeTiles.add(tiles, HomeTile.Choice(.row, "top10"))
        check("adding", added.tiles.count == tiles.count + 1 && added.tiles[1].source == "top10")
        check("moving", HomeTiles.move(added.tiles, added.id ?? "", to: 0).first?.source == "top10")
        check("renaming back", HomeTiles.rename(HomeTiles.rename(tiles, "b", "X"), "b", " ").first { $0.id == "b" }?.name == nil)
        let mixed = [("1", HomeTile.Size.half), ("2", .half), ("3", .third), ("4", .third), ("5", .full)].map { HomeTile(id: $0.0, kind: .row, size: $0.1, source: $0.0) }
        check("lines", HomeTiles.lines(mixed).map(\.count) == [2, 2, 1], "\(HomeTiles.lines(mixed).map(\.count))")
        check("a phone's rows are full", HomeTileBoard.fitted(tiles, wide: false).allSatisfy { $0.size == .full || $0.kind == .page })

        // Sources
        let json = """
        {"id":"s1","title":"Mine","viewMode":"KEEP","folders":[
          {"id":"f1","title":"Nineties","tileShape":"POSTER","layout":"GRID","sources":[{"title":"Best","sortBy":"vote_average.desc","provider":"tmdb","mediaType":"MOVIE",
             "tmdbSourceType":"DISCOVER","filters":{"year":1994,"voteCountGte":500,"withGenres":"18","empty":""}}]},
          {"id":"f2","title":"Catalog","tileShape":"LANDSCAPE","catalogSources":[{"addonId":"com.linvo.cinemeta","type":"movie","catalogId":"top"}]}]}
        """
        let source = HomeSource.parse(json).first
        check("one row", source?.rowID == "source-s1" && source?.folders.count == 2)
        check("filters", source?.folders.first?.natives.first?.query == ["sort_by": "vote_average.desc", "primary_release_year": "1994", "vote_count.gte": "500", "with_genres": "18"],
              "\(source?.folders.first?.natives.first?.query ?? [:])")
        check("a list of rows", HomeSource.parse("[\(json),{\"id\":\"x\"}]").count == 1)
        check("not a row", HomeSource.parse("{\"id\":\"x\",\"title\":\"y\",\"folders\":[]}").isEmpty && HomeSource.parse("hello").isEmpty)
        let turned = source?.showing("f1", grid: false)
        check("layout is kept in the source", turned?.folders.first?.isGrid == false && turned?.value["viewMode"]?.string == "KEEP")
        check("an addon's catalog", source.map { HomeShelf.all($0.folders[1]) }?.first.map { if case .catalog = $0.content { true } else { false } } ?? false)

        // The banner's lists
        func pool(_ n: Int) -> String { (0..<n).map { "{\"id\":\"tt\($0)\",\"type\":\"movie\",\"name\":\"N\",\"background\":\"https://x/\($0).jpg\",\"imdbRating\":\"\"}" }.joined(separator: ",") }
        let lists = HeroFeed.read(Data("{\"sources\":{\"now\":[\(pool(5)),{\"id\":5}],\"trakt\":[\(pool(2))],\"simkl\":[\(pool(6))]}}".utf8)) ?? [:]
        check("feeds", HeroFeed.pick(lists, .trending).count == 5 && HeroFeed.pick(lists, .simkl).count == 6)
        check("a short one falls back", HeroFeed.pick(lists, .trakt).count == 5 && HeroFeed.pick([:], .trakt).isEmpty)

        // Travelling, through the same lines the sync uses
        let store = HomeRailsStore.shared
        let before = (store.tiles, store.tilesOn, store.feed, store.bannerRow, store.sources)
        let table = LinkTable(LinkSyncTable.homeLines)
        func write(_ key: String, _ value: LinkValue) { table.owner(key).map { table.lines[$0].write([key: value]) } }
        func held(_ key: String) -> LinkValue? { table.owner(key).flatMap { table.lines[$0].read()?[key] } }
        write("key|home|tiles", HomeTiles.value(tiles)); write("key|home|tilesOn", .bool(true)); write("key|home|feed", .string("simkl"))
        write("key|home|banner", .string("addon:x:movie:top")); write("key|home|source|s1", source?.value ?? .null)
        check("tiles come in and go out the same", store.tiles == tiles && held("key|home|tiles") == HomeTiles.value(tiles))
        check("switch", store.tilesOn && held("key|home|tilesOn") == .bool(true))
        check("feed and row", store.feed == .simkl && held("key|home|banner") == .string("addon:x:movie:top"))
        check("a source comes in whole", held("key|home|source|s1") == source?.value)
        write("key|home|feed", .string("something new")); write("key|home|tiles", .string("no list"))
        check("nonsense changes nothing", store.feed == .simkl && store.tiles == tiles)
        write("key|home|source|s1", .null); write("key|home|tiles", .null); write("key|home|tilesOn", .null); write("key|home|feed", .null); write("key|home|banner", .null)
        check("removed", !store.sources.contains { $0.id == "s1" } && store.tiles.isEmpty && !store.tilesOn && store.feed == .trending && store.bannerRow == nil)
        (store.tiles, store.tilesOn, store.feed, store.bannerRow, store.sources) = before

        let seed = HomeTileEdits.copyOfHome()
        check("a copy of Home", !seed.isEmpty && HomeTiles.read(HomeTiles.value(seed)) == seed, "\(seed.count)")
        print("[Home] \(passed) passed, \(failed) failed")
    }
}
#endif
