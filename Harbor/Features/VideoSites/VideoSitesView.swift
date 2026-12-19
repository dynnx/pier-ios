import SwiftUI

/// Pages of the video sites the person added.
enum VideoSitesRoute: Hashable {
    case hub
    case video(site: String, item: ForeignSiteItem)
    case channel(site: String, url: String, name: String)
    case playlist(site: String, item: ForeignSiteItem)

    @MainActor @ViewBuilder var destination: some View {
        switch self {
        case .hub: VideoSitesView()
        case .video(let site, let item): VideoSiteVideoView(siteId: site, item: item)
        case .channel(let site, let url, let name): VideoSiteChannelView(siteId: site, url: url, name: name)
        case .playlist(let site, let item): VideoSiteListView(siteId: site, item: item)
        }
    }
    /// Where choosing something leads, if anywhere.
    static func of(_ item: ForeignSiteItem, site: String) -> VideoSitesRoute? {
        switch item.kind {
        case .video, .nested: .video(site: site, item: item)
        case .channel: .channel(site: site, url: item.url, name: item.name)
        case .playlist: .playlist(site: site, item: item)
        default: nil
        }
    }
}

/// A list a site sends in pages.
@MainActor @Observable
final class VideoSitePages {
    private(set) var page = ForeignSitePage()
    private(set) var isLoading = false
    private(set) var failure: String?
    private(set) var isLoaded = false
    private var turn = 0

    func load(_ first: @escaping () async throws -> ForeignSitePage) async {
        turn += 1
        let mine = turn
        (page, failure, isLoading, isLoaded) = (ForeignSitePage(), nil, true, false)
        do {
            if OfflineMode.shared.isOn { throw ForeignError(message: "Pier is in offline mode.") }
            let got = try await first()
            guard mine == turn else { return }
            page = got
        } catch {
            guard mine == turn else { return }
            if !Task.isCancelled { failure = error.localizedDescription }
        }
        isLoading = false
        isLoaded = !Task.isCancelled
    }
    func more(_ runner: ForeignSiteRunner) async {
        guard !isLoading, failure == nil, let pager = page.pager else { return }
        isLoading = true
        let mine = turn
        do {
            let next = try await runner.next(pager)
            guard mine == turn else { return }
            page.add(next)
        } catch {
            guard mine == turn else { return }
            if !Task.isCancelled { failure = error.localizedDescription }
        }
        isLoading = false
    }
    /// After a failed page: what is there stays.
    func tryAgain(_ runner: ForeignSiteRunner) async { failure = nil; await more(runner) }
}

/// "Video sites": what a site shows on its first page, and searching it.
struct VideoSitesView: View {
    @State private var siteId: String?
    @State private var pages = VideoSitePages()
    @State private var abilities: ForeignSiteAbilities?
    @State private var query = ""
    @State private var asked = ""
    @State private var forChannels = false
    @State private var reload = 0
    private let store = VideoSites.shared

    private var site: ForeignSite? { store.usable.first { $0.id == siteId } ?? store.usable.first }
    private struct Question: Hashable { var site: String?, settings: [String: String]?, version: String?, words: String, forChannels: Bool, reload: Int }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if store.usable.count > 1, Studio.on {
                    StudioTabs(options: store.usable.map { ($0.id, $0.name) },
                               selection: Binding(get: { site?.id ?? "" }, set: { siteId = $0; query = ""; asked = ""; forChannels = false }))
                } else if store.usable.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(store.usable) { s in
                                Chip(title: s.name, isSelected: s.id == site?.id) { siteId = s.id; query = ""; asked = ""; forChannels = false }
                            }
                        }
                        .padding(.horizontal, Spacing.page)
                    }
                }
                if !asked.isEmpty, abilities?.channels == true {
                    HarborSegments("Look for", selection: $forChannels, options: [(false, "Videos"), (true, "Channels")])
                        .frame(maxWidth: Studio.on ? 240 : nil).padding(.horizontal, Spacing.page)
                }
                if let site {
                    if asked.isEmpty, abilities?.home == false, Studio.on {
                        StudioEmpty(symbol: "magnifyingglass", title: "Search \(site.name)", message: "This site has no first page.").padding(.top, 80)
                    } else if asked.isEmpty, abilities?.home == false {
                        Text("This site has no first page. Search it instead.").font(.subheadline).foregroundStyle(Color.inkMuted)
                            .frame(maxWidth: .infinity).padding(.top, 60)
                    } else {
                        VideoSiteGrid(pages: pages, site: site, empty: asked.isEmpty ? "The site shows nothing here." : "Nothing found for \u{201C}\(asked)\u{201D}.") { reload += 1 }
                    }
                } else {
                    EmptyStateView(symbol: "play.rectangle.on.rectangle", title: "No video sites", message: "Add one by link in Extensions.").padding(.top, 80)
                }
            }
            .padding(.vertical, 12)
        }
        .scrollDismissesKeyboard(.immediately)
        .harborBackground()
        .navigationTitle(store.usable.count == 1 ? site?.name ?? "Video sites" : "Video sites")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search \(site?.name ?? "")")
        .onSubmit(of: .search) { asked = query.trimmingCharacters(in: .whitespacesAndNewlines) }
        .onChange(of: query) { if query.isEmpty { asked = ""; forChannels = false } }
        .toolbar {
            if let site {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { VideoSiteSettingsView(id: site.id) } label: { Image(systemName: "slider.horizontal.3") }.accessibilityLabel("\(site.name) settings")
                }
            }
        }
        .refreshable { reload += 1 }
        .task(id: Question(site: site?.id, settings: site?.settings, version: site?.version, words: asked, forChannels: forChannels, reload: reload)) { await load() }
    }

    private struct Loaded: Equatable { var site: String, words: String, forChannels: Bool, reload: Int, settings: [String: String], version: String }
    @State private var loaded: Loaded?
    private func load() async {
        guard let site else { return }
        let want = Loaded(site: site.id, words: asked, forChannels: forChannels, reload: reload, settings: site.settings, version: site.version)
        // Coming back from a video keeps the list and the place in it.
        guard loaded != want else { return }
        let runner = store.runner(site), words = asked, forChannels = forChannels
        if loaded?.site != site.id || loaded?.version != site.version { abilities = nil }
        await pages.load {
            let can = try await runner.abilities()
            abilities = can
            if words.isEmpty { return can.home ? try await runner.home() : ForeignSitePage() }
            return forChannels && can.channels ? try await runner.channels(words) : try await runner.search(words)
        }
        if !Task.isCancelled { loaded = want }
    }
}

/// Cards in as many columns as fit, loading on as the end comes near.
struct VideoSiteGrid: View {
    let pages: VideoSitePages
    let site: ForeignSite
    var empty: String
    var retry: () -> Void
    private var runner: ForeignSiteRunner { VideoSites.shared.runner(site) }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 16, alignment: .top)], alignment: .leading, spacing: Studio.on ? 26 : 20) {
            ForEach(pages.page.items) { item in
                VideoSiteCard(item: item, siteId: site.id)
                    .onAppear { if item.id == pages.page.items.last?.id { Task { await pages.more(runner) } } }
            }
            if Studio.on, pages.isLoading, pages.page.items.isEmpty { ForEach(0..<4, id: \.self) { _ in skeleton } }
        }
        .padding(.horizontal, Spacing.page)
        if pages.isLoading, !Studio.on || !pages.page.items.isEmpty { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24) }
        if let failure = pages.failure {
            VStack(spacing: 12) {
                StatusLine(kind: .failure, text: failure)
                Button("Try again") { if pages.page.items.isEmpty { retry() } else { Task { await pages.tryAgain(runner) } } }.siteButton()
            }
            .padding(.horizontal, Spacing.page)
        } else if pages.isLoaded, !pages.isLoading, pages.page.items.isEmpty {
            Text(empty).font(Studio.on ? .studio(Studio.labelSize) : .subheadline).foregroundStyle(Color.inkMuted).frame(maxWidth: .infinity).padding(.top, 40)
        }
    }

    private var skeleton: some View {
        VStack(alignment: .leading, spacing: 10) {
            Skeleton(radius: 10).aspectRatio(16 / 9, contentMode: .fit)
            Skeleton(radius: 4).frame(width: 220, height: 13)
            Skeleton(radius: 4).frame(width: 150, height: 11)
        }
        .accessibilityHidden(true)
    }
}

private extension View {
    @ViewBuilder func siteButton() -> some View {
        if Studio.on { buttonStyle(.studio(.secondary)) } else { buttonStyle(.bordered) }
    }
}

struct VideoSiteCard: View {
    let item: ForeignSiteItem
    let siteId: String

    var body: some View {
        if let route = VideoSitesRoute.of(item, site: siteId) {
            if Studio.on { NavigationLink(value: route) { card }.buttonStyle(.pressScale) } else { NavigationLink(value: route) { card }.buttonStyle(.plain) }
        } else {
            card.opacity(0.6).accessibilityHint("Pier can't open this")
        }
    }
    @ViewBuilder private var card: some View {
        if item.kind == .channel {
            HStack(spacing: 14) {
                RemoteImage(url: VideoSites.picture(item.picture), maxPoints: 64) { Image(systemName: "person.crop.circle").font(.title).foregroundStyle(Color.inkSubtle) }
                    .frame(width: 56, height: 56).background(Color.elevated).clipShape(Circle()).accessibilityHidden(true)
                words
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        } else {
            VStack(alignment: .leading, spacing: Studio.on ? 10 : 8) {
                Color.elevated.aspectRatio(16 / 9, contentMode: .fit)
                    .overlay { RemoteImage(url: VideoSites.picture(item.picture), maxPoints: 420) { Image(systemName: "play.rectangle").font(.title2).foregroundStyle(Color.inkSubtle) } }
                    .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                    .overlay(alignment: .bottomTrailing) {
                        if let corner, Studio.on, !item.isLive {
                            StudioArtPill(text: corner).padding(8)
                        } else if let corner, Studio.on {
                            Text(corner.capitalized).font(.studio(Studio.microSize, .semibold)).foregroundStyle(.white)
                                .padding(.horizontal, 8).frame(height: 21).background(Color.danger, in: Capsule()).padding(8)
                        } else if let corner {
                            Text(corner).font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(.white)
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(item.isLive ? Color.danger : .black.opacity(0.75), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .padding(8)
                        }
                    }
                    .accessibilityHidden(true)
                words
            }
            .contentShape(Rectangle())
        }
    }
    private var corner: String? {
        if item.isLive { return "LIVE" }
        if item.kind == .playlist { return item.count.map { "\($0) videos" } ?? "Playlist" }
        return item.duration.map(VideoSiteFormat.length)
    }
    private var words: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.name).font(Studio.on ? .studio(Studio.bodySize, .semibold) : .subheadline.weight(.semibold)).foregroundStyle(Color.ink)
                .lineLimit(2).multilineTextAlignment(.leading)
            if let line = VideoSiteFormat.about(item) {
                Text(line).font(Studio.on ? .studio(Studio.metaSize) : .footnote).foregroundStyle(Studio.on ? Color.inkSubtle : Color.inkMuted).lineLimit(1)
            }
            if !item.opens { Text(item.kind == .locked ? "Members only" : "Pier can't open this").font(.footnote).foregroundStyle(Color.inkSubtle) }
        }
        .accessibilityElement(children: .combine)
    }
}

enum VideoSiteFormat {
    static func length(_ seconds: Double) -> String {
        let s = Int(min(seconds, 360_000))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
    static func count(_ n: Int) -> String { n.formatted(.number.notation(.compactName)) }
    static func about(_ item: ForeignSiteItem, person: Bool = true) -> String? {
        [item.kind == .channel ? item.followers.map { count($0) + " followers" } : nil, person ? item.person?.name : nil,
         item.views.flatMap { $0 > 0 ? count($0) + (item.isLive ? " watching" : " views") : nil },
         item.date.map { $0.formatted(.relative(presentation: .named)) }].compactMap { $0 }.joined(separator: " · ").nilIfEmpty
    }
}

/// One video: play it, read about it, go on to others like it.
struct VideoSiteVideoView: View {
    let siteId: String
    let item: ForeignSiteItem
    @State private var video: ForeignSiteVideo?
    @State private var failure: String?
    @State private var wantsYouTube = false
    @State private var isStarting = false
    @State private var showsAll = false
    @State private var reload = 0
    @State private var related = VideoSitePages()
    private let store = VideoSites.shared

    var body: some View {
        let shown = video?.item ?? item
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Button(action: play) {
                    Color.elevated.aspectRatio(16 / 9, contentMode: .fit)
                        .overlay { RemoteImage(url: VideoSites.picture(shown.picture ?? item.picture), maxPoints: 900) { Color.elevated } }
                        .overlay {
                            if video == nil && failure == nil || isStarting { ProgressView().controlSize(.large).tint(.white) } else if canPlay {
                                Image(systemName: "play.fill").font(.system(size: 26)).foregroundStyle(.white).frame(width: 68, height: 68).background(.black.opacity(0.55), in: Circle())
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
                }
                .buttonStyle(.plain).disabled(!canPlay || isStarting).accessibilityLabel("Play \(shown.name)")
                VStack(alignment: .leading, spacing: 8) {
                    if shown.isLive { Badge(text: Studio.on ? "Live" : "LIVE", tint: .danger) }
                    Text(shown.name).font(Studio.on ? .studio(21, .semibold) : .title3.weight(.semibold)).foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true)
                    if let line = line(shown) { Text(line).font(Studio.on ? .studio(Studio.metaSize) : .footnote).foregroundStyle(Color.inkMuted) }
                }
                if Studio.on, failure == nil {
                    StudioSplitButton(title: "Play", action: play)
                        .disabled(!canPlay || isStarting).opacity(!canPlay || isStarting ? 0.4 : 1)
                }
                if let failure {
                    StatusLine(kind: .failure, text: failure)
                    Button("Try again") { reload += 1 }.siteButton()
                } else if youTube == nil, let problem = video?.problem { StatusLine(kind: .info, text: problem) }
                if let person = shown.person ?? item.person { channel(person) }
                if let about = shown.about?.nilIfEmpty {
                    Text(about).font(Studio.on ? .studio(Studio.labelSize) : .subheadline).foregroundStyle(Color.inkMuted).lineLimit(showsAll ? nil : 4).textSelection(.enabled)
                    Button(showsAll ? "Show less" : "Show more") { withAnimation(.harbor()) { showsAll.toggle() } }
                        .font(Studio.on ? .studio(Studio.metaSize, .semibold) : .subheadline.weight(.semibold))
                        .frame(minHeight: Studio.on ? 44 : nil).padding(.top, Studio.on ? -14 : 0)
                }
            }
            .padding(.horizontal, Spacing.page).padding(.vertical, 12)
            if let site = store.site(siteId), !related.page.items.isEmpty {
                LazyVStack(alignment: .leading, spacing: 14) {
                    Text("More like this").font(Studio.on ? .studio(Studio.sectionSize, .semibold) : .headline).foregroundStyle(Color.ink).padding(.horizontal, Spacing.page).accessibilityAddTraits(.isHeader)
                    VideoSiteGrid(pages: related, site: site, empty: "") {}
                }
                .padding(.bottom, 28)
            }
        }
        .harborBackground()
        .navigationTitle(store.site(siteId)?.name ?? "Video")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: reload) { await load() }
    }

    /// Set once the site's own code has had its turn and found nothing to play in a YouTube video.
    private var youTube: String? { wantsYouTube || video?.choices.isEmpty == true ? YouTubeVideo.id(ofLink: item.url) : nil }
    private var canPlay: Bool { video?.choices.isEmpty == false || youTube != nil }

    private func line(_ shown: ForeignSiteItem) -> String? {
        [VideoSiteFormat.about(shown, person: false), video?.likes.flatMap { $0 > 0 ? VideoSiteFormat.count($0) + " likes" : nil }, shown.duration.map(VideoSiteFormat.length)]
            .compactMap { $0 }.joined(separator: " · ").nilIfEmpty
    }
    @ViewBuilder private func channel(_ person: ForeignSitePerson) -> some View {
        let label = HStack(spacing: 12) {
            RemoteImage(url: VideoSites.picture(person.icon), maxPoints: 48) { Image(systemName: "person.crop.circle").font(.title2).foregroundStyle(Color.inkSubtle) }
                .frame(width: 40, height: 40).background(Color.elevated).clipShape(Circle()).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(person.name).font(Studio.on ? .studio(Studio.bodySize, .semibold) : .subheadline.weight(.semibold)).foregroundStyle(Color.ink)
                if let n = person.followers, n > 0 { Text(VideoSiteFormat.count(n) + " followers").font(Studio.on ? .studio(Studio.metaSize) : .footnote).foregroundStyle(Color.inkMuted) }
            }
            Spacer(minLength: 0)
            if person.url != nil { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.inkSubtle).accessibilityHidden(true) }
        }
        .padding(12).background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        if let url = person.url { NavigationLink(value: VideoSitesRoute.channel(site: siteId, url: url, name: person.name)) { label }.buttonStyle(.plain) } else { label }
    }

    private func load() async {
        guard video == nil, let site = store.usable.first(where: { $0.id == siteId }) else { return }
        failure = nil
        let runner = store.runner(site)
        do {
            if OfflineMode.shared.isOn { throw ForeignError(message: "Pier is in offline mode.") }
            video = try await runner.video(item.url)
        } catch {
            guard !Task.isCancelled else { return }
            guard YouTubeVideo.id(ofLink: item.url) != nil, (error as? ForeignError)?.isOffline != true, !OfflineMode.shared.isOn else { failure = error.localizedDescription; return }
            wantsYouTube = true
        }
        if (try? await runner.abilities())?.related == true { await related.load { try await runner.related(item.url) } }
    }
    private func play() {
        guard let site = store.usable.first(where: { $0.id == siteId }) else { return }
        if let youTube { return store.playYouTube(youTube, video?.item ?? item, from: site) }
        guard let video else { return }
        isStarting = true
        Task { await store.play(video, from: site); isStarting = false }
    }
}

struct VideoSiteChannelView: View {
    let siteId: String, url: String, name: String
    @State private var about: ForeignSiteItem?
    @State private var pages = VideoSitePages()
    @State private var reload = 0
    @State private var loaded = -1

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if let banner = VideoSites.picture(about?.banner) {
                    Color.elevated.frame(height: 120).overlay { RemoteImage(url: banner, maxPoints: 900) { Color.elevated } }.clipped().accessibilityHidden(true)
                }
                HStack(spacing: 14) {
                    RemoteImage(url: VideoSites.picture(about?.picture), maxPoints: 72) { Image(systemName: "person.crop.circle").font(.largeTitle).foregroundStyle(Color.inkSubtle) }
                        .frame(width: 64, height: 64).background(Color.elevated).clipShape(Circle()).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(about?.name ?? name).font(Studio.on ? .studio(22, .semibold) : .title3.weight(.semibold)).foregroundStyle(Color.ink)
                        if let n = about?.followers, n > 0 { Text(VideoSiteFormat.count(n) + " followers").font(Studio.on ? .studio(Studio.metaSize) : .footnote).foregroundStyle(Color.inkMuted) }
                    }
                }
                .padding(.horizontal, Spacing.page)
                if let d = about?.about?.nilIfEmpty { Text(d).font(Studio.on ? .studio(Studio.labelSize) : .footnote).foregroundStyle(Color.inkMuted).lineLimit(4).padding(.horizontal, Spacing.page) }
                if let site = VideoSites.shared.site(siteId) { VideoSiteGrid(pages: pages, site: site, empty: "This channel shows no videos.") { reload += 1 } }
            }
            .padding(.vertical, 12)
        }
        .harborBackground()
        .navigationTitle(about?.name ?? name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: reload) {
            guard loaded != reload, let site = VideoSites.shared.usable.first(where: { $0.id == siteId }) else { return }
            let runner = VideoSites.shared.runner(site)
            if !OfflineMode.shared.isOn { about = (try? await runner.channel(url)) ?? about }
            await pages.load { try await runner.channelVideos(url) }
            if !Task.isCancelled { loaded = reload }
        }
    }
}

struct VideoSiteListView: View {
    let siteId: String
    let item: ForeignSiteItem
    @State private var pages = VideoSitePages()
    @State private var reload = 0
    @State private var loaded = -1

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if let site = VideoSites.shared.site(siteId) { VideoSiteGrid(pages: pages, site: site, empty: "This playlist is empty.") { reload += 1 } }
            }
            .padding(.vertical, 12)
        }
        .harborBackground()
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: reload) {
            guard loaded != reload, let site = VideoSites.shared.usable.first(where: { $0.id == siteId }) else { return }
            let runner = VideoSites.shared.runner(site)
            await pages.load { try await runner.playlist(item.url) }
            if !Task.isCancelled { loaded = reload }
        }
    }
}
