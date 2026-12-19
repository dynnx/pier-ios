import SwiftUI

/// Library → Audiobooks: audiobooks and podcasts from the person's Audiobookshelf servers.
struct AudiobooksView: View {
    struct Shelf: Hashable, Identifiable { var server: OwnServer; var library: AudioLibrary; var id: String { server.id + library.id } }

    @State private var shelves: [Shelf] = []
    @State private var shelf: Shelf?
    @State private var progress: [AudioTitle] = []
    @State private var items: [AudioTitle] = []
    @State private var page = 0
    @State private var hasMore = false
    @State private var isLoading = true
    @State private var error: String?
    @State private var query = ""
    @State private var opened: AudioTitle?
    @State private var showsPlayer = false
    @State private var run = 0
    private let servers = OwnServerStore.shared
    private var player: AudiobookPlayer { .shared }

    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 160), spacing: Spacing.rail, alignment: .top)]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                if !continuing.isEmpty { continueRail }
                if shelves.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(shelves) { s in
                                Chip(title: servers.audioServers.count > 1 ? "\(s.library.name) · \(s.server.name)" : s.library.name, isSelected: s == shelf) { shelf = s }
                            }
                        }
                        .padding(.horizontal, Spacing.page)
                    }
                }
                if shelf != nil { searchField.padding(.horizontal, Spacing.page) }
                LazyVGrid(columns: columns, spacing: 20) {
                    ForEach(items) { t in
                        Button { Haptics.tap(); opened = t } label: { BookCard(title: t.title, detail: t.author, cover: t.cover, fraction: player.place(of: t).map(fraction), ratio: 1) }
                            .buttonStyle(.pressScale)
                            .onAppear { if hasMore, t.id == items.last?.id { Task { await more() } } }
                    }
                }
                .padding(.horizontal, Spacing.page)
                if Studio.on, isLoading, items.isEmpty { ReadingGridSkeleton(ratio: 1, count: 6).padding(.horizontal, Spacing.page) }
                else if isLoading { ProgressView().frame(maxWidth: .infinity).padding(30) }
                else if let error { EmptyStateView(symbol: "exclamationmark.triangle", title: "Couldn't load audiobooks", message: error, actionTitle: "Try again") { Task { await load() } }.frame(maxWidth: .infinity) }
                else if items.isEmpty { EmptyStateView(symbol: "headphones", title: "Nothing here", message: query.isEmpty ? "This library is empty." : "Try another name.").frame(maxWidth: .infinity) }
            }
            .padding(.vertical, 12)
        }
        .scrollDismissesKeyboard(.interactively)
        .task(id: servers.audioServers) { await load() }
        .refreshable { await load() }
        .onChange(of: shelf) { query = ""; Task { await restart() } }
        .sheet(item: $opened) { AudiobookPageView(title: $0).presentationBackground(Color.canvas) }
        .sheet(isPresented: $showsPlayer) { AudiobookPlayerView().presentationBackground(Color.canvas) }
    }

    private func fraction(_ s: SavedListening) -> Double { s.isFinished ? 1 : s.duration > 0 ? s.time / s.duration : 0 }

    /// What is open, then this phone's own list, then what the servers know from other devices.
    private var continuing: [AudioTitle] {
        var out: [AudioTitle] = [], seen = Set<String>()
        for t in [player.title].compactMap({ $0 }) + player.unfinished.map(\.title) + progress where seen.insert(t.serverId + "/" + t.rowId).inserted {
            if servers.server(t.serverId) != nil, player.place(of: t)?.isFinished != true { out.append(t) }
        }
        return Array(out.prefix(20))
    }

    private var continueRail: some View {
        VStack(alignment: .leading, spacing: 12) {
            if Studio.on { StudioSectionTitle("Continue listening") } else {
                Text("Continue listening").font(.display(21, weight: .medium)).foregroundStyle(Color.ink).padding(.horizontal, Spacing.page).accessibilityAddTraits(.isHeader)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: Spacing.rail) {
                    ForEach(continuing, id: \.rowId) { t in
                        Button { Haptics.tap(); player.play(t); showsPlayer = true } label: {
                            BookCard(title: t.episode?.title ?? t.title, detail: t.episode == nil ? t.author : t.title, cover: t.cover, fraction: player.place(of: t).map(fraction), ratio: 1)
                        }
                        .buttonStyle(.pressScale)
                        .frame(width: 130)
                        .contextMenu {
                            Button { opened = t } label: { Label("Details", systemImage: "info.circle") }
                            if let s = player.place(of: t), !player.isCurrent(t) { Button(role: .destructive) { player.forget(s.id) } label: { Label("Remove from this \(CastHere.name)", systemImage: "trash") } }
                        }
                    }
                }
                .padding(.horizontal, Spacing.page)
            }
            .scrollClipDisabled()
        }
    }

    @ViewBuilder private var searchField: some View {
        if Studio.on {
            ReadingSearchField(prompt: "Search \(shelf?.library.name ?? "")", text: $query, onClear: { Task { await restart() } }) { Task { await restart() } }
        } else { classicSearch }
    }

    private var classicSearch: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.inkSubtle).accessibilityHidden(true)
            TextField("Search \(shelf?.library.name ?? "")", text: $query).submitLabel(.search).autocorrectionDisabled().onSubmit { Task { await restart() } }
            if !query.isEmpty {
                Button { query = ""; Task { await restart() } } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.inkSubtle) }.accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
        .background(Color.surface, in: Capsule())
    }

    private func load() async {
        isLoading = true; error = nil
        var found: [Shelf] = [], listening: [AudioTitle] = [], problem: Error?
        for s in servers.audioServers {
            guard let client = servers.audio(s.id) else { continue }
            do {
                found += try await client.libraries().map { Shelf(server: s, library: $0) }
                listening += (try? await client.inProgress()) ?? []
            } catch is CancellationError { return } catch { problem = error }
        }
        shelves = found
        progress = listening
        if found.isEmpty { items = []; isLoading = false; error = problem?.localizedDescription ?? "This server has no libraries this account can see."; return }
        if let shelf, found.contains(shelf) { await restart() } else { shelf = found.first }
    }

    private func restart() async {
        run += 1
        items = []; page = 0; hasMore = false; isLoading = false
        await more()
    }

    private func more() async {
        guard let shelf, let client = servers.audio(shelf.server.id), !isLoading else { return }
        let mine = run, q = query.trimmingCharacters(in: .whitespaces)
        isLoading = true; error = nil
        do {
            let got = q.isEmpty ? try await client.titles(shelf.library, page: page) : (items: try await client.search(q, in: shelf.library), more: false)
            guard mine == run else { return }
            let seen = Set(items.map(\.id))
            items += got.items.filter { !seen.contains($0.id) }
            page += 1; hasMore = got.more
        } catch is CancellationError {} catch { if mine == run { self.error = error.localizedDescription; hasMore = false } }
        if mine == run { isLoading = false }
    }
}

/// One audiobook with its chapters, or a podcast with its episodes.
struct AudiobookPageView: View {
    let title: AudioTitle
    @State private var detail: AudioDetail?
    @State private var error: String?
    @State private var showsPlayer = false
    private var player: AudiobookPlayer { .shared }

    private var shown: AudioTitle { var t = detail?.title ?? title; t.episode = nil; return t }
    private enum Tab: Hashable { case parts, details }
    @State private var tab = Tab.parts

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    // MARK: Studio

    private var studio: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    ReadingPanel(cover: shown.cover, title: shown.title, ratio: 1, lines: panelLines)
                    if !title.isPodcast { listenRow }
                    if let about = shown.about { ReadingSynopsis(text: about) }
                    if let error {
                        VStack(alignment: .leading, spacing: 10) {
                            StatusLine(kind: .failure, text: error)
                            Button("Try again") { Task { await load() } }.buttonStyle(.studio(.secondary))
                        }
                        .padding(.horizontal, Spacing.page)
                    }
                    if detail == nil, error == nil { ReadingRowsSkeleton() }
                    if let detail { parts(detail) }
                }
                .padding(.top, 8).padding(.bottom, 40)
            }
            .toolbar { DoneToolbar() }
            .task { if detail == nil { await load() } }
            .sheet(isPresented: $showsPlayer) { AudiobookPlayerView().presentationBackground(Color.canvas) }
        }
    }

    private var panelLines: [String] {
        let kind = [shown.year, shown.isPodcast ? "Podcast" : "Audiobook", shown.isPodcast ? nil : shown.duration.map(Self.length)].compactMap { $0 }.joined(separator: ", ")
        return [shown.author, kind, shown.narrator.map { "Read by \($0)" }].compactMap { $0 }
    }

    private var listenRow: some View {
        let place = player.place(of: shown)
        let time = place?.time ?? detail?.progress[""]?.time ?? 0
        let whole = place?.duration ?? shown.duration ?? 0
        return VStack(alignment: .leading, spacing: 10) {
            StudioSplitButton(title: hasStarted ? "Continue listening" : "Listen", fill: true) { player.play(shown); showsPlayer = true } menu: {
                Button { listen(shown, at: 0) } label: { Label("From the beginning", systemImage: "backward.end") }
            }
            if hasStarted, whole > 0 {
                HStack(spacing: 12) {
                    ProgressBar(fraction: min(1, time / whole), height: 3, track: Color.raised)
                    Text(Self.length(max(0, whole - time)) + " left").font(.studio(Studio.metaSize)).monospacedDigit().foregroundStyle(Color.inkSubtle)
                }
            }
        }
        .padding(.horizontal, Spacing.page)
    }

    @ViewBuilder private func parts(_ detail: AudioDetail) -> some View {
        let hasParts = !detail.episodes.isEmpty || !detail.chapters.isEmpty
        if hasParts {
            StudioTabs(options: [(Tab.parts, detail.episodes.isEmpty ? "Chapters" : "Episodes"), (Tab.details, "Details")], selection: $tab)
        }
        if !hasParts || tab == .details {
            let t = detail.title
            let lines: [(String, String?)] = [("Author", t.author), ("Read by", t.narrator), ("Series", t.series), ("Released", t.year),
                                              ("Length", t.isPodcast ? nil : t.duration.map(Self.length)),
                                              (detail.episodes.isEmpty ? "Chapters" : "Episodes", hasParts ? "\(detail.episodes.isEmpty ? detail.chapters.count : detail.episodes.count)" : nil)]
            let facts = lines.compactMap { l in l.1.flatMap { $0.isEmpty ? nil : (l.0, $0) } }
            if !facts.isEmpty { ReadingFacts(lines: facts).padding(.horizontal, Spacing.page) }
        } else if !detail.episodes.isEmpty {
            LazyVStack(spacing: 0) { ForEach(detail.episodes) { episode($0, detail.progress[$0.id]).padding(.horizontal, Spacing.page).padding(.vertical, 12) } }
        } else {
            LazyVStack(spacing: 0) {
                ForEach(detail.chapters) { c in
                    Button { listen(shown, at: c.start) } label: {
                        StudioRow(title: c.title, detail: nil) { EmptyView() } trailing: {
                            Text(c.start.clockString).font(.studio(Studio.metaSize)).monospacedDigit().foregroundStyle(Color.inkSubtle)
                        }
                        .padding(.horizontal, Spacing.page).contentShape(Rectangle())
                    }
                    .buttonStyle(StudioDimStyle())
                }
            }
        }
    }

    // MARK: Classic

    private var classic: some View {
        NavigationStack {
            List {
                VStack(spacing: 14) {
                    MangaCover(url: shown.cover, title: shown.title).aspectRatio(1, contentMode: .fit).frame(width: 190)
                    Text(shown.title).font(.display(24, weight: .semibold)).foregroundStyle(Color.ink).multilineTextAlignment(.center)
                    if let author = shown.author { Text(author).foregroundStyle(Color.inkMuted) }
                    let line = [shown.narrator.map { "Read by \($0)" }, shown.isPodcast ? nil : shown.duration.map(Self.length), shown.year].compactMap { $0 }.joined(separator: " · ")
                    if !line.isEmpty { Text(line).font(.footnote).foregroundStyle(Color.inkSubtle).multilineTextAlignment(.center) }
                    if !title.isPodcast {
                        Button { listen(shown) } label: { Label(hasStarted ? "Continue" : "Listen", systemImage: "play.fill") }.buttonStyle(PrimaryPillStyle())
                    }
                    if let about = shown.about { Text(about).font(.callout).foregroundStyle(Color.inkMuted).frame(maxWidth: .infinity, alignment: .leading) }
                    if let error { StatusLine(kind: .failure, text: error); Button("Try again") { Task { await load() } } }
                    if detail == nil, error == nil { ProgressView() }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                if let detail, !detail.episodes.isEmpty {
                    Section { ForEach(detail.episodes) { episode($0, detail.progress[$0.id]) } } header: {
                        SettingsHeader("Episodes")
                    }.harborRows()
                } else if let detail, !detail.chapters.isEmpty {
                    Section {
                        ForEach(detail.chapters) { c in
                            Button { listen(shown, at: c.start) } label: {
                                HStack {
                                    Text(c.title).foregroundStyle(Color.ink)
                                    Spacer()
                                    Text(c.start.clockString).font(.footnote.monospacedDigit()).foregroundStyle(Color.inkSubtle)
                                }
                            }
                        }
                    } header: {
                        SettingsHeader("Chapters")
                    }
                    .harborRows()
                }
            }
            .harborList()
            .toolbar { DoneToolbar() }
            .task { if detail == nil { await load() } }
            .sheet(isPresented: $showsPlayer) { AudiobookPlayerView().presentationBackground(Color.canvas) }
        }
    }

    private var hasStarted: Bool { (player.place(of: shown)?.time ?? detail?.progress[""]?.time ?? 0) > 1 }

    private func listen(_ t: AudioTitle, at start: Double? = nil) {
        Haptics.tap()
        player.play(t, at: start)
        showsPlayer = true
    }

    private func episode(_ e: AudioEpisode, _ p: AudioProgress?) -> some View {
        var t = shown
        t.episode = e
        let ready = t, local = player.place(of: ready)
        let done = local?.isFinished ?? p?.isFinished ?? false
        let part = local.map { $0.duration > 0 ? $0.time / $0.duration : 0 } ?? p?.fraction ?? 0
        return Button { listen(ready) } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(e.title).font(Studio.on ? .studio(Studio.bodySize, .medium) : nil).foregroundStyle(done ? Color.inkSubtle : Color.ink)
                    let line = [e.publishedAt?.formatted(date: .abbreviated, time: .omitted), e.duration.map(Self.length), done ? "Finished" : nil].compactMap { $0 }.joined(separator: " · ")
                    if !line.isEmpty { Text(line).font(.footnote).foregroundStyle(Color.inkMuted) }
                    if part > 0, !done {
                        if Studio.on { ProgressBar(fraction: min(1, part), height: 3, track: Color.raised).frame(maxWidth: 190).padding(.top, 3) }
                        else { ProgressBar(fraction: min(1, part), track: Color.inkSubtle.opacity(0.3)) }
                    }
                }
                Spacer(minLength: 0)
                if Studio.on { Image(systemName: "play.fill").font(.system(size: 13)).foregroundStyle(Color.inkMuted).accessibilityHidden(true) }
                else { Image(systemName: "play.circle").font(.title2).foregroundStyle(Color.accent).accessibilityHidden(true) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static func length(_ s: Double) -> String { Duration.seconds(s).formatted(.units(allowed: [.hours, .minutes], width: .narrow)) }

    private func load() async {
        error = nil
        guard let client = OwnServerStore.shared.audio(title.serverId) else { error = "This server is no longer added."; return }
        do { detail = try await client.detail(title.id) } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }
}
