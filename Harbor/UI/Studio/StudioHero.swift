import SwiftUI

/// One title in a Studio hero.
struct StudioHeroItem: Identifiable, Equatable {
    var id: String
    /// The small grey words on top: "Continue watching" and, dimmer, "Season 1, Episode 4".
    var eyebrow: String
    var eyebrowDetail: String? = nil
    var title: String
    var logo: URL? = nil
    var backdrop: URL?
    /// A quiet line under the name: the episode, or "2026, Show, Romance".
    var line: String? = nil
    /// Two lines about the title.
    var about: String? = nil
    var fraction: Double? = nil
    var meta: MetaItem
    var videoId: String? = nil

    static func == (a: StudioHeroItem, b: StudioHeroItem) -> Bool { a.id == b.id && a.fraction == b.fraction && a.line == b.line }
}

/// The full-bleed artwork at the top of Home and Discover. It runs up behind the navigation bar, melts into the page, and
/// cross-fades through its titles. Put it first in the page's `ScrollView`; `topInset` is the safe area above it.
struct StudioHero<Top: View, Actions: View>: View {
    let items: [StudioHeroItem]
    var topInset: CGFloat = 0
    /// Its height under the bar on an iPhone.
    var compactHeight: CGFloat = 404
    /// What sits over the artwork at the very top, usually the filter pills.
    @ViewBuilder var top: () -> Top
    /// The buttons of one title.
    @ViewBuilder var actions: (StudioHeroItem) -> Actions

    @State private var index = 0
    @State private var isPaused = false
    @ReducedMotion private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var item: StudioHeroItem? { items.isEmpty ? nil : items[min(index, items.count - 1)] }
    private var height: CGFloat { sizeClass == .regular ? 520 : compactHeight }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            top()
            Spacer(minLength: 0)
            if let item {
                words(item).id(item.id)
                    .transition(reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(y: 8)), removal: .opacity))
                HStack(spacing: 10) {
                    actions(item)
                    Spacer(minLength: 0)
                    if items.count > 1 { pager }
                }
                .padding(.horizontal, Spacing.page).padding(.top, 14)
            }
        }
        .frame(height: height)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .bottom) { artwork.bleedsSideways() }
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { drag in
            guard abs(drag.translation.width) > abs(drag.translation.height) * 1.6, abs(drag.translation.width) > 44 else { return }
            isPaused = true
            move(drag.translation.width < 0 ? 1 : -1)
        })
        .onChange(of: items.count) { index = min(index, max(items.count - 1, 0)) }
        // Ready before their turn comes.
        .task(id: items.map(\.id)) { for item in items where item.logo != nil && !Task.isCancelled { _ = await HomeLogos.image(for: item.meta) } }
        .task(id: "\(items.count)\(isPaused)\(index)") {
            guard !reduceMotion, !isPaused, items.count > 1 else { return }
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, scenePhase == .active else { return }
            move(1)
        }
    }

    private func move(_ step: Int) {
        guard items.count > 1 else { return }
        withAnimation(.harbor(0.6)) { index = (index + step + items.count) % items.count }
    }

    private var artwork: some View {
        ZStack {
            Color.canvasBase
            if let item {
                RemoteImage(url: item.backdrop, maxPoints: 900)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                    .id(item.id).transition(.opacity)
            }
            // Over the picture, behind the words.
            if FestiveStore.shared.snowOn { SnowfallView(count: 26, fillsScreen: false) }
        }
        .frame(height: height + topInset - 24)
        .mask {
            LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.42),
                                   .init(color: .black.opacity(0.45), location: 0.68), .init(color: .black.opacity(0.1), location: 0.88),
                                   .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
        }
        .overlay(alignment: .top) {
            // Keeps the bar's buttons and the pills readable on bright artwork.
            LinearGradient(stops: [.init(color: .black.opacity(0.74), location: 0), .init(color: .black.opacity(0.56), location: 0.5), .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom).frame(height: topInset + 100)
        }
        .clipped()
        // Pulling the page down stretches the picture instead of showing a gap above it.
        .visualEffect { content, geo in
            let pull = max(0, geo.frame(in: .scrollView(axis: .vertical)).minY + topInset)
            return content.scaleEffect(1 + pull / max(geo.size.height, 1), anchor: .bottom)
        }
        .padding(.bottom, 24)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func words(_ item: StudioHeroItem) -> some View {
        NavigationLink(value: item.meta) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    Text(item.eyebrow).foregroundStyle(Color.ink.opacity(0.85))
                    if let detail = item.eyebrowDetail { Text("/").foregroundStyle(Color.ink.opacity(0.28)); Text(detail).foregroundStyle(Color.ink.opacity(0.68)) }
                }
                .font(.studio(Studio.metaSize, .medium)).lineLimit(1)
                name(item)
                if let line = item.line {
                    Text(line).font(.studio(Studio.labelSize)).foregroundStyle(Color.ink.opacity(0.72)).lineLimit(1)
                }
                if let about = item.about {
                    Text(about).font(.studio(Studio.labelSize)).foregroundStyle(Color.inkMuted).lineLimit(2).multilineTextAlignment(.leading)
                }
                if let fraction = item.fraction, fraction > 0 { StudioProgressLine(fraction: fraction).frame(width: 190).padding(.top, 2) }
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(.horizontal, Spacing.page)
            .contentShape(Rectangle())
        }
        .buttonStyle(StudioDimStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([item.eyebrow, item.title, item.eyebrowDetail, item.line].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint("Opens details")
    }

    @ViewBuilder private func name(_ item: StudioHeroItem) -> some View {
        let text = Text(item.title).font(.studio(32, .semibold)).foregroundStyle(Color.ink).lineLimit(2).minimumScaleFactor(0.7)
            .multilineTextAlignment(.leading)
        if item.logo == nil {
            text
        } else if ThemeStore.shared.isLight {
            // The prepared logos below are made for a dark page.
            RemoteImage(url: item.logo, contentMode: .fit, maxPoints: 300) { text.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading) }
                .frame(maxWidth: 240, maxHeight: 84, alignment: .bottomLeading)
        } else {
            StudioHeroLogo(meta: item.meta) { text }
        }
    }

    private var pager: some View {
        HStack(spacing: 2) {
            // Gives up its dots before it pushes a button off the screen.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    ForEach(items.indices, id: \.self) { i in
                        Capsule().fill(Color.ink.opacity(i == index ? 0.95 : 0.35)).frame(width: i == index ? 14 : 4, height: 4)
                    }
                }
                Color.clear.frame(width: 0, height: 4)
            }
            .accessibilityHidden(true)
            if !reduceMotion {
                Button { Haptics.tap(); isPaused.toggle() } label: {
                    Image(systemName: isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 10, weight: .semibold)).contentTransition(.symbolEffect(.replace))
                        .foregroundStyle(Color.ink).frame(width: 30, height: 30).background(Color.elevated, in: Circle())
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.pressScale).padding(.trailing, -8)
                .accessibilityLabel(isPaused ? "Keep changing titles" : "Stop changing titles")
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// A title's logo without its empty edges, so it starts exactly where the words and buttons do. The name where it has none.
private struct StudioHeroLogo<Name: View>: View {
    let meta: MetaItem
    @ViewBuilder var name: () -> Name
    @State private var logo: UIImage?
    @State private var settled = false

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let logo = logo ?? HomeLogos.cached(meta) {
                Image(uiImage: logo).resizable().scaledToFit().frame(maxWidth: 240, maxHeight: 84, alignment: .bottomLeading).transition(.opacity)
            } else if settled {
                name().transition(.opacity)
            } else {
                Color.clear.frame(width: 1, height: 60)
            }
        }
        .task(id: meta.id) {
            guard HomeLogos.cached(meta) == nil else { return }
            let found = await HomeLogos.image(for: meta)
            guard !Task.isCancelled else { return }
            withAnimation(.studioBase) { logo = found; settled = true }
        }
    }
}
