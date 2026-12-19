import SwiftUI

// Rows someone adds to Home from a link or pasted JSON: folders that open addon catalogs, TMDB searches or Trakt lists. The same
// JSON and the same rules as the desktop's `src/lib/custom-sources.ts`.

/// One added row. `value` is the JSON as it came, so fields nobody here reads travel on untouched.
struct HomeSource: Identifiable, Hashable {
    struct Catalog: Hashable { var addon: String, type: String, id: String }
    struct Native: Hashable {
        var title: String
        var provider: String
        var isTV: Bool
        var kind: String
        /// TMDB's number of a film series or a company.
        var tmdbID: String?
        var traktID: String?
        var query: [String: String]
    }
    struct Folder: Identifiable, Hashable {
        var id: String
        var title: String
        var cover: URL?
        var isWide: Bool
        var hidesTitle: Bool
        var isGrid: Bool
        var catalogs: [Catalog]
        var natives: [Native]
    }

    private(set) var value: LinkValue
    let id: String
    let title: String
    private(set) var folders: [Folder]
    /// What the row is called everywhere: in the order, among the hidden ones and in tiles.
    var rowID: String { "source-" + id }

    init?(_ value: LinkValue) {
        guard let id = value["id"]?.string, let title = value["title"]?.string, let raw = value["folders"]?.array, !raw.isEmpty else { return nil }
        var folders: [Folder] = []
        for item in raw {
            guard let folder = Self.folder(item) else { return nil }
            folders.append(folder)
        }
        (self.value, self.id, self.title, self.folders) = (value, id, title, folders)
    }

    private static func folder(_ raw: LinkValue) -> Folder? {
        guard let id = raw["id"]?.string, let title = raw["title"]?.string, let shape = raw["tileShape"]?.string,
              shape == "LANDSCAPE" || shape == "POSTER" else { return nil }
        let catalogs = raw["catalogSources"]?.array ?? [], natives = raw["sources"]?.array ?? []
        guard !catalogs.isEmpty || !natives.isEmpty else { return nil }
        var out = Folder(id: id, title: title, cover: cover(raw["coverImageUrl"]?.string), isWide: shape == "LANDSCAPE",
                         hidesTitle: raw["hideTitle"]?.bool ?? false, isGrid: raw["layout"]?.string == "GRID", catalogs: [], natives: [])
        for item in catalogs {
            guard let addon = item["addonId"]?.string, let type = item["type"]?.string, let catalog = item["catalogId"]?.string else { return nil }
            out.catalogs.append(Catalog(addon: addon, type: type, id: catalog))
        }
        for item in natives {
            guard let provider = item["provider"]?.string, let media = item["mediaType"]?.string else { return nil }
            let kind = item["tmdbSourceType"]?.string ?? "", number = words(item["tmdbId"])
            out.natives.append(Native(title: item["title"]?.string ?? "", provider: provider, isTV: media.uppercased() == "TV", kind: kind, tmdbID: number,
                                      traktID: words(item["traktListId"]),
                                      query: query(sortBy: item["sortBy"]?.string, filters: item["filters"]?.object ?? [:], isTV: media.uppercased() == "TV",
                                                   company: kind == "COMPANY" ? number : nil)))
        }
        return out
    }
    private static func cover(_ address: String?) -> URL? {
        address.flatMap(URL.init(string:)).flatMap { ["https", "http"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
    }
    /// A value as it would stand in an address; nil for none, nothing and lists.
    private static func words(_ value: LinkValue?) -> String? {
        switch value {
        case .string(let v): v.nilIfEmpty
        case .number(let v): v == v.rounded() && abs(v) < 1e15 ? String(Int(v)) : String(v)
        case .bool(let v): String(v)
        default: nil
        }
    }

    /// TMDB's own names for the filters.
    static func query(sortBy: String?, filters: [String: LinkValue], isTV: Bool, company: String?) -> [String: String] {
        var out: [String: String] = [:]
        if let sortBy, !sortBy.isEmpty { out["sort_by"] = sortBy }
        for (name, value) in filters {
            guard let value = words(value) else { continue }
            switch name {
            case "year": out[isTV ? "first_air_date_year" : "primary_release_year"] = value
            case "voteCountGte": out["vote_count.gte"] = value
            case "voteAverageGte": out["vote_average.gte"] = value
            default: out[name.reduce(into: "") { $0 += $1.isUppercase ? "_" + $1.lowercased() : String($1) }] = value
            }
        }
        if let company { out["with_companies"] = company }
        return out
    }

    // MARK: Reading

    /// The rows in a list, or the one row; what isn't one is left out.
    static func read(_ value: LinkValue?) -> [HomeSource] {
        guard let value else { return [] }
        var seen = Set<String>()
        return (value.array ?? [value]).compactMap(HomeSource.init).filter { seen.insert($0.id).inserted }
    }
    static func parse(_ json: String) -> [HomeSource] { read(LinkValue(data: Data(json.utf8))) }

    /// The same row with one folder shown as rows or as a grid.
    func showing(_ folder: String, grid: Bool) -> HomeSource {
        guard var object = value.object, let raw = object["folders"]?.array else { return self }
        object["folders"] = .array(raw.map { item in
            guard item["id"]?.string == folder, var fields = item.object else { return item }
            fields["layout"] = .string(grid ? "GRID" : "CLASSIC")
            return .object(fields)
        })
        return HomeSource(.object(object)) ?? self
    }
}

// MARK: - What a folder holds

/// One list inside a folder.
struct HomeShelf: Identifiable, Hashable {
    enum Content: Hashable {
        case tmdb(TMDBSource), series(Int), trakt(Int), catalog(CatalogRef)
        /// Why it can't be shown here.
        case missing(String)
    }
    var id: Int
    var title: String
    var content: Content

    /// TMDB and Trakt first, then the addons', as on the desktop.
    @MainActor static func all(_ folder: HomeSource.Folder) -> [HomeShelf] {
        var out: [HomeShelf] = []
        func put(_ title: String, _ content: Content) { out.append(HomeShelf(id: out.count, title: title, content: content)) }
        for source in folder.natives {
            put(source.title.nilIfEmpty ?? folder.title, content(source))
        }
        for source in folder.catalogs {
            let addon = AddonStore.shared.addons.first { $0.manifest.id == source.addon }
            let def = addon?.manifest.catalogs.first { $0.type == source.type && $0.id == source.id }
            let title = folder.catalogs.count + folder.natives.count == 1 ? folder.title : def?.name ?? source.id
            if let addon { put(title, .catalog(CatalogRef(addon: addon, catalog: def ?? CatalogDef(type: source.type, id: source.id)))) }
            else { put(title, .missing("This needs the addon \(source.addon), which isn't installed here.")) }
        }
        return out
    }

    @MainActor private static func content(_ source: HomeSource.Native) -> Content {
        switch source.provider {
        case "tmdb":
            guard AppSettings.shared.hasTMDB else { return .missing("This needs a TMDB key. Add one under Metadata in Settings.") }
            if source.kind == "COLLECTION", let id = source.tmdbID.flatMap({ Int($0) }) { return .series(id) }
            if source.kind == "DISCOVER" || source.kind == "COMPANY" {
                let type = source.isTV ? "tv" : "movie"
                return .tmdb(TMDBSource(path: "/discover/\(type)", query: source.query, type: type))
            }
            return .missing("Pier doesn't know this kind of list.")
        case "trakt":
            guard let id = source.traktID.flatMap({ Int($0) }) else { return .missing("Pier doesn't know this kind of list.") }
            return TraktStore.shared.isConnected ? .trakt(id) : .missing("This is a Trakt list. Connect Trakt in Settings to see it.")
        default: return .missing("Pier doesn't know this kind of list.")
        }
    }

    /// `page` counts from 1, `loaded` is how many titles came before. Nothing means the end.
    @MainActor func load(page: Int = 1, loaded: Int = 0) async throws -> [MetaItem] {
        switch content {
        case .tmdb(let source): return page > 40 ? [] : await HomeTMDB.list(source, page: page)
        case .series(let id): return page > 1 ? [] : await TMDB.collection(id: id)?.parts ?? []
        case .trakt(let id):
            return page > 1 ? [] : try await TraktStore.shared.items(of: TraktList(id: id, name: title, about: nil, count: 0, owner: "Trakt"))
        case .catalog(let ref): return try await AddonStore.shared.catalog(ref, skip: loaded)
        case .missing: return []
        }
    }
}

// MARK: - The row

struct HomeFolderRoute: Hashable {
    var source: String
    var folder: String
    /// One list of it, "See all".
    var shelf: Int? = nil

    @MainActor var found: HomeSource.Folder? { HomeRailsStore.shared.sources.first { $0.id == source }?.folders.first { $0.id == folder } }
}

/// An added row on Home: its folders side by side.
struct HomeSourceRail: View {
    let source: HomeSource
    let title: String
    @Environment(\.posterWidth) private var posterWidth

    var body: some View {
        // One shape for the whole row, the first folder's.
        let isWide = source.folders.first?.isWide ?? true
        VStack(alignment: .leading, spacing: Studio.on ? Studio.headerGap : 10) {
            SectionHeader<HomeFolderRoute>(title: title, destination: nil)
            HomeStrip {
                ForEach(source.folders) { folder in
                    NavigationLink(value: HomeFolderRoute(source: source.id, folder: folder.id)) {
                        HomeFolderCard(folder: folder, size: isWide ? CGSize(width: 236, height: 133) : CGSize(width: posterWidth, height: posterWidth * 1.5))
                    }
                    .buttonStyle(.pressScale)
                }
            }
        }
    }
}

private struct HomeFolderCard: View {
    let folder: HomeSource.Folder
    let size: CGSize

    var body: some View {
        Color.surface
            .overlay {
                if let cover = folder.cover { RemoteImage(url: cover, maxPoints: 420) { Color.surface } }
            }
            .overlay {
                if !folder.hidesTitle, folder.cover != nil {
                    LinearGradient(stops: [.init(color: .clear, location: 0.4), .init(color: .black.opacity(0.78), location: 1)], startPoint: .top, endPoint: .bottom)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if !folder.hidesTitle || folder.cover == nil {
                    Text(folder.title).font(.studio(15, .semibold)).foregroundStyle(folder.cover == nil ? Color.ink : .white)
                        .multilineTextAlignment(.leading).lineLimit(2).padding(12)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: Studio.homeRadius, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(folder.title)
            .accessibilityAddTraits(.isButton)
    }
}

// MARK: - The folder's page

/// Everything in a folder: rows one under another, or one list at a time as a grid. A folder with one list is that list.
struct HomeFolderView: View {
    let route: HomeFolderRoute
    @State private var tab = 0

    var body: some View {
        Group {
            if let folder = route.found {
                let shelves = HomeShelf.all(folder)
                if let shelf = shelves.count == 1 ? shelves.first : route.shelf.flatMap({ id in shelves.first { $0.id == id } }) {
                    ScrollView { HomeShelfGrid(shelf: shelf).padding(.vertical, 12) }
                        .navigationTitle(route.shelf == nil ? folder.title : shelf.title)
                } else {
                    pages(folder, shelves).navigationTitle(folder.title)
                }
            } else {
                EmptyStateView(symbol: "square.stack", title: "Nothing here yet!", message: "This row was removed from Home.")
            }
        }
        .harborBackground()
        .navigationBarTitleDisplayMode(.inline)
    }

    private func pages(_ folder: HomeSource.Folder, _ shelves: [HomeShelf]) -> some View {
        ScrollView {
            if folder.isGrid {
                VStack(alignment: .leading, spacing: 16) {
                    StudioTabs(options: shelves.map { ($0.id, $0.title) }, selection: $tab)
                    if let shelf = shelves.first(where: { $0.id == tab }) ?? shelves.first { HomeShelfGrid(shelf: shelf).id(shelf.id) }
                }
                .padding(.vertical, 8)
            } else {
                LazyVStack(alignment: .leading, spacing: Spacing.section) {
                    ForEach(shelves) { shelf in
                        HomeShelfRail(shelf: shelf, route: HomeFolderRoute(source: route.source, folder: route.folder, shelf: shelf.id))
                    }
                }
                .padding(.vertical, 12)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Haptics.select()
                    if let source = HomeRailsStore.shared.sources.first(where: { $0.id == route.source }) {
                        HomeRailsStore.shared.add([source.showing(route.folder, grid: !folder.isGrid)])
                    }
                } label: {
                    Image(systemName: folder.isGrid ? "list.bullet" : "square.grid.2x2")
                }
                .accessibilityLabel(folder.isGrid ? "Show as rows" : "Show as a grid")
            }
        }
    }
}

private struct HomeShelfGrid: View {
    let shelf: HomeShelf
    @State private var pager = Pager()
    /// TMDB leaves out what has no poster, so pages are counted and not worked out.
    private final class Pager { var page = 0 }

    var body: some View {
        if case .missing(let why) = shelf.content {
            EmptyStateView(symbol: "square.stack", title: shelf.title, message: why).frame(minHeight: 360)
        } else {
            MetaGrid(reloadKey: "\(shelf.hashValue)") { loaded in
                pager.page = loaded == 0 ? 1 : pager.page + 1
                return try await shelf.load(page: pager.page, loaded: loaded)
            }
        }
    }
}

private struct HomeShelfRail: View {
    let shelf: HomeShelf
    let route: HomeFolderRoute
    @State private var metas: [MetaItem]?

    var body: some View {
        Group {
            if let why = note {
                VStack(alignment: .leading, spacing: 6) {
                    SectionHeader<HomeFolderRoute>(title: shelf.title, destination: nil)
                    Text(why).font(.subheadline).foregroundStyle(Color.inkMuted).padding(.horizontal, Spacing.page)
                }
            } else if let metas {
                PosterRail(title: shelf.title, metas: metas, destination: route)
            } else {
                RailSkeleton()
            }
        }
        .task(id: shelf) {
            let found = (try? await shelf.load()) ?? []
            if !Task.isCancelled { metas = Array(found.prefix(24)) }
        }
    }
    private var note: String? {
        if case .missing(let why) = shelf.content { return why }
        return metas?.isEmpty == true ? "Nothing here yet!" : nil
    }
}

// MARK: - Adding one

/// "Add Custom Source": a link to JSON, or the JSON itself.
struct HomeAddSourceView: View {
    var added: ([HomeSource]) -> Void = { _ in }
    private enum Mode: Hashable { case link, text }
    @State private var mode = Mode.link
    @State private var link = ""
    @State private var text = ""
    @State private var error: String?
    @State private var isBusy = false
    @FocusState private var isTyping: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                Picker("Where the source comes from", selection: $mode) {
                    Text("JSON URL").tag(Mode.link)
                    Text("Paste JSON").tag(Mode.text)
                }
                .pickerStyle(.segmented).labelsHidden()
                if mode == .link {
                    TextField("https://", text: $link)
                        .keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(.go).onSubmit(save).focused($isTyping)
                        .accessibilityLabel("JSON URL")
                } else {
                    TextField("JSON", text: $text, axis: .vertical)
                        .lineLimit(6...14).font(.system(size: 14, design: .monospaced)).textInputAutocapitalization(.never).autocorrectionDisabled().focused($isTyping)
                }
            } footer: {
                if let error { Text(error).foregroundStyle(Color.danger) } else { Text("Provide a JSON link or paste it directly.") }
            }
            .harborRows()
        }
        .formStyle(.grouped).harborList()
        .navigationTitle("Add Custom Source").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                if isBusy { ProgressView() } else { Button("Add Source", action: save) }
            }
        }
        .onChange(of: mode) { error = nil }
        .onAppear { isTyping = true }
    }

    private func save() {
        guard !isBusy else { return }
        error = nil
        isBusy = true
        Task {
            defer { isBusy = false }
            let json: String
            if mode == .link {
                let address = link.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !address.isEmpty else { error = "URL cannot be empty"; return }
                guard let url = URL(string: address), ["https", "http"].contains(url.scheme?.lowercased() ?? ""), let data = try? await HTTP.data(url, timeout: 15) else {
                    error = "Failed to fetch JSON"; return
                }
                json = String(decoding: data, as: UTF8.self)
            } else {
                json = text
                guard !json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { error = "JSON cannot be empty"; return }
            }
            var found = HomeSource.parse(json)
            // The iPhone's keyboard makes typed quotes curly.
            if found.isEmpty { found = HomeSource.parse(json.replacingOccurrences(of: "[\u{201C}\u{201D}\u{201E}]", with: "\"", options: .regularExpression)) }
            guard !found.isEmpty else { error = "Invalid SourceRow JSON format"; return }
            HomeRailsStore.shared.add(found)
            Haptics.success()
            added(found)
            dismiss()
        }
    }
}
