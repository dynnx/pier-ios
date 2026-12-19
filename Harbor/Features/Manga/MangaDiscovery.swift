import Charts
import SwiftUI
import Observation

/// "Picked for you": what readers of the same titles also liked.
@MainActor
@Observable
final class MangaPicks {
    private(set) static var shared = MangaPicks()
    static func useActiveProfile() { shared = MangaPicks() }
    private struct Saved: Codable { var from: [Int]; var entries: [AniListEntry] }
    private var all: [AniListEntry]
    @ObservationIgnored private var from: [Int]
    @ObservationIgnored private var isLoading = false
    private static var key: String { ProfileSpace.current.vault("manga-picks") + (ParentalStore.shared.allowsAdult ? "-all" : "") }

    private init() {
        let saved = AnimeDiskCache.load(Saved.self, Self.key, maxAge: 3 * 86_400)
        all = saved?.entries ?? []
        from = saved?.from ?? []
    }

    /// Without what has been started, listed or favourited since.
    var entries: [AniListEntry] { all.isEmpty ? [] : all.filter { [taken = Self.taken] in !taken.contains($0.id) } }

    private static var taken: Set<Int> {
        let store = MangaStore.shared, tracking = MangaTracking.shared
        return Set((store.progress.map(\.id) + store.favorites.map(\.id)).compactMap { tracking.anilistId($0) } + AniListLibrary.shared.manga.map(\.id))
    }

    /// The titles to go by: what was read last, favourites, then what the AniList scores say was liked.
    private static var seeds: [Int] {
        let store = MangaStore.shared, tracking = MangaTracking.shared
        let liked = AniListLibrary.shared.manga.filter { $0.status != .dropped && ($0.score >= 7 || $0.status == .current) }.sorted { $0.score > $1.score }
        var seen = Set<Int>()
        let ids = store.progress.prefix(6).compactMap { tracking.anilistId($0.id) } + store.favorites.prefix(6).compactMap { tracking.anilistId($0.id) } + liked.prefix(6).map(\.id)
        return Array(ids.filter { seen.insert($0).inserted }.prefix(10))
    }

    func refresh() async {
        let seeds = Self.seeds
        guard !seeds.isEmpty else { all = []; return }
        guard !isLoading, Set(seeds) != Set(from) || all.isEmpty else { return }
        isLoading = true
        defer { isLoading = false }
        guard let found = try? await AniListStore.shared.recommended(from: seeds, leaving: Self.taken) else { return }
        all = Array(found.prefix(40))
        from = seeds
        AnimeDiskCache.save(Saved(from: seeds, entries: all), Self.key)
    }
}

/// Titles with chapters that came out since the last look.
struct MangaUpdatesRail: View {
    var side = ReadingSide.manga
    private let updates = MangaUpdates.shared

    var body: some View {
        let fits = Comics.shared.sorter(side)
        let items = updates.unread.filter { fits($0.manga) }
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "New chapters", subtitle: updates.checkedAt.map { "Checked " + $0.formatted(.relative(presentation: .named)) })
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: Spacing.rail) {
                        ForEach(items.prefix(30)) { u in
                            NavigationLink(value: u.manga) {
                                MangaCard(manga: u.manga, width: 118, caption: u.chapters.last?.label)
                                    .overlay(alignment: .topTrailing) {
                                        if Studio.on {
                                            StudioArtPill(text: u.chapters.count == 1 ? "New" : "\(u.chapters.count) new").padding(6).accessibilityHidden(true)
                                        } else { Text(u.chapters.count == 1 ? "NEW" : "\(u.chapters.count) NEW")
                                            .font(.system(size: 10, weight: .bold)).foregroundStyle(Color.onAccent)
                                            .padding(.horizontal, 7).padding(.vertical, 4)
                                            .background(Color.accent, in: Capsule())
                                            .padding(6)
                                            .accessibilityHidden(true) }
                                    }
                            }
                            .buttonStyle(.pressScale)
                            .contextMenu {
                                Button { withAnimation(.harbor()) { updates.dismiss(u) } } label: { Label("Not now", systemImage: "eye.slash") }
                            }
                        }
                    }
                    .padding(.horizontal, Spacing.page)
                }
                .scrollClipDisabled()
            }
        }
    }
}

/// Puts several wishes together: genres, where it is from, whether it is finished, how well it is rated.
struct MangaFilterSheet: View {
    @State private var filter: MangaFilter
    private let apply: (MangaFilter) -> Void
    @Environment(\.dismiss) private var dismiss

    init(_ current: MangaFilter, apply: @escaping (MangaFilter) -> Void) {
        var f = current
        if !f.isCustom {
            f.recent = false
            f.symbol = nil
            f.title = MangaFilter.customTitle
        }
        _filter = State(initialValue: f)
        self.apply = apply
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Sort by", selection: $filter.sort) { ForEach(MangaFilter.sorts, id: \.value) { Text($0.title).tag($0.value) } }
                } header: {
                    SettingsHeader("Order")
                }
                .readingRows()
                Section {
                    FlowLayout(spacing: 8) {
                        ForEach(MangaFilter.genreNames, id: \.self) { g in
                            Chip(title: g, isSelected: filter.genres.contains(g)) {
                                if filter.genres.contains(g) { filter.genres.removeAll { $0 == g } } else { filter.genres.append(g) }
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
                } header: {
                    SettingsHeader("Genres")
                } footer: {
                    if filter.genres.count > 1 { Text("Shows titles that have all \(filter.genres.count).") }
                }
                Section {
                    Picker("From", selection: $filter.country) {
                        Text("Anywhere").tag(String?.none)
                        Text("Japan (manga)").tag(String?.some("JP"))
                        Text("Korea (manhwa)").tag(String?.some("KR"))
                        Text("China (manhua)").tag(String?.some("CN"))
                    }
                    Picker("Status", selection: $filter.status) {
                        Text("Any").tag(String?.none)
                        Text("Finished").tag(String?.some("FINISHED"))
                        Text("Still coming out").tag(String?.some("RELEASING"))
                    }
                    Picker("Rating", selection: $filter.minScore) {
                        Text("Any").tag(0)
                        ForEach([60, 70, 75, 80, 85], id: \.self) { Text("\($0)% or better").tag($0) }
                    }
                }
                .readingRows()
            }
            .formStyle(.grouped)
            .harborList()
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Reset") { filter = MangaFilter(title: MangaFilter.customTitle) } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Show") {
                        // Nothing asked for is the plain list.
                        apply(filter == MangaFilter(title: MangaFilter.customTitle) ? .popular : filter)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationBackground(Color.canvas)
    }
}

struct MangaHistoryRoute: Hashable {}

/// What was read, how much of it, and when.
struct MangaHistoryView: View {
    @State private var query = ""
    @State private var reading: MangaReaderRequest?
    private let store = MangaStore.shared

    private struct Day: Identifiable { let date: Date; let count: Int; var id: Date { date } }

    private var week: [Day] {
        let cal = Calendar.current, today = cal.startOfDay(for: Date())
        return (0..<14).reversed().compactMap { back in
            cal.date(byAdding: .day, value: -back, to: today).map { Day(date: $0, count: store.readingLog[MangaStore.dayKey($0)] ?? 0) }
        }
    }

    var body: some View {
        let text = query.trimmingCharacters(in: .whitespaces)
        let rows = store.progress.filter { text.isEmpty || $0.title.localizedCaseInsensitiveContains(text) }
        List {
            if text.isEmpty, !store.progress.isEmpty {
                Section {
                    HStack(spacing: 0) {
                        figure("\(store.readChapters.values.reduce(0) { $0 + $1.count })", "chapters read")
                        figure("\(store.progress.count)", store.progress.count == 1 ? "title" : "titles")
                        figure("\(store.readingStreak)", store.readingStreak == 1 ? "day in a row" : "days in a row")
                    }
                    if !store.readingLog.isEmpty {
                        Chart(week) { day in
                            BarMark(x: .value("Day", day.date, unit: .day), y: .value("Chapters", day.count), width: .ratio(0.6))
                                .foregroundStyle(Color.accent).cornerRadius(4)
                        }
                        .chartXAxis { AxisMarks(values: .stride(by: .day, count: 3)) { AxisValueLabel(format: .dateTime.day().month(.abbreviated)) } }
                        .chartYAxis { AxisMarks(values: .automatic(desiredCount: 3)) { AxisGridLine().foregroundStyle(Color.edgeSoft); AxisValueLabel() } }
                        .frame(height: 130)
                        .padding(.vertical, 6)
                        .accessibilityLabel("Chapters finished per day, last two weeks")
                    }
                }
                .harborRows()
            }
            Section {
                ForEach(rows) { e in
                    Group {
                        if TVMangaLink.needsSource(e.id) { NavigationLink(value: e.summary) { row(e) } }
                        else { Button { reading = MangaReaderRequest(manga: e.summary, chapterId: nil) } label: { row(e) } }
                    }
                        .harborRows()
                        .swipeActions { Button("Remove", role: .destructive) { store.removeProgress(e.id) } }
                        .contextMenu { NavigationLink(value: e.summary) { Label("Open title", systemImage: "book") } }
                }
            } header: {
                if Studio.on { SettingsHeader(text.isEmpty ? "History" : "Results") } else { Text(text.isEmpty ? "History" : "Results") }
            }
        }
        .harborList()
        .overlay {
            if store.progress.isEmpty {
                EmptyStateView(symbol: "clock", title: "Nothing read yet", message: "Titles you open in the reader are listed here.")
            }
        }
        .searchable(text: $query, prompt: "Search your history")
        .navigationTitle("Your reading")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(item: $reading) { MangaReaderView(request: $0) }
    }

    private func figure(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.display(26, weight: .semibold)).monospacedDigit().foregroundStyle(Color.ink)
            Text(label).font(.system(size: 12)).foregroundStyle(Color.inkMuted)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func row(_ e: MangaProgressEntry) -> some View {
        HStack(spacing: Studio.on ? 14 : 12) {
            MangaCover(url: e.cover, title: "", radius: Radius.sm).frame(width: 44, height: 66)
            VStack(alignment: .leading, spacing: 3) {
                Text(e.title).font(.system(size: 16, weight: .medium)).foregroundStyle(Color.ink).lineLimit(2)
                Text(e.chapterLabel + (e.completed == true ? " · read" : " · p. \(e.page)/\(max(e.totalPages, e.page))")).font(.system(size: 13)).foregroundStyle(Color.inkMuted)
                Text(Date(timeIntervalSince1970: e.updatedAt / 1000).formatted(.relative(presentation: .named))).font(.system(size: 12)).foregroundStyle(Color.inkSubtle)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
