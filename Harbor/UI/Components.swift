import SwiftUI

// MARK: - Poster card

/// Poster with title fallback, rating chip, watched/progress state. Width drives everything.
struct PosterCard: View {
    let meta: MetaItem
    var width: CGFloat = 118
    var showTitle: Bool = false

    private var aspect: CGFloat { meta.isLandscapePoster ? 16.0 / 9.0 : (meta.isSquarePoster ? 1 : 2.0 / 3.0) }
    private var imageWidth: CGFloat { meta.isLandscapePoster ? width * 1.7 : width }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            PosterImage(meta: meta)
                .frame(width: imageWidth, height: imageWidth / aspect)
            if showTitle, Studio.on {
                StudioCardText(title: meta.name, detail: meta.studioLine).frame(width: imageWidth)
            } else if showTitle {
                VStack(alignment: .leading, spacing: 1) {
                    Text(meta.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.ink)
                        .lineLimit(1)
                    if let y = meta.year {
                        Text(y).font(.system(size: 12)).foregroundStyle(Color.inkSubtle).lineLimit(1)
                    }
                }
                .frame(width: imageWidth, alignment: .leading)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(meta.name + (meta.year.map { ", \($0)" } ?? ""))
        .accessibilityAddTraits(.isButton)
    }
}

/// The artwork itself, flexible size (fills the frame it is given).
struct PosterImage: View {
    let meta: MetaItem
    var radius: CGFloat = Radius.art
    /// Hide the watchlist bookmark where every poster would carry it (the Watchlist itself).
    var showBookmark: Bool = true
    /// Studio's Home leaves the score off unless someone asks for scores.
    var showRating: Bool = true

    var body: some View {
        let settings = AppSettings.shared
        let entry = LibraryStore.shared.entry(meta.id)
        // With an RPDB key the poster comes with ratings drawn on; the normal poster is the fallback.
        let ratingPoster = RPDB.posterURL(for: meta)
        RemoteImage(url: ratingPoster ?? meta.posterURL, maxPoints: 260, fallback: ratingPoster == nil ? nil : meta.posterURL) {
            ZStack {
                LinearGradient(colors: Studio.on ? [.elevated, .elevated] : [.elevated, .surface], startPoint: .top, endPoint: .bottom)
                Text(meta.name)
                    .font(.display(14, weight: .medium))
                    .foregroundStyle(Color.inkMuted)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .padding(10)
            }
        }
        .filling()
        .clipped()
        .overlay(alignment: .topTrailing) {
            if showRating, settings.showRatingsOnPosters, ratingPoster == nil, let r = meta.ratingValue {
                RatingChip(rating: r).padding(6)
            }
        }
        .overlay(alignment: .topLeading) {
            if showBookmark, entry?.inWatchlist == true {
                Image(systemName: "bookmark.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Studio.on ? .white : Color.onAccent)
                    .padding(Studio.on ? 6 : 5)
                    .background(Studio.on ? Studio.onArt : Color.accent, in: Circle())
                    .padding(6)
            }
        }
        .overlay(alignment: .bottom) {
            if let p = entry?.progress, !p.upNext, p.fraction > 0.02 {
                ProgressBar(fraction: p.fraction).padding(.horizontal, 8).padding(.bottom, 8)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Studio.on ? .clear : Color.hairline, lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

struct RatingChip: View {
    let rating: Double
    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "star.fill").font(.system(size: 8, weight: .bold))
            Text(String(format: "%.1f", rating)).font(.system(size: 10.5, weight: .bold)).monospacedDigit()
        }
        .foregroundStyle(Color.ink)
        .padding(.horizontal, 6).padding(.vertical, 3.5)
        .background(.black.opacity(0.62), in: Capsule())
        .accessibilityLabel("Rated \(String(format: "%.1f", rating))")
    }
}

struct ProgressBar: View {
    let fraction: Double
    var height: CGFloat = 3.5
    var track: Color = .white.opacity(0.28)
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule().fill(Color.accent).frame(width: max(height, geo.size.width * fraction))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

extension MetaItem {
    /// "2026, Show": the grey line under a Studio poster.
    var studioKind: String { MediaTypes.singular(type) }
    var studioLine: String { [year, MediaTypes.singular(type)].compactMap { $0 }.joined(separator: ", ") }
    /// The score to write under a poster: none when scores are off, or already drawn on the poster itself.
    @MainActor var studioScore: String? {
        guard AppSettings.shared.showRatingsOnPosters, RPDB.posterURL(for: self) == nil else { return nil }
        return ratingValue.map { String(format: "%.1f", $0) }
    }
    /// "2024 · ★ 7.4", for a grid that holds one kind of title and so needn't name it.
    @MainActor var studioScoreLine: String {
        let parts = [year, studioScore.map { "★ " + $0 }].compactMap { $0 }
        return parts.isEmpty ? studioKind : parts.joined(separator: " · ")
    }
}

// MARK: - Rails

struct SectionHeader<Destination: Hashable>: View {
    let title: String
    var subtitle: String? = nil
    var destination: Destination?

    var body: some View {
        if Studio.on {
            StudioSectionTitle(title: title, caption: subtitle) {
                if let destination {
                    NavigationLink(value: destination) { StudioSeeAll() }.buttonStyle(StudioDimStyle()).accessibilityLabel("See all \(title)")
                }
            }
        } else { classic }
    }

    private var classic: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.display(21, weight: .medium))
                    .foregroundStyle(Color.ink)
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle).font(.system(size: 13)).foregroundStyle(Color.inkSubtle).lineLimit(1)
                }
            }
            Spacer(minLength: 12)
            if let destination {
                NavigationLink(value: destination) {
                    HStack(spacing: 3) {
                        Text("See all")
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                    }
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.inkMuted)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("See all \(title)")
            }
        }
        .padding(.horizontal, Spacing.page)
        .accessibilityAddTraits(.isHeader)
    }
}

extension SectionHeader where Destination == Never {
    init(title: String, subtitle: String? = nil) {
        self.title = title; self.subtitle = subtitle; self.destination = nil
    }
}

/// Horizontal rail of posters. Tapping navigates with `NavigationLink(value: MetaItem)`.
struct PosterRail<Destination: Hashable>: View {
    let title: String
    let metas: [MetaItem]
    var destination: Destination?
    var cardWidth: CGFloat = 118

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.on ? Studio.headerGap : 10) {
            SectionHeader(title: title, destination: destination)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: Spacing.rail) {
                    ForEach(metas) { meta in
                        NavigationLink(value: meta) { PosterCard(meta: meta, width: cardWidth, showTitle: Studio.on) }
                            .buttonStyle(.pressScale)
                            .metaContextMenu(meta)
                    }
                }
                .padding(.horizontal, Spacing.page)
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .scrollClipDisabled()
        }
    }
}

extension PosterRail where Destination == Never {
    init(title: String, metas: [MetaItem], cardWidth: CGFloat = 118) {
        self.title = title; self.metas = metas; self.destination = nil; self.cardWidth = cardWidth
    }
}

/// "Top 10" rail with big outlined rank numerals behind each poster.
struct RankRail: View {
    let title: String
    let metas: [MetaItem]

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.on ? Studio.headerGap : 10) {
            SectionHeader(title: title)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .bottom, spacing: 4) {
                    ForEach(Array(metas.prefix(10).enumerated()), id: \.element.id) { index, meta in
                        NavigationLink(value: meta) {
                            HStack(alignment: .bottom, spacing: -8) {
                                Text("\(index + 1)")
                                    .font(.rank(92))
                                    .foregroundStyle(
                                        LinearGradient(colors: Studio.on ? [Color.ink.opacity(0.26), Color.ink.opacity(0.26)] : [Color.ink.opacity(0.9), Color.ink.opacity(0.25)],
                                                       startPoint: .top, endPoint: .bottom))
                                    .frame(minWidth: index == 9 ? 84 : 54, alignment: .trailing)
                                    .offset(y: 14)
                                    .accessibilityHidden(true)
                                PosterCard(meta: meta, width: 112)
                            }
                        }
                        .buttonStyle(.pressScale)
                        .metaContextMenu(meta)
                        .accessibilityLabel("Number \(index + 1), \(meta.name)")
                    }
                }
                .padding(.horizontal, Spacing.page)
            }
            .scrollClipDisabled()
        }
    }
}

// MARK: - Context menu shared by every poster

struct MetaContextMenu: ViewModifier {
    let meta: MetaItem
    func body(content: Content) -> some View {
        let library = LibraryStore.shared
        content.contextMenu {
            Button {
                library.toggleWatchlist(meta)
                Haptics.success()
            } label: {
                Label(library.isInWatchlist(meta.id) ? "Remove from Watchlist" : "Add to Watchlist",
                      systemImage: library.isInWatchlist(meta.id) ? "bookmark.slash" : "bookmark")
            }
            if meta.isMovie {
                let watched = library.isWatched(metaId: meta.id, videoId: meta.id)
                Button {
                    library.setWatched(!watched, meta: meta, videoIds: [meta.id])
                } label: {
                    Label(watched ? "Mark as Unwatched" : "Mark as Watched", systemImage: watched ? "eye.slash" : "eye")
                }
            }
            if let imdb = meta.imdb, let url = URL(string: "https://www.imdb.com/title/\(imdb)/") {
                ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
            }
        }
    }
}

extension View {
    func metaContextMenu(_ meta: MetaItem) -> some View { modifier(MetaContextMenu(meta: meta)) }
}

// MARK: - Small pieces

/// Selectable capsule chip used for filters.
struct Chip: View {
    let title: String
    var systemImage: String? = nil
    var isSelected: Bool
    var action: () -> Void

    var body: some View {
        Button {
            Haptics.select()
            action()
        } label: {
            HStack(spacing: 6) {
                if let systemImage { Image(systemName: systemImage).font(.system(size: 13, weight: .semibold)) }
                Text(title).font(.system(size: Studio.on ? 14 : 14.5, weight: Studio.on ? .medium : .semibold))
            }
            .foregroundStyle(isSelected ? Color.canvasBase : Color.ink)
            .padding(.horizontal, Studio.on ? 14 : 15)
            .frame(height: Studio.on ? 34 : 36)
            .background(isSelected ? AnyShapeStyle(Color.ink) : AnyShapeStyle(Color.elevated), in: Capsule())
            .overlay(Capsule().strokeBorder(isSelected || Studio.on ? Color.clear : Color.edgeSoft, lineWidth: 1))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressScale)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Tiny uppercase tag such as "4K" or "HDR".
struct Badge: View {
    let text: String
    var tint: Color = .inkMuted
    var filled: Bool = false
    var body: some View {
        Text(text)
            .font(.system(size: Studio.on ? 11 : 10.5, weight: Studio.on ? .medium : .bold))
            .tracking(Studio.on ? 0 : 0.3)
            .foregroundStyle(filled ? Color.onAccent : tint)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(filled ? AnyShapeStyle(tint) : AnyShapeStyle(tint.opacity(0.14)),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

/// Full-page empty / error state with an optional action.
struct EmptyStateView: View {
    var symbol: String
    var title: String
    var message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        if Studio.on {
            StudioEmpty(symbol: symbol, title: title, message: message, actionTitle: actionTitle, action: action)
        } else { classic }
    }

    private var classic: some View {
        VStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .regular))
                .foregroundStyle(Color.accent)
                .frame(width: 76, height: 76)
                .background(Color.accentSoft, in: Circle())
                .accessibilityHidden(true)
            Text(title)
                .font(.display(22, weight: .medium))
                .foregroundStyle(Color.ink)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.system(size: 15))
                .foregroundStyle(Color.inkMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(PrimaryPillStyle())
                    .padding(.top, 6)
            }
        }
        .padding(.horizontal, 36)
        .frame(maxWidth: 460)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Shimmering placeholder block.
struct Skeleton: View {
    var radius: CGFloat = Radius.art
    @State private var phase: CGFloat = -1
    @ReducedMotion private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Color.surface)
            .overlay {
                if !reduceMotion {
                    GeometryReader { geo in
                        LinearGradient(colors: [.clear, Color.ink.opacity(0.07), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: geo.size.width * 0.6)
                            .offset(x: phase * geo.size.width * 1.4)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                }
            }
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) { phase = 1 }
            }
            .accessibilityHidden(true)
    }
}

struct RailSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Studio.on ? Studio.headerGap : 10) {
            Skeleton(radius: 6).frame(width: 150, height: 20).padding(.horizontal, Spacing.page)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Spacing.rail) {
                    ForEach(0..<5, id: \.self) { _ in
                        VStack(alignment: .leading, spacing: 8) {
                            Skeleton().frame(width: 118, height: 177)
                            if Studio.on {
                                Skeleton(radius: 4).frame(width: 84, height: 11)
                                Skeleton(radius: 4).frame(width: 52, height: 10)
                            }
                        }
                    }
                }
                .padding(.horizontal, Spacing.page)
            }
            .scrollDisabled(true)
        }
    }
}

// MARK: - Paged poster grid ("See all", Discover results)

/// Route for a full catalog grid.
struct CatalogRoute: Hashable {
    var ref: CatalogRef
    var genre: String? = nil
    var title: String? = nil
}

/// Adaptive poster grid with infinite scroll. `loader(skip)` returns the next page (empty = end).
struct MetaGrid<Middle: View>: View {
    let reloadKey: String
    let loader: (Int) async throws -> [MetaItem]
    /// Something across the whole width after the first two rows of posters.
    let middle: Middle?

    init(reloadKey: String, loader: @escaping (Int) async throws -> [MetaItem], @ViewBuilder middle: () -> Middle) {
        self.reloadKey = reloadKey; self.loader = loader; self.middle = middle()
    }

    @State private var items: [MetaItem] = []
    @State private var isLoading = false
    @State private var reachedEnd = false
    @State private var error: String?
    @State private var loadedKey: String?
    @State private var perRow = 3

    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 170), spacing: 12, alignment: .top)]
    private var lead: Int { perRow * 2 }

    var body: some View {
        content
            // As many as the adaptive columns fit, so the first part always ends with a full row.
            .onGeometryChange(for: Int.self) { max(1, Int(($0.size.width - Spacing.page * 2 + 12) / 116)) } action: { perRow = $0 }
            .task(id: reloadKey) { await reload() }
    }

    private var content: some View {
        VStack(spacing: 0) {
            if items.isEmpty && isLoading {
                skeletons(middle == nil ? 12 : lead)
                if let middle { middle; skeletons(lead) }
            } else if items.isEmpty, let error {
                EmptyStateView(symbol: "wifi.exclamationmark", title: "Couldn't load this catalog", message: error,
                               actionTitle: "Try again") { Task { await reload() } }
                    .frame(minHeight: 360)
            } else if items.isEmpty && loadedKey != nil {
                EmptyStateView(symbol: "square.stack", title: "Nothing here", message: "This catalog didn't return any titles for the current filters.")
                    .frame(minHeight: 360)
            } else {
                if let middle {
                    posters(items.prefix(lead))
                    middle
                    if items.count > lead { posters(items.dropFirst(lead)) }
                } else {
                    posters(items[...])
                }
                if isLoading { ProgressView().tint(.inkMuted).padding(.vertical, 20).frame(maxWidth: .infinity) }
            }
            // Still there when the catalog has nothing to show.
            if items.isEmpty, !isLoading, loadedKey != nil, let middle { middle }
        }
        .frame(maxWidth: .infinity)
    }

    private func skeletons(_ count: Int) -> some View {
        LazyVGrid(columns: columns, spacing: Studio.on ? 22 : 16) {
            ForEach(0..<count, id: \.self) { _ in Skeleton().aspectRatio(2.0 / 3.0, contentMode: .fit) }
        }
        .padding(.horizontal, Spacing.page)
    }

    private func posters(_ metas: ArraySlice<MetaItem>) -> some View {
        LazyVGrid(columns: columns, spacing: Studio.on ? 22 : 16) {
            ForEach(metas) { meta in
                NavigationLink(value: meta) { poster(meta) }
                    .buttonStyle(.pressScale)
                    .metaContextMenu(meta)
                    .onAppear { if meta.id == items.last?.id { Task { await loadMore() } } }
            }
        }
        .padding(.horizontal, Spacing.page)
    }

    @ViewBuilder private func poster(_ meta: MetaItem) -> some View {
        if Studio.on {
            VStack(alignment: .leading, spacing: 8) {
                // The score is in the line under it, so nothing covers the picture.
                PosterImage(meta: meta, showRating: false).aspectRatio(2.0 / 3.0, contentMode: .fit)
                StudioCardText(title: meta.name, detail: meta.studioScoreLine, titleLines: 2)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([meta.name, meta.year, meta.studioScore.map { "Rated " + $0 }].compactMap { $0 }.joined(separator: ", "))
            .accessibilityAddTraits(.isButton)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                PosterImage(meta: meta).aspectRatio(2.0 / 3.0, contentMode: .fit)
                Text(meta.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.inkMuted)
                    .lineLimit(1)
            }
        }
    }

    private func reload() async {
        items = []; reachedEnd = false; error = nil; loadedKey = nil
        await loadMore()
        loadedKey = reloadKey
    }

    private func loadMore() async {
        guard !isLoading, !reachedEnd else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await loader(items.count)
            guard !Task.isCancelled else { return }
            let known = Set(items.map(\.id))
            let fresh = page.filter { !known.contains($0.id) }
            if fresh.isEmpty { reachedEnd = true } else { items += fresh }
        } catch is CancellationError {
        } catch {
            if items.isEmpty { self.error = error.localizedDescription } else { reachedEnd = true }
        }
    }
}

/// Full-screen grid for one catalog, with a genre menu when the catalog offers genres.
struct CatalogGridView: View {
    let route: CatalogRoute
    @State private var genre: String?

    init(route: CatalogRoute) {
        self.route = route
        _genre = State(initialValue: route.genre)
    }

    var body: some View {
        let ref = route.ref
        ScrollView {
            MetaGrid(reloadKey: ref.id + (genre ?? "")) { skip in
                try await AddonStore.shared.catalog(ref, genre: genre, skip: skip)
            }
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .harborBackground()
        .navigationTitle(route.title ?? ref.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !ref.catalog.genreOptions.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Genre", selection: $genre) {
                            if !ref.catalog.requiresGenre { Text("All genres").tag(String?.none) }
                            ForEach(ref.catalog.genreOptions, id: \.self) { g in Text(g).tag(String?.some(g)) }
                        }
                    } label: {
                        Label(genre ?? "Genre", systemImage: "line.3.horizontal.decrease")
                    }
                }
            }
        }
    }
}

extension MetaGrid where Middle == EmptyView {
    init(reloadKey: String, loader: @escaping (Int) async throws -> [MetaItem]) {
        self.reloadKey = reloadKey; self.loader = loader; middle = nil
    }
}
