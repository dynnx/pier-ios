import SwiftUI

extension CommunityKind {
    var title: String {
        switch self {
        case .video: "Films and shows"
        case .anime: "Anime"
        case .manga: "Manga"
        case .comics: "Comics"
        case .books: "Books"
        case .sites: "Video sites"
        }
    }
    /// Off because of a kids profile or the parental lock: Pier can't check what these show.
    @MainActor var isBlocked: Bool {
        switch self {
        case .video, .anime: ForeignAddons.shared.isBlocked(.streams)
        case .manga, .comics: ForeignAddons.shared.isBlocked(.manga) || MangaExtensionStore.shared.isBlocked
        case .books: ForeignAddons.shared.isBlocked(.novels)
        case .sites: VideoSites.shared.isBlocked
        }
    }
}

/// Adds one addon from the public lists, through the same places as adding by link. Asks first.
@MainActor @Observable
final class CommunityInstaller {
    enum State { case new, busy, needsSetup(String), added }

    var asking: CommunityAddon?
    var settingUp: String?
    var offer: ForeignSite.Offer?
    private(set) var problems: [String: String] = [:]
    private var busy: Set<String> = []

    func state(_ a: CommunityAddon) -> State {
        if busy.contains(a.id) { return .busy }
        switch a.format {
        case "seanime-manga":
            guard let e = MangaExtensionStore.shared.installed.first(where: { $0.id == a.entryId }) else { return .new }
            return e.needsSetup ? .needsSetup(e.id) : .added
        case "grayjay":
            return VideoSites.shared.installed.contains { $0.address == a.address } ? .added : .new
        default:
            guard let key = CommunityLists.shared.entry(a)?.key, let e = ForeignAddons.shared.addon(key) else { return .new }
            return ForeignAddons.shared.needsSetup(e) ? .needsSetup(e.id) : .added
        }
    }

    /// A video site has a page of its own that says what it may reach, so that one asks instead.
    func add(_ a: CommunityAddon) { if a.format == "grayjay" { install(a) } else { asking = a } }

    func install(_ a: CommunityAddon) {
        guard busy.insert(a.id).inserted else { return }
        problems[a.id] = nil
        Task {
            do { try await bring(a) } catch {
                Haptics.warn()
                problems[a.id] = error.localizedDescription
            }
            busy.remove(a.id)
        }
    }

    private func bring(_ a: CommunityAddon) async throws {
        if OfflineMode.shared.isOn { throw ForeignError(message: "Pier is in offline mode.") }
        let source: String
        switch a.format {
        case "grayjay":
            guard case .offer(let o) = try await VideoSites.sites.look(a.address, installed: VideoSites.shared.installed) else {
                throw ForeignError(message: "That address is not a video site.")
            }
            offer = o
            return
        case "seanime-manga":
            let store = MangaExtensionStore.shared, found = try await store.lookUp(a.address)
            guard let one = found.first(where: { $0.id == a.entryId }) else { throw ForeignError(message: "That addon isn't at its address any more.") }
            try await store.install(one, makeActive: false)
            if store.installed.first(where: { $0.id == one.id })?.needsSetup == true { settingUp = one.id }
            source = MangaExtensionStore.prefix + one.id
        default:
            let store = ForeignAddons.shared
            guard let entry = CommunityLists.shared.entry(a) else { throw ForeignError(message: "That addon isn't in its list any more.") }
            try await store.add(entry, from: a.listAddress)
            if let there = store.addon(entry.key), store.needsSetup(there) { settingUp = there.id }
            source = ForeignAddons.mangaPrefix + entry.key
        }
        if a.kinds.contains(.comics) { Comics.shared.set(a.kinds.contains(.manga) ? .both : .comics, for: source) }
        Haptics.success()
    }
}

/// One addon from the lists: what it is, and the button to add it.
struct CommunityListRow: View {
    let addon: CommunityAddon
    let installer: CommunityInstaller

    private var small: String {
        let names = addon.languages.prefix(3).map { $0 == "multi" ? "Many languages" : MangaFormat.languageName($0) }
        return ([addon.family] + addon.kinds.map(\.title) + [names.joined(separator: ", "), addon.adult ? "18+" : ""]).filter { !$0.isEmpty }.joined(separator: " · ")
    }
    private var covers: String? { addon.summary?.nilIfEmpty ?? addon.site.flatMap { URL(string: $0)?.host ?? $0.nilIfEmpty } }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            MangaExtensionIcon(url: addon.icon?.absoluteString)
            VStack(alignment: .leading, spacing: 3) {
                Text(addon.name).font(.system(size: 16, weight: .medium)).foregroundStyle(Color.ink)
                Text(small).font(.system(size: 13)).foregroundStyle(Color.inkSubtle)
                if let covers { Text(covers).font(.footnote).foregroundStyle(Color.inkMuted).lineLimit(2) }
                if let problem = installer.problems[addon.id] { StatusLine(kind: .failure, text: problem).lineLimit(5) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            button
        }
        .padding(.vertical, 2)
        .harborRows()
    }

    @ViewBuilder private var button: some View {
        switch installer.state(addon) {
        case .new: Button("Add") { installer.add(addon) }.readingSmallButton().accessibilityLabel("Add \(addon.name)")
        case .busy: ProgressView().accessibilityLabel("Adding")
        case .needsSetup(let id): Button("Set up") { installer.settingUp = id }.readingSmallButton().accessibilityLabel("Set up \(addon.name)")
        case .added: Text("Added").font(.footnote).foregroundStyle(Color.inkSubtle).fixedSize()
        }
    }
}

private struct CommunityInstalls: ViewModifier {
    @Bindable var installer: CommunityInstaller

    func body(content: Content) -> some View {
        content
            .alert("Add \(installer.asking?.name ?? "this addon")?", isPresented: Binding(get: { installer.asking != nil }, set: { if !$0 { installer.asking = nil } }),
                   presenting: installer.asking) { addon in
                Button("Add") { installer.install(addon) }
                Button("Cancel", role: .cancel) {}
            } message: { addon in
                Text("\(addon.address)\n\nExtensions are small programs made by other people, and Pier hasn't checked these. Only continue if you trust where this one comes from.")
            }
            .sheet(isPresented: Binding(get: { installer.settingUp != nil }, set: { if !$0 { installer.settingUp = nil } })) {
                if let id = installer.settingUp {
                    page { if ForeignAddons.shared.addon(id) != nil { ForeignAddonDetail(id: id) } else { MangaExtensionDetail(id: id) } }
                }
            }
            .sheet(isPresented: Binding(get: { installer.offer != nil }, set: { if !$0 { installer.offer = nil } })) {
                if let offer = installer.offer { page { VideoSiteOfferView(offer: offer) { installer.offer = nil } } }
            }
    }

    private func page(@ViewBuilder _ content: () -> some View) -> some View {
        NavigationStack {
            content().toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { installer.settingUp = nil; installer.offer = nil }.fontWeight(.semibold)
                }
            }
        }
        .tint(Color.accent)
        .presentationBackground(Color.canvas)
    }
}

extension View {
    /// The question before adding, and the pages that setting up needs.
    func communityInstalls(_ installer: CommunityInstaller) -> some View { modifier(CommunityInstalls(installer: installer)) }
}
