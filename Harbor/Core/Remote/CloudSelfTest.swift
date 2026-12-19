#if DEBUG
import Foundation

/// The cases of the Harbor account, with made-up devices against the pretend GitHub whose address is in `-debugGitHub`.
/// Nothing here touches a real store, the Keychain or the real GitHub. iPhone: `-debugRoute cloudtest`, Apple TV:
/// `-debugCloudTest YES`. This file is the same in both apps.
@MainActor
enum CloudSelfTest {
    /// A profile's manga, kept in memory by the rules every app follows.
    private final class Shelf: LibraryShelf {
        var removals = LibraryRemovals([:])
        private var lists: [LibraryTitle.List: [LibraryTitle]] = [:]

        func told(_ list: LibraryTitle.List) -> [LibraryTitle] { (lists[list] ?? []).sorted { $0.at > $1.at } }
        func put(_ title: LibraryTitle, _ list: LibraryTitle.List) {
            lists[list] = (lists[list] ?? []).filter { Set($0.names).isDisjoint(with: title.names) } + [title]
        }
        func drop(_ anilistID: Int, _ list: LibraryTitle.List) {
            for title in told(list) where title.anilistID == anilistID { for key in title.keys(list) { removals.note(key, at: LinkSync.now) } }
            lists[list]?.removeAll { $0.anilistID == anilistID }
        }
        func take(reading: [LibraryTitle], follows: [LibraryTitle], removals: LibraryRemovals, now: Double) {
            self.removals = removals
            for (list, news) in [(LibraryTitle.List.reading, reading), (.follow, follows)] {
                var held = LibraryIndex((lists[list] ?? []).filter { !removals.isGone(list, $0.names, at: $0.at) }) { $0.names }
                for title in news where !removals.isGone(list, title.names, at: title.at) && !held.held(title.names).contains(where: { $0.at >= title.at }) {
                    held.remove(title.names)
                    held.add(title, names: title.names)
                }
                lists[list] = held.all
            }
        }
        func names(_ list: LibraryTitle.List) -> [String] { told(list).map(\.title).sorted() }
    }

    /// A device: its profiles, and for each of them what is in its stores.
    private final class Device: CloudHome {
        var profiles: [CloudProfile]
        let firstID: String
        var activeID: String
        let ages = [3, 5, 7, 9, 12]
        var firstCanBeKid = true, isSettling = false, asksWho = true
        var held: [String: [String: LinkValue]] = [:]
        private var books: [String: LinkBook] = [:]
        private var tables: [String: LinkTable] = [:]
        private var sealedBooks: [String: LinkBook] = [:]
        private var sealedTables: [String: LinkTable] = [:]
        private var kept: Data?, token: String?, sealKept: Data?
        private(set) var cloud: CloudSync!
        private let github: CloudGitHub

        init(_ names: [String], _ github: CloudGitHub) {
            self.github = github
            profiles = names.enumerated().map { CloudProfile(id: "p\($0)-" + UUID().uuidString, name: $1, color: 0, avatar: CloudProfile.plainAvatar, age: nil) }
            firstID = profiles[0].id
            activeID = firstID
            restart()
        }
        func restart() {
            cloud = CloudSync(self, github: github, keeper: .init(load: { self.kept }, save: { self.kept = $0 }, token: { self.token }, setToken: { self.token = $0 },
                                                       sealKey: { self.sealKept }, setSealKey: { self.sealKept = $0 }))
        }
        var isTokenKept: Bool { token != nil }
        private var shelves: [String: Shelf] = [:]
        /// Profiles whose manga stays out of the account, as a child's does.
        var withoutLibrary: Set<String> = []
        var shelf: Shelf {
            let shelf = shelves[activeID] ?? Shelf()
            shelves[activeID] = shelf
            return shelf
        }
        func openLibrary() -> (any LibraryShelf)? { withoutLibrary.contains(activeID) ? nil : shelf }

        func add(_ profile: CloudProfile) -> String? {
            var new = profile
            new.id = UUID().uuidString
            profiles.append(new)
            return new.id
        }
        func update(_ profile: CloudProfile) { if let i = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[i] = profile } }
        func remove(_ id: String) { profiles.removeAll { $0.id == id }; held[id] = nil; cloud.profileDeleted(id) }
        func openChoices() -> (book: LinkBook, table: LinkTable, allowed: (String) -> Bool)? {
            let id = activeID, book = books[id] ?? LinkBook()
            books[id] = book
            let table = tables[id] ?? LinkTable(["team|", "set|", "key|", "live.list|", "together", "theme.art|"].map { family in
                LinkLine(key: family, read: { (self.held[id] ?? [:]).filter { $0.key.hasPrefix(family) } }, write: { changes in
                    for (key, value) in changes { self.held[id, default: [:]][key] = value.isNull ? nil : value }
                })
            })
            tables[id] = table
            LinkSync.look(book, table, now: LinkSync.now)
            return (book, table, { _ in true })
        }
        func closeChoices(news: Bool) {}
        func openSealed() -> (book: LinkBook, table: LinkTable)? {
            let id = activeID, book = sealedBooks[id] ?? LinkBook()
            sealedBooks[id] = book
            let table = sealedTables[id] ?? LinkTable(["key|", "live.list|", "together"].map { family in
                LinkLine(key: family, read: { (self.held[id] ?? [:]).filter { $0.key.hasPrefix(family) } }, write: { changes in
                    for (key, value) in changes { self.held[id, default: [:]][key] = value.isNull ? nil : value }
                })
            })
            sealedTables[id] = table
            LinkSync.look(book, table, now: LinkSync.now)
            return (book, table)
        }
        func closeSealed(news: Bool) {}
        var isSealKept: Bool { sealKept != nil }

        subscript(key: String) -> LinkValue? {
            get { held[activeID]?[key] }
            set { held[activeID, default: [:]][key] = newValue }
        }
        func named(_ name: String) -> CloudProfile? { profiles.first { $0.name == name } }
        func rename(_ name: String, _ new: String) { if let i = profiles.firstIndex(where: { $0.name == name }) { profiles[i].name = new } }
        func signIn() async {
            cloud.signIn()
            await wait { self.cloud.isSignedIn || self.cloud.problem != nil }
        }
    }

    private static var failed = 0, passed = 0, base = ""
    private static func check(_ ok: Bool, _ what: String) {
        if ok { passed += 1 } else { failed += 1; print("[CloudTest] FAILED: \(what)") }
    }
    private static func wait(_ seconds: Double = 20, _ done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
    }
    private static func ask(_ path: String, _ body: LinkValue? = nil) async -> LinkValue {
        var request = URLRequest(url: URL(string: base + path)!)
        if let body { request.httpMethod = "POST"; request.httpBody = body.data }
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return .null }
        return LinkValue(data: data) ?? .null
    }
    private static func control(_ what: [String: LinkValue]) async { _ = await ask("/_control", .object(what)) }
    private static func file(_ name: String) async -> LinkValue? { await ask("/_state").array?.last?["files"]?[name] }
    private static func rounds(_ devices: Device...) async -> CloudError? {
        for device in devices {
            do { try await device.cloud.round() } catch { return error as? CloudError ?? .offline }
            // So that two changes never share a moment.
            try? await Task.sleep(for: .milliseconds(5))
        }
        return nil
    }
    private static func names(_ device: Device) -> [String] { device.profiles.map(\.name).sorted() }

    static func run() async {
        failed = 0; passed = 0
        guard let address = UserDefaults.standard.string(forKey: "debugGitHub"), let github = CloudGitHub(pretend: address) else { return print("[CloudTest] needs -debugGitHub http://127.0.0.1:8787") }
        base = address
        _ = await ask("/_reset", .object([:]))
        await signingIn(github)
        _ = await ask("/_reset", .object([:]))
        await profiles(github)
        _ = await ask("/_reset", .object([:]))
        await choices(github)
        _ = await ask("/_reset", .object([:]))
        await askingWho(github)
        _ = await ask("/_reset", .object([:]))
        await trouble(github)
        _ = await ask("/_reset", .object([:]))
        await sealed(github)
        _ = await ask("/_reset", .object([:]))
        await library(github)
        small()
        print("[CloudTest] done: \(passed) passed, \(failed) failed")
    }

    /// Manga files in the gist, whoever's they are: "manga." for what is followed, "manga-read." for places.
    private static func mangaFiles() async -> [String: LinkValue] {
        (await ask("/_state").array?.last?["files"]?.object ?? [:]).filter { $0.key.hasPrefix("manga") }
    }

    private static func library(_ github: CloudGitHub) async {
        func title(_ al: Int, _ name: String, id: String? = nil, chapter: String? = nil, at: Double = LinkSync.now) -> LibraryTitle {
            LibraryTitle(id: id, anilistID: al, malID: nil, title: name, cover: nil, at: at,
                         reading: chapter.map { .init(chapterID: nil, number: $0, label: "Chapter \($0)", page: 0, pages: 0, isDone: true) })
        }
        let phone = Device(["Me"], github), tv = Device(["Me"], github)
        phone.shelf.put(title(1, "One"), .follow)
        phone.shelf.put(title(1, "One", chapter: "12"), .reading)
        tv.shelf.put(title(2, "Two"), .follow)
        await phone.signIn(); await tv.signIn()
        check(await rounds(phone, tv, phone) == nil, "rounds with a library go through")
        check(phone.shelf.names(.follow) == ["One", "Two"] && tv.shelf.names(.follow) == ["One", "Two"], "both devices follow what either did")
        check(tv.shelf.told(.reading).first?.reading?.number == "12", "the place in a manga arrives")
        check(await mangaFiles().count == 2, "the library has two files of its own: \(await mangaFiles().keys.sorted())")

        tv.shelf.put(title(1, "One", chapter: "13"), .reading)
        _ = await rounds(tv, phone)
        check(phone.shelf.told(.reading).first?.reading?.number == "13", "a later chapter follows")
        phone.shelf.put(title(1, "One", chapter: "2", at: 1000), .reading)
        _ = await rounds(phone, tv)
        check(phone.shelf.told(.reading).first?.reading?.number == "13" && tv.shelf.told(.reading).first?.reading?.number == "13", "an older place changes nothing")

        phone.shelf.drop(2, .follow)
        _ = await rounds(phone, tv, phone)
        check(phone.shelf.names(.follow) == ["One"] && tv.shelf.names(.follow) == ["One"], "a title taken off is off everywhere")
        try? await Task.sleep(for: .milliseconds(5))
        tv.shelf.put(title(2, "Two"), .follow)
        _ = await rounds(tv, phone)
        check(phone.shelf.names(.follow) == ["One", "Two"], "and can be followed again")

        // A library brought over from another app, in one go.
        let now = LinkSync.now
        for n in 0..<1500 { phone.shelf.put(title(1000 + n, "Brought \(n)", at: now - Double(n)), .follow) }
        check(await rounds(phone, tv) == nil, "a long library goes through")
        check(tv.shelf.told(.follow).count == 1502, "all of it arrives: \(tv.shelf.told(.follow).count)")
        let before = await mangaFiles()
        _ = await rounds(phone, tv, phone)
        check(await mangaFiles() == before, "and then it settles")

        let kid = Device(["Me"], github)
        kid.withoutLibrary = [kid.activeID]
        kid.shelf.put(title(9, "Private"), .follow)
        await kid.signIn()
        _ = await rounds(kid, phone)
        check(kid.shelf.names(.follow) == ["Private"] && !phone.shelf.names(.follow).contains("Private"), "a profile that keeps its manga here neither gets nor gives any")
    }

    private static func signingIn(_ github: CloudGitHub) async {
        let phone = Device(["Me"], github)
        await control(["signin": .string("denied")])
        await phone.signIn()
        check(!phone.cloud.isSignedIn && phone.cloud.problem != nil && phone.cloud.code == nil, "a refused code says so")
        await control(["signin": .string("ok"), "polls": .number(3)])
        phone.cloud.signIn()
        await wait { phone.cloud.code != nil }
        check(phone.cloud.code?.user.contains("-") == true, "a code to enter")
        phone.cloud.cancelSignIn()
        check(phone.cloud.code == nil && !phone.cloud.isStarting, "cancelled")
        // The reading of who it is fails twice.
        await control(["polls": .number(1), "fail": .number(500), "failTimes": .number(2)])
        await phone.signIn()
        check(phone.cloud.account?.login == "sam" && phone.isTokenKept, "signed in, also when GitHub stumbles")
        _ = await rounds(phone)
        phone.restart()
        check(phone.cloud.isSignedIn, "still signed in after a restart")
        phone.cloud.signOut()
        check(!phone.cloud.isSignedIn && !phone.isTokenKept && phone.profiles.count == 1, "signing out keeps the profiles")
    }

    private static func profiles(_ github: CloudGitHub) async {
        let phone = Device(["Dyn", "Mia"], github), tv = Device(["Primary", "Mia", "Gran"], github)
        phone.firstCanBeKid = false
        await phone.signIn(); await tv.signIn()
        check(await rounds(phone, tv, phone) == nil, "rounds go through")
        check(names(phone) == ["Dyn", "Gran", "Mia"], "a profile from the other device arrives: \(names(phone))")
        check(names(tv) == ["Dyn", "Gran", "Mia"], "the first one is the same person, Mia too: \(names(tv))")
        // Rename, colour, kid
        tv.rename("Mia", "Mimi")
        if let i = tv.profiles.firstIndex(where: { $0.name == "Mimi" }) { tv.profiles[i].color = 3; tv.profiles[i].age = 7; tv.profiles[i].avatar = "🦊" }
        _ = await rounds(tv, phone)
        let mimi = phone.named("Mimi")
        check(mimi?.color == 3 && mimi?.age == 7 && mimi?.avatar == "🦊" && phone.named("Mia") == nil, "a renamed kid follows")
        // A new one
        _ = phone.add(CloudProfile(id: "", name: "Leo", color: 5, avatar: "star.fill", age: nil))
        _ = await rounds(phone, tv)
        check(tv.named("Leo")?.color == 5 && tv.named("Leo")?.avatar == "star.fill", "a new profile arrives")
        // Deleted
        phone.remove(phone.named("Gran")!.id)
        _ = await rounds(phone)
        tv.activeID = tv.named("Gran")!.id
        _ = await rounds(tv)
        check(tv.named("Gran") != nil, "the open profile stays for now")
        tv.activeID = tv.firstID
        tv.cloud.profileChanged()
        check(tv.named("Gran") == nil, "and goes at the next switch")
        _ = await rounds(tv, phone, tv)
        check(names(phone) == ["Dyn", "Leo", "Mimi"] && names(tv) == names(phone), "a deleted profile stays away")
        // Only missing, such as after a restored backup: it comes back.
        tv.profiles.removeAll { $0.name == "Leo" }
        _ = await rounds(tv, phone)
        check(tv.named("Leo") != nil && phone.named("Leo") != nil, "a missing profile comes back")
        // The first one can't be taken away from the others.
        tv.profiles.removeAll { $0.id == tv.firstID }
        tv.activeID = tv.profiles[0].id
        tv.cloud.profileDeleted(tv.firstID)
        _ = await rounds(tv, phone, tv)
        check(phone.named("Dyn") != nil && tv.named("Dyn") == nil, "the first profile leaves only the device it was deleted on")
        let text = String(decoding: (await file(CloudFile.rosterName) ?? .null).data, as: UTF8.self)
        check(!text.lowercased().contains("pin\""), "no PIN in the list of profiles")
    }

    /// "Use on all my devices": an order each device follows once.
    private static func askingWho(_ github: CloudGitHub) async {
        let phone = Device(["Dyn", "Mia"], github), tv = Device(["Dyn", "Mia"], github)
        await phone.signIn(); await tv.signIn()
        _ = await rounds(phone, tv, phone)
        phone.asksWho = false
        _ = await rounds(phone, tv)
        check(tv.asksWho, "the switch alone stays on its device")
        if let i = tv.profiles.firstIndex(where: { $0.name == "Mia" }) { tv.profiles[i].age = 7; tv.activeID = tv.profiles[i].id }
        phone.cloud.askEverywhere()
        _ = await rounds(phone, tv)
        check(!tv.asksWho, "the order arrives, also while a child is watching")
        tv.asksWho = true
        tv.restart()
        _ = await rounds(tv, phone, tv)
        check(tv.asksWho && !phone.asksWho, "a change made afterwards stays, also after a restart")
        tv.cloud.askEverywhere()
        _ = await rounds(tv, phone)
        check(phone.asksWho, "and the newest order wins")
    }

    private static func choices(_ github: CloudGitHub) async {
        let phone = Device(["Dyn", "Mia"], github), tv = Device(["Primary"], github)
        phone["team|a"] = .number(1); tv["team|b"] = .number(2)
        phone["set|ios|x"] = .string("phone"); phone["set|same"] = .string("phone"); tv["set|same"] = .string("tv")
        phone["key|tmdb"] = .string("SECRET"); phone["live.list|1"] = .string("SECRET"); phone["together"] = .string("SECRET")
        phone["theme.art|1"] = .object(["jpeg": .string("AAAA")])
        await phone.signIn(); await tv.signIn()
        _ = await rounds(phone, tv, phone, tv)
        check(phone["team|b"] == .number(2) && tv["team|a"] == .number(1), "what was there adds up")
        check(tv["set|same"] == .string("phone") && phone["set|same"] == .string("phone"), "at a tie GitHub's value counts")
        check(tv["theme.art|1"] == phone["theme.art|1"], "a picture arrives")
        let main = await file("profile.main.json")?["items"]?.object ?? [:], art = await file("art.main.json")?["items"]?.object ?? [:]
        check(main["set|ios|x"] != nil && main["theme.art|1"] == nil && art.count == 1, "pictures have their own file")
        check(tv["key|tmdb"] == nil && !main.keys.contains { !CloudFile.mayLeave($0) }, "no key leaves")
        check(!String(decoding: await ask("/_state").data, as: UTF8.self).contains("SECRET"), "nor its text")
        // Newest wins, removal, also with the older one sent last.
        phone["set|same"] = .string("old")
        _ = phone.openChoices()
        try? await Task.sleep(for: .milliseconds(20))
        tv["set|same"] = .string("new")
        _ = await rounds(tv, phone, tv)
        check(phone["set|same"] == .string("new") && tv["set|same"] == .string("new"), "the newest wins")
        phone["team|b"] = nil
        _ = await rounds(phone, tv)
        check(tv["team|b"] == nil && tv["team|a"] != nil, "a removal follows")
        // Another person's choices stay apart.
        phone.activeID = phone.named("Mia")!.id
        phone["team|mia"] = .number(1)
        phone.cloud.profileChanged()
        _ = await rounds(phone, tv)
        check(tv["team|mia"] == nil && phone["team|a"] == nil, "nothing crosses to another profile")
        tv.activeID = tv.named("Mia")!.id
        tv.cloud.profileChanged()
        check(tv["team|a"] == nil, "a new profile starts with its own")
        _ = await rounds(tv)
        check(tv["team|mia"] == .number(1) && tv["team|a"] == nil, "and gets its person's choices")
        // A kid's choices stay here.
        phone.profiles[phone.profiles.firstIndex { $0.name == "Mia" }!].age = 7
        phone["team|kid"] = .number(1)
        _ = await rounds(phone, tv)
        check(tv.named("Mia")?.age == 7 && tv["team|kid"] == nil, "a kids profile doesn't share what it chooses")
        check(await ask("/_log")["leaks"]?.array?.isEmpty == true, "the pretend GitHub saw no leak")
    }

    private static func trouble(_ github: CloudGitHub) async {
        let phone = Device(["Dyn"], github), tv = Device(["Primary"], github)
        phone["team|a"] = .number(1)
        await phone.signIn()
        _ = await rounds(phone)
        // What a newer version wrote
        let future = LinkValue.object(["at": .number(5), "v": .string("later"), "more": .bool(true)])
        var held = (await file("profile.main.json"))?.object ?? [:]
        held["items"] = .object((held["items"]?.object ?? [:]).merging(["future|x": future]) { $1 })
        held["extra"] = .string("kept")
        await control(["put": .object(["file": .string("profile.main.json"), "content": .object(held)])])
        phone["team|b"] = .number(1)
        _ = await rounds(phone)
        let written = await file("profile.main.json")
        check(written?["items"]?["future|x"] == future && written?["extra"] == .string("kept") && written?["items"]?["team|b"] != nil, "unknown keys survive")
        // Cut off
        for i in 0..<40 { phone["team|long\(i)"] = .string(String(repeating: "x", count: 40)) }
        _ = await rounds(phone)
        await control(["truncate": .number(300)])
        await tv.signIn()
        check(await rounds(tv) == nil && tv["team|long39"] != nil, "a file that is cut off is fetched whole")
        await control(["truncate": .number(1_000_000)])
        check(await ask("/_log")["leaks"]?.array?.isEmpty == true, "without the token")
        // Waits
        await control(["fail": .number(403), "retryAfter": .number(60), "failTimes": .number(1)])
        tv.cloud.sync(asked: true)
        await wait { !tv.cloud.isSyncing }
        check(tv.cloud.isSignedIn && tv.cloud.problem != nil, "403: says it has to wait")
        if case .wait? = await rounds(tv) { check(true, "") } else { check(false, "and waits") }
        // Damaged
        await control(["fail": .null, "damage": .string("profile.main.json")])
        let broken = await file("profile.main.json")
        phone["team|c"] = .number(1)
        phone.cloud.sync(asked: true)
        await wait { !phone.cloud.isSyncing }
        check(phone.cloud.problem == CloudError.unreadable.localizedDescription && phone["team|a"] != nil, "a damaged file is named")
        check(await file("profile.main.json") == broken, "and left alone")
        // Signed out by GitHub
        await control(["revoke": .bool(true)])
        phone.cloud.sync(asked: true)
        await wait { !phone.cloud.isSyncing }
        check(phone.cloud.needsSignIn && !phone.cloud.isSignedIn && !phone.isTokenKept && phone["team|a"] != nil, "401: sign in again, nothing is lost")
    }

    private static func sealed(_ github: CloudGitHub) async {
        let phone = Device(["Dyn"], github), tv = Device(["Primary"], github)
        let words = "correct horse battery staple"
        phone["key|debrid|realdebrid"] = .string("SECRET-rd-1234")
        phone["together"] = .string("wss://SECRET.example/relay")
        phone["team|a"] = .number(1)
        let addon = CloudAddons.family + CloudAddons.id("https://SECRET.example/conf/manifest.json")
        phone[addon] = .object(["url": .string("https://SECRET.example/conf/manifest.json"), "n": .number(0)])
        phone["key|trakt"] = .object(["accessToken": .string("SECRET-trakt-a"), "refreshToken": .string("SECRET-trakt-r"), "createdAt": .number(1), "expiresIn": .number(2)])
        phone["key|pin"] = .string("SECRET-4321")
        phone["key|pin|parental"] = .string("SECRET-8765")
        phone["key|home|order"] = .object(["order": .array([.string("addon:https://SECRET.example|movie|top")])])
        await phone.signIn(); await tv.signIn()
        _ = await rounds(phone, tv)
        check(tv["team|a"] == .number(1) && tv["key|debrid|realdebrid"] == nil, "without a passphrase only the plain choices come")
        check(phone.cloud.sealState == .locked, "and it asks for one")
        phone.cloud.unlock("short")
        check(!phone.cloud.isUnlocking && phone.cloud.sealState == .locked, "a short passphrase is refused")
        phone.cloud.unlock(words)
        await wait(60) { !phone.cloud.isUnlocking }
        check(phone.cloud.sealState == .ready && phone.isSealKept, "the passphrase makes a key, which is kept")
        _ = await rounds(phone)
        let state = String(decoding: await ask("/_state").data, as: UTF8.self)
        let checkFile = await file(CloudSeal.checkName), mainFile = await file(CloudSeal.fileName("main"))
        check(checkFile != nil && mainFile != nil, "the sealed files are written")
        check(!state.contains("SECRET") && !state.contains("realdebrid") && !state.contains(words), "they hold nothing readable")
        tv.cloud.unlock("correct horse battery stapler")
        await wait(60) { !tv.cloud.isUnlocking }
        check(tv.cloud.sealState == .wrong && !tv.isSealKept && tv["key|debrid|realdebrid"] == nil, "a wrong passphrase fails cleanly")
        _ = await rounds(tv)
        check(tv["key|debrid|realdebrid"] == nil, "and opens nothing")
        tv.cloud.unlock(words)
        await wait(60) { !tv.cloud.isUnlocking }
        check(tv.cloud.sealState == .ready, "the right one works")
        _ = await rounds(tv)
        check(tv["key|debrid|realdebrid"] == .string("SECRET-rd-1234") && tv["together"] == phone["together"], "the keys arrive")
        check(tv[addon] == phone[addon] && tv["key|trakt"] == phone["key|trakt"] && tv["key|pin"] == phone["key|pin"]
              && tv["key|pin|parental"] == phone["key|pin|parental"] && tv["key|home|order"] == phone["key|home|order"], "and the addons, sign-ins, PINs and Home")
        tv["key|debrid|realdebrid"] = .string("SECRET-rd-5678")
        tv["live.list|a"] = .string("SECRET-list")
        _ = tv.openSealed()
        _ = await rounds(tv, phone)
        check(phone["key|debrid|realdebrid"] == .string("SECRET-rd-5678") && phone["live.list|a"] == .string("SECRET-list"), "a change goes back the other way")
        tv["key|debrid|realdebrid"] = nil
        _ = tv.openSealed()
        _ = await rounds(tv, phone)
        check(phone["key|debrid|realdebrid"] == nil, "a removal follows")
        // A device that starts again keeps its key; one locked by hand forgets it.
        phone.restart()
        check(phone.cloud.sealState == .ready, "the key outlives a restart")
        phone.cloud.lock()
        check(phone.cloud.sealState == .locked && !phone.isSealKept, "locking forgets the key")
        // A new passphrase set elsewhere: the old key is dropped and nothing is written with it.
        let before = await file(CloudSeal.fileName("main"))
        phone.restart()
        phone.cloud.unlock(words)
        await wait(60) { !phone.cloud.isUnlocking }
        tv.cloud.startOver("a different passphrase")
        await wait(60) { !tv.cloud.isUnlocking }
        let kept = await file(CloudSeal.fileName("main"))
        check(tv.cloud.sealState == .ready && kept == before, "a new passphrase")
        phone["key|tmdb"] = .string("SECRET-tmdb")
        _ = phone.openSealed()
        _ = await rounds(phone)
        check(phone.cloud.sealState == .changed && !phone.isSealKept, "the other device asks again")
        check(await file(CloudSeal.fileName("main")) == before, "and writes nothing with the old key")
        tv["key|omdb"] = .string("SECRET-omdb")
        _ = tv.openSealed()
        _ = await rounds(tv)
        check(await file(CloudSeal.fileName("main")) != before, "the new key writes the box again")
        phone.cloud.unlock("a different passphrase")
        await wait(60) { !phone.cloud.isUnlocking }
        _ = await rounds(phone, tv)
        check(phone.cloud.sealState == .ready && phone["key|omdb"] == .string("SECRET-omdb") && tv["key|tmdb"] == .string("SECRET-tmdb"), "and both meet again")
        // A damaged sealed file is never written over.
        await control(["put": .object(["file": .string(CloudSeal.fileName("main")), "content": .string("{broken")])])
        tv["key|omdb"] = .string("SECRET-omdb-2")
        _ = tv.openSealed()
        _ = await rounds(tv)
        check(await file(CloudSeal.fileName("main")) == .string("{broken") && tv.cloud.problem != nil, "a sealed file that won't open is left alone")
        check(await ask("/_log")["leaks"]?.array?.isEmpty == true, "the pretend GitHub saw no leak")
    }

    /// The addon list in the sealed file: the same ids as the desktop's, built-ins untouched, places and switches kept.
    private static func addons() {
        let torrentio = "https://torrentio.strem.fun/manifest.json", other = "https://x.example/é/manifest.json"
        check(CloudAddons.id(torrentio) == "a0f9f0e4e87cdf6e" && CloudAddons.id(other) == "b6a89a06835fdd34" && CloudAddons.id("") == "811c9dc51b873593",
              "an addon's id is the same as in the other apps")
        let builtIn = { (url: String) in url.contains("cinemeta") }
        typealias Entry = CloudAddons.Entry
        let a = "https://a.example/manifest.json", b = "https://b.example/SECRET/manifest.json", c = "https://c.example/manifest.json", cine = "https://v3-cinemeta.strem.io/manifest.json"
        let values = CloudAddons.values([Entry(url: cine), Entry(url: a), Entry(url: b, off: true), Entry(url: "not an address")], builtIn: builtIn)
        check(values.count == 2 && values[CloudAddons.family + CloudAddons.id(a)] == .object(["url": .string(a), "n": .number(0)])
              && values[CloudAddons.family + CloudAddons.id(b)] == .object(["url": .string(b), "n": .number(1), "off": .bool(true)]), "addons are sent with their place, built-ins left out")
        func key(_ url: String) -> String { CloudAddons.family + CloudAddons.id(url) }
        let came: [String: LinkValue] = [key(c): .object(["url": .string(c), "n": .number(0)]), key(b): .object(["url": .string(b), "n": .number(1)]),
                                          key(a): .null, key(cine): .null]
        var (list, missing) = CloudAddons.applied(came, to: [Entry(url: cine), Entry(url: a), Entry(url: b, off: true)], builtIn: builtIn)
        check(list == [Entry(url: cine), Entry(url: b)] && missing == [Entry(url: c)], "a removal follows, a new one waits to be installed, built-ins stay")
        list.append(Entry(url: "https://C.example"))
        (list, missing) = CloudAddons.applied(came, to: list, builtIn: builtIn)
        check(list == [Entry(url: cine), Entry(url: "https://C.example"), Entry(url: b)] && missing.isEmpty, "once installed it takes its place, however its address was written")
        (list, _) = CloudAddons.applied([key(a): .object(["url": .string(c), "n": .number(0)])], to: list, builtIn: builtIn)
        check(list.count == 2 + 1 && !list.contains { $0.url == c }, "an address that doesn't match its id is ignored")
        typealias Extension = CloudExtensions.Entry
        let manga = Extension(format: CloudExtensions.seanime, id: "Chikari", url: "https://example.org/chikari/manifest.json", off: true)
        check(manga.key == "key|ext|aa19a3abb0bf3c35" && Extension(format: "aidoku", id: "en.Site", url: a).key == "key|ext|5f0572e4806867a2",
              "an extension's key is the same as in the other apps")
        check(CloudExtensions.entry(manga.key, manga.value) == manga && CloudExtensions.entry("key|ext|0", manga.value) == nil
              && CloudExtensions.values([manga, Extension(format: "sora", id: "x", url: "pasted")]).count == 1, "an extension goes out and comes back, a pasted one stays")
    }

    /// A sign-in that ends on one device is not taken away from the others.
    private static func away() {
        var held: [String: LinkValue] = ["key|trakt": .string("a"), "key|tmdb": .string("b")]
        var trakt = LinkLine(key: "key|trakt", read: { held.filter { $0.key == "key|trakt" } }, write: { _ in })
        trakt.away = { _ in true }
        let table = LinkTable([trakt, LinkLine(key: "key|tmdb", read: { held.filter { $0.key == "key|tmdb" } }, write: { _ in })]), book = LinkBook()
        LinkSync.look(book, table, now: LinkSync.now)
        held = [:]
        LinkSync.look(book, table, now: LinkSync.now + 10)
        check(book.items["key|trakt"]?.v == .string("a") && book.items["key|tmdb"]?.v == .null, "a sign-out stays on its own device, a removed key does not")
    }

    /// Home under `key|home|`: the same values as `tests/cloud-home-layout.test.ts` in the desktop app, letter for letter.
    private static func home() {
        typealias Shared = CloudLayout.Shared
        typealias Carry = CloudLayout.Carry
        let phoneText = #"{"key|home|hidden|tmdb-top-rated-tv":true,"key|home|name|addon:org.example.kitsu:anime:kitsu-anime-trending":"Kitsu now","key|home|name|tmdb-trending-movies":"Hot movies","key|home|order":{"known":["addon:org.example.kitsu:anime:kitsu-anime-trending","cm-drama-tv","svc-netflix-tvmovie","tmdb-anime-crunchyroll","tmdb-top-rated-tv","tmdb-trending-movies","top10"],"order":["top10","addon:org.example.kitsu:anime:kitsu-anime-trending","svc-netflix-tvmovie","tmdb-trending-movies","cm-drama-tv"]},"key|home|top|tmdb-anime-crunchyroll":true,"key|home|top|top10":false}"#
        let webText = #"{"key|home|hidden|cm-horror":true,"key|home|hidden|tmdb-top-rated-tv":true,"key|home|name|addon:org.example.kitsu:anime:kitsu-anime-trending":"Kitsu now","key|home|name|tmdb-trending-movies":"Hot movies","key|home|order":{"known":["addon:org.example.kitsu:anime:kitsu-anime-trending","anime-airing","cm-drama-tv","svc-netflix-tvmovie","tmdb-anime-crunchyroll","tmdb-now-playing","tmdb-top-rated-tv","tmdb-trending-movies","top10"],"order":["tmdb-now-playing","anime-airing","top10","addon:org.example.kitsu:anime:kitsu-anime-trending","svc-netflix-tvmovie","tmdb-trending-movies","cm-drama-tv"]},"key|home|shown|tmdb-airing-today":true,"key|home|top|tmdb-anime-crunchyroll":true,"key|home|top|top10":false}"#
        /// A device's Home with the line it syncs through. `shown` lives in the carry when the app has no use for it.
        @MainActor final class HomeDevice {
            var rows: Shared, carry: Carry, names: CloudLayout.Names
            private(set) var line: LinkLine!
            init(_ rows: Shared = Shared(), carry: Carry = Carry(), names: CloudLayout.Names, shownInCarry: Bool) {
                (self.rows, self.carry, self.names) = (rows, carry, names)
                line = CloudLayout.line(names: { [unowned self] in self.names }, rows: { [unowned self] carry in
                    var rows = self.rows
                    if shownInCarry { rows.shown = carry.shown }
                    return rows
                }, apply: { [unowned self] in self.rows = $0 }, carry: { [unowned self] in self.carry }, keep: { [unowned self] in self.carry = $0 })
            }
            /// The same bytes as the desktop's `canonical`.
            var sends: String? { line.read().map { String(decoding: LinkValue.object($0).data, as: UTF8.self) } }
            func take(_ text: String) { if case .object(let values)? = LinkValue(data: Data(text.utf8)) { line.write(values) } }
        }
        let kitsu = CloudLayout.Addon(url: "https://anime-kitsu.strem.fun/manifest.json", manifest: "org.example.kitsu", catalogs: [("anime", "kitsu-anime-trending")])
        let phone = CloudLayout.phone([kitsu]), tv = CloudLayout.tv([kitsu])
        let kitsuHere = "addon-https://anime-kitsu.strem.fun/manifest.json|anime/kitsu-anime-trending"
        // The hidden row and the numbered one were in its order once, so its order has heard of them.
        let iPhone = HomeDevice(Shared(order: ["tmdb-trending", kitsuHere, "svc-netflix-tvmovie", "tmdb-trending-movies", "cm-s-drama"],
                                   hidden: ["tmdb-top-tv", "addon-https://gone.example/manifest.json|movie/x"],
                                   names: ["tmdb-trending-movies": "Hot movies", kitsuHere: "Kitsu now"], ranked: ["a-tmdb-crunchyroll"], plain: ["tmdb-trending"]),
                            carry: Carry(known: ["tmdb-anime-crunchyroll", "tmdb-top-rated-tv"]), names: phone, shownInCarry: true)
        check(iPhone.sends == phoneText, "the iPhone's Home goes out under the shared names, a key for each row")
        iPhone.take(webText)
        check(iPhone.rows == Shared(order: ["tmdb-now-playing", "anime-airing", "tmdb-trending", kitsuHere, "svc-netflix-tvmovie", "tmdb-trending-movies", "cm-s-drama"],
                                    hidden: ["cm-horror", "tmdb-top-tv"], names: ["tmdb-trending-movies": "Hot movies", kitsuHere: "Kitsu now"],
                                    ranked: ["a-tmdb-crunchyroll"], plain: ["tmdb-trending"], shown: ["tmdb-airing-today"]) && iPhone.carry.shown == ["tmdb-airing-today"],
              "the desktop's Home comes in under the iPhone's names")
        check(iPhone.sends == webText, "and goes out again the same, so it settles")
        let kitsuTV = "addon:https://anime-kitsu.strem.fun|anime|kitsu-anime-trending"
        let appleTV = HomeDevice(names: tv, shownInCarry: false)
        check(appleTV.sends == "{}", "an empty Home sends nothing")
        appleTV.take(webText)
        check(appleTV.rows == Shared(order: ["tmdb-now-playing", "anime-airing", "top10", kitsuTV, "svc-netflix-tvmovie", "tmdb-trending-movies", "cm-drama-tv"],
                                     hidden: ["cm-horror", "tmdb-top-rated-tv"], names: ["tmdb-trending-movies": "Hot movies", kitsuTV: "Kitsu now"],
                                     ranked: ["a-tmdb-crunchyroll"], plain: ["top10"], shown: ["tmdb-airing-today"]), "the Apple TV takes it under its own names")
        check(appleTV.sends == webText, "and the Apple TV sends back the same")
        // Rows the sender never heard of keep their place; rows it knew and dropped go; an unhide spreads.
        let held = Shared(order: ["x", "a", "mine", "gone", "b"], hidden: ["gone"])
        let next = CloudLayout.take([CloudLayout.orderKey: .object(["order": .array([.string("b"), .string("a")]), "known": .array(["a", "b", "gone"].map(LinkValue.string))]),
                                     "key|home|hidden|gone": .null], held: held, known: [])
        check(next.home.order == ["x", "b", "a", "mine"] && next.home.hidden.isEmpty && next.known == ["a", "b", "gone", "mine", "x"],
              "a row only this device has keeps its place, a dropped one goes, an unhide spreads")
        // One row's key says nothing about the others.
        let mixed = Shared(order: ["a", "b"], hidden: ["a"], names: ["b": "Bee"], ranked: ["c"])
        let cleared = CloudLayout.take(["key|home|name|b": .null], held: mixed, known: ["a", "b"]).home
        let shownAgain = CloudLayout.take(["key|home|hidden|a": .null, "key|home|top|c": .bool(false)], held: mixed, known: ["a", "b"]).home
        check(cleared == Shared(order: ["a", "b"], hidden: ["a"], ranked: ["c"]) && shownAgain == Shared(order: ["a", "b"], names: ["b": "Bee"], plain: ["c"]),
              "a change to one row's key leaves the other rows alone")
        // The live failure: one device clears a name, the other shows a hidden row ~30 s later before it hears. Both stay.
        let plainNames = CloudLayout.Names([], aliases: [:]) { _, _, _ in "" }
        let one = HomeDevice(Shared(order: ["cm-action"], hidden: ["cm-horror"], names: ["cm-action": "Big Fights"]), names: plainNames, shownInCarry: false)
        let two = HomeDevice(names: plainNames, shownInCarry: false)
        let books = (LinkBook(), LinkBook()), tables = (LinkTable([one.line]), LinkTable([two.line]))
        func round(_ now: Double, _ late: Double? = nil) {
            let late = late ?? now
            LinkSync.look(books.0, tables.0, now: now)
            LinkSync.look(books.1, tables.1, now: late)
            LinkSync.merge(books.0, tables.0, books.1.items, now: late)
            LinkSync.merge(books.1, tables.1, books.0.items, now: late)
        }
        round(1000); round(2000)
        check(two.rows.names == ["cm-action": "Big Fights"] && two.rows.hidden == ["cm-horror"], "a second device takes the first one's Home")
        one.rows.names = [:]
        two.rows.hidden = []
        round(3000, 33_000); round(4000)
        check(one.rows.names.isEmpty && two.rows.names.isEmpty && one.rows.hidden.isEmpty && two.rows.hidden.isEmpty && one.sends == two.sends,
              "two devices that change different rows at once both keep their change")
        // Harbor's own rows, switched off on one device. The same text is OWN_HIDDEN in the desktop's test.
        let ownHidden = #"{"key|home|hidden|coming-up":true,"key|home|hidden|home-manga":true,"key|home|hidden|new-episodes":true}"#
        let off = HomeDevice(Shared(hidden: ["home-manga", "new-episodes", "coming-up"]), names: phone, shownInCarry: true)
        let other = HomeDevice(names: phone, shownInCarry: true)
        check(off.sends == ownHidden, "Harbor's own rows go out under the names every Harbor gives them")
        other.take(ownHidden)
        check(other.sends == ownHidden && other.rows.hidden == ["coming-up", "home-manga", "new-episodes"], "and come in the same, so it settles")
        other.take(#"{"key|home|hidden|coming-up":null,"key|home|hidden|home-manga":null}"#)
        check(other.rows.hidden == ["new-episodes"], "showing one again spreads too")
        // An addon this device lacks: its rows' absence takes nothing away.
        let bare = HomeDevice(names: CloudLayout.tv([]), shownInCarry: false)
        check(bare.line.away?("key|home|hidden|addon:org.example.kitsu:anime:kitsu-anime-trending") == true && bare.line.away?("key|home|hidden|top10") == false
              && appleTV.line.away?("key|home|hidden|addon:org.example.kitsu:anime:kitsu-anime-trending") == false, "a row of an addon that isn't here says nothing when absent")
        check(CloudLayout.addonRow("a:b%c", "movie", "x") == "addon:a%3Ab%25c:movie:x", "an addon row's parts are escaped")
        check(phone.own("tmdb-trending") == nil && phone.own("top10") == "tmdb-trending" && tv.own("tmdb-anime-long") == "a-tmdb-long", "names map both ways, never twice")
        let leak = HomeDevice(Shared(order: ["addon-https://k.example/SECRET/manifest.json|movie/x", "a"], names: ["addon-https://k.example/SECRET/manifest.json|movie/x": "Mine"]),
                          names: phone, shownInCarry: true)
        check(leak.sends.map { !$0.contains("SECRET") && !$0.contains("://") } == true, "an addon's address never leaves")
    }

    private static func small() {
        check(CloudGitHub(pretend: "https://example.com") == nil && CloudGitHub(pretend: "http://127.0.0.1.example.com") == nil, "only this Mac can pretend")
        check((try? CloudFile(Data(#"{"format":"harbor-sync","v":2,"items":{}}"#.utf8))) == nil, "a newer file is not touched")
        var file = CloudFile()
        let now = LinkSync.now
        file.take(["a|1": LinkItem(at: now - 91 * 86_400_000, v: .null), "key|x": LinkItem(at: now, v: .bool(true)), "b|1": LinkItem(at: now, v: .bool(true))], now: now)
        check(Array(file.items.keys) == ["b|1"], "old removals and sealed lines are dropped")
        check(CloudRows.joined(["b", "a"], ["a", "addon:http://x|m|c", "b"]) == ["b", "a", "addon:http://x|m|c"], "an addon's row keeps its place here")
        addons()
        away()
        home()
        let own = CloudSettings.lines.map(\.key)
        check(Set(own).count == own.count && !own.contains { key in ["key", "token", "url", "session", "server", "pin", "password"].contains { key.lowercased().hasSuffix($0) } }, "no setting sounds like a key")
    }
}
#endif
