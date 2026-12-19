import SwiftUI
import Observation

// Christmas: from 1 December to 6 January the app takes on Christmas colours, snow falls, and
// Home counts down to Christmas with a row of Christmas films. Each part has its own switch under
// Settings → Appearance; the viewer's own theme comes back by itself when the season ends.

/// The season and the viewer's switches. Like `ThemeStore`, readable from any context and written on the main thread.
@Observable
final class FestiveStore: @unchecked Sendable {
    static let shared = FestiveStore()
    private let d = UserDefaults.standard

    var theme: Bool { didSet { d.set(theme, forKey: "festive.theme") } }
    /// Studio keeps its own black and white unless this is turned on.
    var studioTheme: Bool { didSet { d.set(studioTheme, forKey: "festive.studioTheme") } }
    var snow: Bool { didSet { d.set(snow, forKey: "festive.snow") } }
    var home: Bool { didSet { d.set(home, forKey: "festive.home") } }

    private init() {
        theme = d.object(forKey: "festive.theme") as? Bool ?? true
        studioTheme = d.bool(forKey: "festive.studioTheme")
        snow = d.object(forKey: "festive.snow") as? Bool ?? true
        home = d.object(forKey: "festive.home") as? Bool ?? true
    }

    /// Today, or `-festiveDate 2026-12-24` in debug builds.
    var today: Date {
        #if DEBUG
        if let text = UserDefaults.standard.string(forKey: "festiveDate") {
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
            if let date = f.date(from: text) { return date }
        }
        #endif
        return Date()
    }

    /// 1 December to 6 January.
    var isSeason: Bool {
        let parts = Calendar.current.dateComponents([.month, .day], from: today)
        return parts.month == 12 || (parts.month == 1 && (parts.day ?? 0) <= 6)
    }

    var themeOn: Bool { isSeason && (ThemeStore.shared.isStudio ? studioTheme : theme) }
    var snowOn: Bool { isSeason && snow }
    var homeOn: Bool { isSeason && home }

    /// Deep pine, snow-white text, gold edges and a cranberry accent.
    static let palette = ThemePalette(
        canvas: .oklch(0.17, 0.028, 165), surface: .oklch(0.21, 0.032, 165),
        elevated: .oklch(0.255, 0.036, 165), raised: .oklch(0.30, 0.04, 165),
        ink: .oklch(0.97, 0.012, 90), inkMuted: .oklch(0.79, 0.022, 120),
        inkSubtle: .oklch(0.70, 0.024, 130),
        edge: .oklch(0.62, 0.09, 85, alpha: 0.40), edgeSoft: .oklch(0.62, 0.09, 85, alpha: 0.18),
        accent: .oklch(0.62, 0.21, 27))
}

// MARK: - Snow

/// Gentle snow. It never takes a touch, and stops for Reduce Motion. In the classic look it falls over the whole app; in Studio
/// only on the page's background and the big picture on Home, so no flake crosses a poster or a word.
struct SnowfallView: View {
    var count = 48
    var fillsScreen = true
    @ReducedMotion private var reduceMotion
    @Environment(\.scenePhase) private var phase

    var body: some View {
        if !reduceMotion {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: phase != .active)) { context in
                Canvas { g, size in
                    let t = context.date.timeIntervalSinceReferenceDate
                    let travel = size.height + 24
                    for i in 0..<count {
                        func r(_ k: Double) -> Double { let x = sin(Double(i) * 12.9898 + k * 78.233) * 43758.5453; return x - x.rounded(.down) }
                        let speed = 18 + r(1) * 34, radius = 1.1 + r(2) * 2.3, drift = 10 + r(3) * 24
                        let y = (t * speed + r(4) * travel).truncatingRemainder(dividingBy: travel) - 12
                        let x = r(5) * size.width + sin(t * (0.35 + r(6) * 0.5) + r(4) * 6.28) * drift
                        // Bigger flakes are nearer, so brighter.
                        let opacity = 0.25 + (radius / 3.4) * 0.45
                        g.fill(Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)), with: .color(.white.opacity(opacity)))
                    }
                }
            }
            .allowsHitTesting(false)
            .ignoresSafeArea(edges: fillsScreen ? .all : [])
            .accessibilityHidden(true)
        }
    }
}

// MARK: - Home

/// The countdown, with a string of lights along the top.
struct ChristmasBanner: View {
    var body: some View {
        let (title, line) = Self.words(FestiveStore.shared.today)
        VStack(alignment: .leading, spacing: 6) {
            ChristmasLights().frame(height: 14)
            Text(title).font(.display(22, weight: .semibold)).foregroundStyle(Color.ink)
            Text(line).font(.system(size: 14)).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
                .padding(.trailing, 48)
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            LinearGradient(colors: [Studio.on ? Color.surface : Color.accent.opacity(0.22), Color.surface], startPoint: .topLeading, endPoint: .bottomTrailing)
                .clipShape(RoundedRectangle(cornerRadius: Radius.xl, style: .continuous))
        }
        .overlay(RoundedRectangle(cornerRadius: Radius.xl, style: .continuous).strokeBorder(Studio.on ? Color.clear : Color.edgeSoft, lineWidth: 1))
        .overlay(alignment: .bottomTrailing) { Text("🎄").font(.system(size: 40)).padding(12).accessibilityHidden(true) }
        .padding(.horizontal, Spacing.page)
        .accessibilityElement(children: .combine)
    }

    static func words(_ today: Date) -> (String, String) {
        let cal = Calendar.current
        let parts = cal.dateComponents([.year, .month, .day], from: today)
        let year = parts.year ?? 2026, month = parts.month ?? 12, day = parts.day ?? 1
        if month == 1 { return ("🎆 Happy New Year!", "Christmas is packed away soon. Snow stays until the 6th.") }
        switch day {
        case 24: return ("🎅 Santa's on his way tonight!", "Leave out the cookies. Something cosy is waiting below.")
        case 25: return ("🎁 Merry Christmas!", "From everyone at Pier. Enjoy the day.")
        case 26...31: return ("⛄ Happy holidays", "The best time of year for a film under a blanket.")
        default:
            let christmas = cal.date(from: DateComponents(year: year, month: 12, day: 25)) ?? today
            let sleeps = cal.dateComponents([.day], from: cal.startOfDay(for: today), to: christmas).day ?? 0
            return ("🎄 \(sleeps) sleep\(sleeps == 1 ? "" : "s") until Christmas", "Santa is checking his list. Here's something festive while you wait.")
        }
    }
}

/// A string of bulbs that twinkle in turn.
struct ChristmasLights: View {
    @ReducedMotion private var reduceMotion
    private let colors: [Color] = [.oklch(0.68, 0.21, 25), .oklch(0.78, 0.16, 145), .oklch(0.85, 0.15, 85), .oklch(0.72, 0.13, 240)]

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.5, paused: reduceMotion)) { context in
            let tick = Int(context.date.timeIntervalSinceReferenceDate * 2)
            GeometryReader { geo in
                let count = max(4, Int(geo.size.width / 22))
                ZStack {
                    Path { p in
                        p.move(to: CGPoint(x: 0, y: 3))
                        for i in 0..<count { p.addQuadCurve(to: CGPoint(x: CGFloat(i + 1) * geo.size.width / CGFloat(count), y: 3), control: CGPoint(x: (CGFloat(i) + 0.5) * geo.size.width / CGFloat(count), y: 9)) }
                    }
                    .stroke(Color.inkSubtle.opacity(0.5), lineWidth: 1)
                    ForEach(0..<count, id: \.self) { i in
                        let lit = reduceMotion || (i + tick) % 3 != 0
                        Capsule().fill(colors[i % colors.count])
                            .frame(width: 6, height: 9)
                            .shadow(color: colors[i % colors.count].opacity(lit ? 0.9 : 0), radius: 4)
                            .opacity(lit ? 1 : 0.35)
                            .position(x: (CGFloat(i) + 0.5) * geo.size.width / CGFloat(count), y: 10)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Christmas films everyone knows, by IMDb id; posters come from the same image service as Cinemeta's.
enum ChristmasMovies {
    private static let list: [(String, String, String)] = [
        ("tt0099785", "Home Alone", "1990"), ("tt0319343", "Elf", "2003"), ("tt0338348", "The Polar Express", "2004"),
        ("tt0170016", "How the Grinch Stole Christmas", "2000"), ("tt4729430", "Klaus", "2019"), ("tt0111070", "The Santa Clause", "1994"),
        ("tt0097958", "National Lampoon's Christmas Vacation", "1989"), ("tt0107688", "The Nightmare Before Christmas", "1993"),
        ("tt1430607", "Arthur Christmas", "2011"), ("tt0104940", "The Muppet Christmas Carol", "1992"), ("tt0085334", "A Christmas Story", "1983"),
        ("tt0104431", "Home Alone 2: Lost in New York", "1992"), ("tt2709692", "The Grinch", "2018"), ("tt0314331", "Love Actually", "2003"),
        ("tt0457939", "The Holiday", "2006"), ("tt0116705", "Jingle All the Way", "1996"), ("tt0038650", "It's a Wonderful Life", "1946"),
        ("tt0039628", "Miracle on 34th Street", "1947"), ("tt0087363", "Gremlins", "1984"), ("tt0096061", "Scrooged", "1988"),
        ("tt1067106", "A Christmas Carol", "2009"), ("tt0095016", "Die Hard", "1988"),
    ]

    static let metas: [MetaItem] = list.map { id, name, year in
        var item = MetaItem(id: id, type: "movie", name: name)
        item.poster = "https://images.metahub.space/poster/medium/\(id)/img"
        item.releaseInfo = year
        item.imdbId = id
        return item
    }
}

// MARK: - Settings

struct FestiveSettingsSection: View {
    @State private var festive = FestiveStore.shared
    @State private var rails = HomeRailsStore.shared

    var body: some View {
        Section {
            Toggle("Christmas colours", isOn: ThemeStore.shared.isStudio ? $festive.studioTheme : $festive.theme)
            Toggle("Falling snow", isOn: $festive.snow)
            Toggle("Countdown and Christmas films on Home", isOn: $rails.showChristmas)
        } header: {
            SettingsHeader("Christmas")
        } footer: {
            Text(festive.isSeason
                 ? "On from 1 December to 6 January. Your own theme comes back by itself afterwards."
                 : "Comes back on 1 December.")
        }
        .harborRows()
        .disabled(!festive.isSeason)
    }
}
