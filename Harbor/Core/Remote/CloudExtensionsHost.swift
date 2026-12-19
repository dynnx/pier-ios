import Foundation

/// This iPhone's extensions, for `CloudExtensions`.
@MainActor
struct ExtensionHost: CloudExtensionHost {
    static let placer = CloudExtensionPlacer(ExtensionHost())

    private var manga: MangaExtensionStore { .shared }
    private var foreign: ForeignAddons { .shared }

    var owner: String { ProfileStore.shared.activeID }
    var entries: [CloudExtensions.Entry]? {
        guard !manga.isBlocked, !foreign.isBlocked(.streams), !foreign.isBlocked(.manga) else { return nil }
        return manga.installed.map { .init(format: CloudExtensions.seanime, id: $0.id, url: $0.manifest.manifestURI ?? "", off: !$0.isEnabled) }
            + foreign.installed.map { .init(format: $0.entry.format, id: $0.entry.id, url: $0.home ?? "", off: !$0.isOn) }
    }
    func install(_ entry: CloudExtensions.Entry) async throws {
        if entry.format == CloudExtensions.seanime {
            guard let found = try await manga.lookUp(entry.url).first(where: { $0.id.lowercased() == entry.id.lowercased() }) else {
                throw MangaExtensionStore.Failure(message: "That extension isn't at its address any more.")
            }
            try await manga.install(found, makeActive: false)
            return
        }
        let store = foreign
        let (found, list) = try await ForeignAddons.formats.sent(entry.url, format: entry.format, id: entry.id, web: ForeignAddons.webForLinks)
        guard ParentalStore.shared.allowsAdult || !found.nsfw else { throw ForeignError(message: "Adult extensions are hidden on this \(CastHere.name).") }
        try await store.add(found, from: list)
    }
    func remove(_ entry: CloudExtensions.Entry) {
        if entry.format == CloudExtensions.seanime { manga.installed.filter { same($0, entry) }.forEach { manga.remove($0.id) } }
        else { foreign.installed.filter { same($0, entry) }.forEach { foreign.remove($0.id) } }
    }
    func setOn(_ entry: CloudExtensions.Entry, _ on: Bool) {
        if entry.format == CloudExtensions.seanime { manga.installed.filter { same($0, entry) }.forEach { manga.setEnabled($0.id, on) } }
        else { foreign.installed.filter { same($0, entry) }.forEach { foreign.setOn($0.id, on) } }
    }
    private func same(_ a: MangaExtensionStore.Installed, _ b: CloudExtensions.Entry) -> Bool { a.id == b.id }
    private func same(_ a: ForeignAddon, _ b: CloudExtensions.Entry) -> Bool { a.entry.format == b.format && a.entry.id == b.id }
}
