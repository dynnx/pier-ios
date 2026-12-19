import SwiftUI
import UIKit

// Home's rows in the Studio look: each kind of row has its own shape. Wide pictures with the title's logo for what is being
// watched and for Streaming, one big picture before the posters of the popular rows, quiet numbers for a Top 10, small
// posters beside the day for what is coming. A plain row of posters has names; posters on a picture, beside
// a number or after a big picture go without. Scores stay off unless someone asks for them.

// MARK: - Words

enum HomeWords {
    /// "Season 2, Episode 4", or "Episode 12" for an anime, which counts on its own.
    static func episode(season: Int?, number: Int?, anime: Bool) -> String? {
        guard let number else { return nil }
        guard let season, !anime else { return "Episode \(number)" }
        return season == 0 ? "Special \(number)" : "Season \(season), Episode \(number)"
    }

    /// The same from a video's id, "tt0944947:2:4".
    static func episode(videoId: String, meta: MetaItem) -> String? {
        let parts = videoId.split(separator: ":")
        guard parts.count >= 3, let number = Int(parts[parts.count - 1]) else { return nil }
        return episode(season: meta.id.hasPrefix("tt") || meta.id.hasPrefix("tmdb:") ? Int(parts[parts.count - 2]) : nil, number: number, anime: meta.isAnimeRecord)
    }

    /// "Today", "Tomorrow", "Yesterday", "Sunday" within six days, else "December 28".
    static func day(_ date: Date) -> String {
        let cal = Calendar.current
        let away = cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: date)).day ?? 0
        switch away {
        case 0: return "Today"
        case 1: return "Tomorrow"
        case -1: return "Yesterday"
        case -6...6: return date.formatted(.dateTime.weekday(.wide))
        default: return date.formatted(.dateTime.month(.wide).day())
        }
    }

    /// "48 min left", "1 hr 5 min left", "Almost done"
    static func left(_ p: WatchProgress) -> String? {
        guard !p.upNext, p.duration > 0 else { return nil }
        let minutes = Int((p.remaining / 60).rounded())
        if minutes < 1 { return "Almost done" }
        if minutes < 60 { return "\(minutes) min left" }
        return minutes % 60 == 0 ? "\(minutes / 60) hr left" : "\(minutes / 60) hr \(minutes % 60) min left"
    }

    static func line(_ parts: String?...) -> String? { parts.compactMap { $0?.nilIfEmpty }.joined(separator: " · ").nilIfEmpty }
}

extension MetaItem {
    /// Known by its number on an anime site rather than by IMDb's.
    var isAnimeRecord: Bool { ["kitsu:", "mal:", "anilist:", "anidb:"].contains { id.hasPrefix($0) } }
    /// Artwork for a wide card: a real backdrop, never the poster pretending to be one.
    var widePictureURL: URL? { background != nil && background == poster ? nil : heroBackgroundURL }
}

extension Studio {
    /// Scores on Home's posters.
    @MainActor static var cardLabels: Bool { !on || AppSettings.shared.studioCardLabels }
    static let homeGap = Spacing.rail
    static let homeRadius: CGFloat = 10
}

// MARK: - Title logos

/// Finds a title's logo once: the one it came with, then TMDB's. Made ready for a dark picture: the empty edges cut off, so
/// logos line up and don't end up tiny, and black letters turned white.
@MainActor
enum HomeLogos {
    private static var ready: [String: UIImage] = [:]
    private static var missing: [String: Date] = [:]
    private static let maxPixel = 600

    static func cached(_ meta: MetaItem) -> UIImage? { ready[meta.id] }

    static func image(for meta: MetaItem) async -> UIImage? {
        if let hit = ready[meta.id] { return hit }
        if let since = missing[meta.id], Date().timeIntervalSince(since) < 600 { return nil }
        if let url = meta.heroLogoURL, let logo = await load(url) { return keep(logo, meta) }
        if let url = await tmdbLogo(meta), let logo = await load(url) { return keep(logo, meta) }
        if !Task.isCancelled { missing[meta.id] = Date() }
        return nil
    }

    private static func keep(_ logo: UIImage, _ meta: MetaItem) -> UIImage {
        if ready.count > 150 { ready.removeAll() }
        ready[meta.id] = logo
        return logo
    }

    private static func load(_ url: URL) async -> UIImage? {
        guard let image = await ImagePipeline.shared.image(url, maxPixel: maxPixel) else { return nil }
        return await Task.detached(priority: .userInitiated) { prepared(image) }.value
    }

    private struct Images: Decodable {
        struct Logo: Decodable { var file_path: String? }
        var logos: [Logo]?
    }

    private static func tmdbLogo(_ meta: MetaItem) async -> URL? {
        guard meta.id.hasPrefix("tmdb:"), TMDB.isEnabled, let id = meta.id.split(separator: ":").last.flatMap({ Int($0) }) else { return nil }
        let key = TMDB.key
        var parts = URLComponents(string: "https://api.themoviedb.org/3/\(meta.type == "movie" ? "movie" : "tv")/\(id)/images")!
        parts.queryItems = [URLQueryItem(name: "include_image_language", value: "en")]
        var headers = ["Accept": "application/json"]
        if key.count > 40 { headers["Authorization"] = "Bearer \(key)" } else { parts.queryItems?.append(URLQueryItem(name: "api_key", value: key)) }
        guard let url = parts.url, let data = try? await HTTP.data(url, headers: headers, timeout: 15),
              let found = try? JSONDecoder().decode(Images.self, from: data) else { return nil }
        // A drawing made of lines (SVG) can't be shown here.
        let path = found.logos?.compactMap(\.file_path).first { !$0.lowercased().hasSuffix(".svg") }
        return TMDB.image(path, "w500").flatMap(URL.init(string:))
    }

    nonisolated private static func prepared(_ image: UIImage) -> UIImage {
        guard let picture = image.cgImage else { return image }
        let width = picture.width, height = picture.height
        guard width > 8, height > 8, width * height < 4_000_000,
              let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        canvas.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let bytes = canvas.data?.assumingMemoryBound(to: UInt8.self) else { return image }
        var left = width, right = -1, top = height, bottom = -1, solid = 0, bright = 0
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4, alpha = bytes[i + 3]
                guard alpha > 24 else { continue }
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
                guard alpha > 140 else { continue }
                solid += 1
                if max(bytes[i], bytes[i + 1], bytes[i + 2]) > 90 { bright += 1 }
            }
        }
        guard right - left > 8, bottom - top > 8 else { return image }
        let box = CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
        // Letters only: a solid dark plate would become a white one.
        if bright * 25 < solid, solid < Int(box.width * box.height) * 7 / 10 {
            canvas.setBlendMode(.sourceIn)
            canvas.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        guard let out = canvas.makeImage()?.cropping(to: box) else { return image }
        return UIImage(cgImage: out)
    }
}

/// A title's logo on its picture, or its name where it has none. Stays empty while it looks.
private struct HomeTitleMark: View {
    let meta: MetaItem
    let box: CGSize
    @State private var logo: UIImage?
    @State private var settled = false

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let logo = logo ?? HomeLogos.cached(meta) {
                Image(uiImage: logo).resizable().scaledToFit()
                    .frame(maxWidth: box.width, maxHeight: box.height, alignment: .bottomLeading)
                    .transition(.opacity)
            } else if settled {
                Text(meta.name).font(.studio(17, .semibold)).foregroundStyle(.white)
                    .multilineTextAlignment(.leading).lineLimit(2).minimumScaleFactor(0.85)
                    .frame(width: box.width * 1.5, alignment: .leading)
                    .transition(.opacity)
            }
        }
        .accessibilityHidden(true)
        .task(id: meta.id) {
            guard HomeLogos.cached(meta) == nil else { return }
            logo = nil; settled = false
            let found = await HomeLogos.image(for: meta)
            guard !Task.isCancelled else { return }
            withAnimation(.studioBase) { logo = found; settled = true }
        }
    }
}

// MARK: - Cards

/// A wide picture with the title's logo in its corner, a line along the bottom edge for how far it was watched, and at most
/// one quiet line under it. Given a `title`, the picture stays bare and the name goes under it.
struct HomeArtCard: View {
    let meta: MetaItem
    var picture: URL? = nil
    var fraction: Double? = nil
    var line: String? = nil
    var size = CGSize(width: 270, height: 152)
    var marked = true
    var title: String? = nil

    var body: some View {
        let image = picture ?? meta.widePictureURL
        let marked = marked && title == nil
        VStack(alignment: .leading, spacing: 8) {
            Color.surface
                .overlay {
                    RemoteImage(url: image ?? meta.posterURL, maxPoints: 420) {
                        image == nil ? AnyView(blank) : AnyView(RemoteImage(url: meta.posterURL, maxPoints: 420) { blank })
                    }
                }
                .overlay {
                    if marked {
                        LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: .black.opacity(0.78), location: 1)], startPoint: .top, endPoint: .bottom)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if marked {
                        HomeTitleMark(meta: meta, box: CGSize(width: size.width * 0.54, height: size.height * 0.44))
                            .padding(.leading, 14).padding(.bottom, 14)
                    }
                }
                .overlay(alignment: .bottom) {
                    if let fraction, fraction > 0 { bar(fraction) }
                }
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: Studio.homeRadius, style: .continuous))
            if let title {
                StudioCardText(title: title, detail: line).frame(width: size.width)
            } else if let line {
                Text(line).font(.studio(Studio.metaSize)).monospacedDigit().foregroundStyle(Color.inkMuted).lineLimit(1)
                    .frame(width: size.width, alignment: .leading)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private var blank: some View {
        if let title { HomeBlankCover(name: title, waits: (picture ?? meta.widePictureURL ?? meta.posterURL) != nil) } else { Color.elevated }
    }

    private func bar(_ fraction: Double) -> some View {
        Rectangle().fill(.white.opacity(0.28)).frame(height: 4)
            .overlay(alignment: .leading) {
                GeometryReader { geo in Rectangle().fill(.white).frame(width: max(4, geo.size.width * min(fraction, 1))) }
            }
    }
}

/// The cover of something without a picture, such as a video file: its first letter, large, on a colour of its own.
private struct HomeBlankCover: View {
    let name: String
    /// A picture may still come, so the plain grey stays a moment first.
    let waits: Bool
    @State private var isShown = false

    var body: some View {
        // Always the same colour for the same name.
        let hue = Double(name.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % 360) / 360
        ZStack {
            Color.elevated
            if isShown || !waits {
                LinearGradient(colors: [Color(hue: hue, saturation: 0.42, brightness: 0.40), Color(hue: hue, saturation: 0.50, brightness: 0.17)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .overlay(alignment: .bottomTrailing) {
                        Text(name.first { $0.isLetter || $0.isNumber }.map { String($0).uppercased() } ?? "")
                            .font(.system(size: 190, weight: .bold)).foregroundStyle(.white.opacity(0.13))
                            .fixedSize().offset(x: -12, y: 48)
                    }
                    .transition(.opacity)
            }
        }
        .clipped()
        .accessibilityHidden(true)
        .task {
            guard waits else { return }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            withAnimation(.studioBase) { isShown = true }
        }
    }
}

/// A poster, with its name under it in a plain row.
struct HomePoster: View {
    let meta: MetaItem
    var isNamed = false
    /// The usual poster of a row when nobody says.
    var fixedSize: CGSize? = nil
    @Environment(\.posterWidth) private var posterWidth

    private var size: CGSize { fixedSize ?? CGSize(width: posterWidth, height: posterWidth * 1.5) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PosterImage(meta: meta, radius: Studio.homeRadius, showRating: Studio.cardLabels)
                .frame(width: width, height: size.height)
            if isNamed { StudioCardText(title: meta.name).frame(width: width) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([meta.name, meta.year].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
    }

    /// Some addons have wide or square covers.
    private var width: CGFloat { meta.isLandscapePoster ? size.height * 16 / 9 : (meta.isSquarePoster ? size.height : size.width) }
}

/// A title on Home: a press opens it, a long press has the usual menu.
private struct HomeLink<Label: View>: View {
    let meta: MetaItem
    @ViewBuilder var label: () -> Label
    var body: some View {
        NavigationLink(value: meta) { label() }.buttonStyle(.pressScale).metaContextMenu(meta)
    }
}

/// What every row shares: side by side, stopping at a card, running off both edges of the screen.
struct HomeStrip<Content: View>: View {
    var gap: CGFloat = Studio.homeGap
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: gap, content: content)
                .padding(.horizontal, Spacing.page)
                .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollClipDisabled()
    }
}

// MARK: - Rows

/// A catalog row in the shape that goes with it.
struct HomeMixedRail: View {
    let row: HomeRow

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.headerGap) {
            header
            switch row.style {
            case .rank: HomeRankStrip(metas: row.metas)
            case .led:
                // A title without a wide picture stays a poster.
                if row.metas.first?.widePictureURL == nil { HomePosterStrip(metas: row.metas) } else { led }
            case .episodes: episodes
            case .days: days
            case .posters: HomePosterStrip(metas: row.metas)
            case .wide: wide
            }
        }
    }

    /// Every title on a wide picture. One without stays a poster's crop.
    private var wide: some View {
        HomeStrip {
            ForEach(Array(row.metas.enumerated()), id: \.element.id) { index, meta in
                HomeLink(meta: meta) {
                    HomeArtCard(meta: meta, picture: meta.widePictureURL)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(meta.name)
                        .accessibilityAddTraits(.isButton)
                }
                .studioRise(index)
            }
        }
    }

    @ViewBuilder private var header: some View {
        if row.style == .rank {
            StudioSectionTitle(row.title)
        } else if let grid = row.tmdbRoute {
            SectionHeader(title: row.title, destination: grid)
        } else if let grid = row.animeRoute {
            SectionHeader(title: row.title, destination: grid)
        } else if let route = row.route {
            SectionHeader(title: row.title, destination: route)
        } else {
            StudioSectionTitle(row.title)
        }
    }

    /// One big picture, then posters of the same height.
    private var led: some View {
        HomeStrip {
            ForEach(Array(row.metas.enumerated()), id: \.element.id) { index, meta in
                HomeLink(meta: meta) {
                    if index == 0 {
                        HomeArtCard(meta: meta, size: CGSize(width: 290, height: 163))
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(meta.name)
                            .accessibilityAddTraits(.isButton)
                    } else {
                        HomePoster(meta: meta, fixedSize: CGSize(width: 109, height: 163))
                    }
                }
                .studioRise(index)
            }
        }
    }

    /// The newest episode of each show, on a wide picture.
    private var episodes: some View {
        HomeStrip {
            ForEach(Array(row.metas.enumerated()), id: \.element.id) { index, meta in
                let note = HomeAnime.shared.fresh[meta.id]
                HomeLink(meta: meta) {
                    HomeEpisodeCard(meta: meta, title: meta.name,
                                    line: HomeWords.line(HomeWords.episode(season: nil, number: note?.episode, anime: true), note.map { HomeWords.day($0.date) }))
                }
                .studioRise(index)
            }
        }
    }

    private var days: some View {
        HomeStrip(gap: 18) {
            ForEach(Array(row.metas.enumerated()), id: \.element.id) { index, meta in
                let note = HomeAnime.shared.soon[meta.id]
                HomeLink(meta: meta) {
                    HomeDayCard(meta: meta, day: note?.day ?? "Soon", line: note?.time)
                }
                .studioRise(index)
            }
        }
    }
}

struct HomePosterStrip: View {
    let metas: [MetaItem]
    var isNamed = true
    var body: some View {
        HomeStrip {
            ForEach(Array(metas.enumerated()), id: \.element.id) { index, meta in
                HomeLink(meta: meta) { HomePoster(meta: meta, isNamed: isNamed) }.studioRise(index)
            }
        }
    }
}

/// Large quiet numbers that the posters stand in front of.
struct HomeRankStrip: View {
    let metas: [MetaItem]

    var body: some View {
        HomeStrip {
            ForEach(Array(metas.prefix(10).enumerated()), id: \.element.id) { index, meta in
                HomeLink(meta: meta) {
                    HomePoster(meta: meta, fixedSize: CGSize(width: 134, height: 201))
                        .padding(.leading, index == 9 ? 96 : 58)
                        .background(alignment: .topLeading) {
                            Text("\(index + 1)")
                                .font(.system(size: 118, weight: .bold)).tracking(-9)
                                .foregroundStyle(Color.ink.mix(with: .canvas, by: 0.74))
                                .fixedSize()
                                .frame(height: 201, alignment: .bottomLeading)
                                .offset(x: -4, y: 20)
                                .accessibilityHidden(true)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Number \(index + 1), \(meta.name)")
                        .accessibilityAddTraits(.isButton)
                }
                .studioRise(index)
            }
        }
    }
}

/// A wide picture with the show and its episode under it.
struct HomeEpisodeCard: View {
    let meta: MetaItem
    var picture: URL? = nil
    let title: String
    let line: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HomeArtCard(meta: meta, picture: picture, size: CGSize(width: 236, height: 133), marked: false)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.studio(Studio.labelSize, .semibold)).foregroundStyle(Color.ink).lineLimit(1)
                if let line { Text(line).font(.studio(Studio.metaSize)).foregroundStyle(Color.inkMuted).lineLimit(1) }
            }
            .frame(width: 236, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, line].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
    }
}

/// A small poster beside the day it comes out.
struct HomeDayCard: View {
    let meta: MetaItem
    let day: String
    let line: String?

    var body: some View {
        HStack(spacing: 14) {
            PosterImage(meta: meta, radius: 8, showBookmark: false, showRating: false).frame(width: 78, height: 117)
            VStack(alignment: .leading, spacing: 4) {
                Text(day).font(.studio(Studio.bodySize, .semibold)).foregroundStyle(Color.ink).lineLimit(1)
                Text(meta.name).font(.studio(Studio.labelSize)).foregroundStyle(Color.ink).lineLimit(2)
                if let line { Text(line).font(.studio(Studio.metaSize)).foregroundStyle(Color.inkMuted).lineLimit(2) }
            }
            .multilineTextAlignment(.leading)
            .frame(width: 144, alignment: .leading)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([day, meta.name, line].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Streaming

/// Every streaming service in one row, with the services as words beside the heading.
struct HomeStreamingRow: View {
    let services: [HomeRow]
    let request: (String) -> Void
    @AppStorage("homeStreamingTab") private var last = ""
    @Namespace private var space

    static func isService(_ row: HomeRow) -> Bool { row.id.hasPrefix("svc-") }
    /// The same service on Home, Movies and Shows.
    private static func key(_ row: HomeRow) -> String { row.id.split(separator: "-").dropFirst().first.map(String.init) ?? row.id }
    private static func name(_ row: HomeRow) -> String { row.title.hasPrefix("Popular on ") ? String(row.title.dropFirst(11)) : row.title }

    var body: some View {
        if let chosen = services.first(where: { Self.key($0) == last }) ?? services.first {
            VStack(alignment: .leading, spacing: 10) {
                header(chosen)
                cards(chosen)
            }
            .task(id: chosen.id + (chosen.isLoaded ? "+" : "")) { if !chosen.isLoaded { request(chosen.id) } }
        }
    }

    private func header(_ chosen: HomeRow) -> some View {
        HStack(spacing: 10) {
            Text("Streaming").font(.studio(Studio.sectionSize, .semibold)).foregroundStyle(Color.ink).fixedSize()
                .accessibilityAddTraits(.isHeader)
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .firstTextBaseline, spacing: 20) {
                        ForEach(services) { service in
                            let isOn = service.id == chosen.id
                            Button {
                                guard !isOn else { return }
                                Haptics.select()
                                withAnimation(.studioBase) { last = Self.key(service); reader.scrollTo(service.id, anchor: .center) }
                            } label: {
                                Text(Self.name(service)).font(.studio(Studio.bodySize, isOn ? .semibold : .medium)).lineLimit(1)
                                    .foregroundStyle(isOn ? Color.ink : Color.inkMuted)
                                    .padding(.vertical, 6)
                                    .overlay(alignment: .bottom) {
                                        if isOn { Capsule().fill(Color.ink).frame(height: 2).matchedGeometryEffect(id: "line", in: space) }
                                    }
                                    .frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(StudioDimStyle())
                            .accessibilityAddTraits(isOn ? .isSelected : [])
                            .id(service.id)
                        }
                    }
                    .padding(.leading, 8).padding(.trailing, Spacing.page)
                }
                .task {
                    try? await Task.sleep(for: .milliseconds(50))
                    if chosen.id != services.first?.id { reader.scrollTo(chosen.id, anchor: .center) }
                }
            }
            // Names slide away under a soft edge instead of being cut beside the heading.
            .mask { HStack(spacing: 0) { LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 8); Color.black } }
        }
        .padding(.leading, Spacing.page)
        .padding(.vertical, -6)
    }

    @ViewBuilder private func cards(_ service: HomeRow) -> some View {
        if !service.isLoaded {
            HomeWideSkeleton()
        } else if service.style == .rank {
            HomeRankStrip(metas: service.metas).id(service.id)
        } else {
            HomeStrip {
                ForEach(Array(service.metas.enumerated()), id: \.element.id) { index, meta in
                    HomeLink(meta: meta) {
                        HomeArtCard(meta: meta)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(meta.name)
                            .accessibilityAddTraits(.isButton)
                    }
                    .studioRise(index)
                }
                if let grid = service.tmdbRoute {
                    NavigationLink(value: grid) {
                        Text("See all").font(.studio(Studio.bodySize, .medium)).foregroundStyle(Color.ink)
                            .frame(width: 118, height: 152)
                            .background(Color.surface, in: RoundedRectangle(cornerRadius: Studio.homeRadius, style: .continuous))
                    }
                    .buttonStyle(.pressScale)
                    .accessibilityLabel("See all on \(Self.name(service))")
                }
            }
            // Each service starts at its first title.
            .id(service.id)
        }
    }
}

struct HomeWideSkeleton: View {
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Studio.homeGap) {
                ForEach(0..<3, id: \.self) { _ in Skeleton(radius: Studio.homeRadius).frame(width: 270, height: 152) }
            }
            .padding(.horizontal, Spacing.page)
        }
        .scrollDisabled(true)
    }
}

/// A row that is still on its way, in the size it will have.
struct HomeRowSkeleton: View {
    let style: HomeRow.Style
    @Environment(\.posterWidth) private var posterWidth

    var body: some View {
        let card: CGSize = switch style {
        case .posters: CGSize(width: posterWidth, height: posterWidth * 1.5)
        case .led: CGSize(width: 109, height: 163)
        case .rank: CGSize(width: 134, height: 201)
        case .episodes: CGSize(width: 236, height: 133)
        case .days: CGSize(width: 78, height: 117)
        case .wide: CGSize(width: 270, height: 152)
        }
        VStack(alignment: .leading, spacing: Studio.headerGap) {
            Skeleton(radius: 5).frame(width: 150, height: 20).padding(.horizontal, Spacing.page)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Studio.homeGap) {
                    ForEach(0..<5, id: \.self) { i in
                        Skeleton(radius: Studio.homeRadius).frame(width: style == .led && i == 0 ? 290 : card.width, height: card.height)
                    }
                }
                .padding(.horizontal, Spacing.page)
            }
            .scrollDisabled(true)
            if style == .episodes || style == .posters { Color.clear.frame(height: style == .episodes ? 28 : 14) }
        }
    }
}

// MARK: - Christmas

/// The Christmas films over one wide picture that fades into the page.
struct HomeChristmasRow: View {
    private let sceneHeight: CGFloat = 300
    @Environment(\.homeRowName) private var rowName
    @State private var width: CGFloat = 0
    private static let scene = URL(string: "https://images.metahub.space/background/medium/tt0338348/img")

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(rowName ?? HomeRailsStore.shared.title(.christmas)).font(.studio(30, .semibold)).foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                Text(countdown).font(.studio(Studio.labelSize)).foregroundStyle(.white.opacity(0.8))
            }
            .shadow(color: .black.opacity(0.55), radius: 8, y: 1)
            .padding(.horizontal, Spacing.page)
            HomePosterStrip(metas: ChristmasMovies.metas, isNamed: false)
        }
        .padding(.top, 150)
        .padding(.bottom, 8)
        .background {
            // The boy stands beside the heading, with the train over him. The picture must not decide the row's size.
            Color.clear
                .overlay(alignment: .topLeading) {
                    RemoteImage(url: Self.scene, maxPoints: 900) { Color.clear }
                        .frame(width: max(sceneHeight * 16 / 9, width), height: max(sceneHeight, width * 9 / 16))
                        .overlay {
                            LinearGradient(stops: [.init(color: .canvas, location: 0), .init(color: .canvas.opacity(0), location: 0.25),
                                                   .init(color: .black.opacity(0.1), location: 0.5), .init(color: .canvas, location: 1)],
                                           startPoint: .top, endPoint: .bottom)
                        }
                }
                .clipped()
                .overlay { LinearGradient(colors: [.canvas.opacity(0.45), .canvas.opacity(0)], startPoint: .leading, endPoint: UnitPoint(x: 0.5, y: 0.5)) }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .bleedsSideways()
                .accessibilityHidden(true)
        }
    }

    /// The old banner's count, without its decorations.
    private var countdown: String {
        let words = ChristmasBanner.words(FestiveStore.shared.today).0
        return String(words.drop { !$0.isLetter && !$0.isNumber })
    }
}

// MARK: - Anime

/// The three anime rows of Studio's Home. AniList turns people away after a few requests a minute, so one request brings all
/// three with their pictures and days, and it is kept for an hour.
@MainActor
@Observable
final class HomeAnime {
    static let shared = HomeAnime()
    static let rows = ["anime-new", "anime-popular", "anime-upcoming"]

    struct Fresh: Codable { var episode: Int; var date: Date }
    struct Soon: Codable {
        /// "Tomorrow", or the month when that is all that is known.
        var date: Date
        var precision: Precision
        enum Precision: String, Codable { case month, day, time }
        @MainActor var day: String { precision == .month ? date.formatted(.dateTime.month(.wide).year()) : HomeWords.day(date) }
        @MainActor var time: String? { precision == .time ? date.formatted(date: .omitted, time: .shortened) : nil }
    }
    private struct Board: Codable {
        var new: [MetaItem] = [], popular: [MetaItem] = [], upcoming: [MetaItem] = []
        var fresh: [String: Fresh] = [:]
        var soon: [String: Soon] = [:]
    }

    private(set) var fresh: [String: Fresh] = [:]
    private(set) var soon: [String: Soon] = [:]
    @ObservationIgnored private var task: Task<Board, Never>?

    func metas(_ row: String) async -> [MetaItem] {
        let board = await board()
        fresh = board.fresh; soon = board.soon
        switch row {
        case "anime-new": return board.new
        case "anime-popular": return board.popular
        default: return board.upcoming
        }
    }

    private func board() async -> Board {
        if let hit = AnimeDiskCache.load(Board.self, "home-board", maxAge: 3600) { return hit }
        if let task { return await task.value }
        let task = Task { () -> Board in
            if let board = try? await Self.load(), !board.popular.isEmpty { AnimeDiskCache.save(board, "home-board"); return board }
            // Yesterday's rows are better than none, but a day that has passed is not "upcoming".
            var old = AnimeDiskCache.load(Board.self, "home-board", maxAge: 3 * 86_400) ?? Board()
            old.upcoming.removeAll { (old.soon[$0.id]?.date ?? .distantPast) < Date() && old.soon[$0.id]?.precision != .month }
            return old
        }
        self.task = task
        defer { self.task = nil }
        return await task.value
    }

    // MARK: The request

    private struct Response: Decodable {
        struct Payload: Decodable { var a: Schedule; var b: Schedule; var popular: List; var soon: List }
        struct Schedule: Decodable { var airingSchedules: [Airing?]? }
        struct List: Decodable { var media: [Media?]? }
        var data: Payload
    }
    private struct Airing: Decodable { var episode: Int; var airingAt: Int; var media: Media? }
    private struct Media: Decodable {
        struct Title: Decodable { var romaji: String?; var english: String? }
        struct Cover: Decodable { var extraLarge: String?; var large: String? }
        struct Day: Decodable { var year: Int?; var month: Int?; var day: Int? }
        struct Next: Decodable { var episode: Int; var airingAt: Int }
        var id: Int
        var title: Title
        var coverImage: Cover?
        var bannerImage: String?
        var format: String?
        var averageScore: Int?
        var seasonYear: Int?
        var genres: [String]?
        var popularity: Int?
        var isAdult: Bool?
        var status: String?
        var startDate: Day?
        var nextAiringEpisode: Next?
        var name: String { title.english?.nilIfEmpty ?? title.romaji ?? "" }
    }

    private static func load() async throws -> Board {
        let fields = "id title { romaji english } coverImage { extraLarge large } bannerImage format averageScore seasonYear genres popularity isAdult status"
        let aired = "airingSchedules(airingAt_greater: $from, airingAt_lesser: $to, sort: TIME_DESC) { episode airingAt media { \(fields) } }"
        let query = """
        query ($from: Int, $to: Int) {
          a: Page(page: 1, perPage: 50) { \(aired) }
          b: Page(page: 2, perPage: 50) { \(aired) }
          popular: Page(perPage: 30) { media(type: ANIME, sort: TRENDING_DESC, isAdult: false) { \(fields) } }
          soon: Page(perPage: 50) { media(type: ANIME, sort: POPULARITY_DESC, isAdult: false, status: NOT_YET_RELEASED) { \(fields) startDate { year month day } nextAiringEpisode { episode airingAt } } }
        }
        """
        let now = Date()
        let body: [String: Any] = ["query": query, "variables": ["from": Int(now.timeIntervalSince1970) - 5 * 86_400, "to": Int(now.timeIntervalSince1970)]]
        let data = try await HTTP.postJSON(Response.self, URL(string: "https://graphql.anilist.co")!, body: body).data

        // The newest episode of each show people follow; the rest are shorts and shows for small children.
        var seen = Set<Int>()
        var airings: [Airing] = []
        for case let airing? in (data.a.airingSchedules ?? []) + (data.b.airingSchedules ?? []) where airings.count < 24 {
            guard let m = airing.media, m.isAdult != true, (m.popularity ?? 0) >= 8000, seen.insert(m.id).inserted else { continue }
            airings.append(airing)
        }
        var popular: [Media] = []
        for case let m? in data.popular.media ?? [] where m.status != "NOT_YET_RELEASED" { popular.append(m) }
        var soon: [(media: Media, when: Soon)] = []
        for case let m? in data.soon.media ?? [] {
            if let day = when(m), day.precision == .month || day.date > now { soon.append((m, day)) }
        }
        soon.sort { $0.when.date < $1.when.date }
        soon = Array(soon.prefix(20))

        var wanted = Set<Int>(popular.map(\.id))
        wanted.formUnion(airings.compactMap { $0.media?.id })
        wanted.formUnion(soon.map { $0.media.id })
        let ids = Array(wanted)
        let kitsu = await AnimeKitsuMap.shared.kitsuIDs("anilist", ids)
        var board = Board()
        for a in airings {
            guard let m = a.media, let item = meta(m, kitsu), board.fresh[item.id] == nil else { continue }
            board.new.append(item)
            board.fresh[item.id] = Fresh(episode: a.episode, date: Date(timeIntervalSince1970: TimeInterval(a.airingAt)))
        }
        board.popular = popular.compactMap { meta($0, kitsu) }
        for (m, when) in soon {
            guard let item = meta(m, kitsu), board.soon[item.id] == nil else { continue }
            board.upcoming.append(item)
            board.soon[item.id] = when
        }
        return board
    }

    /// When it starts: to the minute, the day or the month. Nothing for "some time in 2027".
    private static func when(_ m: Media) -> Soon? {
        if let next = m.nextAiringEpisode { return Soon(date: Date(timeIntervalSince1970: TimeInterval(next.airingAt)), precision: .time) }
        guard let year = m.startDate?.year, let month = m.startDate?.month else { return nil }
        let cal = Calendar(identifier: .gregorian), day = m.startDate?.day
        guard let date = cal.date(from: DateComponents(year: year, month: month, day: day ?? 1)),
              day != nil || cal.date(byAdding: .month, value: 1, to: date) ?? date > Date() else { return nil }
        return Soon(date: date, precision: day == nil ? .month : .day)
    }

    private static func meta(_ m: Media, _ kitsu: [Int: Int]) -> MetaItem? {
        guard !m.name.isEmpty, let poster = m.coverImage?.extraLarge ?? m.coverImage?.large else { return nil }
        return MetaItem(id: kitsu[m.id].map { "kitsu:\($0)" } ?? "anilist:\(m.id)", type: m.format == "MOVIE" ? "movie" : "series", name: m.name,
                        poster: poster, background: m.bannerImage, releaseInfo: m.seasonYear.map(String.init),
                        imdbRating: m.averageScore.map { String(format: "%.1f", Double($0) / 10) }, genres: m.genres)
    }
}
