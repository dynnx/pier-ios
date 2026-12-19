import SwiftUI

/// "Your year", worked out on this phone from the watch history Harbor already keeps for this profile.
/// Harbor only saves where you stopped, not how long you watched, so the hours are an estimate:
/// finished films count as 105 minutes, finished episodes as 42, plus any resume points. Nothing is sent anywhere.
struct YearReview {
    var year: Int
    var titles = 0
    var movies = 0
    var shows = 0
    var episodes = 0
    var hours = 0.0
    var top: [(name: String, hours: Double)] = []
    var busiestMonth: String?
    var chaptersRead = 0
    var teams: [String] = []
    var isEmpty: Bool { titles == 0 }

    @MainActor static func make(year: Int) -> YearReview {
        var r = YearReview(year: year)
        let calendar = Calendar.current
        var perMonth: [Int: Int] = [:]
        var rows: [(String, Double)] = []
        for e in LibraryStore.shared.entries.values {
            guard let date = e.lastWatched, calendar.component(.year, from: date) == year else { continue }
            let finished = Double(e.watched.count)
            let each = e.type == "movie" ? 105.0 : 42.0
            let resumed = e.positions.values.reduce(0) { $0 + $1.position } / 60
            let hours = (finished * each + resumed) / 60
            guard hours > 0 else { continue }
            r.titles += 1
            r.hours += hours
            if e.type == "movie" { r.movies += 1 } else { r.shows += 1; r.episodes += e.watched.count }
            rows.append((e.name, hours))
            perMonth[calendar.component(.month, from: date), default: 0] += 1
        }
        r.top = rows.sorted { $0.1 > $1.1 }.prefix(5).map { (name: $0.0, hours: $0.1) }
        if let m = perMonth.max(by: { $0.value < $1.value })?.key { r.busiestMonth = calendar.monthSymbols[m - 1] }
        r.chaptersRead = MangaStore.shared.readChapters.values.reduce(0) { $0 + $1.count }
        r.teams = SportsFavoritesStore.shared.teams.prefix(4).map(\.name)
        return r
    }
}

struct YearInReviewView: View {
    @State private var review = YearReview.make(year: Calendar.current.component(.year, from: Date()))

    var body: some View {
        Form {
            if review.isEmpty {
                Section { Text("Nothing watched yet this year. Watch something and it shows up here.").foregroundStyle(Color.inkMuted) }
                    .harborRows()
            } else {
                Section {
                    row("About", String(format: review.hours >= 10 ? "%.0f hours" : "%.1f hours", review.hours), "clock.fill")
                    row("Movies", "\(review.movies)", "film.fill")
                    row("Shows", "\(review.shows) (\(review.episodes) episodes)", "play.rectangle.fill")
                    if let m = review.busiestMonth { row("Busiest month", m, "calendar") }
                } header: {
                    SettingsHeader("Watching")
                }
                .harborRows()
                Section {
                    ForEach(Array(review.top.enumerated()), id: \.offset) { i, t in
                        row("\(i + 1). \(t.name)", String(format: "%.1f h", t.hours), i == 0 ? "trophy.fill" : "film.stack")
                    }
                } header: {
                    SettingsHeader("Most watched")
                }
                .harborRows()
            }
            if review.chaptersRead > 0 || !review.teams.isEmpty {
                Section {
                    if review.chaptersRead > 0 { row("Manga chapters read", "\(review.chaptersRead) (all time)", "book.fill") }
                    if !review.teams.isEmpty { row("Your teams", review.teams.joined(separator: ", "), "sportscourt.fill") }
                } header: {
                    SettingsHeader("Also")
                }
                .harborRows()
            }
            Section { EmptyView() } footer: {
                Text("Worked out only from what this \(CastHere.name) has saved; nothing leaves it. Hours are an estimate because Pier keeps where you stopped, not how long you watched.")
            }
        }
        .formStyle(.grouped)
        .harborList()
        .navigationTitle("Your \(String(review.year))")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ title: String, _ value: String, _ symbol: String) -> some View {
        HStack(spacing: 12) {
            if Studio.on {
                SettingsStudioSymbol(symbol: symbol)
            } else {
                Image(systemName: symbol).foregroundStyle(Color.accent).frame(width: 26).accessibilityHidden(true)
            }
            Text(title).font(Studio.on ? .studio(16, .medium) : nil).foregroundStyle(Color.ink).lineLimit(1)
            Spacer(minLength: 8)
            Text(value).font(Studio.on ? .studio(Studio.bodySize) : nil).foregroundStyle(Color.inkMuted).multilineTextAlignment(.trailing)
        }
    }
}
