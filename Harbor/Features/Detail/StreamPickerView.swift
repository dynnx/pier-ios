import SwiftUI
import Observation

@MainActor
@Observable
final class StreamPickerModel {
    let meta: MetaItem
    let video: Video?

    private(set) var ranked: RankedStreams = .empty
    private(set) var answered = 0
    private(set) var total = 0
    private(set) var isLoading = false
    private(set) var failures: [String] = []
    private(set) var subtitles: [SubtitleTrack] = []
    private(set) var hasLoaded = false
    /// Every addon has answered or given up; subtitles may still be on their way.
    private(set) var hasAllAnswers = false
    private(set) var hasSubtitles = false
    @ObservationIgnored private(set) var answeredAddons: Set<String> = []
    @ObservationIgnored private var raw: [AddonStream] = []

    init(meta: MetaItem, video: Video?) { self.meta = meta; self.video = video }

    var pendingAddons: Int { max(total - answered, 0) }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        // Left half way (another tab, back): the next look starts over.
        defer { isLoading = false }
        failures = []; answered = 0; answeredAddons = []; hasAllAnswers = false; hasSubtitles = false
        let meta = await TMDB.withIMDb(meta)
        let target = PlaybackBuilder.streamTarget(meta: meta, video: video)
        total = AddonStore.shared.streamSourceCount(type: target.type, id: target.id, meta: meta, video: video)
        raw = PlaybackBuilder.embeddedStreams(meta: meta, video: video)
        if !raw.isEmpty { ranked = await PlaybackBuilder.rank(raw, meta: meta, video: video) }

        async let subs: Void = loadSubtitles(type: target.type, id: target.id)
        for await batch in AddonStore.shared.streams(type: target.type, id: target.id, meta: meta, video: video) {
            answered += 1
            answeredAddons.insert(batch.addon.manifest.id)
            if let e = batch.error { failures.append("\(batch.addon.manifest.name): \(e)") }
            guard !batch.streams.isEmpty else { continue }
            raw += batch.streams
            let result = await PlaybackBuilder.rank(raw, meta: meta, video: video)
            guard !Task.isCancelled else { return }
            withAnimation(.harbor(0.3)) { ranked = result }
        }
        guard !Task.isCancelled else { return }
        hasAllAnswers = true
        await subs
        hasLoaded = true
    }

    private func loadSubtitles(type: String, id: String) async {
        subtitles = await AddonStore.shared.subtitles(type: type, id: id)
        hasSubtitles = true
    }
}

struct StreamPickerView: View {
    let route: StreamRoute
    @State private var model: StreamPickerModel
    @State private var tier: StreamTier?
    @State private var showRejected = false
    @State private var resolvingId: String?
    @State private var alert: String?
    /// The torrent that waits for an OK: others in it see the device's address.
    @State private var askingFor: ScoredStream?
    /// Why debrid didn't play it.
    @State private var askingBecause: String?
    /// Finding the best source and starting it, with the title's art instead of the list.
    @State private var isFinding: Bool
    @State private var findingStatus = "Finding the best source"
    /// The video was started for the user, who hasn't seen the list.
    @State private var didAutoPlay = false
    /// Why the list is shown although the best source should have started.
    @State private var problem: String?
    /// The stream the user picked, remembered for the show's other episodes once it has played.
    @State private var picked: ScoredStream?
    @State private var startOver = false
    @State private var downloadNotice: StreamDownloadNotice?
    /// Studio: only streams of this addon.
    @State private var source: String?
    @Environment(\.openURL) private var openURL
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss

    init(route: StreamRoute, startOver: Bool = false) {
        self.route = route
        _model = State(initialValue: StreamPickerModel(meta: route.meta, video: route.video))
        _startOver = State(initialValue: startOver)
        _isFinding = State(initialValue: route.autoPlay && AppSettings.shared.autoPlayBestStream)
    }

    private var visible: [ScoredStream] {
        guard let tier else { return model.ranked.all }
        return model.ranked.all.filter { $0.tier == tier }
    }

    var body: some View {
        Group {
            if isFinding {
                FindingSourceView(meta: route.meta, video: route.video, status: TorrentEngine.shared.finding ?? findingStatus,
                                  choose: { showList() }, cancel: { dismiss() })
            } else {
                ScrollView {
                    if Studio.on { studio } else { classic }
                }
                .transition(.opacity)
            }
        }
        .harborBackground()
        .navigationTitle(isFinding ? "" : "Streams")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.load() }
        .task(id: isFinding) { if isFinding { await findAndPlay() } }
        .onChange(of: PlayerPresenter.shared.current?.id) { old, new in if old != nil, new == nil { playerClosed() } }
        .alert("Can't play this stream", isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) {
            if alert?.contains("streaming server") == true {
                Button("Open Settings") { router.sheet = .settings }
            }
            Button("OK", role: .cancel) {}
        } message: { Text(alert ?? "") }
        .alert("Play this torrent?", isPresented: Binding(get: { askingFor != nil }, set: { if !$0 { askingFor = nil } }),
               presenting: askingFor) { stream in
            Button("Play") { TorrentEngine.isAllowed = true; play(stream) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text([askingBecause, TorrentEngine.notice].compactMap { $0 }.joined(separator: "\n\n")) }
        .streamDownloadNotice($downloadNotice)
    }

    private var classic: some View {
        let store = AddonStore.shared
        return LazyVStack(alignment: .leading, spacing: 10) {
            header
            problemLine
            if !store.hasAnyStreamAddon && model.ranked.all.isEmpty {
                EmptyStateView(symbol: "puzzlepiece.extension", title: "No stream addons yet",
                               message: "Pier ships no sources of its own. Install a stream addon you're authorized to use and its streams will show up here.",
                               actionTitle: "Open Addons") { router.sheet = .addons }
                    .frame(minHeight: 380)
            } else if model.ranked.all.isEmpty && model.isLoading {
                ForEach(0..<6, id: \.self) { _ in Skeleton().frame(height: 86) }
            } else if model.ranked.all.isEmpty && model.hasLoaded {
                EmptyStateView(symbol: "exclamationmark.magnifyingglass", title: "No streams found",
                               message: emptyMessage, actionTitle: "Try again") { Task { await model.load() } }
                    .frame(minHeight: 340)
            } else {
                if model.ranked.byTier.count > 1 { tierBar }
                if let resumeAt {
                    HarborSegments("Start", selection: $startOver, options: [(false, "Resume at \(resumeAt.clockString)"), (true, "Start over")])
                }
                if tier == nil, let best = model.ranked.primary {
                    StreamRow(stream: best, isBest: true, isResolving: resolvingId == best.id) { play(best) }
                        .streamDownloadMenu(best, media: route, play: { play(best) }, download: { download(best) })
                }
                ForEach(visible.filter { tier != nil || $0.id != model.ranked.primary?.id }) { s in
                    StreamRow(stream: s, isBest: false, isResolving: resolvingId == s.id) { play(s) }
                        .streamDownloadMenu(s, media: route, play: { play(s) }, download: { download(s) })
                }
            }
            if !model.ranked.rejected.isEmpty { rejectedSection }
            if !model.failures.isEmpty && model.hasLoaded {
                Text(model.failures.joined(separator: "\n"))
                    .font(.system(size: 12)).foregroundStyle(Color.inkSubtle)
                    .padding(.top, 6)
            }
        }
        .padding(.horizontal, Spacing.page)
        .padding(.bottom, 28)
    }

    // MARK: Studio

    private struct SourceGroup: Identifiable { var id: String; var streams: [ScoredStream] }

    /// The streams that pass the filters under their addon, the addon with the best one first.
    private var groups: [SourceGroup] {
        var order: [String] = [], found: [String: [ScoredStream]] = [:]
        for s in visible where (source == nil || s.stream.addonName == source) && !(showsBest && s.id == model.ranked.primary?.id) {
            if found[s.stream.addonName] == nil { order.append(s.stream.addonName) }
            found[s.stream.addonName, default: []].append(s)
        }
        return order.map { SourceGroup(id: $0, streams: found[$0] ?? []) }
    }
    private var sources: [String] {
        var seen = Set<String>()
        return model.ranked.all.map(\.stream.addonName).filter { seen.insert($0).inserted }
    }
    private var showsBest: Bool { tier == nil && source == nil }

    private var studio: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            studioHeader
            problemLine
            if !AddonStore.shared.hasAnyStreamAddon && model.ranked.all.isEmpty {
                EmptyStateView(symbol: "puzzlepiece.extension", title: "No stream addons yet",
                               message: "Pier ships no sources of its own. Install a stream addon you're authorized to use and its streams will show up here.",
                               actionTitle: "Open Addons") { router.sheet = .addons }
                    .frame(minHeight: 380)
            } else if model.ranked.all.isEmpty && model.isLoading {
                ForEach(0..<7, id: \.self) { _ in studioSkeleton }
            } else if model.ranked.all.isEmpty && model.hasLoaded {
                EmptyStateView(symbol: "exclamationmark.magnifyingglass", title: "No streams found",
                               message: emptyMessage, actionTitle: "Try again") { Task { await model.load() } }
                    .frame(minHeight: 340)
            } else {
                if model.ranked.byTier.count > 1 || sources.count > 1 { studioFilters }
                if let resumeAt {
                    HarborSegments("Start", selection: $startOver, options: [(false, "Resume at \(resumeAt.clockString)"), (true, "Start over")])
                        .padding(.top, 6)
                }
                if showsBest, let best = model.ranked.primary {
                    studioSource("Best match", detail: best.stream.addonName)
                    row(best, isFirst: true)
                }
                ForEach(groups) { group in
                    studioSource(group.id.nilIfEmpty ?? "Other", detail: "\(group.streams.count)")
                    ForEach(group.streams) { s in row(s, isFirst: s.id == group.streams.first?.id) }
                }
                if groups.isEmpty, !showsBest {
                    Text("No streams match both filters.").font(.studio(Studio.labelSize)).foregroundStyle(Color.inkMuted)
                        .frame(maxWidth: .infinity).padding(.vertical, 60)
                }
            }
            if !model.ranked.rejected.isEmpty { rejectedSection }
            if !model.failures.isEmpty && model.hasLoaded {
                Text(model.failures.joined(separator: "\n")).font(.studio(12)).foregroundStyle(Color.inkSubtle).padding(.top, 10)
            }
        }
        .padding(.horizontal, Spacing.page)
        .padding(.bottom, 28)
    }

    private func row(_ s: ScoredStream, isFirst: Bool) -> some View {
        StreamRow(stream: s, isBest: showsBest && s.id == model.ranked.primary?.id, isResolving: resolvingId == s.id) { play(s) }
            .streamDownloadMenu(s, media: route, play: { play(s) }, download: { download(s) })
            .overlay(alignment: .top) { if !isFirst { Rectangle().fill(Color.edgeSoft).frame(height: 1) } }
    }

    private func studioSource(_ title: String, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.studio(16, .semibold)).foregroundStyle(Color.ink)
            Text(detail).font(.studio(Studio.metaSize)).foregroundStyle(Color.inkSubtle).monospacedDigit()
        }
        .lineLimit(1)
        .padding(.top, 22).padding(.bottom, 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var studioHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(route.meta.name).font(.studio(Studio.titleSize, .semibold)).foregroundStyle(Color.ink).lineLimit(2).minimumScaleFactor(0.8)
                .accessibilityAddTraits(.isHeader)
            if let v = route.video {
                Text([v.episodeTag?.replacingOccurrences(of: " · ", with: " "), v.title].compactMap { $0 }.joined(separator: ", "))
                    .font(.studio(Studio.labelSize)).foregroundStyle(Color.inkMuted).lineLimit(2)
            }
            HStack(spacing: 8) {
                if model.isLoading {
                    ProgressView().controlSize(.small).tint(.inkMuted)
                    Text(model.total == 0 ? "Checking addons…" : "\(model.answered) of \(model.total) addons answered").contentTransition(.numericText())
                } else if model.hasLoaded {
                    let n = model.ranked.all.count
                    if n > 0 { Text("\(n) stream\(n == 1 ? "" : "s"), best first") }
                }
            }
            .font(.studio(Studio.metaSize)).foregroundStyle(Color.inkSubtle)
            .frame(minHeight: 22)
        }
        .padding(.top, 8).padding(.bottom, 6)
    }

    private var studioFilters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if sources.count > 1 {
                    Menu {
                        Picker("Source", selection: Binding(get: { source }, set: { new in withAnimation(.studioBase) { source = new } })) {
                            Text("All sources").tag(String?.none)
                            ForEach(sources, id: \.self) { Text($0).tag(Optional($0)) }
                        }
                    } label: { StudioMenuLabel(title: source ?? "All sources", isActive: source != nil) }
                    .accessibilityLabel("Source")
                    .accessibilityValue(source ?? "All sources")
                }
                if model.ranked.byTier.count > 1 {
                    Chip(title: "All", isSelected: tier == nil) { withAnimation(.studioBase) { tier = nil } }
                    ForEach(model.ranked.byTier, id: \.tier) { group in
                        Chip(title: "\(group.tier.label)  \(group.streams.count)", isSelected: tier == group.tier) {
                            withAnimation(.studioBase) { tier = group.tier }
                        }
                    }
                }
            }
        }
        .scrollClipDisabled()
    }

    private var studioSkeleton: some View {
        HStack(alignment: .top, spacing: 14) {
            Skeleton(radius: 4).frame(width: 44, height: 16)
            VStack(alignment: .leading, spacing: 9) {
                Skeleton(radius: 4).frame(width: 170, height: 13)
                Skeleton(radius: 4).frame(width: 120, height: 11)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 16)
    }

    /// Saves a direct stream for offline viewing (long-press → Download).
    private func download(_ s: ScoredStream) {
        Haptics.tap()
        downloadNotice = StreamDownloadNotice(text: "Preparing download…", isWorking: true)
        Task {
            do {
                try await DownloadStore.shared.enqueue(meta: route.meta, video: route.video, stream: s.stream,
                                                       quality: s.headline, sizeHint: s.parsed.size,
                                                       subtitles: model.subtitles)
                Haptics.success()
                downloadNotice = StreamDownloadNotice(text: "Download started. Find it in Downloads.")
            } catch is CancellationError {
                downloadNotice = nil
            } catch {
                Haptics.warn()
                downloadNotice = StreamDownloadNotice(text: error.localizedDescription, isFailure: true)
            }
        }
    }

    private var emptyMessage: String {
        if model.ranked.rejected.isEmpty {
            return "None of your addons returned a stream for this title. It may not be released yet, or your addons don't cover it."
        }
        return "Every result was filtered out as a fake or mismatch. You can review the hidden results below."
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(route.meta.name)
                .font(.display(24, weight: .medium)).foregroundStyle(Color.ink).lineLimit(2)
            if let v = route.video {
                Text([v.episodeTag, v.title].compactMap { $0 }.joined(separator: " — "))
                    .font(.system(size: 15)).foregroundStyle(Color.inkMuted).lineLimit(2)
            }
            HStack(spacing: 8) {
                if model.isLoading {
                    ProgressView().controlSize(.small).tint(.inkMuted)
                    Text(model.total == 0 ? "Checking addons…" : "\(model.answered) of \(model.total) addons answered")
                } else if model.hasLoaded {
                    let n = model.ranked.all.count
                    Text("\(n) stream\(n == 1 ? "" : "s"), best first")
                }
            }
            .font(.system(size: 13)).foregroundStyle(Color.inkSubtle)
            .padding(.top, 2)
            .frame(minHeight: 20)
        }
        .padding(.top, 8).padding(.bottom, 4)
    }

    private var tierBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Chip(title: "All", isSelected: tier == nil) { withAnimation(.harbor()) { tier = nil } }
                ForEach(model.ranked.byTier, id: \.tier) { group in
                    Chip(title: "\(group.tier.label) · \(group.streams.count)", isSelected: tier == group.tier) {
                        withAnimation(.harbor()) { tier = group.tier }
                    }
                }
            }
        }
        .scrollClipDisabled()
    }

    private var rejectedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.harbor()) { showRejected.toggle() }
            } label: {
                HStack {
                    Image(systemName: "shield.lefthalf.filled")
                    Text("\(model.ranked.rejected.count) hidden as fake or mismatched")
                    Spacer()
                    Image(systemName: "chevron.down").rotationEffect(.degrees(showRejected ? 180 : 0))
                }
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color.inkMuted)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showRejected {
                ForEach(model.ranked.rejected) { r in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(r.reason).font(.system(size: 12, weight: Studio.on ? .medium : .semibold)).foregroundStyle(Color.danger)
                        Text(r.parsed.stream.fullText)
                            .font(.system(size: 12)).foregroundStyle(Color.inkSubtle).lineLimit(3)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(RejectedCard())
                }
            }
        }
        .padding(.top, 10)
    }

    /// Where this title was left, when it can be resumed.
    private var resumeAt: Double? {
        guard AppSettings.shared.resumePlayback else { return nil }
        let media = PlaybackBuilder.mediaRef(meta: route.meta, video: route.video)
        return LibraryStore.shared.resumePoint(metaId: route.meta.id, videoId: media.videoId)?.position
    }

    @ViewBuilder private var problemLine: some View {
        if let problem {
            Text(problem).font(Studio.on ? .studio(Studio.labelSize) : .system(size: 14)).foregroundStyle(Color.ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 6)
        }
        if resolvingId != nil, let finding = TorrentEngine.shared.finding {
            Text(finding).font(Studio.on ? .studio(Studio.labelSize) : .system(size: 14)).monospacedDigit()
                .foregroundStyle(Color.inkMuted)
                .padding(.vertical, 6)
        }
    }

    // MARK: Playing the best source

    private func showList(because problem: String? = nil) {
        didAutoPlay = false
        self.problem = problem
        withAnimation(.harbor(0.3)) { isFinding = false }
    }

    /// Starts the best source, then the next good ones when it doesn't open. The list only comes up when none does.
    private func findAndPlay() async {
        // Back from the video, or something else plays already: never start it again.
        guard !didAutoPlay else { return }
        if PlayerPresenter.shared.current != nil { didAutoPlay = true; return }
        let favorite = route.video == nil ? nil : PlaybackBuilder.favorite(of: route.meta.id)
        var tried: Set<String> = []
        var trouble: String?
        while let pick = await model.autoPick(favorite: favorite, tried: tried) {
            tried.insert(pick.id)
            await model.waitForSubtitles()
            do {
                let request = try await PlaybackBuilder.request(meta: route.meta, video: route.video, pick: pick, ranked: model.ranked,
                                                                subtitles: model.subtitles, startOver: startOver, from: model)
                guard !Task.isCancelled, isFinding else { return }
                didAutoPlay = true
                // Nobody pressed anything for this one, so it never takes the place of a video that started meanwhile.
                if PlayerPresenter.shared.current == nil { PlayerPresenter.shared.play(request, automatic: true) }
                return
            } catch {
                guard !Task.isCancelled else { return }
                if case TorrentEngine.Problem.needsConsent(let reason) = error {
                    guard isFinding else { return }
                    showList()
                    askingBecause = reason
                    askingFor = pick
                    return
                }
                if case DebridError.provider(let line) = error { trouble = line }
                if !AppSettings.shared.tryNextSourceOnFail || tried.count >= 5 { break }
                findingStatus = "Trying another source"
            }
        }
        guard !Task.isCancelled, isFinding else { return }
        showList(because: DebridStore.shared.takeNotice() ?? trouble ?? model.autoPlayProblem(tried: tried.count))
    }

    /// Goes back to where Play was pressed, unless the user was choosing from the list.
    private func playerClosed() {
        if let picked, route.video != nil, !PlayerPresenter.shared.lastFailed, AppSettings.shared.keepSameSource {
            LibraryStore.shared.rememberSource(metaId: route.meta.id, bingeGroup: picked.stream.behaviorHints?.bingeGroup, addonId: picked.stream.addonId)
        }
        picked = nil
        guard didAutoPlay else { return }
        if PlayerPresenter.shared.lastFailed {
            showList(because: "The video couldn't be played, so pick another source.")
        } else {
            var quietly = Transaction()
            quietly.disablesAnimations = true
            withTransaction(quietly) { dismiss() }
        }
    }

    private func play(_ s: ScoredStream) {
        guard resolvingId == nil else { return }
        resolvingId = s.id
        Haptics.tap()
        Task {
            defer { resolvingId = nil }
            do {
                let req = try await PlaybackBuilder.request(meta: route.meta, video: route.video, pick: s,
                                                            ranked: model.ranked, subtitles: model.subtitles, byHand: true,
                                                            startOver: startOver, from: model)
                picked = s
                problem = nil
                PlayerPresenter.shared.play(req)
            } catch StreamResolveError.external(let url) {
                openURL(url)
            } catch TorrentEngine.Problem.needsConsent(let reason) {
                askingBecause = reason
                _ = DebridStore.shared.takeNotice()     // said in the question
                askingFor = s
            } catch is CancellationError {
            } catch {
                Haptics.warn()
                _ = DebridStore.shared.takeNotice()
                alert = error.localizedDescription
            }
        }
    }
}

/// The card of one hidden result.
private struct RejectedCard: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if Studio.on { content.studioGroup(radius: 10) } else { content.harborCard(radius: Radius.md) }
    }
}

struct StreamRow: View {
    let stream: ScoredStream
    var isBest: Bool
    var isResolving: Bool
    var action: () -> Void

    private var playable: Bool { PlaybackBuilder.canTry(stream.stream) || stream.stream.ytId != nil || stream.stream.externalUrl != nil }

    private var tierTint: Color {
        switch stream.tier {
        case .uhdDv, .uhdHdr, .uhd: .accent
        case .p1080Hdr, .p1080: .ink
        case .rough: .danger
        default: .inkMuted
        }
    }

    var body: some View {
        Button(action: action) {
            if Studio.on { studio } else { classic }
        }
        .buttonStyle(.pressScale)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(isBest ? "Best match. " : "")\(stream.headline). \(stream.detailLine)\(stream.isCached ? ". Instant" : "")")
        .accessibilityAddTraits(.isButton)
    }

    private var classic: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 2) {
                Text(stream.parsed.resolution.label)
                    .font(.system(size: 15, weight: .heavy)).foregroundStyle(tierTint)
                if let hdr = stream.parsed.hdr {
                    Text(hdr.label).font(.system(size: 9.5, weight: .bold)).foregroundStyle(Color.inkMuted)
                }
            }
            .frame(width: 58, height: 52)
            .background(Color.elevated, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))

            VStack(alignment: .leading, spacing: 5) {
                if isBest {
                    Label("Best match", systemImage: "sparkles")
                        .font(.system(size: 11.5, weight: .bold)).foregroundStyle(Color.accent)
                }
                FlowBadges(badges: stream.badges)
                Text(stream.detailLine)
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(Color.inkMuted).lineLimit(2)
                if let name = (stream.stream.behaviorHints?.filename ?? stream.stream.title ?? stream.stream.description)?
                    .split(separator: "\n").first.map(String.init), !name.isEmpty {
                    Text(name).font(.system(size: 11.5)).foregroundStyle(Color.inkSubtle).lineLimit(2)
                }
                if !playable {
                    Label("Needs a streaming server", systemImage: "externaldrive.badge.exclamationmark")
                        .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.inkSubtle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Group {
                if isResolving {
                    ProgressView().tint(.ink)
                } else {
                    Image(systemName: stream.isCached ? "bolt.fill" : (playable ? "play.fill" : "lock.fill"))
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(stream.isCached ? Color.accent : Color.inkMuted)
                }
            }
            .frame(width: 28, height: 52)
        }
        .padding(12)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
            .strokeBorder(isBest ? Color.accent.opacity(0.6) : Color.edgeSoft, lineWidth: isBest ? 1.5 : 1))
        .opacity(playable ? 1 : 0.6)
    }

    // MARK: Studio

    /// Quality as plain text on the left, what the file is in the middle, how it plays on the right.
    private var studio: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(stream.parsed.resolution.label).font(.studio(Studio.bodySize, .semibold)).foregroundStyle(Color.ink)
                if let hdr = stream.parsed.hdr { Text(hdr.label).font(.studio(Studio.microSize)).foregroundStyle(Color.inkSubtle) }
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .frame(width: 50, alignment: .leading)

            VStack(alignment: .leading, spacing: 4) {
                let kind = studioKind, detail = studioDetail
                if !kind.isEmpty { Text(kind).font(.studio(Studio.labelSize, .medium)).foregroundStyle(Color.ink).lineLimit(1) }
                if !detail.isEmpty { Text(detail).font(.studio(Studio.metaSize)).foregroundStyle(Color.inkMuted).lineLimit(2) }
                if let name = (stream.stream.behaviorHints?.filename ?? stream.stream.title ?? stream.stream.description)?
                    .split(separator: "\n").first.map(String.init), !name.isEmpty {
                    Text(name).font(.studio(12)).foregroundStyle(Color.inkSubtle).lineLimit(2)
                }
                if !playable { Text("Needs a streaming server").font(.studio(12, .medium)).foregroundStyle(Color.inkMuted) }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)

            Group {
                if isResolving {
                    ProgressView().controlSize(.small).tint(.ink)
                } else {
                    Image(systemName: stream.isCached ? "bolt.fill" : (playable ? "play" : "lock")).font(.system(size: 13, weight: .medium))
                        .foregroundStyle(stream.isCached ? Color.ink : Color.inkSubtle)
                }
            }
            .frame(width: 24, height: 20)
        }
        .padding(.vertical, 13)
        .opacity(playable ? 1 : 0.55)
        .contentShape(Rectangle())
    }

    /// Everything the badges say after the resolution and HDR, as "HEVC, Atmos, 7.1, REMUX".
    private var studioKind: String {
        stream.badges.dropFirst(stream.parsed.hdr == nil ? 1 : 2).joined(separator: ", ")
    }

    /// The detail line without the addon, which is the title over the rows.
    private var studioDetail: String {
        let addon = stream.stream.addonName.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = stream.detailLine.components(separatedBy: " · ")
        if !addon.isEmpty, parts.first == addon { parts.removeFirst() }
        return parts.joined(separator: ", ")
    }
}

/// Badges on one line, clipped rather than wrapped (keeps row heights stable).
struct FlowBadges: View {
    let badges: [String]
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(Array(badges.prefix(7).enumerated()), id: \.offset) { _, b in Badge(text: b) }
            }
        }
        .scrollDisabled(true)
        .frame(height: 20)
    }
}
