import SwiftUI
import Observation

// Harbor's design tokens, ported from the desktop app's `@theme` block (src/index.css).
// Dark unless the person uses a light theme of their own; warm amber accent, serif display type over a neutral cool-grey canvas.

extension Color {
    /// OKLCH → sRGB, so tokens can be written exactly as they are in Harbor's CSS.
    static func oklch(_ L: Double, _ C: Double, _ hDeg: Double, alpha: Double = 1) -> Color {
        let h = hDeg * .pi / 180
        let a = C * cos(h), b = C * sin(h)
        let l_ = L + 0.3963377774 * a + 0.2158037573 * b
        let m_ = L - 0.1055613458 * a - 0.0638541728 * b
        let s_ = L - 0.0894841775 * a - 1.2914855480 * b
        let l = l_ * l_ * l_, m = m_ * m_ * m_, s = s_ * s_ * s_
        func gamma(_ x: Double) -> Double {
            let v = x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055
            return min(max(v, 0), 1)
        }
        return Color(.sRGB,
                     red: gamma(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
                     green: gamma(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
                     blue: gamma(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s),
                     opacity: alpha)
    }

    // Themed tokens. These read the active `ThemePreset` through `ThemeStore`, an `@Observable`,
    // so any view body that touches them re-renders when the theme changes.
    static var canvasBase: Color { ThemeStore.shared.palette.canvas }
    static var surface: Color { ThemeStore.shared.palette.surface }
    static var elevated: Color { ThemeStore.shared.palette.elevated }
    static var raised: Color { ThemeStore.shared.palette.raised }
    static var ink: Color { ThemeStore.shared.palette.ink }
    static var inkMuted: Color { ThemeStore.shared.palette.inkMuted }
    static var inkSubtle: Color { ThemeStore.shared.palette.inkSubtle }
    static var edge: Color { ThemeStore.shared.palette.edge }
    static var edgeSoft: Color { ThemeStore.shared.palette.edgeSoft }
    static var danger: Color { ThemeStore.shared.palette.danger }
    static let success = oklch(0.72, 0.15, 150)
    static let harborGold = Color(red: 0xE0 / 255, green: 0xA3 / 255, blue: 0x3E / 255)

    /// The faint line around pictures and glass.
    static var hairline: Color { ThemeStore.shared.isLight ? Color(uiColor: UIColor { UIColor(white: $0.userInterfaceStyle == .dark ? 1 : 0, alpha: 0.1) }) : .white.opacity(0.09) }

    /// Page background. Pure black when that setting is on, except in a light theme, where text would vanish.
    @MainActor static var canvas: Color { AppSettings.shared.amoledBlack && !ThemeStore.shared.isLight ? .black : canvasBase }
    /// Live accent colour: the theme's own accent, unless the user has picked one in the accent picker since.
    @MainActor static var accent: Color {
        let store = ThemeStore.shared
        if FestiveStore.shared.themeOn { return store.palette.accent }
        let chosen = AppSettings.shared.accent
        if (store.custom == nil && store.preset == .harbor) || chosen.rawValue != store.accentBaseline { return chosen.color }
        return store.palette.accent
    }
    @MainActor static var accentSoft: Color { accent.opacity(0.18) }
    /// Text colour that reads on top of the accent.
    static var onAccent: Color {
        if FestiveStore.shared.themeOn { return .white }
        // The accents in the picker are all light enough for dark text; a theme's own may not be.
        if let own = ThemeStore.shared.custom, !ThemeStore.shared.accentIsPicked { return own.onAccent }
        return oklch(0.2, 0.02, 60)
    }
}

/// Corner sizes. Studio is squarer than the classic look.
enum Radius {
    static let sm: CGFloat = 6
    static var md: CGFloat { Studio.on ? 8 : 10 }
    static var lg: CGFloat { Studio.on ? 12 : 14 }
    static var xl: CGFloat { Studio.on ? 14 : 20 }
    static var xxl: CGFloat { Studio.on ? 16 : 28 }
    /// Posters and other artwork.
    static var art: CGFloat { Studio.on ? 9 : 14 }
}

enum Spacing {
    /// Horizontal page gutter.
    static let page: CGFloat = 16
    /// Between cards side by side, in a row or a grid.
    static let rail: CGFloat = 12
    static var section: CGFloat { Studio.on ? 34 : 28 }
}

extension Font {
    /// Serif display face (Harbor uses Sentient; New York is the native equivalent). Studio uses the plain sans face.
    static func display(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        if Studio.on { return .system(size: size, weight: weight == .medium || weight == .regular ? .semibold : weight) }
        return .system(size: size, weight: weight, design: ThemeStore.shared.custom?.serif == false ? .default : .serif)
    }
    /// Condensed-feeling numerals for rank badges.
    static func rank(_ size: CGFloat) -> Font {
        .system(size: size, weight: .heavy, design: .default).width(.condensed)
    }
}

extension Animation {
    /// Harbor's `--ease-out` cubic-bezier(0.16, 1, 0.3, 1).
    /// With reduced motion things settle at once instead of gliding.
    static func harbor(_ duration: Double = 0.25) -> Animation {
        ProfileSpace.current.defaults.bool(forKey: "reduceMotion") || UIAccessibility.isReduceMotionEnabled
            ? .linear(duration: min(duration, 0.1)) : .timingCurve(0.16, 1, 0.3, 1, duration: duration)
    }
}

/// True when the iPhone's own Reduce Motion is on, or Harbor's.
@propertyWrapper
struct ReducedMotion: DynamicProperty {
    @Environment(\.accessibilityReduceMotion) private var system
    @AppStorage("reduceMotion") private var own = false
    var wrappedValue: Bool { system || own }
}

extension ShapeStyle where Self == Color {
    static var harborCanvas: Color { Color.canvasBase }
}

extension View {
    /// Standard page background, with the theme's picture behind it when there is one.
    func harborBackground() -> some View { background { ThemeBackdrop() } }

    /// Artwork that runs on under a bar at the side of the screen, where iPhone Duo keeps its tabs. Only for pictures: words and
    /// buttons stay clear of the bar. The page's `ScrollView` needs `scrollClipDisabled()`, or it cuts the picture off at the bar.
    func bleedsSideways() -> some View { ignoresSafeArea(.container, edges: .horizontal) }

    /// Keeps the page's margin between a pill in the navigation bar and a bar at the side; the system leaves none there.
    func clearOfSideBar() -> some View { modifier(SideBarGap()) }

    /// For the places that stay dark whatever the theme: the player, Live TV, the manga reader.
    func alwaysDark() -> some View { environment(\.colorScheme, .dark).toolbarColorScheme(.dark, for: .navigationBar, .tabBar) }

    /// Hairline-bordered card surface.
    func harborCard(radius: CGFloat = Radius.lg, fill: Color = .surface) -> some View {
        background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.edgeSoft, lineWidth: 1))
    }
}

private struct SideBarGap: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) { Gap(content: content) } else { content }
    }

    @available(iOS 27.1, *)
    private struct Gap<Inner: View>: View {
        let content: Inner
        @Environment(\.toolbarVerticalEdge) private var edge
        var body: some View { content.padding(.trailing, edge == .trailing ? Spacing.page : 0) }
    }
}

/// The page's colour, and the theme's picture behind it, dimmed so text on top stays readable.
struct ThemeBackdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        picture.overlay { if Studio.on, FestiveStore.shared.snowOn { SnowfallView() } }
    }

    @ViewBuilder private var picture: some View {
        let store = ThemeStore.shared
        if let art = store.art, let theme = store.custom, (scheme == .light) == theme.isLight {
            Color.canvas
                .overlay { Image(uiImage: art).resizable().scaledToFill() }
                .overlay { Color.black.opacity(theme.isLight ? 0 : 0.45) }
                .overlay { Color.canvas.opacity(max(theme.background?.dim ?? 0.65, theme.isLight ? 0.7 : 0.5)) }
                .clipped()
                .ignoresSafeArea()
                .accessibilityHidden(true)
        } else {
            Color.canvas.ignoresSafeArea()
        }
    }
}

/// Press feedback used by cards and rows: a small scale-down, like the desktop app's `active:scale-95`.
struct PressScaleStyle: ButtonStyle {
    var scale: CGFloat = 0.96
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.harbor(0.2), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressScaleStyle {
    static var pressScale: PressScaleStyle { PressScaleStyle() }
}

/// Filled capsule button ("Play").
struct PrimaryPillStyle: ButtonStyle {
    var tint: Color = .ink
    var foreground: Color = .canvasBase
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: Studio.on ? 15 : 16, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, Studio.on ? 20 : 22)
            .frame(minHeight: Studio.on ? 44 : 50)
            .background(tint, in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.harbor(0.2), value: configuration.isPressed)
    }
}

/// Quiet translucent capsule / circle button.
struct GlassPillStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Color.ink)
            .padding(.horizontal, 18)
            .frame(minHeight: Studio.on ? 44 : 50)
            .background(Studio.on ? AnyShapeStyle(Color.elevated) : AnyShapeStyle(.ultraThinMaterial), in: Capsule())
            .overlay(Capsule().strokeBorder(Studio.on ? .clear : Color.hairline, lineWidth: 1))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.harbor(0.2), value: configuration.isPressed)
    }
}

enum Haptics {
    /// Mirrors the Haptic feedback setting; read straight from defaults so this works off the main actor.
    private static var on: Bool { ProfileSpace.current.defaults.object(forKey: "haptics") as? Bool ?? true }
    static func tap() { if on { UIImpactFeedbackGenerator(style: .light).impactOccurred() } }
    static func select() { if on { UISelectionFeedbackGenerator().selectionChanged() } }
    static func success() { if on { UINotificationFeedbackGenerator().notificationOccurred(.success) } }
    static func warn() { if on { UINotificationFeedbackGenerator().notificationOccurred(.warning) } }
}

// MARK: - Theme presets

/// The colour tokens a theme can change. Everything else (danger, success, radii, type) is shared.
struct ThemePalette {
    var canvas, surface, elevated, raised: Color
    var ink, inkMuted, inkSubtle: Color
    var edge, edgeSoft: Color
    var accent: Color
    var danger = Color.oklch(0.62, 0.19, 25)
}

/// Desktop Harbor's built-in themes (src/lib/theme.ts), colours only. The app stays dark, so MinUI uses the
/// desktop "MinUI Dark" tokens, and themes whose surfaces are translucent on desktop are flattened onto their canvas.
enum ThemePreset: String, CaseIterable, Identifiable {
    case studio, studioGrey = "studio-grey", harbor, nord, stremio, crunchy, royal, dracula, forest, noir, aurora, minui, velvet
    var id: String { rawValue }

    var title: String {
        switch self {
        case .studio: "Studio"
        case .studioGrey: "Studio grey"
        case .harbor: "Pier classic"
        case .nord: "Nord"
        case .stremio: "Stremio"
        case .crunchy: "Crunchy"
        case .royal: "Royal"
        case .dracula: "Dracula"
        case .forest: "Forest"
        case .noir: "Noir"
        case .aurora: "Aurora"
        case .minui: "MinUI"
        case .velvet: "Velvet"
        }
    }

    /// The ones to pick from. A child's page never wears Studio.
    static var offered: [ThemePreset] { ThemeStore.activeIsKid ? allCases.filter { !$0.isStudio } : allCases }
    /// Both Studio themes share one layout and differ only in their greys.
    var isStudio: Bool { self == .studio || self == .studioGrey }

    var palette: ThemePalette {
        func hex(_ v: UInt32, _ alpha: Double = 1) -> Color {
            Color(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255,
                  blue: Double(v & 0xFF) / 255, opacity: alpha)
        }
        /// iOS keeps the faintest text a step brighter than desktop for legibility on small screens:
        /// a third of the way from muted towards the desktop "subtle" value.
        func subtle(_ muted: UInt32, _ desktop: UInt32) -> Color {
            func ch(_ shift: UInt32) -> Double {
                let a = Double((muted >> shift) & 0xFF), b = Double((desktop >> shift) & 0xFF)
                return (a + (b - a) * 0.32) / 255
            }
            return Color(.sRGB, red: ch(16), green: ch(8), blue: ch(0), opacity: 1)
        }
        func make(_ canvas: UInt32, _ surface: UInt32, _ elevated: UInt32, _ raised: UInt32,
                  ink: UInt32, muted: UInt32, subtle desktopSubtle: UInt32,
                  edge: (UInt32, Double), soft: (UInt32, Double), accent: UInt32) -> ThemePalette {
            ThemePalette(canvas: hex(canvas), surface: hex(surface), elevated: hex(elevated), raised: hex(raised),
                         ink: hex(ink), inkMuted: hex(muted), inkSubtle: subtle(muted, desktopSubtle),
                         edge: hex(edge.0, edge.1), edgeSoft: hex(soft.0, soft.1), accent: hex(accent))
        }
        switch self {
        case .studio:
            // Near black and flat; white is the only accent. The same values as the desktop's `studio-preset.ts`.
            return ThemePalette(canvas: hex(0x0C0D10), surface: hex(0x14161A), elevated: hex(0x1D1F25), raised: hex(0x282B32),
                                ink: hex(0xF5F6F8), inkMuted: hex(0xABAFB9), inkSubtle: hex(0x9094A0),
                                edge: hex(0xFFFFFF, 0.10), edgeSoft: hex(0xFFFFFF, 0.06), accent: hex(0xFFFFFF), danger: hex(0xE5484D))
        case .studioGrey:
            // The same look in the dark grey it started with.
            var p = make(0x1A1A1A, 0x212121, 0x2B2B2B, 0x353535, ink: 0xF2F2F2, muted: 0xB0B0B0, subtle: 0x838383,
                         edge: (0xFFFFFF, 0.10), soft: (0xFFFFFF, 0.06), accent: 0xF2F2F2)
            p.danger = hex(0xE5484D)
            return p
        case .harbor:
            return ThemePalette(canvas: .oklch(0.18, 0.004, 260), surface: .oklch(0.22, 0.004, 260),
                                elevated: .oklch(0.27, 0.004, 260), raised: .oklch(0.32, 0.004, 260),
                                ink: .oklch(0.97, 0.003, 260), inkMuted: .oklch(0.72, 0.003, 260),
                                inkSubtle: .oklch(0.65, 0.003, 260),
                                edge: .oklch(0.36, 0.004, 260, alpha: 0.55), edgeSoft: .oklch(0.36, 0.004, 260, alpha: 0.25),
                                accent: .oklch(0.78, 0.13, 60))
        case .nord:
            return make(0x2E3440, 0x353A47, 0x3B4252, 0x434C5E, ink: 0xECEFF4, muted: 0xD8DEE9, subtle: 0x8B95A4,
                        edge: (0x4C566A, 0.55), soft: (0x4C566A, 0.25), accent: 0x88C0D0)
        case .stremio:
            // Desktop ink is white at 90 / 60 / 35 %; flattened onto the canvas here.
            return make(0x0C0B11, 0x181434, 0x1F1B3F, 0x2A2358, ink: 0xE7E7E7, muted: 0x9E9DA0, subtle: 0x616064,
                        edge: (0xFFFFFF, 0.14), soft: (0xFFFFFF, 0.06), accent: 0x7B5BF5)
        case .crunchy:
            return make(0x000000, 0x151515, 0x272727, 0x414141, ink: 0xFFFFFF, muted: 0xBBBBBB, subtle: 0x8C8C8C,
                        edge: (0xFFFFFF, 0.10), soft: (0xFFFFFF, 0.05), accent: 0xFF640A)
        case .royal:
            return make(0x0C1118, 0x141A24, 0x1C2230, 0x262D3D, ink: 0xF5F6FA, muted: 0xB8BCCA, subtle: 0x6D7384,
                        edge: (0x2E3647, 0.63), soft: (0x2E3647, 0.30), accent: 0xF08032)
        case .dracula:
            return make(0x282A36, 0x21222C, 0x44475A, 0x565969, ink: 0xF8F8F2, muted: 0xD6D6D0, subtle: 0x6272A4,
                        edge: (0x6272A4, 0.55), soft: (0x6272A4, 0.25), accent: 0xBD93F9)
        case .forest:
            return ThemePalette(canvas: .oklch(0.18, 0.018, 145), surface: .oklch(0.22, 0.020, 145),
                                elevated: .oklch(0.26, 0.024, 145), raised: .oklch(0.31, 0.026, 145),
                                ink: .oklch(0.97, 0.012, 140), inkMuted: .oklch(0.74, 0.020, 140),
                                inkSubtle: .oklch(0.67, 0.021, 140),
                                edge: .oklch(0.38, 0.028, 145, alpha: 0.55), edgeSoft: .oklch(0.38, 0.028, 145, alpha: 0.25),
                                accent: .oklch(0.80, 0.15, 145))
        case .noir:
            return make(0x000000, 0x070707, 0x0E0E0E, 0x1A1A1A, ink: 0xF5F5F5, muted: 0x9A9A9A, subtle: 0x555555,
                        edge: (0xFFFFFF, 0.08), soft: (0xFFFFFF, 0.03), accent: 0xFFFFFF)
        case .aurora:
            // Desktop surfaces are white at 4 / 7 / 11 % over the canvas; flattened here.
            return make(0x06112A, 0x101B33, 0x172239, 0x212B41, ink: 0xF4F9FF, muted: 0xC7D8EE, subtle: 0x7D96BD,
                        edge: (0xFFFFFF, 0.18), soft: (0xFFFFFF, 0.08), accent: 0x7CD6FF)
        case .minui:
            return make(0x101014, 0x17171C, 0x1E1E25, 0x26262E, ink: 0xF4F4F5, muted: 0xA1A1AA, subtle: 0x63636B,
                        edge: (0xFFFFFF, 0.12), soft: (0xFFFFFF, 0.06), accent: 0x14B8A6)
        case .velvet:
            return make(0x160C1B, 0x1F1226, 0x2B1934, 0x382242, ink: 0xF6EFE3, muted: 0xC4B6A2, subtle: 0x7A6C64,
                        edge: (0xD4B562, 0.18), soft: (0xD4B562, 0.08), accent: 0xD4B562)
        }
    }
}

extension Notification.Name {
    /// A theme was added, changed, removed or put on. `object` is the `ThemeStore`.
    static let harborThemesChanged = Notification.Name("harbor.themesChanged")
}

/// The active theme and the person's own themes. Not main-actor bound so the colour tokens stay usable from any
/// context (default arguments, button styles); it is only ever written from the main thread.
///
/// Custom themes belong to the phone; which one is on, and whether it follows the other devices, belongs to the
/// person watching.
@Observable
final class ThemeStore: @unchecked Sendable {
    private(set) static var shared = ThemeStore()
    static func useActiveProfile() { shared = ThemeStore() }
    @ObservationIgnored private let space = ProfileSpace.current
    private static let presetKey = "themePreset"
    private static let customKey = "themeCustom"
    private static let baselineKey = "themePresetAccentBaseline"
    private static let followKey = "themeFollowsOthers"
    private static let movedKey = "themeStudioMoved"
    private static let file = "themes.json"
    fileprivate static var activeIsKid: Bool {
        guard let data = UserDefaults.standard.data(forKey: "harbor.profiles"),
              let all = try? JSONDecoder().decode([Profile].self, from: data) else { return false }
        return all.first { $0.id == ProfileSpace.current.id }?.isKid == true
    }

    /// Selected preset, persisted under "themePreset". It comes back when a custom theme is removed.
    private(set) var preset: ThemePreset
    /// Themes the person made or brought over, oldest first.
    private(set) var customThemes: [PortableTheme]
    /// The custom theme that is on, if any.
    private(set) var custom: PortableTheme?
    /// Its background picture.
    private(set) var art: UIImage?
    private var basePalette: ThemePalette
    /// The theme's colours, or Christmas's while the season is on (`FestiveStore`).
    var palette: ThemePalette { FestiveStore.shared.themeOn ? FestiveStore.palette : basePalette }
    /// The accent-picker value at the moment the theme was chosen. While the picker still shows it, the theme's
    /// own accent is used; picking a different accent afterwards overrides the theme.
    private(set) var accentBaseline: String
    /// "Use the same theme on all devices". Off until someone turns it on.
    var followsOthers: Bool {
        didSet {
            space.defaults.set(followsOthers, forKey: Self.followKey)
            changed()
        }
    }

    /// False until someone chose either way.
    var followsOthersWasSet: Bool { space.defaults.object(forKey: Self.followKey) != nil }

    private init() {
        let d = ProfileSpace.current.defaults
        var p = ThemePreset(rawValue: d.string(forKey: Self.presetKey) ?? "") ?? .studio
        // Everyone on the old standard look gets Studio once; whoever picks the classic one afterwards keeps it.
        // A child's page keeps its own warm colours.
        if Self.activeIsKid {
            if p.isStudio { p = .harbor }
        } else if !d.bool(forKey: Self.movedKey) {
            d.set(true, forKey: Self.movedKey)
            if p == .harbor || p == .studio {
                p = .studio
                d.set(p.rawValue, forKey: Self.presetKey)
                d.set(d.string(forKey: "accent") ?? AccentPreset.amber.rawValue, forKey: Self.baselineKey)
            }
        }
        let all = (Storage.load([PortableTheme].self, from: Self.file) ?? []).compactMap(\.checked)
        let own = d.string(forKey: Self.customKey).flatMap { id in all.first { $0.id == id } }
        preset = p
        customThemes = all
        custom = own
        basePalette = own?.palette ?? p.palette
        accentBaseline = d.string(forKey: Self.baselineKey) ?? ""
        followsOthers = d.bool(forKey: Self.followKey)
        art = own.flatMap { Self.picture($0.id) }
    }

    /// The id of the theme that is on: a preset's name or a custom theme's "user:…".
    var activeID: String { custom?.id ?? preset.rawValue }
    /// The Studio layout is on: its own cards, headers, buttons and spacing, not only its colours.
    var isStudio: Bool { custom == nil && preset.isStudio }
    var activeTitle: String { custom?.name ?? preset.title }
    /// The app is light only for a light theme of the person's own.
    var isLight: Bool { !FestiveStore.shared.themeOn && custom?.isLight == true }
    var colorScheme: ColorScheme { isLight ? .light : .dark }

    private func changed() { NotificationCenter.default.post(name: .harborThemesChanged, object: self) }

    @MainActor
    func select(_ new: ThemePreset) {
        preset = new
        custom = nil
        art = nil
        basePalette = new.palette
        space.defaults.set(new.rawValue, forKey: Self.presetKey)
        space.defaults.removeObject(forKey: Self.customKey)
        useThemeAccent()
        changed()
    }

    /// Names other Harbor apps use for the themes they share with this one.
    private static let otherNames: [String: ThemePreset] = ["cool-grey": .harbor, "crunch": .crunchy, "tokyo-night": .royal,
                                                            "midnight": .royal, "minui-dark": .minui]

    /// Puts on a theme by id. False when this app doesn't have it, and then nothing changes.
    @MainActor @discardableResult
    func use(_ id: String) -> Bool {
        if let own = customThemes.first(where: { $0.id == id }) {
            guard own.id != custom?.id else { return true }
            show(own)
            space.defaults.set(own.id, forKey: Self.customKey)
            useThemeAccent()
            changed()
            return true
        }
        guard let p = ThemePreset(rawValue: id) ?? Self.otherNames[id] else { return false }
        // A child's page never wears Studio.
        if p.isStudio, Self.activeIsKid { return false }
        if custom != nil || p != preset { select(p) }
        return true
    }

    private func show(_ theme: PortableTheme) {
        custom = theme
        basePalette = theme.palette
        art = Self.picture(theme.id)
    }

    /// Adds or replaces a theme. `art` is its picture as JPEG or PNG; nil keeps the one it has, and a theme without a
    /// background has none. False when it isn't a sound theme.
    @MainActor @discardableResult
    func save(_ theme: PortableTheme, art: Data? = nil) -> Bool {
        guard let good = theme.checked else { return false }
        let picture = Self.artURL(good.id)
        if good.background == nil {
            try? FileManager.default.removeItem(at: picture)
        } else if let art {
            guard let ready = art.count <= ThemeArt.maxBytes && art.starts(with: [0xFF, 0xD8, 0xFF]) && UIImage(data: art) != nil
                    ? art : ThemeArt.prepared(art) else { return false }
            try? ready.write(to: picture, options: .atomic)
        }
        if let i = customThemes.firstIndex(where: { $0.id == good.id }) { customThemes[i] = good } else { customThemes.append(good) }
        Storage.save(customThemes, to: Self.file)
        if custom?.id == good.id { show(good) }
        changed()
        return true
    }

    /// Takes a theme away. When it was on, the last built-in theme comes back.
    @MainActor
    func remove(_ id: String) {
        guard customThemes.contains(where: { $0.id == id }) else { return }
        customThemes.removeAll { $0.id == id }
        Storage.save(customThemes, to: Self.file)
        try? FileManager.default.removeItem(at: Self.artURL(id))
        if custom?.id == id { select(preset) } else { changed() }
    }

    /// A theme's picture as it is kept (JPEG), for sending on.
    func artData(_ id: String) -> Data? { try? Data(contentsOf: Self.artURL(id)) }

    private static func picture(_ id: String) -> UIImage? { UIImage(contentsOfFile: artURL(id).path) }
    private static func artURL(_ id: String) -> URL {
        let safe = String(id.dropFirst(PortableTheme.prefix.count).map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") ? $0 : "_" })
        return Storage.url("theme-\(safe).jpg")
    }

    /// An accent chosen in the picker since the theme was put on. Read from the saved value, so any thread may ask.
    var accentIsPicked: Bool { (space.defaults.string(forKey: "accent") ?? AccentPreset.amber.rawValue) != accentBaseline }

    /// True when the accent picker is overriding the theme's own accent.
    @MainActor var accentIsOverridden: Bool {
        (custom != nil || preset != .harbor) && AppSettings.shared.accent.rawValue != accentBaseline
    }

    /// The picked accent for other phones, empty when the theme's own is on.
    @MainActor var pickedAccent: String {
        get { AppSettings.shared.accent.rawValue == accentBaseline ? "" : AppSettings.shared.accent.rawValue }
        set {
            guard newValue != pickedAccent else { return }
            guard let accent = AccentPreset(rawValue: newValue) else { if newValue.isEmpty { useThemeAccent() }; return }
            AppSettings.shared.accent = accent
            if accentBaseline == newValue {
                accentBaseline = ""
                space.defaults.set("", forKey: Self.baselineKey)
            }
            changed()
        }
    }

    /// Drops the accent override so the theme's own accent shows again.
    @MainActor func useThemeAccent() {
        accentBaseline = AppSettings.shared.accent.rawValue
        space.defaults.set(accentBaseline, forKey: Self.baselineKey)
    }
}
