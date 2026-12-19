import SwiftUI

/// Books as a page of its own, opened from Discover.
struct BooksPage: View {
    var body: some View {
        BooksView().harborBackground().navigationTitle("Books").navigationBarTitleDisplayMode(.inline)
    }
}

/// One place books come from: a server, a free library, or an extension.
struct BookSource: Identifiable {
    let id: String
    let name: String
    var novels: (any NovelSource)?

    /// Every place this person has, their own servers first.
    @MainActor static var all: [BookSource] {
        OwnServerStore.shared.bookServers.map { BookSource(id: $0.id, name: $0.name) }
            + FreeLibraryStore.shared.added.map { BookSource(id: $0.serverId, name: $0.name) }
            + NovelSources.shared.all.map { BookSource(id: $0.id, name: $0.name, novels: $0) }
    }

    /// `-debugBooksFail archive` makes sources with that in their id fail, and `-debugBooksNoFile archive` only their downloads.
    static func debugFail(_ id: String, file: Bool = false) throws {
        #if DEBUG
        if let bad = UserDefaults.standard.string(forKey: file ? "debugBooksNoFile" : "debugBooksFail"), !bad.isEmpty, id.localizedCaseInsensitiveContains(bad) { throw URLError(.cannotConnectToHost) }
        #endif
    }
}

// MARK: - One library

/// What a title says once accents, punctuation and the wording around it are put aside, so copies from different places can be told to be the same book.
struct BookName {
    let full: String
    let base: String
    let authors: Set<String>
    /// Volume numbers; two volumes are never one book.
    let numbers: [Int]

    init(title: String, author: String?) {
        let words = Set(Self.key(author ?? "").split(separator: " ").map(String.init).filter { w in
            w.count > 2 && !w.contains(where: \.isNumber) && !["the", "and", "von", "van", "various", "unknown", "anonymous"].contains(w)
        })
        authors = words
        // "Bram Stoker - Dracula" is Dracula.
        var title = title
        if let dash = title.range(of: #"\s+[-–—]\s+"#, options: .regularExpression), case let who = Self.key(String(title[..<dash.lowerBound])).split(separator: " "),
           !who.isEmpty, !words.isEmpty, who.allSatisfy({ words.contains(String($0)) || $0.count < 3 }) { title = String(title[dash.upperBound...]) }
        full = Self.plain(title)
        let cut = title.range(of: #"\s*[:;(\[{|=]\s*|\s+[-–—]\s+|\s*/\s*|,\s+or,?\s+"#, options: [.regularExpression, .caseInsensitive])
        let short = cut.map { Self.plain(String(title[..<$0.lowerBound])) } ?? full
        base = short.isEmpty ? full : short
        var found: [Int] = [], before = ""
        for w in full.split(separator: " ").map(String.init) {
            if w.count < 4, let n = Int(w) { found.append(n) } else if ["vol", "volume", "part", "book", "tome"].contains(before), let n = Self.roman(w) { found.append(n) }
            before = w
        }
        numbers = found
    }

    func isSame(as o: BookName) -> Bool {
        guard base == o.base, numbers == o.numbers, !base.isEmpty else { return false }
        // Two different subtitles are two books of one series.
        guard full == o.full || full == base || o.full == o.base || full.hasPrefix(o.full) || o.full.hasPrefix(full) else { return false }
        if authors.isEmpty || o.authors.isEmpty { return full == o.full && full.contains(" ") }
        return authors.intersection(o.authors).count >= min(2, authors.count, o.authors.count)
    }

    /// How well this answers a search, 0 to 100. 50 or more means every word was found.
    func score(_ query: String) -> Int {
        guard !query.isEmpty else { return 50 }
        if full == query || base == query { return 100 }
        if full.hasPrefix(query + " ") { return 92 }
        if (" " + full + " ").contains(" " + query + " ") { return 86 }
        let small: Set<String> = ["the", "a", "an", "of", "and", "or", "to", "in", "on", "by", "for", "with"]
        let all = query.split(separator: " ").map(String.init), strong = all.filter { !small.contains($0) }
        let asked = strong.isEmpty ? all : strong, words = full.split(separator: " ").map(String.init)
        func has(_ w: String, _ list: some Sequence<String>) -> Bool { list.contains { $0 == w || (w.count >= 4 && $0.hasPrefix(w) && $0.count - w.count <= 3) } }
        let inTitle = asked.filter { has($0, words) }.count, inEither = asked.filter { has($0, words) || has($0, authors) }.count
        let extra = min(12, max(0, base.split(separator: " ").count - inTitle) * 3)
        if inTitle == asked.count { return 80 - extra }
        if inEither == asked.count { return inTitle > 0 ? 78 - extra : 62 }
        return 45 * inEither / asked.count
    }

    static func key(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "&", with: " and ")
            .replacingOccurrences(of: "['’`]", with: "", options: .regularExpression)
            .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }
    static func plain(_ s: String) -> String {
        let k = key(s)
        for article in ["the ", "a ", "an "] where k.hasPrefix(article) { return String(k.dropFirst(article.count)) }
        return k
    }
    private static func roman(_ s: String) -> Int? {
        let worth: [Character: Int] = ["i": 1, "v": 5, "x": 10, "l": 50]
        let n = s.compactMap { worth[$0] }
        guard !n.isEmpty, n.count == s.count else { return nil }
        return n.indices.reduce(0) { $0 + ($1 + 1 < n.count && n[$1] < n[$1 + 1] ? -n[$1] : n[$1]) }
    }
}

/// One book, with every place that has it.
struct BookWork: Identifiable {
    let id: String
    var editions: [BookToRead]
    let name: BookName
    /// Its place among its source's books, then that source's place in the list. Sorting by these mixes the sources.
    let rank: Int
    let order: Int

    var title: String { editions[0].title }
    var author: String? { editions.lazy.compactMap(\.author).first }
    var cover: String? { editions.lazy.compactMap(\.cover).first }

    init(_ book: BookToRead, name: BookName, rank: Int = 0, order: Int = 0) {
        id = book.id; editions = [book]; self.name = name; self.rank = rank; self.order = order
    }
    init(_ book: BookToRead) { self.init(book, name: BookName(title: book.title, author: book.author)) }
}

/// Books put together from several places, each one once.
private struct BookPool {
    private(set) var works: [String: BookWork] = [:]
    private var named: [String: [String]] = [:]
    private var known: Set<String> = []

    /// The new work, or nil when the book was here already.
    mutating func add(_ book: BookToRead, rank: Int, order: Int) -> BookWork? {
        guard known.insert(book.id).inserted else { return nil }
        let name = BookName(title: book.title, author: book.author)
        if let same = named[name.base]?.first(where: { works[$0]?.name.isSame(as: name) == true }) { works[same]?.editions.append(book); return nil }
        let work = BookWork(book, name: name, rank: rank, order: order)
        works[work.id] = work
        named[name.base, default: []].append(work.id)
        return work
    }
    /// Leaves out everything from sources that are gone.
    mutating func keep(_ sources: Set<String>) {
        for (id, w) in works {
            let left = w.editions.filter { sources.contains($0.sourceId) }
            guard left.count != w.editions.count else { continue }
            known.subtract(w.editions.map(\.id)); known.formUnion(left.map(\.id))
            if left.isEmpty { works[id] = nil; named[w.name.base]?.removeAll { $0 == id } } else { works[id]?.editions = left }
        }
    }
}

/// How far one source has been read.
@MainActor
private final class BookFeed {
    struct Stop { var folder: BookFolder?; var next: String? }
    let source: BookSource
    var stops = [Stop()]
    var opened: Set<String> = []
    var page = 0
    var given = 0
    var isBusy = false
    /// It has been busy for long enough that nobody should wait for it. Its books still come in when it answers.
    var isLate = false
    var failures = 0
    init(_ source: BookSource) { self.source = source }

    var isWaitedFor: Bool { isBusy && !isLate }
    var isOver: Bool { failures > 1 || (source.novels == nil ? stops.isEmpty : page < 0) }

    /// The next books, as many as one answer holds. Shelves on a server are walked through one after another.
    func more() async throws -> [BookToRead] {
        try BookSource.debugFail(source.id)
        if let novels = source.novels {
            let got = try await novels.popular(page: page + 1), fresh = got.filter { opened.insert($0.id).inserted }
            page = fresh.isEmpty ? -1 : page + 1
            return fresh.map(BookToRead.novel)
        }
        guard let catalog = OwnServerStore.shared.books(source.id) else { stops = []; return [] }
        for _ in 0..<8 {
            guard let stop = stops.first else { break }
            let got: BookPage
            do { got = try await catalog.open(stop.folder, next: stop.next) } catch {
                // One shelf that doesn't open is passed over; the front of the source failing is the source failing.
                if stop.folder == nil || error is CancellationError { throw error }
                stops.removeFirst(); continue
            }
            stops.removeFirst()
            let inside = got.folders.filter { opened.insert("shelf " + $0.id).inserted }.map { Stop(folder: $0) }
            let after = got.next.flatMap { $0 == stop.next ? nil : [Stop(folder: stop.folder, next: $0)] } ?? []
            let fresh = got.books.filter { opened.insert($0.id).inserted }
            stops = fresh.isEmpty ? inside + after + stops : after + inside + stops
            if !fresh.isEmpty { return fresh.map(BookToRead.book) }
        }
        return []
    }
}

/// Every book from every source, as one library. Each source is asked on its own, so a slow or broken one only leaves out its own books.
@Observable @MainActor
final class BookLibrary {
    /// Kept while the app is open, so coming back to Books shows it at once.
    static let shared = BookLibrary()
    private(set) var popular: [BookWork] = []
    private(set) var browse: [BookWork] = []
    private(set) var isLoading = false
    private(set) var hasMore = true
    /// Sources that gave nothing because they failed or are taking long.
    private(set) var silent: [String] = []
    private(set) var error: String?
    /// Goes up with every answer, so the end of the page can ask for more while it is still in view.
    private(set) var answers = 0

    private(set) var searched = ""
    private(set) var found: [BookWork] = []
    private(set) var isSearching = false
    private(set) var searchError: String?

    @ObservationIgnored private var feeds: [BookFeed] = []
    @ObservationIgnored private var pool = BookPool()
    @ObservationIgnored private var popularOrder: [String] = []
    @ObservationIgnored private var browseOrder: [String] = []
    /// How many books from the start have been on screen. Those stay where they are when more come in.
    @ObservationIgnored private var popularSeen = 0
    @ObservationIgnored private var browseSeen = 0
    @ObservationIgnored private var startedAt = Date.distantPast
    @ObservationIgnored private var lastError: String?
    @ObservationIgnored private var searches: [Task<Void, Never>] = []
    @ObservationIgnored private var turn = 0

    // MARK: The library

    /// Follows the list of sources: new ones are asked, and books of removed ones go. `again` starts over.
    func load(_ sources: [BookSource], again: Bool = false) {
        if again || startedAt.timeIntervalSinceNow < -3600 {
            feeds = []; pool = BookPool(); popularOrder = []; browseOrder = []; popularSeen = 0; browseSeen = 0
        }
        if feeds.isEmpty || !feeds.contains(where: { $0.given > 0 }) { startedAt = .now }
        let ids = Set(sources.map(\.id))
        if feeds.contains(where: { !ids.contains($0.source.id) }) { feeds.removeAll { !ids.contains($0.source.id) }; pool.keep(ids); publish() }
        feeds = sources.map { s in feeds.first { $0.source.id == s.id } ?? BookFeed(s) }
        // A source that failed earlier gets another go when Books is opened again.
        for f in feeds where f.given == 0 { f.failures = 0; if !f.isBusy { ask(f) } }
        if feeds.isEmpty { popular = []; browse = [] }
        status()
        let wait = startedAt
        Task { try? await Task.sleep(for: .milliseconds(1250)); if wait == startedAt { publish() } }
    }

    /// Starts over and comes back when there is something to show.
    func refresh(_ sources: [BookSource]) async {
        load(sources, again: true)
        for _ in 0..<60 where isLoading && pool.works.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
    }

    func more() { for f in feeds where !f.isBusy && !f.isOver { ask(f) } }

    func saw(popular work: BookWork) { if let i = popular.firstIndex(where: { $0.id == work.id }) { popularSeen = max(popularSeen, i + 1) } }
    func saw(_ work: BookWork) { if let i = browse.firstIndex(where: { $0.id == work.id }) { browseSeen = max(browseSeen, i + 1) } }

    private func ask(_ feed: BookFeed) {
        feed.isBusy = true; feed.isLate = false
        status()
        let late = Task { try? await Task.sleep(for: .seconds(12)); if !Task.isCancelled, feed.isBusy { feed.isLate = true; publish() } }
        Task {
            var got: [BookToRead] = []
            do { got = try await feed.more(); feed.failures = 0 } catch { feed.failures += 1; lastError = error.localizedDescription }
            late.cancel()
            feed.isBusy = false; feed.isLate = false
            guard let order = feeds.firstIndex(where: { $0 === feed }) else { return }
            take(got, from: feed, order: order)
            publish()
        }
    }

    private func take(_ got: [BookToRead], from feed: BookFeed, order: Int) {
        let isFirst = feed.given == 0, share = max(5, 20 / max(1, feeds.count))
        var forPopular = 0
        for b in got {
            guard let work = pool.add(b, rank: feed.given, order: order) else { continue }
            feed.given += 1
            if isFirst, forPopular < share, b.cover != nil { forPopular += 1; popularOrder.append(work.id) } else { browseOrder.append(work.id) }
        }
        if feed.given == 0, !got.isEmpty { feed.given = 1 }
    }

    private func publish() {
        status()
        // The first moment is spent waiting, so the page opens mixed instead of with one source's books on top.
        if startedAt.timeIntervalSinceNow > -1.2, isLoading { return }
        if pool.works.isEmpty, isLoading { return }
        popularOrder = mixed(popularOrder, after: popularSeen); browseOrder = mixed(browseOrder, after: browseSeen)
        withAnimation(popular.isEmpty ? .harbor() : nil) {
            popular = popularOrder.compactMap { pool.works[$0] }
            browse = browseOrder.compactMap { pool.works[$0] }
        }
        answers += 1
    }
    private func mixed(_ ids: [String], after seen: Int) -> [String] {
        let here = ids.filter { pool.works[$0] != nil }
        return here.prefix(seen) + here.dropFirst(seen).sorted { a, b in
            guard let a = pool.works[a], let b = pool.works[b] else { return false }
            return (a.rank, a.order) < (b.rank, b.order)
        }
    }
    private func status() {
        isLoading = feeds.contains(where: \.isWaitedFor)
        hasMore = feeds.contains { !$0.isOver && !$0.isLate }
        silent = feeds.filter { $0.given == 0 && ($0.isLate || (!$0.isBusy && $0.failures > 0)) }.map(\.source.name)
        error = feeds.isEmpty || isLoading || !pool.works.isEmpty ? nil : lastError
    }

    // MARK: Search

    /// Asks every source at once and shows the matches as they come in, the best first.
    func search(_ query: String, in sources: [BookSource], again: Bool = false) {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query != searched || again else { return }
        searches.forEach { $0.cancel() }
        turn += 1
        searches = []; found = []; searchError = nil; searched = query; isSearching = !query.isEmpty && !sources.isEmpty
        guard !query.isEmpty else { return }
        let mine = turn, plain = BookName.plain(query)
        var pool = BookPool(), left = sources.count, failure: String?
        for (order, s) in sources.enumerated() {
            searches.append(Task {
                var got: [BookToRead] = []
                do { got = try await Self.find(query, in: s) } catch { failure = error.localizedDescription }
                guard mine == turn, !Task.isCancelled else { return }
                left -= 1
                for (rank, b) in got.enumerated() { _ = pool.add(b, rank: rank, order: order) }
                let scored = pool.works.values.map { w in (work: w, score: w.name.score(plain)) }
                // Libraries answer loosely. Near misses show only when nothing has every word.
                let best = scored.map(\.score).max() ?? 0, floor = best >= 50 ? 50 : best >= 30 ? 30 : 0
                found = scored.filter { $0.score >= floor }.sorted { ($1.score, $0.work.rank, $0.work.order) < ($0.score, $1.work.rank, $1.work.order) }.map(\.work)
                if left == 0 { isSearching = false; searchError = found.isEmpty ? failure : nil }
            })
        }
        // A source that takes very long no longer keeps the page waiting.
        searches.append(Task { try? await Task.sleep(for: .seconds(15)); if !Task.isCancelled, mine == turn { isSearching = false } })
    }

    private static func find(_ query: String, in source: BookSource) async throws -> [BookToRead] {
        try BookSource.debugFail(source.id)
        if let novels = source.novels { return try await novels.search(query, page: 1).map(BookToRead.novel) }
        return try await OwnServerStore.shared.books(source.id)?.searchBooks(query).map(BookToRead.book) ?? []
    }
}

// MARK: - The page

/// Books: what is being read, what is popular, then everything from every source in one grid.
struct BooksView: View {
    @State private var reading: BookReading?
    @State private var opened: BookWork?
    @State private var removing: SavedBook?
    @State private var query = ""
    private let store = BookStore.shared
    private let library = BookLibrary.shared

    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 150), spacing: Spacing.rail, alignment: .top)]

    var body: some View {
        let sources = BookSource.all
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Spacing.section) {
                if Studio.on, !sources.isEmpty {
                    ReadingSearchField(prompt: "Search all books", text: $query, onSubmit: { library.search(query, in: sources) })
                        .padding(.horizontal, Spacing.page).padding(.bottom, -8)
                }
                if library.searched.isEmpty { front(sources) } else { results(sources) }
            }
            .padding(.vertical, 12)
        }
        .readingSearchable($query, prompt: "Search all books", isPinned: false)
        .onSubmit(of: .search) { library.search(query, in: sources) }
        .task(id: query) {
            // Search as you type, but only once typing pauses: every search asks each source.
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(600)) }
            if !Task.isCancelled { library.search(query, in: BookSource.all) }
        }
        .task(id: sources.map(\.id)) { library.load(sources) }
        .refreshable { await library.refresh(sources) }
        .bookReader($reading)
        .onAppear { ForeignAddons.shared.syncNovels() }
        .sheet(item: $opened) { BookWorkView(work: $0).presentationBackground(Color.canvas) }
        .confirmationDialog("Remove \(removing?.book.title ?? "this book")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { b in
            Button("Remove", role: .destructive) { Haptics.tap(); withAnimation(.harbor()) { store.remove(b.id) } }
        } message: { _ in Text("The download and your place in the book are removed from this \(CastHere.name).") }
    }

    @ViewBuilder private func front(_ sources: [BookSource]) -> some View {
        let now = store.reading, done = store.books.filter { b in !now.contains { $0.id == b.id } }
        if !now.isEmpty || !done.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                heading(now.isEmpty ? "Read before" : "Continue reading")
                rail { ForEach(now + done) { b in card(b).bookRailCard() } }
            }
        }
        let isWaiting = library.popular.isEmpty && library.browse.isEmpty && library.isLoading
        if isWaiting || !library.popular.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                heading("Popular eBooks")
                if isWaiting { loading } else {
                    rail { ForEach(library.popular) { w in workCard(w).bookRailCard().onAppear { library.saw(popular: w) } } }
                }
            }
        }
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                headingText("Browse eBooks")
                Spacer(minLength: 12)
                NavigationLink { BookSourcesView() } label: {
                    Text("Sources")
                        .font(Studio.on ? .studio(Studio.metaSize, .medium) : .system(size: 15, weight: .medium))
                        .foregroundStyle(Studio.on ? Color.inkMuted : Color.accent)
                        .frame(minHeight: 44).contentShape(Rectangle())
                        .padding(.vertical, -14)
                }
                .buttonStyle(.pressScale)
                .accessibilityHint("Add or remove places books come from")
            }
            if !library.silent.isEmpty, library.error == nil {
                Text("\(library.silent.formatted(.list(type: .and))) \(library.silent.count == 1 ? "isn't" : "aren't") answering right now.")
                    .font(Studio.on ? .studio(Studio.metaSize) : .footnote).foregroundStyle(Color.inkMuted)
            }
        }
        .padding(.horizontal, Spacing.page)
        if !library.browse.isEmpty {
            LazyVGrid(columns: columns, spacing: 20) { ForEach(library.browse) { w in workCard(w).onAppear { library.saw(w) } } }
                .padding(.horizontal, Spacing.page).padding(.top, 12 - Spacing.section)
        }
        if sources.isEmpty {
            EmptyStateView(symbol: "book.closed", title: "No sources", message: "Switch on a free library or add your own server, and its books show here.")
                .frame(maxWidth: .infinity).padding(.top, 20)
        } else if let error = library.error {
            EmptyStateView(symbol: "exclamationmark.triangle", title: "Couldn't load books", message: error, actionTitle: "Try again") { library.load(sources, again: true) }
                .frame(maxWidth: .infinity).padding(.top, 20)
        } else if library.browse.isEmpty, library.isLoading {
            ReadingGridSkeleton().padding(.horizontal, Spacing.page).padding(.top, 12 - Spacing.section)
        } else if library.hasMore {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24).task(id: library.answers) { library.more() }
        }
    }

    @ViewBuilder private func results(_ sources: [BookSource]) -> some View {
        if !library.found.isEmpty {
            LazyVGrid(columns: columns, spacing: 20) { ForEach(library.found) { workCard($0) } }.padding(.horizontal, Spacing.page)
            if library.isSearching { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24) }
        } else if library.isSearching {
            ReadingGridSkeleton().padding(.horizontal, Spacing.page)
        } else if let error = library.searchError {
            EmptyStateView(symbol: "exclamationmark.triangle", title: "Couldn't search", message: error, actionTitle: "Try again") { library.search(query, in: sources, again: true) }
                .frame(maxWidth: .infinity).padding(.top, 40)
        } else {
            EmptyStateView(symbol: "book.closed", title: "No matches", message: "Try fewer words, or the author's name.")
                .frame(maxWidth: .infinity).padding(.top, 40)
        }
    }

    private func workCard(_ w: BookWork) -> some View {
        Button { Haptics.tap(); opened = w } label: { BookCard(title: w.title, detail: w.author, cover: w.cover, fraction: fraction(w)) }
            .buttonStyle(.pressScale)
    }
    private func fraction(_ w: BookWork) -> Double? {
        for e in w.editions { if let s = store.saved(e.id) { return s.finished ? 1 : s.fraction } }
        for case .book(let b) in w.editions { if b.finished { return 1 }; if let f = b.fraction, f > 0 { return f } }
        return nil
    }

    private func rail<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: Spacing.rail) { content() }.padding(.horizontal, Spacing.page)
        }
        .scrollClipDisabled()
    }

    private var loading: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: Spacing.rail) {
                ForEach(0..<8, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 9) {
                        Skeleton(radius: Radius.art).frame(width: 118, height: 177)
                        Skeleton(radius: 4).frame(width: 84, height: 12)
                        Skeleton(radius: 4).frame(width: 52, height: 10)
                    }
                }
            }
            .padding(.horizontal, Spacing.page)
        }
        .scrollDisabled(true)
        .accessibilityElement(children: .ignore).accessibilityLabel("Loading")
    }

    private func heading(_ title: String) -> some View { headingText(title).padding(.horizontal, Spacing.page) }

    private func headingText(_ title: String) -> some View {
        Text(title).font(Studio.on ? .studio(Studio.sectionSize, .semibold) : .display(21, weight: .medium)).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
    }

    private func card(_ b: SavedBook) -> some View {
        Button { Haptics.tap(); reading = BookReading(book: b.book) } label: {
            BookCard(title: b.book.title, detail: b.chapter ?? b.book.author, cover: b.book.cover, fraction: b.finished ? 1 : b.fraction)
        }
        .buttonStyle(.pressScale)
        .contextMenu {
            if store.isDownloaded(b.id) { Button { store.removeFile(b.id) } label: { Label("Remove download", systemImage: "arrow.down.circle.dotted") } }
            Button(role: .destructive) { removing = b } label: { Label("Remove", systemImage: "trash") }
        }
    }
}

/// A plain line that opens something: the name, a word about it at the end, and a cover when there is one.
struct BookRow: View {
    let title: String
    var detail: String?
    var cover: String?

    var body: some View {
        HStack(spacing: 12) {
            if let cover { MangaCover(url: cover, radius: Radius.sm).frame(width: 40, height: 58) }
            Text(title)
                .font(Studio.on ? .studio(Studio.bodySize, .medium) : .system(size: 16, weight: .medium))
                .foregroundStyle(Color.ink).lineLimit(2).multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let detail {
                Text(detail).font(Studio.on ? .studio(Studio.metaSize) : .system(size: 14)).foregroundStyle(Color.inkMuted).lineLimit(1)
            }
            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.inkSubtle).accessibilityHidden(true)
        }
        .padding(.vertical, 10)
        .frame(minHeight: 50)
        .bookLine()
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// A row is as tall as its first card, so every card has room for all its lines, whether it uses them or not.
    fileprivate func bookRailCard() -> some View {
        frame(width: 118).fixedSize(horizontal: false, vertical: true).frame(minHeight: Studio.on ? 218 : 240, alignment: .top)
    }

    /// The thin line above each row of a plain list.
    func bookLine() -> some View {
        overlay(alignment: .top) { Rectangle().fill(Studio.on ? Color.edgeSoft : Color.hairline).frame(height: 1) }
    }
}

struct BookCard: View {
    let title: String
    var detail: String?
    var cover: String?
    var fraction: Double?
    var ratio: CGFloat = 2 / 3

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        VStack(alignment: .leading, spacing: 9) {
            MangaCover(url: cover, title: title, radius: Radius.art)
                .aspectRatio(ratio, contentMode: .fit)
                .overlay(alignment: .bottom) {
                    if let fraction, fraction > 0 { StudioProgressLine(fraction: fraction).padding(.horizontal, 6).padding(.bottom, 5) }
                }
            StudioCardText(title: title, detail: detail)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var classic: some View {
        VStack(alignment: .leading, spacing: 6) {
            MangaCover(url: cover, title: title)
                .aspectRatio(ratio, contentMode: .fit)
                .overlay(alignment: .bottom) {
                    if let fraction, fraction > 0 { ProgressBar(fraction: fraction).padding(8) }
                }
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.ink).lineLimit(2).multilineTextAlignment(.leading)
            if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(Color.inkMuted).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Where a book comes from. With several places to choose from, it is a menu.
struct BookFrom: View {
    let editions: [BookToRead]
    @Binding var chosen: BookToRead
    /// Says why the source changed by itself.
    var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if editions.count > 1 {
                Menu {
                    Picker("Source", selection: $chosen) { ForEach(editions, id: \.id) { Text(name($0)).tag($0) } }
                } label: {
                    HStack(spacing: 5) {
                        Text("From \(name(chosen))")
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold)).accessibilityHidden(true)
                    }
                    .font(font(.medium)).foregroundStyle(Studio.on ? Color.ink : Color.accent)
                    .frame(minHeight: 44).contentShape(Rectangle()).padding(.vertical, -8)
                }
                .accessibilityHint("\(editions.count) copies to choose from")
            } else {
                Text("From \(name(chosen))").font(font(.regular)).foregroundStyle(Color.inkMuted)
            }
            if let note { Text(note).font(font(.regular)).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func font(_ weight: Font.Weight) -> Font { Studio.on ? .studio(Studio.metaSize, weight) : .system(size: 14, weight: weight) }
    /// A library can have the same book more than once.
    private func name(_ e: BookToRead) -> String {
        let twins = editions.filter { $0.sourceId == e.sourceId }, place = Self.source(e)
        guard twins.count > 1, let i = twins.firstIndex(where: { $0.id == e.id }), i > 0 else { return place }
        return "\(place), copy \(i + 1)"
    }
    @MainActor static func source(_ e: BookToRead) -> String { BookSource.all.first { $0.id == e.sourceId }?.name ?? "a source that was removed" }
}

/// A book's own page. It opens on the copy already being read, and goes on to the next source when one fails.
struct BookWorkView: View {
    private let editions: [BookToRead]
    @State private var chosen: BookToRead
    @State private var failed: Set<String> = []
    @State private var note: String?
    @State private var isGetting = false
    @State private var getting: Task<Void, Never>?
    @State private var reading: BookReading?
    private let store = BookStore.shared

    init(work: BookWork) {
        let order = Dictionary(BookSource.all.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        let sorted = work.editions.enumerated().sorted { (order[$0.element.sourceId] ?? 99, $0.offset) < (order[$1.element.sourceId] ?? 99, $1.offset) }.map(\.element)
        let store = BookStore.shared
        editions = sorted
        _chosen = State(initialValue: sorted.first { store.saved($0.id) != nil } ?? sorted.first { store.isDownloaded($0.id) } ?? sorted[0])
    }

    var body: some View {
        NavigationStack {
            Group {
                switch chosen {
                case .book(let b): BookPageView(book: b, from: from, isGetting: isGetting) { read(b) }
                case .novel(let n):
                    if let source = NovelSources.shared.source(n.sourceId) {
                        NovelPageView(source: source, novel: n, from: from, failed: hasNext ? { _ = next() } : nil)
                    } else {
                        EmptyStateView(symbol: "book.closed", title: n.title, message: "The source this novel came from is no longer added.")
                    }
                }
            }
            .id(chosen.id)
            .toolbar { DoneToolbar() }
        }
        .bookReader($reading)
        .onDisappear { getting?.cancel() }
    }

    private var from: BookFrom {
        BookFrom(editions: editions, chosen: Binding { chosen } set: { pick in
            getting?.cancel(); isGetting = false
            Haptics.select(); note = nil; failed = []; chosen = pick
        }, note: note)
    }

    private var hasNext: Bool { editions.contains { $0.id != chosen.id && !failed.contains($0.id) } }

    /// Goes to the next copy that hasn't failed, another source's before a second one from the same.
    private func next() -> Bool {
        failed.insert(chosen.id)
        let left = editions.filter { !failed.contains($0.id) }
        guard let other = left.first(where: { $0.sourceId != chosen.sourceId }) ?? left.first else { return false }
        note = "\(BookFrom.source(chosen)) couldn't open this book, so this is another copy."
        chosen = other
        return true
    }

    private func read(_ book: BookItem) {
        // With nowhere else to go, the reader fetches it and says what went wrong.
        guard hasNext, !store.isDownloaded(book.id) else { reading = BookReading(book: .book(book)); return }
        isGetting = true
        getting = Task {
            while case .book(let b) = chosen {
                do {
                    try BookSource.debugFail(b.serverId, file: true)
                    let file = try await store.epub(b)
                    do { _ = try await Task.detached { try EpubBook(file: file) }.value } catch { store.removeFile(b.id); throw error }
                    if !Task.isCancelled { reading = BookReading(book: .book(b)) }
                    break
                } catch {
                    if Task.isCancelled { break }
                    if !next() { note = error.localizedDescription; failed = []; break }
                }
            }
            if !Task.isCancelled { isGetting = false }
        }
    }
}

/// One copy of a book before it is opened.
struct BookPageView: View {
    let book: BookItem
    let from: BookFrom
    let isGetting: Bool
    let read: () -> Void
    private let store = BookStore.shared

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        let saved = store.saved(book.id)
        let part = saved.map { $0.finished ? 1 : $0.fraction } ?? book.fraction ?? 0
        let isNew = saved?.place == nil && (book.fraction ?? 0) == 0
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ReadingPanel(cover: book.cover, title: book.title, lines: [book.author, "Book", book.series].compactMap { $0 })
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Button { Haptics.tap(); read() } label: {
                            if isGetting { Text("Getting the book…") } else { Label(isNew ? "Read" : "Continue reading", systemImage: "book.fill") }
                        }
                        .buttonStyle(.studio(.primary, size: .large, fill: true)).disabled(isGetting)
                        if store.isDownloaded(book.id) {
                            Menu {
                                Button(role: .destructive) { withAnimation(.studioBase) { store.removeFile(book.id) } } label: { Label("Remove download", systemImage: "trash") }
                            } label: { StudioIcon(symbol: "ellipsis") }
                            .accessibilityLabel("More")
                        }
                    }
                    if part > 0 {
                        HStack(spacing: 12) {
                            ProgressBar(fraction: min(1, part), height: 3, track: Color.raised)
                            Text("\(Int((min(1, part) * 100).rounded()))%").font(.studio(Studio.metaSize)).monospacedDigit().foregroundStyle(Color.inkSubtle)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Read \(Int((min(1, part) * 100).rounded())) percent")
                    }
                    if let chapter = saved?.chapter { Text(chapter).font(.studio(Studio.metaSize)).foregroundStyle(Color.inkMuted).lineLimit(1) }
                    from
                }
                .padding(.horizontal, Spacing.page)
                if let about = book.about { ReadingSynopsis(text: about) }
            }
            .padding(.vertical, 12)
        }
    }

    private var classic: some View {
        let saved = store.saved(book.id)
        return ScrollView {
            VStack(spacing: 18) {
                MangaCover(url: book.cover, title: book.title).aspectRatio(2 / 3, contentMode: .fit).frame(width: 170)
                VStack(spacing: 4) {
                    Text(book.title).font(.display(24, weight: .semibold)).foregroundStyle(Color.ink)
                    if let author = book.author { Text(author).foregroundStyle(Color.inkMuted) }
                    if let series = book.series { Text(series).font(.footnote).foregroundStyle(Color.inkSubtle) }
                }
                .multilineTextAlignment(.center)
                Button { Haptics.tap(); read() } label: {
                    if isGetting { Text("Getting the book…") } else { Label(saved?.place == nil && (book.fraction ?? 0) == 0 ? "Read" : "Continue", systemImage: "book.fill") }
                }
                .buttonStyle(PrimaryPillStyle()).disabled(isGetting)
                from
                if let about = book.about {
                    Text(about).font(.callout).foregroundStyle(Color.inkMuted).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
                if store.isDownloaded(book.id) {
                    Button("Remove download", role: .destructive) { withAnimation(.harbor()) { store.removeFile(book.id) } }.font(.callout)
                }
            }
            .padding(Spacing.page)
        }
    }
}

/// A novel and its chapters.
struct NovelPageView: View {
    let source: any NovelSource
    @State var novel: NovelSummary
    let from: BookFrom
    /// Called when this source fails and another one has the novel.
    var failed: (() -> Void)?
    @State private var chapters: [NovelChapter] = []
    @State private var isLoading = true
    @State private var error: String?
    @State private var newestFirst = false
    @State private var reading: BookReading?
    private let store = BookStore.shared

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    // MARK: Studio

    private var studio: some View {
        let saved = store.saved(novel.id)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                ReadingPanel(cover: novel.cover, title: novel.title,
                             lines: [novel.author, ["Novel", novel.status].compactMap { $0 }.joined(separator: ", "), chapters.isEmpty ? nil : "\(chapters.count) \(chapters.count == 1 ? "chapter" : "chapters")"].compactMap { $0 })
                if !chapters.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        StudioSplitButton(title: saved?.place == nil ? "Read" : "Continue reading", symbol: "book.fill", fill: true) {
                            reading = BookReading(book: .novel(novel))
                        } menu: {
                            if let first = chapters.first { Button { read(first) } label: { Label("From the beginning", systemImage: "backward.end") } }
                            if chapters.count > 1, let last = chapters.last { Button { read(last) } label: { Label("Latest chapter", systemImage: "forward.end") } }
                        }
                        if let chapter = saved?.chapter { Text(chapter).font(.studio(Studio.metaSize)).foregroundStyle(Color.inkMuted).lineLimit(1) }
                    }
                    .padding(.horizontal, Spacing.page)
                }
                from.padding(.horizontal, Spacing.page)
                if let about = novel.about { ReadingSynopsis(text: about) }
                VStack(alignment: .leading, spacing: 0) {
                    StudioSectionTitle(title: "Chapters", caption: chapters.isEmpty ? nil : "\(chapters.count)") {
                        if chapters.count > 1 {
                            Button { Haptics.select(); withAnimation(.studioBase) { newestFirst.toggle() } } label: {
                                HStack(spacing: 5) {
                                    Text(newestFirst ? "Newest first" : "Oldest first")
                                    Image(systemName: newestFirst ? "arrow.down" : "arrow.up").font(.system(size: 11, weight: .semibold))
                                }
                                .font(.studio(Studio.metaSize, .medium)).foregroundStyle(Color.inkMuted)
                                .frame(minHeight: 44).contentShape(Rectangle()).padding(.vertical, -14)
                            }
                            .buttonStyle(StudioDimStyle())
                        }
                    }
                    .padding(.bottom, 6)
                    LazyVStack(spacing: 0) {
                        ForEach(newestFirst ? chapters.reversed() : chapters) { c in chapterRow(c, isHere: saved?.place?.href == c.key) }
                    }
                    if isLoading { ReadingRowsSkeleton() }
                    if let error {
                        VStack(alignment: .leading, spacing: 10) {
                            StatusLine(kind: .failure, text: error)
                            Button("Try again") { Task { await load() } }.buttonStyle(.studio(.secondary))
                        }
                        .padding(.horizontal, Spacing.page).padding(.top, 10)
                    } else if !isLoading, chapters.isEmpty {
                        Text("This novel has no chapters yet.").font(.studio(Studio.bodySize)).foregroundStyle(Color.inkMuted).padding(.horizontal, Spacing.page).padding(.top, 10)
                    }
                }
            }
            .padding(.top, 8).padding(.bottom, 40)
        }
        .harborBackground()
        .studioBarTitle(novel.title, after: 130)
        .task { if chapters.isEmpty { await load() } }
        .bookReader($reading)
    }

    private func read(_ c: NovelChapter) { Haptics.tap(); reading = BookReading(book: .novel(novel), chapter: c.key) }

    private func chapterRow(_ c: NovelChapter, isHere: Bool) -> some View {
        Button { read(c) } label: {
            StudioRow(title: c.title, detail: c.publishedAt?.formatted(date: .abbreviated, time: .omitted)) { EmptyView() } trailing: {
                if isHere { Image(systemName: "book.fill").font(.system(size: 13)).foregroundStyle(Color.ink).accessibilityLabel("You are here") }
            }
            .padding(.horizontal, Spacing.page).contentShape(Rectangle())
        }
        .buttonStyle(StudioDimStyle())
    }

    // MARK: Classic

    private var classic: some View {
        let saved = store.saved(novel.id)
        return List {
            VStack(spacing: 14) {
                MangaCover(url: novel.cover, title: novel.title).aspectRatio(2 / 3, contentMode: .fit).frame(width: 150)
                Text(novel.title).font(.display(24, weight: .semibold)).foregroundStyle(Color.ink).multilineTextAlignment(.center)
                let line = [novel.author, novel.status].compactMap { $0 }.joined(separator: " · ")
                if !line.isEmpty { Text(line).font(.callout).foregroundStyle(Color.inkMuted) }
                if !chapters.isEmpty {
                    Button { Haptics.tap(); reading = BookReading(book: .novel(novel)) } label: { Label(saved?.place == nil ? "Read" : "Continue", systemImage: "book.fill") }
                        .buttonStyle(PrimaryPillStyle())
                    if let chapter = saved?.chapter { Text(chapter).font(.footnote).foregroundStyle(Color.inkSubtle) }
                }
                from
                if let about = novel.about { Text(about).font(.callout).foregroundStyle(Color.inkMuted).frame(maxWidth: .infinity, alignment: .leading) }
            }
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            Section {
                ForEach(newestFirst ? chapters.reversed() : chapters) { c in
                    Button { Haptics.tap(); reading = BookReading(book: .novel(novel), chapter: c.key) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.title).foregroundStyle(saved?.place?.href == c.key ? Color.accent : Color.ink)
                                if let date = c.publishedAt { Text(date.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(Color.inkSubtle) }
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if isLoading { ProgressView().frame(maxWidth: .infinity) }
                if let error { StatusLine(kind: .failure, text: error); Button("Try again") { Task { await load() } } }
                else if !isLoading, chapters.isEmpty { Text("This novel has no chapters yet.").foregroundStyle(Color.inkMuted) }
            } header: {
                HStack {
                    Text(chapters.isEmpty ? "Chapters" : "\(chapters.count) chapters")
                    Spacer()
                    if chapters.count > 1 { Button(newestFirst ? "Newest first" : "Oldest first") { Haptics.select(); newestFirst.toggle() }.font(.footnote) }
                }
            }
            .harborRows()
        }
        .harborList()
        .navigationTitle(novel.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { if chapters.isEmpty { await load() } }
        .bookReader($reading)
    }

    private func load() async {
        isLoading = true; error = nil
        do {
            novel = try await source.detail(novel)
            chapters = try await source.chapters(novel)
        } catch is CancellationError {} catch {
            if let failed { return failed() }
            self.error = error.localizedDescription
        }
        isLoading = false
    }
}
