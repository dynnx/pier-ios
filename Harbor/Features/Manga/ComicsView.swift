import SwiftUI

/// The Comics side of the Manga tab: the reader's own comics, what their servers have, and the free library. A search asks
/// every comics source at once.
struct ComicsView: View {
    let query: String
    @State private var model = MangaBrowseModel()
    @State private var showExtensions = false
    /// Goes up when a site let the reader in, so the sources are asked again.
    @State private var round = 0
    private let store = MangaStore.shared
    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 150), spacing: Spacing.rail, alignment: .top)]

    private var words: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Seanime's extensions can be searched but have no lists of their own.
    private var shelves: [MangaServer] { store.comicSources.filter { $0.id != FreeComicsSource.serverId && !$0.id.hasPrefix(MangaExtensionStore.prefix) } }

    var body: some View {
        SiteCheckRows { round += 1 }
        if !words.isEmpty {
            ForEach(store.comicSources) { MangaSearchRail(query: words, source: $0).id("\($0.id) \(round)") }
            if store.comicSources.isEmpty { empty }
        } else {
            MangaOwnShelf(side: .comics).studioRise(1)
            MangaUpdatesRail(side: .comics).studioRise(2)
            ForEach(shelves) { ComicSourceRail(server: $0).id("\($0.id) \(round)") }
            if store.usesFreeComics { free } else if shelves.isEmpty { empty }
        }
    }

    private var empty: some View {
        EmptyStateView(symbol: "books.vertical", title: "No comics sources", message: "Add an extension that has comics, or turn on Free comics in Sources & language.",
                       actionTitle: "Add extensions") { showExtensions = true }
            .sheet(isPresented: $showExtensions) { MangaExtensionsSheet(kinds: [.comics, .manga]).presentationBackground(Color.canvas) }
    }

    private var free: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: FreeComicsClient.sourceName, subtitle: FreeComicsClient.about)
            if !model.items.isEmpty {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                    ForEach(model.items) { item in
                        NavigationLink(value: item) { MangaCard(manga: item, caption: item.year.map(String.init)) }
                            .buttonStyle(.pressScale)
                            .onAppear { model.loadMoreIfNeeded(after: item) }
                    }
                }
                .padding(.horizontal, Spacing.page)
                if model.isLoadingMore { ProgressView().frame(maxWidth: .infinity).padding(.top, 8) }
            } else if let error = model.error {
                EmptyStateView(symbol: "wifi.exclamationmark", title: "Couldn't load", message: error, actionTitle: "Try again") { model.reload(refresh: true) }
            } else if model.isLoading {
                if Studio.on { ReadingGridSkeleton().padding(.horizontal, Spacing.page) }
                else { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) }
            }
        }
        .task { model.use(server: FreeComicsSource.serverId, language: "") }
    }
}

/// What one of the reader's comics sources has, with the way to all of it.
private struct ComicSourceRail: View {
    let server: MangaServer
    @State private var items: [MangaSummary] = []
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                SectionHeader(title: server.name)
                Spacer(minLength: 0)
                if !items.isEmpty {
                    NavigationLink(value: MangaSourceRoute(server: server)) { Text("See all") }.readingSmallButton().padding(.trailing, Spacing.page)
                        .accessibilityLabel("See all of \(server.name)")
                }
            }
            if let problem { Text(problem).font(.footnote).foregroundStyle(Color.inkMuted).padding(.horizontal, Spacing.page) }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: Spacing.rail) {
                    ForEach(items) { m in NavigationLink(value: m) { MangaCard(manga: m, width: 118) }.buttonStyle(.pressScale) }
                }
                .padding(.horizontal, Spacing.page)
            }
            .scrollClipDisabled()
        }
        .task(id: server.id) {
            guard items.isEmpty, let client = MangaStore.shared.client(for: server.id) else { return }
            do {
                items = Array(try await client.mergedPopular(refresh: false).prefix(20))
                problem = items.isEmpty ? "Nothing here yet." : nil
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }
}

/// What a source holds, in a menu. Nothing for the ones that hold one kind.
struct SourceHoldsPicker: View {
    let sourceID: String

    var body: some View {
        if Comics.shared.canChange(sourceID) {
            Picker("Holds", selection: Binding(get: { Comics.shared.holds(sourceID) }, set: { Comics.shared.set($0, for: sourceID) })) {
                ForEach(MangaHolds.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
        }
    }
}
