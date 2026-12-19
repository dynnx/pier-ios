import SwiftUI

/// Changes the tiles of one's own Home, with the steps back.
@MainActor
@Observable
final class HomeTileEdits {
    private(set) var past: [[HomeTile]] = []
    private var store: HomeRailsStore { .shared }

    func change(_ next: [HomeTile]) {
        guard next != store.tiles else { return }
        past.append(store.tiles)
        if past.count > 40 { past.removeFirst() }
        store.tiles = next
    }
    func undo() { if let last = past.popLast() { store.tiles = last } }

    /// The normal Home as it stands, so nobody starts from nothing.
    static func copyOfHome() -> [HomeTile] {
        let store = HomeRailsStore.shared, names = HomeRailsStore.names(), model = HomeModel()
        let usual = Dictionary(model.outline().map { ($0.id, $0.style) }) { a, _ in a }
        var parts = HomeTiles.Parts()
        parts.banner = store.showBanner ? store.bannerRow ?? HomeTiles.mix : nil
        parts.continueWatching = AppSettings.shared.showContinueWatching
        for slot in store.slots(model.outline()) {
            switch slot {
            case .row(let row) where HomeStreamingRow.isService(row): parts.streaming = true
            case .row(let row):
                guard let key = names.shared(row.id) else { continue }
                let seed = HomeTiles.SeedRow(key: key, rank: usual[row.id] == .rank, ranked: row.style == .rank)
                if parts.streaming { parts.rest.append(seed) } else { parts.top.append(seed) }
            case .own(let own):
                let seed = HomeTiles.SeedRow(key: own.rawValue)
                if parts.streaming { parts.rest.append(seed) } else { parts.top.append(seed) }
            }
        }
        return HomeTiles.fromHome(parts)
    }
}

/// What a tile is called and what it can be changed into.
@MainActor
struct HomeTileWords {
    let names = HomeRailsStore.names()
    /// Everything Home could show, under the names the person gave it.
    let rows: [HomeRow]
    private let byID: [String: HomeRow]

    init() {
        rows = HomeRailsStore.shared.arranged(HomeModel().outline(everything: true), includingHidden: true)
        byID = Dictionary(rows.map { ($0.id, $0) }) { a, _ in a }
    }

    func row(_ shared: String?) -> HomeRow? { shared.flatMap(names.own).flatMap { byID[$0] } }

    func title(_ choice: HomeTile.Choice) -> String {
        switch choice.kind {
        case .continue: "Continue Watching"
        case .streaming: "Streaming services"
        case .collections: "Collections"
        case .page: choice.source.flatMap(HomeTilePage.init)?.title ?? words(choice.source)
        case .banner where choice.source == HomeTiles.picks: "Featured picks"
        case .banner where choice.source == HomeTiles.mix: "What you're watching, then picks"
        case .banner, .row:
            choice.source.flatMap(HomeRailsStore.OwnRow.init).map(HomeRailsStore.shared.title) ?? row(choice.source)?.title ?? words(choice.source)
        }
    }
    /// A name for something this device doesn't have: the last part of its key.
    private func words(_ key: String?) -> String {
        let last = (key ?? "").split(separator: ":").last.map(String.init) ?? ""
        let text = last.replacingOccurrences(of: "source-", with: "").replacingOccurrences(of: "[-_]+", with: " ", options: .regularExpression)
        return UUID(uuidString: String(last.dropFirst(HomeRailsStore.listPrefix.count))) != nil ? "A list" : text.prefix(1).uppercased() + text.dropFirst()
    }

    func isKnown(_ tile: HomeTile) -> Bool {
        switch tile.kind {
        case .row: tile.source.flatMap(HomeRailsStore.OwnRow.init)?.isPossible ?? (row(tile.source) != nil)
        case .banner: tile.source == HomeTiles.mix || tile.source == HomeTiles.picks || row(tile.source) != nil
        case .page: tile.source.flatMap(HomeTilePage.init)?.isAvailable ?? false
        case .collections: AppSettings.shared.hasTMDB
        case .streaming: rows.contains(where: HomeStreamingRow.isService)
        case .continue: true
        }
    }
    /// The shapes a tile can take. Harbor's own rows and added folders have one of their own.
    func looks(_ tile: HomeTile) -> [HomeTile.Look] {
        guard tile.kind == .row else { return tile.kind.looks }
        return tile.source.flatMap(HomeRailsStore.OwnRow.init) != nil || tile.source?.hasPrefix("source-") == true ? [] : tile.kind.looks
    }

    static func size(_ size: HomeTile.Size) -> String {
        switch size {
        case .full: "Full width"
        case .half: "Half width"
        case .third: "A third of the width"
        }
    }
    static func look(_ look: HomeTile.Look) -> String {
        switch look {
        case .auto: "Usual look"
        case .slim: "Slim"
        case .posters: "Posters"
        case .wide: "Wide pictures"
        case .top10: "Top 10"
        }
    }
    static func kind(_ tile: HomeTile) -> String {
        switch tile.kind {
        case .banner: "Banner"
        case .page: "Page"
        default: tile.look == .top10 ? "Top 10" : "Row"
        }
    }
}

// MARK: - The editor

/// "Your Home": the tiles in their order, with everything that can be done to one.
struct HomeTilesEditor: View {
    /// Back to the rows everyone starts with. The tiles stay.
    var useNormal: () -> Void
    /// A fresh start opens the list of things to add right away.
    var startsAdding = false

    private enum Picking: Identifiable {
        case new, change(HomeTile)
        var id: String { if case .change(let tile) = self { tile.id } else { "" } }
    }
    @State private var edits = HomeTileEdits()
    @State private var picking: Picking?
    @State private var isAddingSource = false
    @State private var isClearing = false
    @State private var renaming: HomeTile?
    @State private var name = ""
    private var store: HomeRailsStore { .shared }

    var body: some View {
        let words = HomeTileWords()
        List {
            Section {
                ForEach(store.tiles) { line($0, words) }
                    .onMove { from, to in
                        var next = store.tiles
                        next.move(fromOffsets: from, toOffset: to)
                        edits.change(next)
                    }
                if store.tiles.isEmpty { Text("Nothing here yet. Add your first tile.").foregroundStyle(Color.inkMuted) }
                Button("Add tile") { picking = .new }.disabled(store.tiles.count >= HomeTiles.max)
            } header: {
                SettingsHeader("Your Home")
            } footer: {
                if !store.tiles.isEmpty { Text("Drag a tile to move it.") }
            }
            .harborRows()
            Section {
                if store.tiles.contains(where: { $0.kind == .banner && ($0.source == HomeTiles.mix || $0.source == HomeTiles.picks) }) {
                    NavigationMenu(title: "Featured picks", value: HomeBannerView.current) {
                        ForEach(HomeRailsStore.Feed.allCases) { feed in
                            Button { store.bannerRow = nil; store.feed = feed } label: {
                                if store.bannerRow == nil, store.feed == feed { Label(feed.title, systemImage: "checkmark") } else { Text(feed.title) }
                            }
                        }
                    }
                }
                Button("Add Source") { isAddingSource = true }
                ForEach(store.sources) { source in
                    HStack {
                        Text(source.title).lineLimit(1)
                        Spacer(minLength: 8)
                        Button("Remove") { HomeTilesEditor.remove(source) }.buttonStyle(.borderless).foregroundStyle(Color.inkMuted)
                            .accessibilityLabel("Remove \(source.title)")
                    }
                }
            } footer: {
                Text("A source is a row from a link or pasted JSON.")
            }
            .harborRows()
            Section {
                Button("Use the normal Home") { Haptics.tap(); useNormal() }
                Button("Clear all", role: .destructive) { isClearing = true }.disabled(store.tiles.isEmpty)
            } footer: {
                Text("Your tiles are kept when you go back to the normal Home.")
            }
            .harborRows()
        }
        .harborList()
        .environment(\.editMode, .constant(.active))
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { Haptics.tap(); withAnimation(.harbor()) { edits.undo() } } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(edits.past.isEmpty).accessibilityLabel("Undo")
            }
        }
        .onAppear { if startsAdding { picking = .new } }
        .sheet(item: $picking) { picking in
            NavigationStack {
                HomeTilePicker(current: { if case .change(let tile) = picking { tile } else { nil } }()) { choice in
                    switch picking {
                    case .new: edits.change(HomeTiles.add(store.tiles, choice).tiles)
                    case .change(let tile): edits.change(HomeTiles.swap(store.tiles, tile.id, choice))
                    }
                }
            }
            .presentationBackground(Color.canvas)
        }
        .sheet(isPresented: $isAddingSource) {
            NavigationStack {
                HomeAddSourceView { found in
                    edits.change(found.map { HomeTile.Choice(.row, $0.rowID) }.reduce(store.tiles) { tiles, choice in
                        tiles.contains { $0.choice == choice } ? tiles : HomeTiles.add(tiles, choice).tiles
                    })
                }
            }
            .presentationBackground(Color.canvas)
        }
        .confirmationDialog("Remove every tile?", isPresented: $isClearing, titleVisibility: .visible) {
            Button("Clear all", role: .destructive) { withAnimation(.harbor()) { edits.change([]) } }
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $name)
            Button("Save") {
                if let tile = renaming { edits.change(HomeTiles.rename(store.tiles, tile.id, name)) }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        } message: { Text("Leave it empty to get the old name back.") }
    }

    /// Takes a source off Home altogether; a tile for it goes too.
    static func remove(_ source: HomeSource) {
        let store = HomeRailsStore.shared
        Haptics.tap()
        withAnimation(.harbor()) {
            store.sources.removeAll { $0.id == source.id }
            store.tiles.removeAll { $0.source == source.rowID }
        }
    }

    private func line(_ tile: HomeTile, _ words: HomeTileWords) -> some View {
        let title = tile.name ?? words.title(tile.choice), known = words.isKnown(tile)
        var notes = [known ? HomeTileWords.kind(tile) : "Not available right now", HomeTileWords.size(tile.size)]
        if let look = tile.look, look != .auto, look != .top10 { notes.append(HomeTileWords.look(look)) }
        return HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(known ? Color.ink : Color.inkSubtle).lineLimit(2)
                Text(notes.joined(separator: ", ")).font(.footnote).foregroundStyle(Color.inkSubtle)
            }
            Spacer(minLength: 0)
            menu(tile, title, words)
        }
        .padding(.vertical, -2)
    }

    private func menu(_ tile: HomeTile, _ title: String, _ words: HomeTileWords) -> some View {
        let at = store.tiles.firstIndex { $0.id == tile.id } ?? 0, looks = words.looks(tile)
        return Menu {
            Button { picking = .change(tile) } label: { Label("Change", systemImage: "arrow.left.arrow.right") }
            Picker(selection: Binding(get: { tile.size }, set: { edits.change(HomeTiles.resize(store.tiles, tile.id, $0)) })) {
                ForEach(HomeTile.Size.allCases, id: \.self) { Text(HomeTileWords.size($0)).tag($0) }
            } label: { Label("Width", systemImage: "arrow.left.and.right") }
                .pickerStyle(.menu)
            if looks.count > 1 {
                Picker(selection: Binding(get: { tile.look ?? .auto }, set: { edits.change(HomeTiles.look(store.tiles, tile.id, $0)) })) {
                    ForEach(looks, id: \.self) { Text(HomeTileWords.look($0)).tag($0) }
                } label: { Label("Look", systemImage: "rectangle.grid.1x2") }
                    .pickerStyle(.menu)
            }
            if tile.kind.canRename {
                Button { name = title; renaming = tile } label: { Label("Rename", systemImage: "pencil") }
            }
            Button { move(tile, at - 1) } label: { Label("Move up", systemImage: "arrow.up") }.disabled(at == 0)
            Button { move(tile, at + 1) } label: { Label("Move down", systemImage: "arrow.down") }.disabled(at >= store.tiles.count - 1)
            Button(role: .destructive) { withAnimation(.harbor()) { edits.change(HomeTiles.remove(store.tiles, tile.id)) } } label: { Label("Remove", systemImage: "trash") }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 17)).foregroundStyle(Color.inkMuted).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("More options for \(title)")
    }
    private func move(_ tile: HomeTile, _ to: Int) {
        Haptics.select()
        withAnimation(.harbor()) { edits.change(HomeTiles.move(store.tiles, tile.id, to: to)) }
    }
}

/// A line with its value at the end, opening a menu.
struct NavigationMenu<Items: View>: View {
    let title: String
    let value: String
    @ViewBuilder var items: () -> Items

    var body: some View {
        Menu(content: items) {
            HStack(spacing: 8) {
                Text(title).foregroundStyle(Color.ink)
                Spacer(minLength: 8)
                Text(value).foregroundStyle(Color.inkMuted).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.inkSubtle)
            }
            .contentShape(Rectangle())
        }
    }
}

// MARK: - What to add

/// Everything a tile can be, with a search over all of it.
struct HomeTilePicker: View {
    var current: HomeTile?
    var pick: (HomeTile.Choice) -> Void

    private enum Tab: String, CaseIterable { case rows = "Rows", banners = "Banners", pages = "Pages" }
    private struct Group: Identifiable {
        var tab: Tab
        var title: String?
        var choices: [HomeTile.Choice]
        var id: String { tab.rawValue + (title ?? "") }
    }
    @State private var tab = Tab.rows
    @State private var search = ""
    @State private var words = HomeTileWords()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let asked = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let used = Set(HomeRailsStore.shared.tiles.map(\.choice))
        let groups = groups.compactMap { group -> Group? in
            var group = group
            if asked.isEmpty { guard group.tab == tab else { return nil } }
            else { group.choices = group.choices.filter { words.title($0).localizedCaseInsensitiveContains(asked) } }
            return group.choices.isEmpty ? nil : group
        }
        List {
            if asked.isEmpty {
                Picker("Kind", selection: $tab) { ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) } }
                    .pickerStyle(.segmented).labelsHidden()
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            }
            ForEach(groups) { group in
                Section {
                    ForEach(group.choices, id: \.self) { choice in line(choice, used: used) }
                } header: {
                    if let title = asked.isEmpty ? group.title : [group.tab.rawValue, group.title].compactMap({ $0 }).joined(separator: ", ") { SettingsHeader(LocalizedStringKey(title)) }
                }
                .harborRows()
            }
            if groups.isEmpty { Text("Nothing found").foregroundStyle(Color.inkMuted).harborRows() }
        }
        .harborList()
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always))
        .navigationTitle(current == nil ? "Add a tile" : "Change this tile").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        .onAppear {
            switch current?.kind {
            case .banner: tab = .banners
            case .page: tab = .pages
            default: break
            }
        }
    }

    private func line(_ choice: HomeTile.Choice, used: Set<HomeTile.Choice>) -> some View {
        let isThis = current?.choice == choice, isUsed = used.contains(choice)
        return Button {
            Haptics.select()
            pick(choice)
            dismiss()
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(words.title(choice)).foregroundStyle(isUsed ? Color.inkSubtle : Color.ink).lineLimit(2)
                    if isThis || isUsed { Text(isThis ? "This tile" : "On your Home").font(.footnote).foregroundStyle(Color.inkSubtle) }
                }
                Spacer(minLength: 0)
                if let page = choice.kind == .page ? choice.source.flatMap(HomeTilePage.init) : nil {
                    Image(systemName: page.symbol).foregroundStyle(Color.inkMuted)
                } else {
                    let posters = posters(choice)
                    if !posters.isEmpty {
                        HStack(spacing: 4) {
                            ForEach(posters) { meta in
                                RemoteImage(url: meta.posterURL, maxPoints: 60) { Color.elevated }
                                    .frame(width: 28, height: 42).clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                            }
                        }
                        .opacity(isUsed ? 0.45 : 1).accessibilityHidden(true)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .disabled(isUsed)
    }

    /// The first three of what Home has loaded already.
    private func posters(_ choice: HomeTile.Choice) -> [MetaItem] {
        switch choice.kind {
        case .continue: return ContinueItem.current().prefix(3).map(\.meta)
        case .banner where choice.source == HomeTiles.picks || choice.source == HomeTiles.mix: return Array((HomeModel.latest?.hero ?? []).prefix(3))
        case .row, .banner:
            guard let id = choice.source.flatMap(words.names.own) else { return [] }
            return Array((HomeModel.latest?.visibleRows.first { $0.id == id }?.metas ?? []).prefix(3))
        default: return []
        }
    }

    private var groups: [Group] {
        var own: [HomeTile.Choice] = [HomeTile.Choice(.continue)], added: [HomeTile.Choice] = [], catalogs: [HomeTile.Choice] = []
        own += HomeRailsStore.OwnRow.allCases.filter(\.isPossible).map { HomeTile.Choice(.row, $0.rawValue) }
        for row in words.rows where !HomeStreamingRow.isService(row) {
            guard let key = words.names.shared(row.id) else { continue }
            let choice = HomeTile.Choice(.row, key)
            if row.id.hasPrefix(HomeRailsStore.listPrefix) || row.id.hasPrefix("source-") { added.append(choice) }
            else if row.id.hasPrefix("harbor-") || row.id.hasPrefix("trakt-") || row.id.hasPrefix("simkl-") { own.append(choice) }
            else { catalogs.append(choice) }
        }
        if words.rows.contains(where: HomeStreamingRow.isService) { own.append(HomeTile.Choice(.streaming)) }
        if AppSettings.shared.hasTMDB { own.append(HomeTile.Choice(.collections)) }
        return [
            Group(tab: .rows, title: nil, choices: own),
            Group(tab: .rows, title: "Added by you", choices: added),
            Group(tab: .rows, title: "Catalogs", choices: catalogs),
            Group(tab: .banners, title: nil, choices: [HomeTile.Choice(.banner, HomeTiles.mix), HomeTile.Choice(.banner, HomeTiles.picks)]),
            // Posters of the anime rows have no wide picture to fill a banner with.
            Group(tab: .banners, title: "From a row", choices: catalogs.filter { !(words.row($0.source).map { HomeAnime.rows.contains($0.id) } ?? false) }.map { HomeTile.Choice(.banner, $0.source) }),
            Group(tab: .pages, title: nil, choices: HomeTilePage.allCases.filter(\.isAvailable).map { HomeTile.Choice(.page, $0.rawValue) }),
        ]
    }
}
