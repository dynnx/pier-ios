import SwiftUI

/// "Auto-select the best source": when to stop waiting for slower addons, and which source comes next.
extension StreamPickerModel {
    /// What a show last played from. `addon` alone matches another release of the same addon.
    struct Favorite { var group: String?; var addon: String? }

    /// A slow addon must not hold up the video: the pick is made shortly after the first playable source, later when
    /// little has answered, and never waits longer than this while there is something to play.
    private static let longestWait: TimeInterval = 10

    /// The best playable source that hasn't been tried. Waits for the addons while a better one may still come; nil when
    /// they are all done and nothing is left. Runs beside `load()`.
    func autoPick(favorite: Favorite? = nil, tried: Set<String> = []) async -> ScoredStream? {
        let began = Date()
        var firstSeen: Date?
        while !Task.isCancelled {
            let pick = best(favorite: favorite, tried: tried)
            if hasAllAnswers { return pick }
            if let pick {
                let seen = firstSeen ?? Date()
                firstSeen = seen
                let waited = Date().timeIntervalSince(seen)
                // Another one after a failure has waited enough already.
                if !tried.isEmpty || Date().timeIntervalSince(began) >= Self.longestWait { return pick }
                let mostAnswered = total > 0 && Double(answered) / Double(total) >= 0.8
                if !isWaiting(for: favorite), waited >= (pick.isCached || mostAnswered ? 1.5 : 4) { return pick }
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return nil
    }

    private func best(favorite: Favorite?, tried: Set<String>) -> ScoredStream? {
        let playable = ranked.all.filter { !tried.contains($0.id) && PlaybackBuilder.canPlay($0.stream) }
        if tried.isEmpty, let same = PlaybackBuilder.same(as: favorite, in: playable) { return same }
        return playable.first { $0.id == ranked.primary?.id } ?? playable.first
    }

    /// The show's usual addon was asked and hasn't answered yet.
    private func isWaiting(for favorite: Favorite?) -> Bool {
        guard let addon = favorite?.addon, !answeredAddons.contains(addon) else { return false }
        return AddonStore.shared.active.contains { $0.manifest.id == addon && $0.provides("stream") }
    }

    /// Subtitles are asked for together with the streams; a slow subtitle addon holds the video up for a moment at most.
    func waitForSubtitles(_ limit: TimeInterval = 3) async {
        let end = Date().addingTimeInterval(limit)
        while !hasSubtitles, Date() < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
    }

    /// Why the list is shown although the best source should have started. Nil when the empty list says so itself.
    func autoPlayProblem(tried: Int) -> String? {
        if tried > 1 { return "The best sources didn't open, so pick another one." }
        if tried == 1 { return "The best source didn't open, so pick another one." }
        let streams = ranked.all.map(\.stream)
        if streams.isEmpty { return nil }
        if streams.contains(where: { $0.infoHash != nil }) {
            return TorrentEngine.isOn ? TorrentEngine.Problem.wifiOnly.localizedDescription : StreamResolveError.needsTorrents
        }
        return "These sources don't play inside Pier, so pick one to open it."
    }
}

/// The title's art while the best source is being found, so the list of sources never shows on the way to the video.
/// Looks like the player's own loading screen, which takes over from it.
struct FindingSourceView: View {
    let meta: MetaItem
    let video: Video?
    var status: String
    let choose: () -> Void
    let cancel: () -> Void

    var body: some View {
        ZStack {
            Color.black
                .overlay {
                    RemoteImage(url: meta.heroBackgroundURL ?? meta.posterURL, maxPoints: 500) { Color.black }
                        .blur(radius: Studio.on ? 18 : 28, opaque: true)
                        .opacity(Studio.on ? 0.34 : 0.45)
                }
                .clipped()
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                VStack(spacing: 10) {
                    name
                    if let video { episode(video) }
                    HStack(spacing: 10) {
                        ProgressView().tint(Color.ink)
                        Text(status)
                            .font(Studio.on ? .studio(Studio.bodySize) : .system(size: 14, weight: .medium))
                            .foregroundStyle(Studio.on ? Color.ink.opacity(0.75) : Color.inkMuted)
                    }
                    .padding(.top, 12)
                }
                .accessibilityElement(children: .combine)
                HStack(spacing: 10) {
                    if Studio.on {
                        Button("Choose a source", action: choose).buttonStyle(.studio())
                        Button("Cancel", action: cancel).buttonStyle(.studio())
                    } else {
                        Button("Choose a source", action: choose).buttonStyle(GlassPillStyle())
                        Button("Cancel", action: cancel).buttonStyle(GlassPillStyle())
                    }
                }
                .padding(.top, 22)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: 560)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var name: some View {
        let text = Text(meta.name).font(Studio.on ? .studio(30, .semibold) : .display(28, weight: .semibold)).foregroundStyle(Color.ink)
            .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.7)
        if Studio.on, let logo = meta.heroLogoURL {
            RemoteImage(url: logo, contentMode: .fit, maxPoints: 300) { text.frame(maxWidth: .infinity, maxHeight: .infinity) }
                .frame(maxWidth: 270, maxHeight: 92)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(meta.name)
        } else { text }
    }

    private func episode(_ video: Video) -> some View {
        HStack(spacing: 7) {
            if let season = video.season, let number = video.episode {
                Text("Season \(season), episode \(number)").fontWeight(.medium).foregroundStyle(Color.ink).fixedSize()
            }
            if let title = video.title?.nilIfEmpty { Text(title).foregroundStyle(Color.ink.opacity(0.6)) }
        }
        .font(Studio.on ? .studio(Studio.bodySize) : .system(size: 15)).lineLimit(1)
    }
}
