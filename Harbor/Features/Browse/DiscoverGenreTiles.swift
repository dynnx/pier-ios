import SwiftUI

/// "Browse by genre": one row of pictures (two rows of gradient tiles in the classic look) that open Cinemeta's catalog for that genre.
struct DiscoverGenreTiles: View {
    /// The type selected in Discover. Falls back to movies when Cinemeta has no catalog for it.
    let type: String
    @Binding var isExpanded: Bool

    private var ref: CatalogRef? {
        let cinemeta = AddonStore.shared.cinemeta
        let tops = cinemeta.manifest.catalogs.filter { $0.id == "top" && !$0.genreOptions.isEmpty }
        guard let def = tops.first(where: { $0.type == type }) ?? tops.first(where: { $0.type == "movie" }) ?? tops.first
        else { return nil }
        return CatalogRef(addon: cinemeta, catalog: def)
    }

    private let rows = Array(repeating: GridItem(.fixed(64), spacing: 10), count: 2)

    var body: some View {
        if let ref {
            // The header can be tapped over 44 points, more than its words need.
            VStack(alignment: .leading, spacing: Studio.on ? -2 : 6) {
                header(ref)
                if isExpanded {
                    Group {
                        if Studio.on { pictures(ref) } else { gradients(ref) }
                    }
                    .scrollClipDisabled()
                    .transition(.opacity)
                }
            }
        }
    }

    private func pictures(_ ref: CatalogRef) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: Spacing.rail) {
                ForEach(ref.catalog.genreOptions, id: \.self) { genre in
                    link(ref, genre) { StudioGenreTile(genre: genre) }
                        .containerRelativeFrame(.horizontal) { width, _ in Studio.genreWidth(on: width) }
                }
            }
            .padding(.horizontal, Spacing.page)
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
    }

    private func gradients(_ ref: CatalogRef) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHGrid(rows: rows, spacing: 10) {
                ForEach(Array(ref.catalog.genreOptions.enumerated()), id: \.element) { index, genre in
                    link(ref, genre) { GenreTile(genre: genre, index: index) }
                }
            }
            .padding(.horizontal, Spacing.page)
        }
        .frame(height: 138)
    }

    private func link(_ ref: CatalogRef, _ genre: String, @ViewBuilder label: () -> some View) -> some View {
        NavigationLink(value: CatalogRoute(ref: ref, genre: genre, title: "\(genre) \(MediaTypes.plural(ref.catalog.type))"), label: label)
            .buttonStyle(.pressScale)
    }

    private func header(_ ref: CatalogRef) -> some View {
        Button {
            Haptics.select()
            withAnimation(.harbor()) { isExpanded.toggle() }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Browse by genre")
                    .font(Studio.on ? .studio(Studio.sectionSize, .semibold) : .display(21, weight: .medium))
                    .foregroundStyle(Color.ink)
                // Studio's tabs right above already say it, unless these are the movie genres standing in for another type.
                if !Studio.on || ref.catalog.type != type {
                    Text(MediaTypes.plural(ref.catalog.type))
                        .font(Studio.on ? .studio(Studio.metaSize) : .subheadline)
                        .foregroundStyle(Color.inkSubtle)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.down")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.inkMuted)
                    .rotationEffect(.degrees(isExpanded ? 0 : -90))
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Spacing.page)
        .accessibilityLabel("Browse by genre, \(MediaTypes.plural(ref.catalog.type))")
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
        .accessibilityAddTraits(.isHeader)
    }
}

/// Studio's genre tile: a well-known title's artwork, left bright, with the genre's name on a shaded foot.
private struct StudioGenreTile: View {
    let genre: String

    var body: some View {
        Color.surface
            .overlay { if let art { RemoteImage(url: art, maxPoints: 200) { Color.surface } } }
            .overlay {
                LinearGradient(stops: [.init(color: .clear, location: 0.4), .init(color: .black.opacity(0.75), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                Text(genre).font(.studio(Studio.bodySize, .semibold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.8)
                    .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                    .padding(.horizontal, 12).padding(.bottom, 9)
            }
            // The shape of the artwork, so nothing is cut off.
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(genre)
    }

    private var art: URL? { Self.titles[genre.lowercased()].flatMap { URL(string: "https://images.metahub.space/background/medium/\($0)/img") } }

    /// IMDb numbers of the titles whose artwork stands for a genre: one clear subject each, so it still reads this small.
    private static let titles = [
        "action": "tt2911666", "adventure": "tt0107290", "animation": "tt0245429", "biography": "tt15398776", "comedy": "tt1119646",
        "crime": "tt0903747", "documentary": "tt0428803", "drama": "tt0120338", "family": "tt4468740", "fantasy": "tt0241527",
        "history": "tt0172495", "horror": "tt1396484", "mystery": "tt1475582", "romance": "tt3783958", "sci-fi": "tt0816692",
        "science fiction": "tt0816692", "sport": "tt16311594", "thriller": "tt0468569", "war": "tt0078788", "western": "tt4236770",
        "music": "tt1727824", "musical": "tt1485796", "reality-tv": "tt0239195", "talk-show": "tt3697842", "game-show": "tt0159881", "news": "tt0123338",
    ]
}

/// One genre tile: a muted two-stop gradient in the genre's hue with a large ghosted symbol.
private struct GenreTile: View {
    let genre: String
    let index: Int

    var body: some View {
        let hue = GenreStyle.hue(for: genre, index: index)
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [.oklch(0.46, 0.10, hue), .oklch(0.27, 0.06, hue + 28)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: GenreStyle.symbol(for: genre))
                .font(.system(size: 38, weight: .semibold))
                .foregroundStyle(Color.ink.opacity(0.16))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .offset(x: 6, y: -4)
                .accessibilityHidden(true)
            Text(genre)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
        }
        .frame(width: 148, height: 64)
        .clipShape(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous).strokeBorder(Color.ink.opacity(0.08), lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(genre)
    }
}

private enum GenreStyle {
    private static let table: [String: (hue: Double, symbol: String)] = [
        "action": (30, "flame.fill"), "adventure": (145, "map.fill"), "animation": (320, "paintpalette.fill"),
        "biography": (70, "person.text.rectangle.fill"), "comedy": (95, "theatermasks.fill"),
        "crime": (275, "magnifyingglass"), "documentary": (200, "camera.fill"), "drama": (350, "theatermask.and.paintbrush.fill"),
        "family": (165, "figure.2.and.child.holdinghands"), "fantasy": (300, "wand.and.stars"),
        "history": (55, "building.columns.fill"), "horror": (15, "moon.fill"), "mystery": (255, "questionmark.circle.fill"),
        "romance": (5, "heart.fill"), "sci-fi": (230, "sparkles"), "science fiction": (230, "sparkles"),
        "sport": (125, "figure.run"), "thriller": (285, "bolt.fill"), "war": (110, "shield.fill"),
        "western": (45, "sun.max.fill"), "music": (185, "music.note"), "musical": (185, "music.note"),
        "reality-tv": (340, "video.fill"), "talk-show": (215, "bubble.left.and.bubble.right.fill"),
        "game-show": (80, "trophy.fill"), "news": (240, "newspaper.fill"), "short": (175, "timer"),
    ]

    static func hue(for genre: String, index: Int) -> Double {
        table[genre.lowercased()]?.hue ?? Double((index * 47) % 360)
    }
    static func symbol(for genre: String) -> String {
        table[genre.lowercased()]?.symbol ?? "film.fill"
    }
}
