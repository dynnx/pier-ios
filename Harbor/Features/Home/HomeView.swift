import SwiftUI

/// Opens a title and immediately starts (or resumes) playback.
struct ResumeRoute: Hashable {
    var meta: MetaItem
    var videoId: String?
}

struct HomeView: View {
    @State private var model = HomeModel()
    @State private var filter: HomeFilter = {
        #if DEBUG
        if let name = UserDefaults.standard.string(forKey: "debugFilter"), let f = HomeFilter(rawValue: name) { return f }
        #endif
        return .all
    }()
    @Environment(AppRouter.self) private var router

    var body: some View {
        Group {
            if OfflineMode.shared.isOn { OfflineView() } else { online }
        }
        .harborBackground()

        .toolbar {
            if Studio.on {
                ToolbarItem(placement: .topBarLeading) { HarborWordmark() }.sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 0) {
                        Button { router.sheet = .tvRemote } label: { Image(systemName: "av.remote") }.accessibilityLabel("TV remote")
                        TogetherButton()
                        ProfileButton(size: 26)
                        Button { router.sheet = .settings } label: { Image(systemName: "gearshape") }.accessibilityLabel("Settings")
                    }
                    .studioBar()
                    .clearOfSideBar()
                }
                .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .topBarLeading) { HarborWordmark() }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { router.sheet = .tvRemote } label: { Image(systemName: "av.remote") }
                        .accessibilityLabel("TV remote")
                    TogetherButton()
                    ProfileButton()
                    // Addons live in Settings: a fifth button pushed the gear off the bar on iPhone.
                    Button { router.sheet = .settings } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarTitleDisplayMode(.inline)
    }

    private var online: some View {
        let signature = model.signature(for: filter)
        return GeometryReader { page in
        let store = HomeRailsStore.shared
        let tiles = filter == .all && store.usesTiles ? HomeTileBoard.fitted(store.tiles, wide: page.size.width >= HomeTileBoard.wide) : nil
        let board = tiles.map { _ in HomeTileBoard(model) }
        let top = top(tiles, board)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Spacing.section) {
                if Studio.on { studioTop(page, top) } else { filterBar }
                if model.failed && !model.isLoading {
                    EmptyStateView(symbol: "wifi.exclamationmark", title: "Couldn't load your home",
                                   message: "Pier couldn't reach the catalog servers. Check your connection and try again.",
                                   actionTitle: "Try again") { Task { await model.load(filter: filter, force: true) } }
                        .frame(minHeight: 420)
                    // Connected to something that leads nowhere, like a plane's Wi-Fi.
                    Button("Use offline mode") { withAnimation(.harbor()) { OfflineMode.shared.isForced = true } }
                        .font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.accent)
                        .frame(maxWidth: .infinity, minHeight: 44)
                } else {
                    if Studio.on {
                        EmptyView()
                    } else if !top.isShown {
                        EmptyView()
                    } else if !top.items.isEmpty {
                        HeroCarousel(items: top.items)
                    } else if top.isWaiting {
                        Skeleton(radius: Radius.xxl)
                            .aspectRatio(16.0 / 13.0, contentMode: .fit)
                            .frame(maxHeight: 440)
                            .padding(.horizontal, Spacing.page)
                            .onAppear(perform: requestLead)
                    }
                    if let tiles, let board {
                        tileRows(tiles, board, width: page.size.width)
                    } else if filter == .all, AppSettings.shared.showContinueWatching {
                        let items = ContinueItem.current()
                        if !items.isEmpty { ContinueWatchingRail(items: Array(items.prefix(20))) }
                    }
                    if tiles == nil { normalRows }
                    if filter == .all {
                        Button { router.sheet = .customizeHome } label: {
                            if Studio.on { DiscoverTile(title: "Customize Home", symbol: "slider.horizontal.3") } else { PlaceLabel(title: "Customize Home", symbol: "slider.horizontal.3") }
                        }
                        .buttonStyle(.pressScale)
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(.bottom, 28)
            .animation(.harbor(0.35), value: model.hero.count)
        }
        .scrollClipDisabled()
        .studioSoftBar()
        .environment(\.posterWidth, Studio.on ? Studio.posterWidth(on: page.size.width) : 118)
        .refreshable {
            async let lists: Void = AniListLibrary.shared.refresh()
            await model.load(filter: filter, force: true)
            await lists
        }
        .task(id: signature) { await model.load(filter: filter) }
        // For New releases and Coming up (`NewEpisodesRail`), once the rest of Home has had its turn.
        .task(id: wantsEpisodes) {
            guard wantsEpisodes else { return }
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { await CalendarModel.shared.load() }
        }
        }
    }

    /// The normal Home's rows. In Studio the streaming services share one, at the place of the highest one.
    @ViewBuilder private var normalRows: some View {
        let slots = slots
        let services = !Studio.on ? [] : slots.compactMap { slot -> HomeRow? in if case .row(let row) = slot, HomeStreamingRow.isService(row) { row } else { nil } }
        if filter == .anime { AniListAnimeShelves() }
        ForEach(slots.filter { slot in slot.id == services.first?.id || !services.contains { $0.id == slot.id } }) { slot in
            HomeSlotRow(slot: slot, services: services, model: model)
        }
    }

    /// Home made of tiles, under its banner.
    @ViewBuilder private func tileRows(_ tiles: [HomeTile], _ board: HomeTileBoard, width: CGFloat) -> some View {
        if tiles.isEmpty {
            EmptyStateView(symbol: "square.grid.2x2", title: "Nothing here yet", message: "Add your first tile.", actionTitle: "Add tile") { router.sheet = .customizeHome }
                .frame(minHeight: 380)
        } else {
            let lead = HomeTiles.leadBanner(tiles)
            HomeTilesView(board: board, tiles: tiles.filter { $0.id != lead?.id }, width: width, filter: $filter)
        }
    }

    private func requestLead() {
        guard filter == .all, HomeRailsStore.shared.usesTiles, let lead = HomeTiles.leadBanner(HomeRailsStore.shared.tiles) else { return }
        if let row = HomeTileBoard(model).row(lead) { model.request(row.id) }
    }

    private var showsBanner: Bool { HomeRailsStore.shared.showBanner }
    /// The rows of the filter in front. Only the whole of Home has Harbor's own ones and the person's arrangement.
    private var slots: [HomeRailsStore.Slot] { filter == .all ? HomeRailsStore.shared.slots(model.visibleRows) : model.visibleRows.map(HomeRailsStore.Slot.row) }
    private var wantsEpisodes: Bool {
        let store = HomeRailsStore.shared
        if store.usesTiles { return store.tiles.contains { $0.source == HomeRailsStore.OwnRow.newEpisodes.rawValue || $0.source == HomeRailsStore.OwnRow.comingUp.rawValue } }
        return store.newEpisodesOn || store.comingUpOn
    }
    private var filters: [HomeFilter] { HomeFilter.allCases.filter { $0 != .anime || !ParentalStore.shared.hidesAnime } }

    /// What the banner at the top shows: the normal Home's, or the first tile when that is one.
    private struct Top { var isShown: Bool, items: [MetaItem], isWaiting: Bool, resumes: Bool? }
    private func top(_ tiles: [HomeTile]?, _ board: HomeTileBoard?) -> Top {
        guard let tiles, let board else { return Top(isShown: showsBanner, items: model.hero, isWaiting: model.isLoading, resumes: nil) }
        guard let lead = HomeTiles.leadBanner(tiles) else { return Top(isShown: false, items: [], isWaiting: false, resumes: nil) }
        // Studio's banner adds what is being watched by itself, with its place and time left.
        let mixes = lead.source == HomeTiles.mix, metas = mixes && Studio.on ? (model.hero.isEmpty && model.isLoading ? nil : model.hero) : board.metas(lead)
        return Top(isShown: true, items: metas ?? [], isWaiting: metas == nil, resumes: mixes)
    }

    /// The big picture with the filter pills a little below it.
    private func studioTop(_ page: GeometryProxy, _ top: Top) -> some View {
        let insets = page.safeAreaInsets
        let height = StudioHomeHero.height(on: page.size.height + insets.top + insets.bottom)
        return VStack(alignment: .leading, spacing: 9) {
            if !top.items.isEmpty, !model.failed, top.isShown {
                StudioHomeHero(featured: top.items, filter: filter, topInset: insets.top, resumes: top.resumes, height: height).studioFade()
            } else if top.isWaiting, top.isShown {
                // A row's own titles are asked for when its banner comes into view.
                StudioHeroSkeleton(height: height).onAppear(perform: requestLead)
            }
            StudioHomeFilters(filter: $filter, filters: filters)
        }
        // The pills belong to the rows under them, so they sit closer than two sections do.
        .padding(.bottom, 18 - Spacing.section)
    }

    private var filterBar: some View {
        ScrollViewReader { bar in
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(filters) { f in
                    Chip(title: f.title, isSelected: filter == f) {
                        withAnimation(.harbor()) { filter = f }
                    }
                    .id(f)
                }
            }
        }
        .contentMargins(.horizontal, Spacing.page, for: .scrollContent)
        .onChange(of: filter, initial: true) { withAnimation(.harbor()) { bar.scrollTo(filter) } }
        }
        .padding(.top, 4)
        .padding(.bottom, -12)
    }
}

/// Mark + "Harbor" in the display face, used as the home title.
struct HarborWordmark: View {
    var body: some View {
        HStack(spacing: Studio.on ? 6 : 7) {
            Image("HarborMark")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(height: Studio.on ? 17 : 20)
                .foregroundStyle(Studio.on ? Color.ink : Color.harborGold)
            Text("Pier")
                .font(.display(Studio.on ? 17 : 22, weight: .semibold))
                .foregroundStyle(Color.ink)
        }
        .fixedSize()
        // In Studio the name sits on the picture itself, without glass behind it.
        .shadow(color: .black.opacity(Studio.on ? 0.45 : 0), radius: 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pier")
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Hero

struct HeroCarousel: View {
    let items: [MetaItem]
    @State private var current: String?
    @State private var userTouched = false
    @ReducedMotion private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(items) { meta in
                        HeroCard(meta: meta)
                            .containerRelativeFrame(.horizontal) { w, _ in min(w - Spacing.page * 2, 760) }
                            .id(meta.id)
                            .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                                content.opacity(phase.isIdentity ? 1 : 0.55).scaleEffect(phase.isIdentity ? 1 : 0.97)
                            }
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, Spacing.page, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $current)
            .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { _ in userTouched = true })

            HStack(spacing: 6) {
                ForEach(items) { meta in
                    Capsule()
                        .fill(meta.id == (current ?? items.first?.id) ? Color.ink.opacity(0.85) : Color.ink.opacity(0.2))
                        .frame(width: meta.id == (current ?? items.first?.id) ? 20 : 6, height: 6)
                }
            }
            .animation(.harbor(), value: current)
            .accessibilityHidden(true)
        }
        .task(id: items.map(\.id).joined()) {
            current = items.first?.id
            guard !reduceMotion, items.count > 1 else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(7))
                guard !Task.isCancelled, !userTouched, scenePhase == .active else { continue }
                let i = items.firstIndex { $0.id == current } ?? 0
                withAnimation(.harbor(0.7)) { current = items[(i + 1) % items.count].id }
            }
        }
    }
}

struct HeroCard: View {
    let meta: MetaItem
    @State private var logoFailed = false

    var body: some View {
        let library = LibraryStore.shared
        let inList = library.isInWatchlist(meta.id)
        ZStack(alignment: .bottomLeading) {
            NavigationLink(value: meta) {
                Color.surface
                    .overlay {
                        RemoteImage(url: meta.heroBackgroundURL, maxPoints: 800) {
                            LinearGradient(colors: [.elevated, .surface], startPoint: .top, endPoint: .bottom)
                        }
                    }
                    .overlay {
                        LinearGradient(stops: [.init(color: .clear, location: 0.3),
                                               .init(color: .black.opacity(0.55), location: 0.62),
                                               .init(color: .black.opacity(0.92), location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                    .clipped()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(meta.name)
            .accessibilityHint("Opens details")

            VStack(alignment: .leading, spacing: 10) {
                RemoteImage(url: meta.heroLogoURL, contentMode: .fit, maxPoints: 300) {
                    Text(meta.name)
                        .font(.display(30, weight: .semibold))
                        .foregroundStyle(Color.ink)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                }
                .frame(maxWidth: 230, maxHeight: 76, alignment: .bottomLeading)
                .shadow(color: .black.opacity(0.5), radius: 8, y: 2)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

                HeroMetaLine(meta: meta).allowsHitTesting(false)

                HStack(spacing: 10) {
                    NavigationLink(value: ResumeRoute(meta: meta, videoId: nil)) {
                        Label("Play", systemImage: "play.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color.canvasBase)
                            .padding(.horizontal, 26)
                            .frame(height: 50)
                            .background(Color.ink, in: Capsule())
                    }
                    .buttonStyle(.pressScale)
                    .accessibilityLabel("Play \(meta.name)")

                    Button {
                        library.toggleWatchlist(meta)
                        Haptics.success()
                    } label: {
                        Image(systemName: inList ? "checkmark" : "plus")
                            .font(.system(size: 18, weight: .semibold))
                            .contentTransition(.symbolEffect(.replace))
                            .foregroundStyle(Color.ink)
                            .frame(width: 50, height: 50)
                            .background(.ultraThinMaterial, in: Circle())
                            .overlay(Circle().strokeBorder(.white.opacity(0.14), lineWidth: 1))
                    }
                    .buttonStyle(.pressScale)
                    .accessibilityLabel(inList ? "Remove from Watchlist" : "Add to Watchlist")

                    NavigationLink(value: meta) {
                        Image(systemName: "info")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(Color.ink)
                            .frame(width: 50, height: 50)
                            .background(.ultraThinMaterial, in: Circle())
                            .overlay(Circle().strokeBorder(.white.opacity(0.14), lineWidth: 1))
                    }
                    .buttonStyle(.pressScale)
                    .accessibilityLabel("Details")
                }
                .padding(.top, 2)
            }
            .padding(20)
        }
        .aspectRatio(16.0 / 13.0, contentMode: .fit)
        .frame(maxHeight: 440)
        .clipShape(RoundedRectangle(cornerRadius: Radius.xxl, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.xxl, style: .continuous).strokeBorder(Color.hairline, lineWidth: 1))
    }
}

struct HeroMetaLine: View {
    let meta: MetaItem
    var body: some View {
        let parts: [String] = [meta.year, MediaTypes.singular(meta.type)].compactMap { $0 } + (meta.genres ?? []).prefix(2)
        HStack(spacing: 8) {
            if let r = meta.ratingValue {
                HStack(spacing: 3) {
                    Image(systemName: "star.fill").font(.system(size: 11)).foregroundStyle(Color.accent)
                    Text(String(format: "%.1f", r)).fontWeight(.semibold).monospacedDigit()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Rated \(String(format: "%.1f", r))")
            }
            Text(parts.joined(separator: " · ")).lineLimit(1)
        }
        .font(.system(size: 13.5, weight: .medium))
        .foregroundStyle(Color.ink.opacity(0.82))
    }
}

// MARK: - Continue watching

struct ContinueWatchingRail: View {
    let items: [ContinueItem]
    @State private var editing: AniListEntry?

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.on ? Studio.headerGap : 10) {
            SectionHeader(title: Studio.on ? "Continue watching" : "Continue Watching")
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: Studio.on ? .top : .center, spacing: Studio.on ? Studio.homeGap : Spacing.rail) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        Group {
                            switch item {
                            case .library(let entry): card(entry)
                            case .anilist(let entry): card(entry)
                            }
                        }
                        .studioRise(index)
                    }
                }
                .padding(.horizontal, Spacing.page)
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .scrollClipDisabled()
        }
        .sheet(item: $editing) { AniListEditor(entry: $0) }
    }

    private func card(_ entry: LibraryEntry) -> some View {
        NavigationLink(value: ResumeRoute(meta: entry.meta, videoId: entry.progress?.videoId)) {
            ContinueCard(entry: entry)
        }
        .buttonStyle(.pressScale)
        .contextMenu {
            NavigationLink(value: entry.meta) { Label("Details", systemImage: "info.circle") }
            Button {
                LibraryStore.shared.hideFromContinue(entry.id)
                // Otherwise its AniList twin would take the empty place.
                if let twin = AniListLibrary.shared.anime(for: entry.meta) { AniListLibrary.shared.hide(twin) }
            } label: { Label("Remove from Continue Watching", systemImage: "xmark.circle") }
        }
    }

    private func card(_ entry: AniListEntry) -> some View {
        NavigationLink(value: ResumeRoute(meta: entry.meta, videoId: entry.nextVideoId)) {
            AniListContinueCard(entry: entry)
        }
        .buttonStyle(.pressScale)
        .contextMenu {
            NavigationLink(value: entry.meta) { Label("Details", systemImage: "info.circle") }
            AniListMenu(entry: entry) { editing = entry }
            Button { AniListLibrary.shared.hide(entry) } label: { Label("Remove from Continue Watching", systemImage: "xmark.circle") }
        }
    }
}

struct ContinueCard: View {
    let entry: LibraryEntry

    private var backdrop: URL? { entry.backdropURL }

    var body: some View {
        if Studio.on {
            let p = entry.progress
            // Some films carry a number where an episode would be.
            let place = entry.meta.type == "movie" ? nil : p.flatMap { HomeWords.episode(season: $0.season, number: $0.episode, anime: entry.meta.isAnimeRecord) }
            let status = p?.upNext == true ? "Up next" : p.flatMap(HomeWords.left)
            HomeArtCard(meta: entry.meta, picture: entry.meta.widePictureURL, fraction: p.flatMap { $0.upNext ? nil : $0.fraction },
                        line: HomeWords.line(place, status) ?? entry.meta.studioKind, title: entry.name)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel([entry.name, place, p?.episodeTitle, status].compactMap { $0 }.joined(separator: ", "))
                .accessibilityAddTraits(.isButton)
        } else { classic }
    }

    private var classic: some View {
        let p = entry.progress
        return ContinueCardFrame(title: entry.name, subtitle: p?.episodeTag.map { [$0, p?.episodeTitle].compactMap { $0 }.joined(separator: " — ") },
                          status: statusText, backdrop: backdrop, fraction: p.flatMap { $0.upNext ? nil : $0.fraction })
    }

    private var statusText: String {
        guard let p = entry.progress else { return "Resume" }
        if p.upNext { return "Up next" }
        let mins = Int((p.remaining / 60).rounded())
        return mins >= 60 ? "\(mins / 60)h \(mins % 60)m left" : "\(max(mins, 1))m left"
    }
}

/// Wide artwork card shared by Harbor's own progress and AniList's.
struct ContinueCardFrame: View {
    let title: String
    let subtitle: String?
    let status: String
    let backdrop: URL?
    let fraction: Double?
    /// Named in the corner when the card comes from a tracker.
    var source: String? = nil

    var body: some View {
        if Studio.on {
            StudioLandscapeCard(title: title, detail: subtitle, pill: status, corner: source, image: backdrop, fraction: fraction)
        } else { classic }
    }

    private var classic: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.surface
                .overlay { RemoteImage(url: backdrop, maxPoints: 420) }
                .overlay {
                    LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom)
                }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill").font(.system(size: 11, weight: .bold))
                            Text(status).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                            Spacer(minLength: 0)
                            if let source { Text(source).font(.system(size: 11, weight: .medium)).opacity(0.75) }
                        }
                        .foregroundStyle(Color.ink)
                        if let fraction { ProgressBar(fraction: fraction) }
                    }
                    .padding(10)
                }
                .frame(width: 264, height: 148)
                .clipShape(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous).strokeBorder(Color.hairline, lineWidth: 1))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.ink).lineLimit(1)
                if let subtitle {
                    Text(subtitle).font(.system(size: 12.5)).foregroundStyle(Color.inkSubtle).lineLimit(1)
                }
            }
            .frame(width: 264, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, subtitle, status, source].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
    }
}
