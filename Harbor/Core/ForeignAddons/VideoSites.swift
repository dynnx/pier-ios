import Foundation
import Observation

/// The active profile's video sites made for the Grayjay app. They have no sign-in and no captcha window in Harbor.
@Observable @MainActor
final class VideoSites {
    private(set) static var shared = VideoSites()
    static func useActiveProfile() { shared = VideoSites() }

    private(set) var installed: [ForeignSite]
    @ObservationIgnored private let space = ProfileSpace.current
    @ObservationIgnored private var running: [String: (state: Int, runner: ForeignSiteRunner)] = [:]
    nonisolated private static let file = "video-sites.json", checkedKey = "video.sites.checked"
    nonisolated static let web = ForeignWeb()
    nonisolated static let sites = ForeignSites(formats: ForeignAddons.formats, web: web)

    private init() { installed = Storage.load([ForeignSite].self, from: ProfileSpace.current.file(Self.file)) ?? [] }

    /// Harbor can't check what a site shows, so a kid gets none and neither does a locked adult filter.
    var isBlocked: Bool { KidsGate.isActive || ParentalStore.shared.locksAdult }
    var usable: [ForeignSite] { isBlocked ? [] : installed.filter(\.isOn) }
    func site(_ id: String) -> ForeignSite? { installed.first { $0.id == id } }

    nonisolated static func picture(_ address: String?) -> URL? { address.flatMap { web.mayReach($0) ? URL(string: $0) : nil } }

    // MARK: Files

    private func fileName(_ id: String) -> String { space.file("video-site-\(ForeignSite.fileName(id)).json") }
    private func stateName(_ id: String) -> String { space.file("video-site-\(ForeignSite.fileName(id)).state") }
    private func save() { Storage.save(installed, to: space.file(Self.file)) }
    nonisolated private static func write(_ file: ForeignSite.File, to name: String) throws {
        do { try JSONEncoder().encode(file).write(to: Storage.url(name), options: .atomic) } catch { throw ForeignError(message: "There isn't enough space on this \(CastHere.name).") }
    }

    func runner(_ site: ForeignSite) -> ForeignSiteRunner {
        var h = Hasher()
        h.combine(site.version)
        h.combine(site.settings)
        let state = h.finalize()
        if let hit = running[site.id], hit.state == state { return hit.runner }
        let file = fileName(site.id), kept = stateName(site.id)
        let made = Self.sites.runner(site, file: { [weak self] in
            if let data = try? Data(contentsOf: Storage.url(file)), let held = try? JSONDecoder().decode(ForeignSite.File.self, from: data) { return held }
            let offer = try await Self.sites.files(of: site)
            try Self.write(offer.file, to: file)
            if offer.site.version != site.version {
                await self?.change(site.id) { if $0.version == site.version { $0.config = offer.site.config; $0.isSigned = offer.site.isSigned; $0.update = nil } }
            }
            return offer.file
        }, state: { try? String(contentsOf: Storage.url(kept), encoding: .utf8) }, keep: { text in
            // It can hold visitor keys.
            try? Data(text.utf8).write(to: Storage.url(kept), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        })
        running[site.id] = (state, made)
        return made
    }
    func fields(_ site: ForeignSite) -> [ForeignSite.Field] { Storage.load(ForeignSite.File.self, from: fileName(site.id))?.fields ?? [] }

    // MARK: Adding and changing

    /// Starts the site once, then adds it or replaces the older copy. The person has said yes by now.
    func add(_ offer: ForeignSite.Offer) async throws {
        _ = try await Self.sites.runner(offer.site, file: { offer.file }, state: { nil }, keep: { _ in }).abilities()
        guard Self.shared === self, !isBlocked else { return }
        try Self.write(offer.file, to: fileName(offer.site.id))
        running[offer.site.id] = nil
        var site = offer.site
        site.update = nil
        if let i = installed.firstIndex(where: { $0.id == site.id }) { installed[i] = site } else { installed.append(site) }
        save()
    }
    func remove(_ id: String) {
        Storage.remove(fileName(id))
        Storage.remove(stateName(id))
        running[id] = nil
        installed.removeAll { $0.id == id }
        save()
    }
    func setOn(_ id: String, _ on: Bool) { change(id) { $0.isOn = on } }
    func setSettings(_ id: String, _ settings: [String: String]) { change(id) { $0.settings = settings } }
    private func change(_ id: String, _ edit: (inout ForeignSite) -> Void) {
        guard let i = installed.firstIndex(where: { $0.id == id }) else { return }
        edit(&installed[i])
        save()
    }

    /// At most once a day unless asked. Only the version number is read; nothing changes until the person says so.
    func checkForUpdates(force: Bool = false) async {
        guard !installed.isEmpty, !OfflineMode.shared.isOn else { return }
        if !force, let last = space.defaults.object(forKey: Self.checkedKey) as? Date, Date().timeIntervalSince(last) < 86_400 { return }
        space.defaults.set(Date(), forKey: Self.checkedKey)
        for site in installed { if let version = await Self.sites.newerVersion(of: site) { change(site.id) { $0.update = version } } }
    }

    // MARK: Playing

    func play(_ video: ForeignSiteVideo, from site: ForeignSite) async {
        guard let first = video.choices.first else { return }
        var r = PlaybackRequest(url: first.url, headers: first.headers, title: video.item.name)
        r.subtitle = [video.item.person?.name, site.name].compactMap { $0 }.joined(separator: " · ")
        r.artwork = Self.picture(video.item.picture)
        r.isLive = first.isLive || video.item.isLive
        r.sources = video.choices.map { c in PlaybackSource(id: c.id, title: c.label, detail: site.name, isCurrent: c == first) { _ in (c.url, c.headers) } }
        for c in video.choices { if let sound = c.sound { r.sounds[c.url] = sound } }
        r.externalSubtitles = await subtitles(video, site)
        guard !Task.isCancelled, !isBlocked else { return }
        PlayerPresenter.shared.play(r)
    }

    /// A YouTube video whose files the site's code can't get at plays in YouTube's own player.
    func playYouTube(_ id: String, _ item: ForeignSiteItem, from site: ForeignSite) {
        guard !isBlocked, let page = YouTubeVideo.page(id) else { return }
        var r = PlaybackRequest(url: page, headers: [:], title: item.name)
        r.subtitle = [item.person?.name, site.name].compactMap { $0 }.joined(separator: " · ")
        r.artwork = Self.picture(item.picture)
        PlayerPresenter.shared.play(r)
    }

    /// Those with an address are loaded by the player. The site hands over the others itself, so they become files.
    private func subtitles(_ video: ForeignSiteVideo, _ site: ForeignSite) async -> [SubtitleTrack] {
        let runner = runner(site), readable = video.subtitles.filter { $0.fileType != "ttml" }
        func track(_ s: ForeignSiteSubtitle, _ url: String) -> SubtitleTrack {
            SubtitleTrack(id: "site-\(s.id)", url: url, lang: s.language?.nilIfEmpty ?? ForeignMatch.languageCode(s.name) ?? "und", label: s.name)
        }
        var tracks = readable.compactMap { s in s.url.flatMap { Self.web.mayReach($0) ? track(s, $0) : nil } }
        let wanted = Set(AppSettings.shared.preferredLanguages.map(LanguageNames.twoLetter) + [LanguageNames.twoLetter(AppSettings.shared.subtitleLanguage), "en"])
        let inside = readable.filter { $0.url == nil }
        let chosen = inside.filter { wanted.contains(LanguageNames.twoLetter($0.language ?? "")) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("video-site-subtitles")
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for s in (chosen.isEmpty ? inside : chosen).prefix(4) {
            guard let text = try? await ForeignStreams.within(6, CancellationError(), { try await runner.subtitle(s.id, of: video) }), !text.isEmpty else { continue }
            let file = folder.appendingPathComponent("\(s.id).\(s.fileType)")
            if (try? Data(text.utf8).write(to: file)) != nil { tracks.append(track(s, file.absoluteString)) }
        }
        return tracks
    }
}
