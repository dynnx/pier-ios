import SwiftUI

struct MangaDownloadsRoute: Hashable {}
struct MangaSourceRoute: Hashable { var server: MangaServer }
/// Looks for a title in every source by a name that can be changed.
struct MangaNameRoute: Hashable { var title: String; var isComic = false }

/// Where to read a title: every source, whether it has it, and how far it goes. Tapping one switches to its chapters.
struct MangaSourcesSection: View {
    let model: MangaSourcesModel
    let picked: String?
    let pick: (MangaSummary) -> Void
    /// nil where there is no room to go looking for more.
    let addSources: (() -> Void)?
    let title: String

    var body: some View {
        if !Studio.on { classic } else if addSources == nil { rows } else { dropdown }
    }

    private var nobodyHasIt: Bool { model.isSettled && !model.rows.isEmpty && !model.rows.contains { $0.hit != nil } }

    // MARK: Studio

    /// "Read from MangaDex" with every source in its menu.
    private var dropdown: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Menu {
                    Section("Read from") {
                        ForEach(model.rows) { row in
                            Button { if let hit = row.hit { pick(hit) } } label: {
                                Text(row.server.name)
                                Text(status(row))
                                if row.server.id == picked { Image(systemName: "checkmark") }
                            }
                            .disabled(row.hit == nil)
                        }
                    }
                    Section {
                        NavigationLink(value: MangaNameRoute(title: title)) { Label("Search by another name", systemImage: "magnifyingglass") }
                        if let addSources { Button(action: addSources) { Label("Add sources", systemImage: "plus") } }
                    }
                } label: {
                    if let name = model.rows.first(where: { $0.id == picked })?.server.name ?? picked.flatMap({ MangaStore.shared.server($0)?.name }) {
                        StudioMenuLabel(title: name, prefix: "Read from")
                    } else { StudioMenuLabel(title: "Sources") }
                }
                .accessibilityLabel("Source")
                .accessibilityValue(model.rows.first { $0.id == picked }?.server.name ?? "")
                if !model.isSettled { ProgressView().controlSize(.small) }
                Spacer(minLength: 0)
                if let row = model.rows.first(where: { $0.id == picked }) {
                    Text(status(row)).font(.studio(Studio.metaSize)).monospacedDigit().foregroundStyle(Color.inkSubtle).lineLimit(1)
                }
            }
            if MangaStore.shared.servers.isEmpty {
                if let addSources { Button("Add a source", action: addSources).buttonStyle(.studio(.secondary)) }
            } else if nobodyHasIt {
                Text("None of your sources has this one under its usual names. Add another source, or search by another name from the menu above.")
                    .font(.studio(Studio.metaSize)).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Spacing.page)
    }

    /// Every source as a row, for a sheet.
    private var rows: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 0) {
                ForEach(model.rows) { row in
                    let isPicked = row.server.id == picked
                    Button { if let hit = row.hit { pick(hit) } } label: {
                        StudioRow(title: row.server.name, detail: status(row)) { EmptyView() } trailing: {
                            if row.state == .looking { ProgressView().controlSize(.small) }
                            else if isPicked { Image(systemName: "checkmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.ink) }
                        }
                        .opacity(row.hit == nil && !isPicked ? 0.5 : 1)
                        .padding(.horizontal, 16)
                    }
                    .buttonStyle(StudioDimStyle())
                    .disabled(row.hit == nil)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(row.server.name), \(status(row))")
                    .accessibilityAddTraits(isPicked ? [.isButton, .isSelected] : .isButton)
                }
            }
            .padding(.vertical, 4)
            .studioGroup()
            if nobodyHasIt {
                Text("None of your sources has this one under its usual names.").font(.studio(Studio.metaSize)).foregroundStyle(Color.inkMuted)
            }
        }
        .padding(.horizontal, Spacing.page)
    }

    // MARK: Classic

    private var classic: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Sources").font(.display(21, weight: .medium)).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
                if !model.isSettled { ProgressView().controlSize(.small) }
                Spacer()
                if let addSources { Menu {
                    NavigationLink(value: MangaNameRoute(title: title)) { Label("Search by another name", systemImage: "magnifyingglass") }
                    Button(action: addSources) { Label("Add sources", systemImage: "plus") }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 15, weight: .medium)).foregroundStyle(Color.inkMuted)
                        .frame(width: 44, height: 44, alignment: .trailing).contentShape(Rectangle())
                }
                .accessibilityLabel("Source options") }
            }
            if MangaStore.shared.servers.isEmpty {
                if let addSources { Button("Add a source", action: addSources).buttonStyle(.bordered) }
            } else {
                VStack(spacing: 0) {
                    ForEach(model.rows) { row in
                        if row.id != model.rows.first?.id { Rectangle().fill(Color.edgeSoft).frame(height: 1).padding(.leading, 46) }
                        line(row)
                    }
                }
                .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous).strokeBorder(Color.edgeSoft, lineWidth: 1))
                if model.isSettled, !model.rows.isEmpty, !model.rows.contains(where: { $0.hit != nil }) {
                    Text("None of your sources has this one under its usual names." + (addSources == nil ? "" : " Add another source, or search by another name from the ⋯ menu."))
                        .font(.footnote).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, Spacing.page)
    }

    private func line(_ row: MangaSourcesModel.Row) -> some View {
        let isPicked = row.server.id == picked
        return Button { if let hit = row.hit { pick(hit) } } label: {
            HStack(spacing: 12) {
                Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18)).foregroundStyle(isPicked ? Color.accent : Color.inkSubtle).opacity(row.hit == nil && !isPicked ? 0.35 : 1)
                Text(row.server.name).font(.system(size: 16, weight: .medium)).foregroundStyle(row.hit == nil && !isPicked ? Color.inkSubtle : Color.ink).lineLimit(1)
                Spacer(minLength: 8)
                Text(status(row)).font(.system(size: 13)).monospacedDigit().foregroundStyle(Color.inkMuted).lineLimit(1)
            }
            .padding(.horizontal, 14).frame(minHeight: 48).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(row.hit == nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.server.name), \(status(row))")
        .accessibilityAddTraits(isPicked ? [.isButton, .isSelected] : .isButton)
    }

    private func status(_ row: MangaSourcesModel.Row) -> String {
        switch row.state {
        case .looking: "Looking…"
        case .missing: "Doesn't have it"
        case .failed: "Not answering"
        case .found where MangaStore.shared.shuffledServers.contains(row.id): "Pages out of order"
        case .found(_, let count, let latest, let code) where MangaStore.shared.prefs.language != "en":
            MangaFormat.languageName(code) + " · \(count) ch." + (latest > 0 ? " · up to \(MangaFormat.number(String(latest)) ?? "")" : "")
        case .found(_, let count, let latest, _):
            count == 1 ? "1 chapter" : "\(count) chapters" + (latest > 0 ? " · up to \(MangaFormat.number(String(latest)) ?? "")" : "")
        }
    }
}

/// Publishers' own apps and sites for a title.
struct OfficialMangaLinks: View {
    let links: [AniListEntry.Link]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Read officially").font(.display(Studio.on ? Studio.sectionSize : 18, weight: .medium)).foregroundStyle(Color.ink)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(links) { link in
                        if let url = URL(string: link.url) {
                            Link(destination: url) {
                                Label(link.site, systemImage: "arrow.up.right")
                                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.ink)
                                    .padding(.horizontal, 14).frame(height: 40)
                                    .background(Color.elevated, in: Capsule())
                                    .frame(minHeight: 44)
                            }
                        }
                    }
                }
            }
            .scrollClipDisabled()
        }
    }
}

/// Manga under the search tab's film and series results.
struct MangaResultsRail: View {
    let query: String
    @State private var items: [MangaItem] = []

    var body: some View {
        Group {
            if items.isEmpty { Color.clear.frame(height: 1) } else {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: "Manga")
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: Spacing.rail) { ForEach(items.prefix(30)) { MangaItemLink(item: $0, width: 118) } }
                            .padding(.horizontal, Spacing.page)
                    }
                    .scrollClipDisabled()
                }
            }
        }
        .task(id: query) {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            let asked = query
            do { try await MangaCatalog.search(asked) { if asked == query { items = $0 } } } catch { if !Task.isCancelled { items = [] } }
        }
    }
}

/// Comics under the search tab's results, from every comics source at once, each with its source's name.
struct ComicsResultsRail: View {
    let query: String
    @State private var items: [MangaSummary] = []
    private let store = MangaStore.shared

    var body: some View {
        Group {
            if items.isEmpty { Color.clear.frame(height: 1) } else {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: "Comics")
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: Spacing.rail) {
                            ForEach(items.prefix(40)) { m in
                                NavigationLink(value: m) { MangaCard(manga: m, width: 118, caption: store.server(m.serverId)?.name) }.buttonStyle(.pressScale)
                            }
                        }
                        .padding(.horizontal, Spacing.page)
                    }
                    .scrollClipDisabled()
                }
            }
        }
        .task(id: query) {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            let asked = query
            var answered = false
            await Comics.search(asked) { if asked == query { items = $0; answered = true } }
            if !Task.isCancelled, !answered { items = [] }
        }
    }
}

/// What one source answers to a search, said in words when that is nothing.
struct MangaSearchRail: View {
    let query: String
    let source: MangaServer
    @State private var status: String?
    @State private var items: [MangaSummary] = []

    var body: some View {
        Group {
            if !items.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: source.name)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: Spacing.rail) {
                            ForEach(items) { m in
                                NavigationLink(value: m) { MangaCard(manga: m, width: 118) }.buttonStyle(.pressScale)
                            }
                        }
                        .padding(.horizontal, Spacing.page)
                    }
                    .scrollClipDisabled()
                }
            } else if let status {
                VStack(alignment: .leading, spacing: 6) {
                    SectionHeader(title: source.name)
                    Text(status).font(.footnote).foregroundStyle(Color.inkMuted).padding(.horizontal, Spacing.page)
                }
            } else {
                Color.clear.frame(height: 1)
            }
        }
        .task(id: query) {
            if items.isEmpty { status = "Searching…" }
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, let client = MangaStore.shared.client(for: source.id) else { return }
            let asked = query
            let box = MangaHits()
            var failure: String?
            do {
                try await client.searchEverySource(asked) { chunk in
                    await box.add(chunk)
                    let all = await box.items
                    await MainActor.run { if asked == query { items = Array(all.prefix(24)) } }
                }
            } catch { failure = error.localizedDescription }
            guard !Task.isCancelled, await box.items.isEmpty else { return }
            items = []
            status = failure ?? "Nothing by that name."
        }
    }
}

/// Every source searched by a name of the reader's choosing, for titles filed under an unusual one.
struct MangaOtherSourcesView: View {
    @State var title: String
    var isComic = false
    private let store = MangaStore.shared

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Spacing.section) {
                if Studio.on { ReadingSearchField(prompt: "Title", text: $title).padding(.horizontal, Spacing.page).padding(.bottom, -18) }
                if !isComic {
                    Text("Your place on AniList and MyAnimeList carries over. Chapters marked as read only on this \(CastHere.name) don't.")
                        .font(.footnote).foregroundStyle(Color.inkMuted).padding(.horizontal, Spacing.page)
                }
                ForEach(isComic ? store.comicSources : store.mangaSources) { MangaSearchRail(query: title, source: $0) }
            }
            .padding(.vertical, 12)
        }
        .harborBackground()
        .navigationTitle("Search by name")
        .navigationBarTitleDisplayMode(.inline)
        .readingSearchable($title, prompt: "Title")
    }
}

/// Everything saved for offline reading, by title.
struct MangaDownloadsView: View {
    private let downloads = MangaDownloads.shared
    @State private var reading: MangaReaderRequest?

    var body: some View {
        @Bindable var store = MangaStore.shared
        List {
            if downloads.waiting > 0 {
                Section {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Downloading \(downloads.waiting) \(downloads.waiting == 1 ? "chapter" : "chapters")")
                        Spacer()
                        Button("Stop", role: .destructive) { downloads.cancelAll() }.buttonStyle(.borderless)
                    }
                }
                .readingRows()
            }
            Section {
                Picker("Save ahead", selection: $store.prefs.keepSaved) {
                    Text("Off").tag(0)
                    ForEach([1, 3, 5, 10], id: \.self) { Text($0 == 1 ? "Next chapter" : "Next \($0) chapters").tag($0) }
                }
                Toggle("Delete once read", isOn: $store.prefs.deleteRead)
            } footer: {
                Text("Saving ahead fetches the next chapters of what you're reading whenever you finish one" + (DownloadStore.shared.wifiOnly ? ", on Wi-Fi only." : "."))
            }
            .readingRows()
            ForEach(downloads.titles, id: \.manga.id) { title in
                let list = title.chapters.sorted { ($0.chapter.chapter.flatMap(Double.init) ?? 0) < ($1.chapter.chapter.flatMap(Double.init) ?? 0) }
                if Studio.on {
                    Section { ForEach(list) { saved($0) } } header: { titleHeader(title.manga, list.count) }.readingRows()
                } else {
                    Section(title.manga.title) { ForEach(list) { saved($0) } }
                }
            }
        }
        .harborList()
        .overlay {
            if downloads.titles.isEmpty, downloads.waiting == 0 {
                EmptyStateView(symbol: "arrow.down.circle", title: "No saved chapters",
                               message: "Use the download button on a manga's page to read it without a connection.")
                    .allowsHitTesting(false)
            }
        }
        .navigationTitle("Downloaded chapters")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !downloads.saved.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { Text(downloads.totalBytes.byteString).font(.footnote).foregroundStyle(Color.inkSubtle) }
            }
        }
        .fullScreenCover(item: $reading) { MangaReaderView(request: $0) }
    }

    private func saved(_ s: MangaDownloads.Saved) -> some View {
        Button { reading = MangaReaderRequest(manga: s.manga, chapterId: s.id) } label: {
            LabeledContent(s.chapter.label) { Text(s.bytes.byteString) }.foregroundStyle(Color.ink)
        }
        .swipeActions { Button("Delete", role: .destructive) { downloads.remove(s.id) } }
    }

    private func titleHeader(_ manga: MangaSummary, _ count: Int) -> some View {
        HStack(spacing: 12) {
            MangaCover(url: manga.cover, title: "", radius: Radius.sm).frame(width: 36, height: 54)
            VStack(alignment: .leading, spacing: 2) {
                Text(manga.title).font(.studio(16, .semibold)).foregroundStyle(Color.ink).lineLimit(2)
                Text(count == 1 ? "1 chapter" : "\(count) chapters").font(.studio(Studio.metaSize)).foregroundStyle(Color.inkSubtle)
            }
        }
        .textCase(nil).padding(.bottom, 6)
    }
}
