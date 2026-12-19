import SwiftUI

// MARK: - On top of artwork

/// A small dark translucent pill on artwork ("24 min left", "New", "8.9").
struct StudioArtPill: View {
    let text: String
    var symbol: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).font(.system(size: 8.5, weight: .semibold)) }
            Text(text).font(.studio(Studio.microSize, .semibold)).monospacedDigit().lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 7).frame(height: 21)
        .background(Studio.onArt, in: Capsule())
    }
}

/// The thin white line along the bottom of artwork.
struct StudioProgressLine: View {
    let fraction: Double
    var height: CGFloat = 3

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.28))
                Capsule().fill(.white).frame(width: max(height, geo.size.width * min(max(fraction, 0), 1)))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

// MARK: - Cards

/// The 16:9 card of Continue watching, episodes, channels and videos: artwork with the pill bottom right and the progress
/// line along its edge, then a white title and "S02E03  Episode name" under it.
struct StudioLandscapeCard: View {
    let title: String
    /// The brighter first word of the second line, as in "S02E03".
    var tag: String? = nil
    var detail: String? = nil
    var pill: String? = nil
    /// A second pill, top left: where the card comes from.
    var corner: String? = nil
    let image: URL?
    /// Shown when there is no `image`, or it can't be loaded (a title's own artwork behind an episode's still).
    var fallback: URL? = nil
    var fraction: Double? = nil
    var width: CGFloat = 270

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Color.surface
                .overlay { RemoteImage(url: image ?? fallback, maxPoints: 420) { fallback == nil ? AnyView(Color.elevated) : AnyView(RemoteImage(url: fallback, maxPoints: 420)) } }
                .frame(width: width, height: width * 9 / 16)
                .overlay(alignment: .bottomTrailing) {
                    if let pill { StudioArtPill(text: pill).padding(8).padding(.bottom, fraction == nil ? 0 : 4) }
                }
                .overlay(alignment: .topLeading) { if let corner { StudioArtPill(text: corner).padding(8) } }
                .overlay(alignment: .bottom) {
                    if let fraction, fraction > 0 { StudioProgressLine(fraction: fraction).padding(.horizontal, 6).padding(.bottom, 4) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.studio(Studio.bodySize, .semibold)).foregroundStyle(Color.ink).lineLimit(1)
                if tag != nil || detail != nil {
                    HStack(spacing: 6) {
                        if let tag { Text(tag).foregroundStyle(Color.inkMuted).fixedSize() }
                        if let detail { Text(detail).foregroundStyle(Color.inkSubtle) }
                    }
                    .font(.studio(Studio.metaSize)).lineLimit(1)
                }
            }
            .frame(width: width, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, tag, detail, pill, corner].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
    }
}

/// The two lines under a poster: white name, grey line.
struct StudioCardText: View {
    let title: String
    var detail: String? = nil
    var titleLines = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.studio(Studio.metaSize, .semibold)).foregroundStyle(Color.ink).lineLimit(titleLines).multilineTextAlignment(.leading)
            if let detail, !detail.isEmpty { Text(detail).font(.studio(12)).monospacedDigit().foregroundStyle(Color.inkSubtle).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A flat list row: small artwork or a symbol, two lines, something on the right.
struct StudioRow<Leading: View, Trailing: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 14) {
            leading()
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.studio(Studio.bodySize, .medium)).foregroundStyle(Color.ink).lineLimit(2)
                if let detail, !detail.isEmpty {
                    Text(detail).font(.studio(Studio.metaSize)).foregroundStyle(Color.inkMuted).lineLimit(2)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .padding(.vertical, 10)
        .frame(minHeight: 56)
        .contentShape(Rectangle())
    }
}

extension StudioRow where Trailing == EmptyView {
    init(title: String, detail: String? = nil, @ViewBuilder leading: @escaping () -> Leading) {
        self.init(title: title, detail: detail, leading: leading, trailing: { EmptyView() })
    }
}

/// Landscape cards loading.
struct StudioLandscapeSkeleton: View {
    var width: CGFloat = 270

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: Studio.cardGap) {
                ForEach(0..<3, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 10) {
                        Skeleton(radius: 10).frame(width: width, height: width * 9 / 16)
                        Skeleton(radius: 4).frame(width: width * 0.55, height: 13)
                        Skeleton(radius: 4).frame(width: width * 0.4, height: 11)
                    }
                }
            }
            .padding(.horizontal, Spacing.page)
        }
        .scrollDisabled(true)
    }
}
