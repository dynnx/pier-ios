import SwiftUI

/// Root of the search tab. Owns the search field; results arrive per addon as rails.
struct SearchView: View {
    @State private var model = SearchModel()
    @State private var query = ""
    /// Studio's pills over the results.
    @State private var kind = SearchKind.all

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var showsLanding: Bool { trimmed.count < SearchModel.minimumLength }

    var body: some View {
        if OfflineMode.shared.isOn {
            NeedsConnectionView(title: "Search needs a connection").harborBackground().navigationTitle("Search")
        } else {
            online
        }
    }

    private var online: some View {
        ScrollView {
            VStack(spacing: 0) {
                if showsLanding {
                    SearchLanding(model: model) { recent in
                        query = recent
                        model.saveRecent(recent)
                        model.queryChanged(recent, immediately: true)
                    }
                } else if Studio.on {
                    studioKinds
                    if kind != .manga { results }
                    if kind == .manga {
                        Text("Matches from your manga and comics sources show up here.").font(.studio(Studio.metaSize)).foregroundStyle(Color.inkSubtle)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Spacing.page)
                    }
                    if !ParentalStore.shared.hidesAnime, kind == .all || kind == .manga {
                        MangaResultsRail(query: trimmed).padding(.top, Spacing.section)
                        ComicsResultsRail(query: trimmed).padding(.top, Spacing.section)
                    }
                } else {
                    results
                    if !ParentalStore.shared.hidesAnime {
                        MangaResultsRail(query: trimmed).padding(.top, Spacing.section)
                        ComicsResultsRail(query: trimmed).padding(.top, Spacing.section)
                    }
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .scrollDismissesKeyboard(.immediately)
        .harborBackground()
        .navigationTitle("Search")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Movies, series, anime, manga, comics")
        .autocorrectionDisabled()
        .onSubmit(of: .search) {
            model.saveRecent(query)
            model.queryChanged(query, immediately: true)
        }
        .onChange(of: query) { _, new in model.queryChanged(new) }
        .onChange(of: showsLanding) { if showsLanding { kind = .all } }
        .task { await model.loadTrendingIfNeeded() }
    }

    // MARK: Results

    @ViewBuilder
    private var results: some View {
        switch model.phase {
        case .idle, .searching:
            SearchSkeleton()
        case .noSources:
            EmptyStateView(symbol: "puzzlepiece.extension", title: "Nothing to search",
                           message: "None of your addons supports search. Install one with a searchable catalog, such as Cinemeta.")
                .frame(minHeight: 380)
        case .failed(let message):
            EmptyStateView(symbol: "wifi.exclamationmark", title: "Search isn't reachable",
                           message: "\(message) Check your connection and try again.",
                           actionTitle: "Try again") { model.retry() }
                .frame(minHeight: 380)
        case .partial, .finished:
            if model.hasResults {
                if Studio.on { studioResults } else { resultList }
            } else if model.phase == .finished {
                noResults
            } else {
                SearchSkeleton()
            }
        }
    }

    // MARK: Studio results

    private var studioKinds: some View {
        let kinds = SearchKind.allCases.filter { !ParentalStore.shared.hidesAnime || ($0 != .anime && $0 != .manga) }
        // Scrolls when large text makes the row wider than the phone.
        return ScrollView(.horizontal, showsIndicators: false) {
            StudioSegments(options: kinds.map { ($0, $0.title) }, selection: $kind).padding(.horizontal, Spacing.page)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .padding(.bottom, 14)
    }

    /// The sources' answers, with only the chosen kind in them.
    private var studioGroups: [SearchModel.ResultGroup] {
        guard kind != .all else { return model.groups }
        return model.groups.compactMap { group in
            var kept = group
            kept.items = group.items.filter { kind.holds($0) }
            return kept.items.isEmpty ? nil : kept
        }
    }

    private var studioResults: some View {
        let groups = studioGroups
        return LazyVStack(alignment: .leading, spacing: Spacing.section) {
            if let top = model.topResult, kind.holds(top) {
                StudioTopResult(meta: top)
                    .padding(.horizontal, Spacing.page)
                    .simultaneousGesture(TapGesture().onEnded { model.saveRecent(model.activeQuery) })
            }
            ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                StudioSearchGroup(group: group, isGrid: kind != .all).studioRise(index)
            }
            if groups.isEmpty, model.phase == .finished {
                StudioEmpty(title: "No \(kind.title.lowercased()) for \u{201C}\(model.activeQuery)\u{201D}", message: "Other kinds of titles did match.",
                            actionTitle: "Show everything") { withAnimation(.studioBase) { kind = .all } }
                    .frame(minHeight: 300)
            }
            if model.phase == .partial {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Still asking other addons").font(.studio(Studio.metaSize)).foregroundStyle(Color.inkSubtle).padding(.horizontal, Spacing.page)
                    RailSkeleton().accessibilityHidden(true)
                }
            }
        }
        .animation(.studioPage, value: groups.map(\.id))
    }

    private var resultList: some View {
        LazyVStack(alignment: .leading, spacing: Spacing.section) {
            if let top = model.topResult {
                TopResultCard(meta: top)
                    .padding(.horizontal, Spacing.page)
                    .simultaneousGesture(TapGesture().onEnded { model.saveRecent(model.activeQuery) })
            }
            ForEach(model.groups) { group in
                PosterRail(title: group.title, metas: group.items)
            }
            if model.phase == .partial {
                HStack(spacing: 10) {
                    ProgressView().tint(.inkMuted)
                    Text("Still asking other addons")
                        .font(.subheadline)
                        .foregroundStyle(Color.inkSubtle)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            }
        }
        .animation(.harbor(), value: model.groups.map(\.id))
    }

    private var noResults: some View {
        VStack(spacing: 22) {
            EmptyStateView(symbol: "magnifyingglass", title: "No results for \u{201C}\(model.activeQuery)\u{201D}",
                           message: "Check the spelling, try the original title, or search with fewer words.")
                .frame(minHeight: 280)
            if !model.trending.isEmpty {
                PosterRail(title: "Try one of these", metas: Array(model.trending.prefix(12)))
            }
        }
    }
}

// MARK: - Studio

/// What the pills over the results keep.
private enum SearchKind: CaseIterable {
    case all, movies, shows, anime, manga

    var title: String {
        switch self {
        case .all: "All"
        case .movies: "Movies"
        case .shows: "Shows"
        case .anime: "Anime"
        case .manga: "Manga"
        }
    }

    func holds(_ meta: MetaItem) -> Bool {
        let isAnime = AddonStore.isAnimeId(meta.id) || meta.type.lowercased().contains("anime")
        return switch self {
        case .all: true
        case .movies: meta.type == "movie"
        case .shows: meta.type == "series" || meta.type == "tv"
        case .anime: isAnime
        case .manga: false
        }
    }
}

/// One source's answer: its name, how many titles, and the posters. A rail under "All", a grid once a kind is chosen.
private struct StudioSearchGroup: View {
    let group: SearchModel.ResultGroup
    let isGrid: Bool

    private var caption: String {
        let count = "\(group.items.count) \(group.items.count == 1 ? "result" : "results")"
        return group.ref.addon.manifest.id == "com.linvo.cinemeta" ? count : "\(group.ref.addon.manifest.name), \(count)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.headerGap) {
            StudioSectionTitle(group.ref.title, caption: caption)
            if isGrid { grid } else { rail }
        }
    }

    private var rail: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: Spacing.rail) {
                ForEach(group.items) { meta in
                    NavigationLink(value: meta) { PosterCard(meta: meta, width: 118, showTitle: true) }.buttonStyle(.pressScale).metaContextMenu(meta)
                }
            }
            .padding(.horizontal, Spacing.page)
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollClipDisabled()
    }

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 170), spacing: 12, alignment: .top)], spacing: 22) {
            ForEach(group.items) { meta in
                NavigationLink(value: meta) {
                    VStack(alignment: .leading, spacing: 8) {
                        PosterImage(meta: meta).aspectRatio(2.0 / 3.0, contentMode: .fit)
                        StudioCardText(title: meta.name, detail: meta.studioLine)
                    }
                }
                .buttonStyle(.pressScale)
                .metaContextMenu(meta)
            }
        }
        .padding(.horizontal, Spacing.page)
    }
}

/// The best match: its poster on a flat card with a few words.
private struct StudioTopResult: View {
    let meta: MetaItem

    private var facts: String {
        [meta.studioLine, meta.ratingValue.map { String(format: "%.1f rating", $0) }].compactMap { $0 }.joined(separator: ", ")
    }

    var body: some View {
        NavigationLink(value: meta) {
            HStack(alignment: .center, spacing: 14) {
                PosterImage(meta: meta).frame(width: 84, height: 126)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Top result").font(.studio(Studio.metaSize, .medium)).foregroundStyle(Color.inkSubtle)
                    Text(meta.name).font(.studio(20, .semibold)).foregroundStyle(Color.ink).lineLimit(2)
                    Text(facts).font(.studio(Studio.metaSize)).foregroundStyle(Color.inkMuted).lineLimit(1)
                    if let about = meta.description?.nilIfEmpty {
                        Text(about).font(.studio(Studio.metaSize)).foregroundStyle(Color.inkSubtle).lineLimit(2).padding(.top, 2)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .studioGroup()
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle(scale: 0.98))
        .metaContextMenu(meta)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Top result: \(meta.name), \(facts)")
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Top result

/// Wide hero card for the best match.
private struct TopResultCard: View {
    let meta: MetaItem

    private var facts: String {
        [MediaTypes.singular(meta.type), meta.year, meta.ratingValue.map { String(format: "%.1f rating", $0) }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        NavigationLink(value: meta) {
            HStack(alignment: .top, spacing: 14) {
                PosterImage(meta: meta, radius: Radius.md)
                    .frame(width: 96, height: 144)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Top result")
                        .font(.caption.weight(.semibold))
                        .textCase(.uppercase)
                        .tracking(0.6)
                        .foregroundStyle(Color.accent)
                    Text(meta.name)
                        .font(.display(24, weight: .medium))
                        .foregroundStyle(Color.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(facts)
                        .font(.subheadline)
                        .foregroundStyle(Color.inkMuted)
                        .lineLimit(1)
                    if let description = meta.description, !description.isEmpty {
                        Text(description)
                            .font(.footnote)
                            .foregroundStyle(Color.inkSubtle)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.inkSubtle)
                    .frame(maxHeight: .infinity)
                    .accessibilityHidden(true)
            }
            .padding(12)
            .frame(minHeight: 168)
            .background {
                // A whisper of the artwork behind the card, kept dark so text stays readable.
                RemoteImage(url: meta.backgroundURL, maxPoints: 420) { Color.surface }
                    .opacity(0.22)
                    .overlay(LinearGradient(colors: [Color.surface.opacity(0.5), Color.surface], startPoint: .leading, endPoint: .trailing))
                    .accessibilityHidden(true)
            }
            .clipShape(RoundedRectangle(cornerRadius: Radius.xl, style: .continuous))
            .harborCard(radius: Radius.xl, fill: .clear)
            .contentShape(RoundedRectangle(cornerRadius: Radius.xl, style: .continuous))
        }
        .buttonStyle(PressScaleStyle(scale: 0.98))
        .metaContextMenu(meta)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Top result: \(meta.name), \(facts)")
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Skeleton

/// Mirrors the result layout (hero card + rails) so nothing jumps when answers arrive.
private struct SearchSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.section) {
            Skeleton(radius: Studio.on ? 12 : Radius.xl)
                .frame(height: Studio.on ? 150 : 168)
                .padding(.horizontal, Spacing.page)
            RailSkeleton()
            RailSkeleton()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Searching")
    }
}
