import SwiftUI

/// Discover tab: the other pages as buttons, then a type, a catalog and (optionally) a genre over an endless poster grid.
/// No banner here: Home already has one.
struct DiscoverView: View {
    @Environment(AppRouter.self) private var router
    @AppStorage("discover.type") private var storedType = ""
    @AppStorage("discover.catalog") private var storedCatalog = ""
    @AppStorage("discover.genre") private var storedGenre = ""
    @AppStorage("discover.genresExpanded") private var genresExpanded = true

    // Everything below is derived from the stored selection and validated against the installed
    // addons, so removing an addon never leaves the screen pointing at a catalog that is gone.
    private var types: [String] { AddonStore.shared.catalogTypes }
    private var selectedType: String? { types.contains(storedType) ? storedType : types.first }
    private var catalogs: [CatalogRef] { selectedType.map { AddonStore.shared.discoverCatalogs(type: $0) } ?? [] }
    private var selectedRef: CatalogRef? { catalogs.first { $0.id == storedCatalog } ?? catalogs.first }
    private var selectedGenre: String? {
        guard let catalog = selectedRef?.catalog else { return nil }
        let options = catalog.genreOptions
        if options.contains(storedGenre) { return storedGenre }
        return catalog.requiresGenre ? options.first : nil
    }

    var body: some View {
        Group {
            if OfflineMode.shared.isOn { NeedsConnectionView(title: "Discover needs a connection") } else { online }
        }
        .harborBackground()
        .navigationTitle("Discover")
        .toolbar {
            if !Studio.on {
                ToolbarItem(placement: .topBarTrailing) { Button("Customize menu") { router.sheet = .customizeMenu } }
            } else if !OfflineMode.shared.isOn {
                // The page's name is in the bar itself, like Pier's on Home, so the page starts right under it.
                ToolbarItem(placement: .topBarLeading) {
                    Text("Discover").font(.studio(Studio.titleSize, .semibold)).foregroundStyle(Color.ink).fixedSize()
                        .accessibilityAddTraits(.isHeader)
                }
                .sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { router.sheet = .customizeMenu } label: {
                        Text("Customize").font(.studio(Studio.labelSize, .medium)).foregroundStyle(Color.inkMuted).fixedSize()
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.pressScale)
                    .accessibilityLabel("Customize menu")
                    .clearOfSideBar()
                }
                .sharedBackgroundVisibility(.hidden)
            }
        }
    }

    @ViewBuilder private var online: some View {
        if Studio.on { studio } else { classic }
    }

    // MARK: Studio

    private var studio: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                DiscoverPageStrip(pages: MenuStore.shared.onDiscover)
                studioBrowser
            }
            .padding(.bottom, 28)
        }
        .scrollClipDisabled()
        .studioSoftBar()
        .toolbarTitleDisplayMode(.inline)
    }

    /// Movies or series, their genres, then one catalog with the moods, collections and so on among its posters.
    @ViewBuilder private var studioBrowser: some View {
        if types.isEmpty {
            shortcuts.buttonStyle(.pressScale)
            noCatalogs
        } else {
            StudioTabs(options: types.map { ($0, MediaTypes.plural($0)) },
                       selection: Binding(get: { selectedType ?? "" }, set: { choose(type: $0) }))
            DiscoverGenreTiles(type: selectedType ?? "movie", isExpanded: $genresExpanded).padding(.top, 9)
            if let ref = selectedRef {
                HStack(spacing: 8) {
                    catalogHeader(ref)
                    if !ref.catalog.genreOptions.isEmpty { genreMenu(ref).padding(.trailing, Spacing.page) }
                }
                .padding(.top, 20)
                // The other ways to browse wait under the first posters, so the page opens on titles.
                grid(ref) { if !MenuStore.shared.tiles.isEmpty { shortcuts.buttonStyle(.pressScale).padding(.top, 18).padding(.bottom, 16) } }
                    .padding(.top, 8)
            } else {
                nothingToBrowse
                shortcuts.buttonStyle(.pressScale)
            }
        }
    }

    /// The catalog's own genres (or years) behind one small pill; the pictures above already show them all.
    private func genreMenu(_ ref: CatalogRef) -> some View {
        Menu {
            Picker("Genre", selection: Binding(get: { selectedGenre ?? "" }, set: { Haptics.select(); storedGenre = $0 })) {
                if !ref.catalog.requiresGenre { Text("All").tag("") }
                ForEach(ref.catalog.genreOptions, id: \.self) { Text($0).tag($0) }
            }
        } label: {
            StudioMenuLabel(title: selectedGenre ?? "All")
        }
        .fixedSize()
        .accessibilityLabel("Filter: \(selectedGenre ?? "All")")
    }

    // MARK: Classic

    private var classic: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                classicLinks.padding(.top, 8).padding(.bottom, 14)
                catalogBrowser
            }
            .padding(.bottom, 28)
        }
    }

    private var classicLinks: some View {
        VStack(alignment: .leading, spacing: 10) {
            DiscoverPages {
                ForEach(MenuStore.shared.onDiscover) { page in
                    NavigationLink(value: page) { classicPage(page.title, page.filledSymbol) }
                }
            }
            .foregroundStyle(Color.ink)
            .padding(.horizontal, Spacing.page)
            shortcuts
        }
        .buttonStyle(.pressScale)
    }

    /// The ways to filter titles, as one row of small tiles.
    @ViewBuilder private var shortcuts: some View {
        let tiles = MenuStore.shared.tiles
        if !tiles.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(tiles) { tile in
                        switch tile {
                        case .forYou: NavigationLink(value: BrowseRoute.forYou) { shortcut(tile, "sparkles") }
                        case .videoSites: NavigationLink(value: VideoSitesRoute.hub) { shortcut(tile, "play.rectangle.on.rectangle") }
                        case .moods: NavigationLink(value: BrowseRoute.moods) { shortcut(tile, "theatermasks") }
                        case .collections: NavigationLink(value: BrowseRoute.collections) { shortcut(tile, Studio.on ? "square.stack" : "square.stack.3d.up") }
                        case .studios: NavigationLink(value: BrowseRoute.brands(.studio)) { shortcut(tile, "building.2") }
                        case .networks: NavigationLink(value: BrowseRoute.brands(.network)) { shortcut(tile, "antenna.radiowaves.left.and.right") }
                        case .queue: DiscoveryQueueTile()
                        case .surprise: SurpriseMeTile()
                        }
                    }
                }
                .padding(.horizontal, Spacing.page)
            }
            .scrollClipDisabled()
        }
    }

    @ViewBuilder private func shortcut(_ tile: DiscoverShortcut, _ symbol: String) -> some View {
        if Studio.on { DiscoverTile(title: tile.title) } else { PlaceLabel(title: tile.title, symbol: symbol) }
    }

    private func classicPage(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
    }

    @ViewBuilder private var catalogBrowser: some View {
                if types.isEmpty {
                    noCatalogs
                } else {
                    typeChips
                    DiscoverGenreTiles(type: selectedType ?? "movie", isExpanded: $genresExpanded)
                        .padding(.top, 10)
                    if let ref = selectedRef {
                        catalogHeader(ref)
                            .padding(.top, Spacing.section - 8)
                        if !ref.catalog.genreOptions.isEmpty {
                            genreChips(ref)
                        }
                        grid(ref).padding(.top, 10)
                    } else {
                        nothingToBrowse
                    }
                }
    }

    private func grid(_ ref: CatalogRef) -> some View {
        MetaGrid(reloadKey: ref.id + "|" + (selectedGenre ?? ""), loader: loader(ref))
    }

    private func grid<Middle: View>(_ ref: CatalogRef, @ViewBuilder middle: () -> Middle) -> some View {
        MetaGrid(reloadKey: ref.id + "|" + (selectedGenre ?? ""), loader: loader(ref), middle: middle)
    }

    private func loader(_ ref: CatalogRef) -> (Int) async throws -> [MetaItem] {
        { [genre = selectedGenre] skip in try await AddonStore.shared.catalog(ref, genre: genre, skip: skip) }
    }

    private var noCatalogs: some View {
        EmptyStateView(symbol: "puzzlepiece.extension", title: "No catalogs yet",
                       message: "Install an addon that provides catalogs and its titles will show up here.")
            .frame(minHeight: 420)
    }

    private var nothingToBrowse: some View {
        EmptyStateView(symbol: "square.stack", title: "Nothing to browse",
                       message: "None of your addons has a \(MediaTypes.plural(selectedType ?? "").lowercased()) catalog that can be browsed.")
            .frame(minHeight: 320)
    }

    // MARK: Type

    private func choose(type: String) {
        guard type != selectedType else { return }
        storedType = type
        storedCatalog = ""
        storedGenre = ""
    }

    private var typeChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(types, id: \.self) { type in
                    Chip(title: MediaTypes.plural(type), systemImage: Studio.on ? nil : MediaTypes.symbol(type), isSelected: type == selectedType) {
                        choose(type: type)
                    }
                }
            }
            .padding(.horizontal, Spacing.page)
        }
        .scrollClipDisabled()
        .animation(.harbor(), value: selectedType)
    }

    // MARK: Catalog

    @ViewBuilder
    private func catalogHeader(_ ref: CatalogRef) -> some View {
        if catalogs.count > 1 {
            Menu {
                ForEach(catalogs) { option in
                    // A Toggle draws the checkmark; two Texts render as title + subtitle in a menu row.
                    Toggle(isOn: selectionBinding(option, current: ref)) {
                        Text(option.catalog.displayName)
                        Text(option.addon.manifest.name)
                    }
                    .toggleStyle(.automatic) // the app's own switch has no place in a menu
                }
            } label: {
                catalogLabel(ref, showsChevron: true)
            }
            .padding(.horizontal, Spacing.page)
            .accessibilityLabel("Catalog: \(ref.catalog.displayName), from \(ref.addon.manifest.name)")
            .accessibilityHint("Opens the list of catalogs")
        } else {
            catalogLabel(ref, showsChevron: false)
                .padding(.horizontal, Spacing.page)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
        }
    }

    @ViewBuilder private func catalogLabel(_ ref: CatalogRef, showsChevron: Bool) -> some View {
        if Studio.on { studioCatalogLabel(ref, showsChevron: showsChevron) } else { classicCatalogLabel(ref, showsChevron: showsChevron) }
    }

    private func studioCatalogLabel(_ ref: CatalogRef, showsChevron: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(ref.catalog.displayName).font(.studio(Studio.sectionSize, .semibold)).foregroundStyle(Color.ink).lineLimit(1)
            if showsChevron {
                Image(systemName: "chevron.down").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.inkMuted).accessibilityHidden(true)
            }
            Text(ref.addon.manifest.name).font(.studio(Studio.metaSize)).foregroundStyle(Color.inkSubtle).lineLimit(1).padding(.leading, 3)
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func classicCatalogLabel(_ ref: CatalogRef, showsChevron: Bool) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(ref.catalog.displayName)
                    .font(.display(24, weight: .medium))
                    .foregroundStyle(Color.ink)
                    .lineLimit(1)
                Text(ref.addon.manifest.name)
                    .font(.subheadline)
                    .foregroundStyle(Color.inkSubtle)
                    .lineLimit(1)
            }
            if showsChevron {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.inkMuted)
                    .frame(width: 30, height: 30)
                    .background(Color.elevated, in: Circle())
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }

    private func selectionBinding(_ option: CatalogRef, current: CatalogRef) -> Binding<Bool> {
        Binding(get: { option.id == current.id }, set: { isOn in
            guard isOn, option.id != current.id else { return }
            Haptics.select()
            storedCatalog = option.id
            storedGenre = ""
        })
    }

    // MARK: Genre

    private func genreChips(_ ref: CatalogRef) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                if !ref.catalog.requiresGenre {
                    Chip(title: "All", isSelected: selectedGenre == nil) { storedGenre = "" }
                }
                ForEach(ref.catalog.genreOptions, id: \.self) { genre in
                    Chip(title: genre, isSelected: genre == selectedGenre) { storedGenre = genre }
                }
            }
            .padding(.horizontal, Spacing.page)
        }
        .frame(height: 44)
        .scrollClipDisabled()
        .padding(.top, 4)
        .animation(.harbor(), value: selectedGenre)
        .id(ref.id) // reset the scroll offset when the catalog changes
    }
}

/// One quiet tile of Discover: a name, with a plain symbol if it has one. Drawn 36 points high, tapped over 44.
struct DiscoverTile: View {
    let title: String
    var symbol: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.system(size: 12, weight: .regular)).foregroundStyle(Color.inkMuted).frame(width: 18) }
            Text(title).font(.studio(Studio.metaSize, .medium)).foregroundStyle(Color.ink).lineLimit(1)
        }
        .padding(.leading, symbol == nil ? 13 : 9).padding(.trailing, 13).frame(minHeight: 36)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// The pages in rows of three equal tiles, two with very large text.
private struct DiscoverPages<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let columns = typeSize.isAccessibilitySize ? 2 : 3
        Group(subviews: content) { pages in
            VStack(spacing: 8) {
                ForEach(Array(stride(from: 0, to: pages.count, by: columns)), id: \.self) { start in
                    HStack(spacing: 8) { ForEach(pages[start..<min(start + columns, pages.count)]) { $0 } }
                }
            }
        }
    }
}

/// The other pages (Books, Live TV) as plain symbols with their names, spread over one row. More than six, or large text, scroll.
private struct DiscoverPageStrip: View {
    let pages: [AppTab]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if pages.isEmpty {
            EmptyView()
        } else if pages.count > 6 || typeSize > .xLarge {
            ScrollView(.horizontal, showsIndicators: false) { row.padding(.horizontal, Spacing.page - reach) }
                .scrollClipDisabled()
        } else if pages.count < 4 {
            row.padding(.horizontal, Spacing.page - reach)
        } else {
            // From one margin of the page to the other.
            HStack(spacing: 0) {
                ForEach(pages) { page in
                    if page != pages.first { Spacer(minLength: 0) }
                    link(page)
                }
            }
            .padding(.horizontal, Spacing.page - reach)
        }
    }

    /// How far a page can be tapped on either side of its name.
    private let reach: CGFloat = 10
    private var row: some View { HStack(spacing: 6) { ForEach(pages) { link($0) } } }

    private func link(_ page: AppTab) -> some View {
        NavigationLink(value: page) {
            VStack(spacing: 7) {
                Image(systemName: page.symbol).font(.system(size: 21, weight: .regular)).foregroundStyle(Color.ink).frame(height: 26)
                Text(page.title).font(.studio(12, .medium)).foregroundStyle(Color.inkMuted).lineLimit(1)
            }
            .fixedSize()
            .padding(.horizontal, reach)
            .frame(minHeight: 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressScale)
        .accessibilityLabel(page.title)
    }
}
