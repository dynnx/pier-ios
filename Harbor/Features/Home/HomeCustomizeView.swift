import SwiftUI

/// Everything on Home with its place, its switch, its name and its look. Opens from the bottom of Home and from Settings.
struct HomeCustomizeView: View {
    @State private var slots: [HomeRailsStore.Slot] = []
    @State private var renaming: HomeRailsStore.Slot?
    @State private var name = ""
    @State private var isChoosingBanner = false
    @State private var isAddingSource = false
    /// A copy of the normal Home that was just made into tiles. Left as it is, it is no change at all.
    @State private var fresh: [HomeTile]?
    @Bindable private var settings = AppSettings.shared
    private var store: HomeRailsStore { .shared }

    var body: some View {
        // Not a Group: that would call `onDisappear` when one list takes the other's place.
        ZStack {
            if store.usesTiles {
                HomeTilesEditor(useNormal: { withAnimation(.harbor()) { fresh = nil; store.tilesOn = false } }, startsAdding: fresh != nil)
            } else { normal }
        }
        .navigationTitle("Customize Home").navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            guard !isChoosingBanner, let copy = fresh else { return }
            fresh = nil
            if store.usesTiles, store.tiles == copy { store.tilesOn = false; store.tiles = [] }
        }
    }

    private func useTiles() {
        Haptics.tap()
        withAnimation(.harbor()) {
            if store.tiles.isEmpty {
                let copy = HomeTileEdits.copyOfHome()
                fresh = copy
                store.tiles = copy
            }
            store.tilesOn = true
        }
    }

    private var normal: some View {
        List {
            if store.canUseTiles {
                Section {
                    Button(store.tiles.isEmpty ? "Build your own Home" : "Use your own Home", action: useTiles)
                } footer: {
                    Text(store.tiles.isEmpty ? "Starts from what is on Home now. Every part becomes a tile you can move, resize or swap." : "Your \(store.tiles.count) tiles are saved.")
                }
                .harborRows()
            }
            Section {
                line("Banner", isOn: store.showBanner) { store.showBanner.toggle() }
                if store.showBanner, !store.classicHome {
                    Button { isChoosingBanner = true } label: {
                        HStack(spacing: 8) {
                            Text("Banner shows").foregroundStyle(Color.ink)
                            Spacer(minLength: 8)
                            Text(HomeBannerView.current).foregroundStyle(Color.inkMuted).lineLimit(1)
                            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.inkSubtle)
                        }
                        .contentShape(Rectangle())
                    }
                }
                line("Continue watching", isOn: settings.showContinueWatching) { settings.showContinueWatching.toggle() }
            } header: {
                SettingsHeader("Always at the top")
            }
            .harborRows()
            Section {
                ForEach(slots) { slot in
                    let isOn = isOn(slot)
                    line(title(slot), note: isRanked(slot) ? "Top 10" : nil, isOn: isOn) { toggle(slot) } options: { options(slot) }
                }
                .onMove { from, to in
                    slots.move(fromOffsets: from, toOffset: to)
                    let ids = slots.map(\.id)
                    store.layout.order = MenuStore.keeping(store.layout.order, in: ids, Set(ids))
                }
            } header: {
                SettingsHeader("Rows")
            } footer: {
                Text(Studio.on && slots.contains { $0.id.hasPrefix("svc-") } ? "Drag a row to move it, tap the eye to hide it or bring it back. The streaming services share one row, at the place of the highest one."
                     : "Drag a row to move it, tap the eye to hide it or bring it back.")
            }
            .harborRows()
            if !store.classicHome {
                Section {
                    Button("Add Source") { isAddingSource = true }
                    let lists = ListsStore.shared.lists.filter { !store.listRows.contains($0.id) }
                    if !lists.isEmpty {
                        Menu("Add a list") {
                            ForEach(lists) { list in Button(list.name) { store.listRows.append(list.id); reload() } }
                        }
                    }
                } footer: {
                    Text("A source is a row from a link or pasted JSON.")
                }
                .harborRows()
            }
            Section {
                Button("Put everything back") {
                    Haptics.tap()
                    withAnimation(.harbor()) {
                        store.layout = .init()
                        store.showChristmas = true
                        store.showNewEpisodes = false
                        settings.showContinueWatching = true
                        store.bannerRow = nil
                        store.feed = .trending
                        reload()
                    }
                }
                .disabled(store.layout == .init() && settings.showContinueWatching && FestiveStore.shared.home && store.bannerRow == nil && store.feed == .trending)
            }
            .harborRows()
        }
        .harborList()
        .environment(\.editMode, .constant(.active))
        .onAppear(perform: reload)
        .navigationDestination(isPresented: $isChoosingBanner) { HomeBannerView() }
        .sheet(isPresented: $isAddingSource) {
            NavigationStack { HomeAddSourceView { _ in reload() } }.presentationBackground(Color.canvas)
        }
        .alert("Rename row", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $name)
            Button("Save") { rename() }
            Button("Cancel", role: .cancel) { renaming = nil }
        } message: { Text("Leave it empty to get the old name back.") }
    }

    private func line(_ title: String, note: String? = nil, isOn: Bool, toggle: @escaping () -> Void, @ViewBuilder options: () -> some View = { EmptyView() }) -> some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(isOn ? Color.ink : Color.inkSubtle).lineLimit(2)
                if !isOn || note != nil {
                    Text(isOn ? note ?? "" : "Hidden").font(.footnote).foregroundStyle(Color.inkSubtle)
                }
            }
            Spacer(minLength: 0)
            options()
            EyeButton(title: title, isOn: isOn, action: toggle)
        }
        .padding(.vertical, -6)
    }

    private func options(_ slot: HomeRailsStore.Slot) -> some View {
        Menu {
            Button { name = title(slot); renaming = slot } label: { Label("Rename", systemImage: "pencil") }
            if case .row(let row) = slot {
                if store.source(row.id) == nil { Button { number(row) } label: { Label(row.style == .rank ? "Show without numbers" : "Number as a Top 10", systemImage: "list.number") } }
                if let source = store.source(row.id) {
                    Button(role: .destructive) { HomeTilesEditor.remove(source); reload() } label: { Label("Remove", systemImage: "trash") }
                } else if row.id.hasPrefix(HomeRailsStore.listPrefix) {
                    Button(role: .destructive) {
                        withAnimation(.harbor()) { store.listRows.removeAll { HomeRailsStore.listPrefix + $0 == row.id }; reload() }
                    } label: { Label("Remove", systemImage: "trash") }
                }
            }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 17)).foregroundStyle(Color.inkMuted).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Options for \(title(slot))")
    }

    private func title(_ slot: HomeRailsStore.Slot) -> String {
        switch slot {
        case .own(let row): store.title(row)
        case .row(let row): row.title
        }
    }
    private func isRanked(_ slot: HomeRailsStore.Slot) -> Bool { if case .row(let row) = slot { row.style == .rank } else { false } }
    private func isOn(_ slot: HomeRailsStore.Slot) -> Bool {
        switch slot {
        case .own(let row): store.isOn(row)
        case .row(let row): !store.layout.hidden.contains(row.id)
        }
    }

    private func toggle(_ slot: HomeRailsStore.Slot) {
        switch slot {
        case .own(let row): store.turn(row, !store.isOn(row))
        case .row(let row):
            if let i = store.layout.hidden.firstIndex(of: row.id) { store.layout.hidden.remove(at: i) } else { store.layout.hidden.append(row.id) }
        }
        reload()
    }

    private func number(_ row: HomeRow) {
        Haptics.select()
        var layout = store.layout
        layout.ranked.removeAll { $0 == row.id }
        layout.plain.removeAll { $0 == row.id }
        let usual = HomeModel().outline().first { $0.id == row.id }?.style
        if row.style == .rank { if usual == .rank { layout.plain.append(row.id) } } else if usual != .rank { layout.ranked.append(row.id) }
        store.layout = layout
        reload()
    }

    private func rename() {
        guard let slot = renaming else { return }
        store.layout.names[slot.id] = name.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty.map { String($0.prefix(60)) }
        renaming = nil
        reload()
    }

    private func reload() { slots = store.slots(HomeModel().outline(), includingHidden: true) }
}

/// Shows or hides the row it is in, with one tap.
struct EyeButton: View {
    let title: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.select()
            withAnimation(.harbor()) { action() }
        } label: {
            Image(systemName: isOn ? "eye" : "eye.slash").font(.system(size: 17)).foregroundStyle(isOn ? Color.ink : Color.inkSubtle)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(isOn ? "Hide \(title)" : "Show \(title)")
    }
}

/// Episodes from the last two weeks of shows someone has started and not seen yet.
/// Home loads the calendar for it: while there is nothing to show this is an empty view, and those never appear.
struct NewEpisodesRail: View {
    /// Studio's other row: what comes next instead of what came out.
    var isComing = false
    private var calendar: CalendarModel { .shared }
    private var rails: HomeRailsStore { .shared }
    @Environment(\.homeRowName) private var rowName

    var body: some View {
        let library = LibraryStore.shared
        let now = Date()
        let fresh = calendar.days.flatMap(\.episodes).filter { e in
            guard e.date <= now, let entry = library.entry(e.show.id), entry.lastWatched != nil else { return false }
            return !entry.watched.contains(e.videoId)
        }
        // One card a show: the oldest one not seen yet.
        var seen = Set<String>()
        let items = fresh.filter { seen.insert($0.show.id).inserted }.sorted { $0.date > $1.date }
        Group {
            if Studio.on {
                StudioEpisodeRails(fresh: isComing ? [] : Array(items.prefix(20)), coming: isComing ? coming(now) : [])
            } else if !items.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: rowName ?? rails.title(.newEpisodes))
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: Spacing.rail) {
                            ForEach(items.prefix(20)) { e in
                                NavigationLink(value: e.show) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        PosterCard(meta: e.show, width: 118)
                                        Text(e.label).font(.caption).foregroundStyle(Color.inkMuted).lineLimit(2).multilineTextAlignment(.leading)
                                            .frame(width: 118, alignment: .leading)
                                    }
                                }
                                .buttonStyle(.pressScale)
                                .metaContextMenu(e.show)
                            }
                        }
                        .padding(.horizontal, Spacing.page)
                    }
                    .scrollClipDisabled()
                }
            }
        }
    }

    /// The next episode of each show that has one in the coming two weeks.
    private func coming(_ now: Date) -> [CalendarModel.Episode] {
        guard Studio.on else { return [] }
        var seen = Set<String>()
        let limit = now.addingTimeInterval(14 * 86400)
        return Array(calendar.days.flatMap(\.episodes).filter { $0.date > now && $0.date < limit }
            .sorted { $0.date < $1.date }.filter { seen.insert($0.show.id).inserted }.prefix(20))
    }
}

/// Studio's two rows of episode cards: what came out and what is next.
private struct StudioEpisodeRails: View {
    let fresh: [CalendarModel.Episode]
    let coming: [CalendarModel.Episode]
    private var rails: HomeRailsStore { .shared }
    @Environment(\.homeRowName) private var rowName

    var body: some View {
        if !fresh.isEmpty || !coming.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.section) {
                if !fresh.isEmpty { rail(rowName ?? rails.title(.newEpisodes), fresh, wide: true) }
                if !coming.isEmpty { rail(rowName ?? rails.title(.comingUp), coming, wide: false) }
            }
        }
    }

    private func rail(_ title: String, _ items: [CalendarModel.Episode], wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: Studio.headerGap) {
            StudioSectionTitle(title)
            HomeStrip(gap: wide ? Studio.homeGap : 18) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, e in
                    let place = HomeWords.episode(videoId: e.videoId, meta: e.show) ?? e.tag
                    NavigationLink(value: e.show) {
                        if wide {
                            HomeEpisodeCard(meta: e.show, picture: still(e), title: e.show.name, line: HomeWords.line(place, HomeWords.day(e.date)))
                        } else {
                            HomeDayCard(meta: e.show, day: HomeWords.day(e.date), line: [place, e.date.formatted(date: .omitted, time: .shortened)].compactMap { $0 }.joined(separator: "\n"))
                        }
                    }
                    .buttonStyle(.pressScale)
                    .metaContextMenu(e.show)
                    .studioRise(index)
                }
            }
        }
    }

    private func still(_ e: CalendarModel.Episode) -> URL? {
        let parts = e.videoId.split(separator: ":")
        guard e.hasAired, parts.count == 3, parts[0].hasPrefix("tt") else { return nil }
        return URL(string: "https://episodes.metahub.space/\(parts[0])/\(parts[1])/\(parts[2])/w780.jpg")
    }
}

struct AnimeGenresView: View {
    private var store: HomeRailsStore { .shared }

    var body: some View {
        List {
            Section {
                ForEach(AnimePicks.genres, id: \.id) { genre in
                    Toggle(genre.name, isOn: Binding(get: { store.animeGenres.contains(genre.id) }, set: { on in
                        if on { store.animeGenres.append(genre.id) } else { store.animeGenres.removeAll { $0 == genre.id } }
                    }))
                }
            } footer: { Text("Top Picks for You also looks at what you watched.") }
            .harborRows()
        }
        .harborList()
        .navigationTitle("Favorite anime genres").navigationBarTitleDisplayMode(.inline)
    }
}
