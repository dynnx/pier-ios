import SwiftUI
import Observation

/// Opens the reader on a title; `chapterId` nil resumes (or starts at the first chapter).
struct MangaReaderRequest: Identifiable, Hashable {
    var manga: MangaSummary
    var chapterId: String?
    /// Opens on this page, counted from zero, instead of where reading stopped.
    var page: Int? = nil
    var id: String { manga.id + "|" + (chapterId ?? "") + (page.map { "|\($0)" } ?? "") }
}

/// Browse state for one server: its filters, the current listing, and search.
@Observable
@MainActor
final class MangaBrowseModel {
    var tags: [MangaTag] = []
    var selectedTag: MangaTag?
    var items: [MangaSummary] = []
    var isLoading = false
    var isLoadingMore = false
    var error: String?
    var query = ""

    @ObservationIgnored private var serverId = ""
    @ObservationIgnored private var canPage = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    private var client: (any MangaSourceClient)? { MangaStore.shared.client(for: serverId) }
    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    @ObservationIgnored private var language = ""

    func use(server id: String, language: String) {
        guard id != serverId || language != self.language else { return }
        serverId = id
        self.language = language
        tags = []
        selectedTag = nil
        items = []
        reload()
        Task { await loadTags() }
    }

    private func loadTags() async {
        guard let client else { return }
        let id = serverId
        let list = (try? await client.tags()) ?? []
        if id == serverId { tags = list }
    }

    func select(_ tag: MangaTag?) {
        selectedTag = tag
        reload()
    }

    /// Restarts the listing for the current filter and search text.
    func reload(refresh: Bool = false) {
        task?.cancel()
        generation += 1
        let gen = generation
        guard let client else { items = []; isLoading = false; return }
        let q = trimmedQuery
        let tag = selectedTag
        isLoading = true
        isLoadingMore = false
        error = nil
        canPage = false
        if refresh { items = [] }
        task = Task { [weak self] in
            do {
                var result: [MangaSummary] = []
                if let tag, tag.id.hasPrefix("category:") {
                    result = try await client.categoryManga(tag.id, query: q)
                } else if let tag {
                    result = try await client.browse(tag.id, q.isEmpty ? .popular : .search, offset: 0, query: q)
                    await MainActor.run { if self?.generation == gen { self?.canPage = !result.isEmpty } }
                } else if q.isEmpty {
                    result = try await client.mergedPopular(refresh: refresh)
                    if client is MangaDexClient || client is FreeComicsSource || client is any OwnServerFiles || client is ForeignMangaClient { await MainActor.run { if self?.generation == gen { self?.canPage = !result.isEmpty } } }
                } else {
                    // Every source answers on its own; show each one's results as they land.
                    await MainActor.run { if self?.generation == gen { self?.items = [] } }
                    try await client.searchEverySource(q) { chunk in
                        await MainActor.run {
                            guard let self, self.generation == gen else { return }
                            let seen = Set(self.items.map(\.id))
                            self.items += chunk.filter { !seen.contains($0.id) }
                        }
                    }
                    await MainActor.run { if self?.generation == gen { self?.isLoading = false } }
                    return
                }
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.generation == gen else { return }
                    self.items = result
                    self.isLoading = false
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.generation == gen else { return }
                    self.error = error.localizedDescription
                    self.isLoading = false
                }
            }
        }
    }

    /// Next page of a single source's listing (merged popular, categories and all-source search do not page).
    func loadMoreIfNeeded(after item: MangaSummary) {
        guard canPage, !isLoading, !isLoadingMore, item.id == items.last?.id,
              let client, let tag = selectedTag?.id ?? (client is MangaDexClient ? "md:popular" : client is any OwnServerFiles || client is FreeComicsSource ? "" : client is ForeignMangaClient ? ForeignMangaClient.popular : nil) else { return }
        let gen = generation
        let q = trimmedQuery
        let offset = items.count
        isLoadingMore = true
        Task { [weak self] in
            let more = (try? await client.browse(tag, q.isEmpty ? .popular : .search, offset: offset, query: q)) ?? []
            guard let self, self.generation == gen else { return }
            let seen = Set(self.items.map(\.id))
            let fresh = more.filter { !seen.contains($0.id) }
            self.items += fresh
            self.canPage = !fresh.isEmpty
            self.isLoadingMore = false
        }
    }
}

/// Manga tab: the reader's own shelves, then every manga there is. Where to read one is chosen on its page.
struct MangaView: View {
    @State private var model = MangaCatalogModel()
    @State private var searchTask: Task<Void, Never>?
    @State private var showFilters = false
    @State private var isRolling = false
    @State private var comicWords = ""
    @Environment(AppRouter.self) private var router
    private let comics = Comics.shared
    private let store = MangaStore.shared
    private let lists = AniListLibrary.shared

    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 150), spacing: Spacing.rail, alignment: .top)]

    var body: some View {
        if Studio.on, !OfflineMode.shared.isOn {
            online.studioBarTitle("Manga").harborBackground()
        } else { classic }
    }

    private var classic: some View {
        Group {
            if OfflineMode.shared.isOn { OfflineView(part: .manga) } else { online }
        }
        .harborBackground()
        .navigationTitle("Manga")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { MangaMenu() } }
    }

    private var online: some View {
        @Bindable var model = model
        let isComics = comics.side == .comics
        let words = isComics ? $comicWords : $model.query, prompt = isComics ? "Search comics" : "Search all manga"
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: Spacing.section) {
                if Studio.on {
                    VStack(spacing: 12) {
                        StudioPageHeader(title: "Manga") { MangaMenu() }
                        sides
                        ReadingSearchField(prompt: prompt, text: words, onSubmit: submit)
                            .padding(.horizontal, Spacing.page)
                    }
                    .padding(.bottom, -8)
                } else { sides }
                if isComics { ComicsView(query: comicWords) } else {
                    if model.query.isEmpty {
                        MangaRecommendedCard()
                        shelves
                        filters
                    }
                    grid
                }
            }
            .padding(.top, Studio.on ? 0 : 8).padding(.bottom, 40)
        }
        .readingSearchable(words, prompt: prompt)
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .onSubmit(of: .search, submit)
        .onChange(of: comics.side) { _, side in
            // What was typed goes along to the other side.
            if side == .comics { comicWords = model.query } else if model.query != comicWords { model.query = comicWords }
        }
        .onChange(of: model.query) {
            // Search as you type, but only once typing pauses: every search asks each source.
            searchTask?.cancel()
            searchTask = Task {
                try? await Task.sleep(for: .milliseconds(model.query.isEmpty ? 0 : 500))
                guard !Task.isCancelled else { return }
                model.reload()
            }
        }
        .refreshable {
            model.reload()
            async let news: Void = MangaUpdates.shared.check()
            await lists.refresh()
            await news
        }
        .task {
            TVMangaLink.shared.sync()
            model.loadIfNeeded()
            await lists.refreshIfStale()
            await MangaPicks.shared.refresh()
            await MangaUpdates.shared.checkIfStale()
            #if DEBUG
            let n = UserDefaults.standard.integer(forKey: "debugMangaNews")
            if n > 0 { MangaUpdates.shared.debugForget(n); await MangaUpdates.shared.check() }
            #endif
        }
        .sheet(isPresented: $showFilters) { MangaFilterSheet(model.filter) { model.select($0) } }
    }

    /// Comics are searched as they are typed, each source on its own.
    private func submit() {
        guard comics.side == .manga else { return }
        searchTask?.cancel()
        model.reload()
    }

    private var sides: some View {
        HarborSegments("Show", selection: Binding(get: { comics.side }, set: { comics.side = $0 }), options: ReadingSide.allCases.map { ($0, $0.title) })
            .padding(.horizontal, Spacing.page)
    }

    @ViewBuilder
    private var shelves: some View {
        MangaOwnShelf(side: .manga).studioRise(1)
        MangaUpdatesRail().studioRise(2)
        let picks = MangaPicks.shared.entries
        if !picks.isEmpty {
            AniListRail(title: "Picked for you", subtitle: "Liked by readers of what you read", entries: Array(picks.prefix(24))) { e in e.averageScore.map { "\($0)%" } }
        }
    }

    /// Opens a well-liked title that isn't on the reader's lists, from what the filter covers.
    private func surprise() {
        isRolling = true
        Task {
            defer { isRolling = false }
            var f = model.filter
            f.minScore = max(f.minScore, 73)
            f.sort = "POPULARITY_DESC"
            let mine = Set(lists.manga.map(\.id) + store.progress.compactMap { MangaTracking.shared.anilistId($0.id) })
            // A narrow filter may have a single page.
            for page in [Int.random(in: 1...12), 1] {
                let found = (try? await AniListStore.shared.mangaPage(f, page: page))?.entries.filter { !mine.contains($0.id) && $0.mediaStatus != "NOT_YET_RELEASED" } ?? []
                if let pick = found.randomElement() {
                    Haptics.success()
                    router.push(AniListMangaRoute(entry: pick))
                    return
                }
            }
            Haptics.warn()
        }
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "All manga")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    let n = model.filter.isCustom ? model.filter.customCount : 0
                    Chip(title: n > 0 ? "Filters · \(n)" : "Filters", systemImage: "slider.horizontal.3", isSelected: model.filter.isCustom) { showFilters = true }
                    Chip(title: isRolling ? "Picking…" : "Surprise me", systemImage: "dice", isSelected: false) { surprise() }.disabled(isRolling)
                    Chip(title: "Collections", systemImage: "square.stack", isSelected: false) { router.push(MangaCollectionsRoute()) }
                    ForEach(MangaFilter.all) { f in
                        Chip(title: f.title, systemImage: Studio.on ? nil : f.symbol, isSelected: model.filter == f) { model.select(f) }
                    }
                }
                .padding(.horizontal, Spacing.page)
            }
        }
    }

    @ViewBuilder
    private var grid: some View {
        if !model.items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                    ForEach(model.items) { item in
                        MangaItemLink(item: item).onAppear { model.loadMoreIfNeeded(after: item) }
                            .studioRise(model.items.prefix(9).firstIndex { $0.id == item.id } ?? 10)
                    }
                }
                .padding(.horizontal, Spacing.page)
                if model.isLoadingMore || (model.isLoading && !model.query.isEmpty) { ProgressView().frame(maxWidth: .infinity).padding(.top, 8) }
            }
            .studioFade()
        } else if model.isLoading {
            if Studio.on { ReadingGridSkeleton().padding(.horizontal, Spacing.page) }
            else { ProgressView().frame(maxWidth: .infinity).padding(.top, 60) }
        } else if let error = model.error {
            EmptyStateView(symbol: "wifi.exclamationmark", title: "Couldn't load", message: error, actionTitle: "Try again") { model.reload() }
                .padding(.top, 30)
            SiteCheckRows(message: error) { model.reload() }
        } else {
            EmptyStateView(symbol: "books.vertical", title: model.query.isEmpty ? "Nothing here yet" : "No results",
                           message: model.query.isEmpty ? "Pull down to load the list again." : "No title matched your search. Try its original name.")
                .padding(.top, 30)
        }
    }
}

/// A catalogue title's card, opening its page.
struct MangaItemLink: View {
    let item: MangaItem
    var width: CGFloat? = nil
    @State private var editing: AniListEntry?

    var body: some View {
        switch item {
        case .listed(let e):
            AniListLink(entry: e) { AniListCard(entry: AniListLibrary.shared.entry(e.id, .manga) ?? e, width: width, caption: caption(e)) }
                .contextMenu { AniListMenu(entry: AniListLibrary.shared.entry(e.id, .manga) ?? e) { editing = e } }
                .sheet(item: $editing) { AniListEditor(entry: $0) }
        case .title(let m):
            NavigationLink(value: m) { MangaCard(manga: m, width: width) }.buttonStyle(.pressScale)
        }
    }

    /// Where the title stands on the user's own list, else its score.
    private func caption(_ e: AniListEntry) -> String? {
        if let mine = AniListLibrary.shared.entry(e.id, .manga), let status = mine.status {
            return status == .current ? "Reading · ch. \(mine.progress)" : status.title(.manga)
        }
        return e.averageScore.map { "\($0)%" }
    }
}

/// Downloads, sources and reading options.
struct MangaMenu: View {
    @State private var showServers = false
    @State private var showExtensions = false
    @State private var showImport = false

    var body: some View {
        Menu {
            Button { showExtensions = true } label: { Label("Add extensions", systemImage: "puzzlepiece.extension") }
            Button { showImport = true } label: { Label("Import from another app", systemImage: "square.and.arrow.down") }
            Divider()
            NavigationLink(value: MangaHistoryRoute()) { Label("Your reading", systemImage: "clock") }
            NavigationLink(value: MangaBookmarksRoute()) { Label("Bookmarks", systemImage: "bookmark") }
            NavigationLink(value: MangaCollectionsRoute()) { Label("Collections", systemImage: "square.stack") }
            NavigationLink(value: MangaDownloadsRoute()) { Label("Downloaded chapters", systemImage: "arrow.down.circle") }
            Button { showServers = true } label: { Label("Sources & language", systemImage: "slider.horizontal.3") }
        } label: {
            if Studio.on, !OfflineMode.shared.isOn { StudioIcon(symbol: "ellipsis") } else { Image(systemName: "ellipsis.circle") }
        }
        .accessibilityLabel("Manga options")
        .sheet(isPresented: $showExtensions) { MangaExtensionsSheet(kinds: Comics.shared.side == .comics ? [.comics, .manga] : [.manga, .comics]).presentationBackground(Color.canvas) }
        .sheet(isPresented: $showImport) { MangaImportSheet().presentationBackground(Color.canvas) }
        .sheet(isPresented: $showServers) {
            NavigationStack { MangaServersView().harborDestinations() }.presentationBackground(Color.canvas)
        }
    }
}

/// One source's own lists: MangaDex's latest updates and tags, or a Suwayomi server's categories.
struct MangaSourceBrowseView: View {
    let server: MangaServer
    @State private var model = MangaBrowseModel()
    @State private var searchTask: Task<Void, Never>?

    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 150), spacing: Spacing.rail, alignment: .top)]

    var body: some View {
        @Bindable var model = model
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Studio.on ? 20 : Spacing.section) {
                if Studio.on { ReadingSearchField(prompt: "Search \(server.name)", text: $model.query).padding(.horizontal, Spacing.page) }
                tagChips
                grid
            }
            .padding(.top, 8).padding(.bottom, 40)
        }
        .readingSearchable($model.query, prompt: "Search \(server.name)")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .onChange(of: model.query) {
            searchTask?.cancel()
            searchTask = Task {
                try? await Task.sleep(for: .milliseconds(model.query.isEmpty ? 0 : 500))
                guard !Task.isCancelled else { return }
                model.reload()
            }
        }
        .refreshable { model.reload(refresh: true) }
        .task { model.use(server: server.id, language: MangaStore.shared.prefs.language) }
        .harborBackground()
        .navigationTitle(server.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var tagChips: some View {
        if !model.tags.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Chip(title: "Popular", systemImage: Studio.on ? nil : "flame", isSelected: model.selectedTag == nil) { model.select(nil) }
                    ForEach(model.tags) { tag in
                        Chip(title: tag.name, systemImage: tag.group == "Categories" && !Studio.on ? "folder" : nil,
                             isSelected: model.selectedTag == tag) { model.select(tag) }
                    }
                }
                .padding(.horizontal, Spacing.page)
            }
        }
    }

    @ViewBuilder
    private var grid: some View {
        if model.items.isEmpty {
            if model.isLoading {
                if Studio.on { ReadingGridSkeleton().padding(.horizontal, Spacing.page) }
                else { ProgressView().frame(maxWidth: .infinity).padding(.top, 60) }
            } else if let error = model.error {
                EmptyStateView(symbol: "wifi.exclamationmark", title: "Couldn't load", message: error,
                               actionTitle: "Try again") { model.reload(refresh: true) }
                    .padding(.top, 30)
                SiteCheckRows(message: error) { model.reload(refresh: true) }
            } else {
                EmptyStateView(symbol: "books.vertical", title: model.query.isEmpty ? "Nothing here yet" : "No results",
                               message: model.query.isEmpty
                                   ? "This source has no titles to show in your reading language."
                                   : "No title matched your search. Try its original name.")
                    .padding(.top, 30)
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: model.query.isEmpty ? (model.selectedTag?.name ?? "Popular") : "Results",
                              subtitle: model.isLoading && !model.query.isEmpty ? "Searching…" : nil)
                LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                    ForEach(model.items) { item in
                        NavigationLink(value: item) { MangaCard(manga: item) }
                            .buttonStyle(.pressScale)
                            .onAppear { model.loadMoreIfNeeded(after: item) }
                    }
                }
                .padding(.horizontal, Spacing.page)
                if model.isLoadingMore { ProgressView().frame(maxWidth: .infinity).padding(.top, 8) }
            }
        }
    }
}

/// Cover with title; optional caption and progress bar for the continue-reading shelf.
struct MangaCard: View {
    let manga: MangaSummary
    var width: CGFloat? = nil
    var caption: String? = nil
    var fraction: Double? = nil
    var showsFavorite = true

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        VStack(alignment: .leading, spacing: 9) {
            MangaCover(url: manga.cover, title: manga.title, radius: Radius.art)
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay(alignment: .bottom) {
                    if let fraction, fraction > 0.01 { StudioProgressLine(fraction: fraction).padding(.horizontal, 6).padding(.bottom, 5) }
                }
                .overlay(alignment: .topLeading) {
                    if showsFavorite, MangaStore.shared.isFavorite(manga.id) {
                        Image(systemName: "heart.fill").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 22, height: 22).background(Studio.onArt, in: Circle()).padding(6)
                    }
                }
            StudioCardText(title: manga.title, detail: caption?.replacingOccurrences(of: "Chapter ", with: "Ch. "))
        }
        .frame(width: width)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(manga.title + (caption.map { ", \($0)" } ?? ""))
        .accessibilityAddTraits(.isButton)
    }

    private var classic: some View {
        VStack(alignment: .leading, spacing: 7) {
            MangaCover(url: manga.cover, title: manga.title)
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay(alignment: .bottom) {
                    if let fraction, fraction > 0.01 {
                        ProgressBar(fraction: fraction).padding(.horizontal, 8).padding(.bottom, 8)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if MangaStore.shared.isFavorite(manga.id) {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color.onAccent)
                            .padding(5)
                            .background(Color.accent, in: Circle())
                            .padding(6)
                    }
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(manga.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let caption {
                    Text(caption).font(.system(size: 12)).foregroundStyle(Color.inkSubtle).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: width)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(manga.title + (caption.map { ", \($0)" } ?? ""))
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Servers

/// Add a Suwayomi server: address plus optional basic-auth login, verified before it is saved.
struct MangaAddServerView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var isChecking = false
    @State private var failure: String?

    var body: some View {
        Form {
            Section {
                TextField("http://192.168.1.20:4567", text: $address)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                TextField("Name (optional)", text: $name)
            } header: {
                SettingsHeader("Server address")
            } footer: {
                Text("The address of your Suwayomi server, as you would open it in a browser. It has to be reachable from this \(CastHere.name).")
            }
            .readingRows()
            Section {
                TextField("Username", text: $username)
                    .textContentType(.username)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                SecureField("Password", text: $password)
                    .textContentType(.password)
            } header: {
                SettingsHeader("Login")
            } footer: {
                Text("Only if the server has basic authentication turned on. The password is kept in this device's keychain.")
            }
            .readingRows()
            if let failure {
                Section {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.danger)
                }
                .readingRows()
            }
        }
        .formStyle(.grouped)
        .harborList()
        .navigationTitle("Add server")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .topBarTrailing) {
                if isChecking {
                    ProgressView()
                } else {
                    Button("Add") { add() }
                        .fontWeight(.semibold)
                        .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func add() {
        guard SuwayomiURL.normalize(address) != nil else {
            failure = "Enter a full address starting with http:// or https://."
            return
        }
        isChecking = true
        failure = nil
        Task {
            let probe = await MangaStore.shared.addServer(name: name, address: address, username: username, password: password)
            isChecking = false
            if probe.ok {
                Haptics.success()
                dismiss()
            } else {
                Haptics.warn()
                failure = probe.message
            }
        }
    }
}

struct MangaServersView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(MangaChapterPicture.pagesKey) private var chapterPages = true
    @State private var showAdd = false
    private let store = MangaStore.shared

    var body: some View {
        @Bindable var store = store
        List {
            Section {
                ForEach(store.servers) { s in
                    let version = MangaExtensionStore.shared.installed.first { $0.serverId == s.id }?.manifest.version
                    VStack(alignment: .leading, spacing: 4) {
                        // Seanime's extensions can be searched but have no lists of their own.
                        if version != nil { sourceRow(s, "Extension · v" + (version ?? "")) }
                        else { NavigationLink(value: MangaSourceRoute(server: s)) { sourceRow(s, s.baseUrl) } }
                        SourceHoldsPicker(sourceID: s.id).font(.system(size: 14)).foregroundStyle(Color.inkMuted)
                    }
                    .swipeActions {
                        if s.id != MangaDexClient.serverId, s.id != FreeComicsSource.serverId {
                            Button(role: .destructive) { store.removeServer(s.id) } label: { Label("Remove", systemImage: "trash") }
                        }
                    }
                }
            } header: {
                SettingsHeader("Your sources")
            } footer: {
                Text("Every title's page shows which of these have it. The one you pick there is tried first next time. Holds says whether a source is used for manga, comics or both.")
            }
            .readingRows()
            Section {
                Toggle("MangaDex", isOn: $store.usesMangaDex)
                Toggle("Free comics", isOn: $store.usesFreeComics)
                NavigationLink { MangaExtensionsView(kinds: Comics.shared.side == .comics ? [.comics, .manga] : [.manga, .comics]) } label: {
                    HStack {
                        Label("Extensions", systemImage: "puzzlepiece.extension")
                        Spacer()
                        let n = MangaExtensionStore.shared.installed.count + ForeignAddons.shared.installed.count + VideoSites.shared.installed.count
                        if n > 0 { Text("\(n)").foregroundStyle(Color.inkSubtle) }
                    }
                }
                Button { showAdd = true } label: { Label("Add a Suwayomi server", systemImage: "plus") }
                NavigationLink { OwnServersView(manga: true) } label: { Label("Komga, Kavita or OPDS", systemImage: "books.vertical") }
                NavigationLink { MangaImportView() } label: { Label("Import from another app", systemImage: "square.and.arrow.down") }
            } header: {
                SettingsHeader("Add or remove")
            } footer: {
                Text("MangaDex is a community site run by volunteers; chapters come from its scanlation groups and publishers, who are credited on each one. Removing a source keeps your favourites and reading history.")
            }
            .readingRows()
            Section {
                Picker("Chapter language", selection: $store.prefs.language) {
                    ForEach(MangaReaderPrefs.languages, id: \.self) { Text(MangaFormat.languageName($0)).tag($0) }
                }
                Picker("Layout", selection: Binding(get: { store.prefs.autoLayout ? MangaReaderMode?.none : store.prefs.mode }, set: {
                    store.prefs.autoLayout = $0 == nil
                    if let mode = $0 { store.prefs.mode = mode }
                })) {
                    Text("Automatic").tag(MangaReaderMode?.none)
                    ForEach(MangaReaderMode.allCases) { Text($0.title).tag(MangaReaderMode?.some($0)) }
                }
                Toggle("Data saver", isOn: $store.prefs.dataSaver)
                if Studio.on { Toggle("Pages as chapter pictures", isOn: $chapterPages) }
            } header: {
                SettingsHeader("Reading")
            } footer: {
                Text("The language applies to MangaDex and to extensions that offer several. Automatic layout scrolls webtoons and turns pages for manga; a title can have its own in the reader. Data saver loads smaller, recompressed pages from MangaDex." + (Studio.on ? " Without pages as chapter pictures, chapters show a cover, so nothing is given away." : ""))
            }
            .readingRows()
        }
        .harborList()
        .onChange(of: store.prefs.language) { store.forgetChapters() }
        .navigationTitle("Manga sources")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() }.fontWeight(.semibold) }
        }
        .sheet(isPresented: $showAdd) {
            NavigationStack { MangaAddServerView() }
                .presentationBackground(Color.canvas)
        }
    }

    private func sourceRow(_ s: MangaServer, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(s.name).font(.system(size: 16, weight: .medium)).foregroundStyle(Color.ink)
            Text(detail).font(.system(size: 13)).foregroundStyle(Color.inkSubtle).lineLimit(1)
        }
    }
}

// MARK: - Studio pieces shared by manga, books and audiobooks

/// The flat search field in a page; the classic look uses the bar's own.
struct ReadingSearchField: View {
    let prompt: String
    @Binding var text: String
    /// Brings the keyboard up at once, for a field that was asked for.
    var opensKeyboard = false
    var onClear: () -> Void = {}
    var onSubmit: () -> Void = {}
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .medium)).foregroundStyle(Color.inkSubtle).accessibilityHidden(true)
            TextField(prompt, text: $text, prompt: Text(prompt).foregroundStyle(Color.inkSubtle))
                .font(.studio(Studio.bodySize)).foregroundStyle(Color.ink)
                .submitLabel(.search).autocorrectionDisabled().textInputAutocapitalization(.never)
                .focused($focused).onSubmit(onSubmit)
            if !text.isEmpty {
                Button { text = ""; onClear() } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.inkMuted)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(StudioDimStyle()).accessibilityLabel("Clear")
            }
        }
        .padding(.leading, 15).padding(.trailing, text.isEmpty ? 15 : 0)
        .frame(minHeight: 44)
        .background(Color.surface, in: Capsule())
        .contentShape(Capsule())
        .onTapGesture { focused = true }
        .onAppear { if opensKeyboard { focused = true } }
    }
}

/// Covers loading.
struct ReadingGridSkeleton: View {
    var ratio: CGFloat = 2.0 / 3.0
    var count = 9

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 150), spacing: Spacing.rail, alignment: .top)], alignment: .leading, spacing: 20) {
            ForEach(0..<count, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 9) {
                    Skeleton(radius: Radius.art).aspectRatio(ratio, contentMode: .fit)
                    Skeleton(radius: 4).frame(width: 84, height: 12)
                    Skeleton(radius: 4).frame(width: 52, height: 10)
                }
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("Loading")
    }
}

/// Rows loading.
struct ReadingRowsSkeleton: View {
    var count = 7
    /// Room for a chapter's picture at the front of each row.
    var pictures = false

    var body: some View {
        VStack(alignment: .leading, spacing: pictures ? 14 : 26) {
            ForEach(0..<count, id: \.self) { i in
                HStack(spacing: pictures ? 14 : nil) {
                    if pictures { Skeleton(radius: Radius.md).frame(width: 132, height: 84) }
                    VStack(alignment: .leading, spacing: 8) {
                        Skeleton(radius: 4).frame(width: i.isMultiple(of: 2) ? 150 : 190, height: 13)
                        Skeleton(radius: 4).frame(width: 110, height: 10)
                    }
                    Spacer()
                    Skeleton(radius: 4).frame(width: 34, height: 10)
                }
            }
        }
        .padding(.horizontal, Spacing.page).padding(.vertical, 12)
        .accessibilityElement(children: .ignore).accessibilityLabel("Loading")
    }
}

/// The top of a title's page: the cover on the left, its name and grey lines beside it.
struct ReadingPanel: View {
    let cover: String?
    let title: String
    var ratio: CGFloat = 2.0 / 3.0
    /// Grey lines under the name, the first one brighter.
    let lines: [String]

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            MangaCover(url: cover, title: title, radius: Radius.art)
                .frame(width: ratio < 1 ? 124 : 144, height: (ratio < 1 ? 124 : 144) / ratio)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) {
                Text(title).font(.studio(24, .semibold)).foregroundStyle(Color.ink)
                    .lineLimit(5).minimumScaleFactor(0.8).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                    Text(line).font(.studio(Studio.labelSize)).foregroundStyle(i == 0 ? Color.inkMuted : Color.inkSubtle).lineLimit(3)
                }
            }
            .padding(.top, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Spacing.page)
    }
}

/// A few quiet lines about a title with "More" under them.
struct ReadingSynopsis: View {
    let text: String
    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(text).font(.studio(Studio.bodySize)).foregroundStyle(Color.inkMuted).lineSpacing(2).textSelection(.enabled)
                .lineLimit(isOpen ? nil : 3)
                .frame(maxWidth: .infinity, alignment: .leading)
            if text.count > 130 {
                Button { withAnimation(.studioPage) { isOpen.toggle() } } label: {
                    Text(isOpen ? "Less" : "More").font(.studio(Studio.labelSize, .semibold)).foregroundStyle(Color.ink)
                        .frame(minWidth: 44, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(StudioDimStyle())
                .accessibilityHint(isOpen ? "Collapses the synopsis" : "Shows the full synopsis")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.studioPage) { isOpen.toggle() } }
        .padding(.horizontal, Spacing.page)
    }
}

/// A dark pill's look, for links and menus that can't take the pill button style.
struct ReadingPillLabel: View {
    var symbol: String? = nil
    let title: String
    var working = false

    var body: some View {
        HStack(spacing: 7) {
            if let symbol { Image(systemName: symbol).font(.system(size: 13, weight: .medium)).symbolEffect(.pulse, isActive: working) }
            Text(title).font(.studio(14.5, .semibold)).lineLimit(1)
        }
        .foregroundStyle(Color.ink)
        .padding(.horizontal, 16).frame(height: 40)
        .background(Color.elevated, in: Capsule())
        .frame(minHeight: 44).contentShape(Rectangle())
    }
}

/// "Released   May 2022" lines with a hairline between them.
struct ReadingFacts: View {
    let lines: [(String, String)]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                if i > 0 { Rectangle().fill(Color.edgeSoft).frame(height: 1) }
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    Text(line.0).foregroundStyle(Color.inkMuted)
                    Spacer(minLength: 0)
                    Text(line.1).foregroundStyle(Color.ink).multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                }
                .font(.studio(Studio.labelSize))
                .padding(.vertical, 13)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 3)
        .studioGroup()
    }
}

private struct ReadingSearchable: ViewModifier {
    @Binding var text: String
    let prompt: String
    let isPinned: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if Studio.on { content.scrollDismissesKeyboard(.immediately) }
        else { content.searchable(text: $text, placement: isPinned ? .navigationBarDrawer(displayMode: .always) : .automatic, prompt: Text(prompt)) }
    }
}

private struct ReadingSmallButton: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if Studio.on { content.buttonStyle(.studio(.secondary, size: .small)) } else { content.buttonStyle(.bordered).controlSize(.small) }
    }
}

extension View {
    /// The bar's search field in the classic look; Studio has `ReadingSearchField` in the page.
    func readingSearchable(_ text: Binding<String>, prompt: String, isPinned: Bool = true) -> some View {
        modifier(ReadingSearchable(text: text, prompt: prompt, isPinned: isPinned))
    }

    /// One flat card around a stack of rows; the classic look's rows bring their own.
    @ViewBuilder func readingGroup() -> some View {
        if Studio.on { padding(.horizontal, 16).padding(.vertical, 4).studioGroup() } else { self }
    }

    /// Studio's flat card behind a list's rows; the classic look keeps the system's.
    func readingRows() -> some View {
        listRowBackground(Studio.on ? Color.surface : nil).listRowSeparatorTint(Studio.on ? Color.edgeSoft : nil)
    }

    func readingSmallButton() -> some View { modifier(ReadingSmallButton()) }
}
