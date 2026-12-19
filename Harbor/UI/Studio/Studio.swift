import SwiftUI

// Studio: Harbor's standard look since December 2026. Near black flat surfaces, a plain sans face, white as the only
// accent, big calm artwork. The other themes keep the classic layout, so anything that differs asks `Studio.on`.
//
// Rules: no gradients, glows or coloured accents; cards have no borders; badges on artwork are dark translucent pills;
// one white button per view; everything else is a dark pill, a round icon button or plain text.

enum Studio {
    /// The Studio layout is showing. Reads an `@Observable`, so a view that asks is drawn again when the theme changes.
    static var on: Bool { ThemeStore.shared.isStudio }

    /// The same for the pages of the Library, which can keep their old layout inside Studio.
    @MainActor static var library: Bool { on && !AppSettings.shared.classicLibrary }

    // Type sizes. Weights are regular, medium and semibold only.
    static let titleSize: CGFloat = 26
    static let sectionSize: CGFloat = 19
    static let bodySize: CGFloat = 15
    static let labelSize: CGFloat = 14
    static let metaSize: CGFloat = 13
    static let microSize: CGFloat = 11.5

    /// Space between wide cards, and between a section's title and its cards.
    static let cardGap: CGFloat = 16
    static let headerGap: CGFloat = 12

    // The gaps of Home and Discover, as the eye sees them: 12 to 16 from a heading to its cards, 16 to 20 between things that
    // belong together, 36 to 38 before a new section. Buttons are tapped over 44 points but drawn smaller, so the numbers in
    // the code are lower than that where one of them is next to the gap.

    /// Posters in a row, sized so that the next one always shows at the edge of an iPhone.
    static func posterWidth(on screen: CGFloat) -> CGFloat { peeking(3, at: 118, on: screen) }
    static func genreWidth(on screen: CGFloat) -> CGFloat { peeking(2, at: 176, on: screen) }
    /// The width at which `count` cards leave a piece of the next one in view, never more than `full`.
    private static func peeking(_ count: CGFloat, at full: CGFloat, on screen: CGFloat) -> CGFloat {
        guard screen > 0 else { return full }
        let fitted = (screen - Spacing.page - count * Spacing.rail - 28) / count
        return min(full, max(full * 0.8, (fitted / 2).rounded(.down) * 2))
    }
    /// The faint fill of tracks and quiet rows, and the dark pill on top of artwork.
    static var wash: Color { Color.ink.opacity(0.06) }
    static let onArt = Color.black.opacity(0.62)
}

extension EnvironmentValues {
    /// How wide the posters of a row are; Home fits them to the screen.
    @Entry var posterWidth: CGFloat = 118
}

extension Font {
    /// Follows the phone's text size, within the range the flat rows and pills have room for.
    static func studio(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        let scaled = UIFontMetrics.default.scaledValue(for: size)
        return .system(size: min(max(scaled, size * 0.9), size * 1.3), weight: weight)
    }
}

// MARK: - Motion

extension Animation {
    /// Tabs, pills and menus.
    static var studioBase: Animation { .harbor(0.22) }
    /// Pages and panels.
    static var studioPage: Animation { .harbor(0.32) }
    /// Small pops only: a check mark, a badge, a bookmark.
    static var studioPop: Animation {
        ProfileSpace.current.defaults.bool(forKey: "reduceMotion") || UIAccessibility.isReduceMotionEnabled
            ? .linear(duration: 0.1) : .spring(response: 0.32, dampingFraction: 0.68)
    }
}

/// Fades in and rises a few points when it first shows, a beat after the one before it.
private struct StudioRise: ViewModifier {
    let index: Int
    @State private var shown = false
    @ReducedMotion private var reduceMotion

    func body(content: Content) -> some View {
        let still = !Studio.on || reduceMotion || index > 9
        content
            .opacity(shown || still ? 1 : 0)
            .offset(y: shown || still ? 0 : 8)
            .onAppear {
                guard !shown else { return }
                withAnimation(.harbor(0.32).delay(Double(max(index, 0)) * 0.028)) { shown = true }
            }
    }
}

extension View {
    /// Studio's entrance: fade up, staggered by `index`. Does nothing in the classic look or with reduced motion.
    func studioRise(_ index: Int = 0) -> some View { modifier(StudioRise(index: index)) }

    /// For what replaces a skeleton.
    @ViewBuilder func studioFade() -> some View { if Studio.on { transition(.opacity.animation(.harbor(0.3))) } else { self } }

    /// The flat card behind a group of rows.
    func studioGroup(radius: CGFloat = 12) -> some View {
        background(Color.surface, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}
