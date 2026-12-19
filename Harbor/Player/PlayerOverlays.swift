import SwiftUI

// Non-control overlays: loading backdrop, gesture feedback, skip / up-next prompts, stats, lock, error.

/// Blurred artwork with the title and a spinner until the first frame arrives.
struct PlayerLoadingView: View {
    let vm: PlayerViewModel
    let close: () -> Void

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    // MARK: Studio

    /// The artwork, dim and out of focus, with the title's logo, what is happening, the source, and two ways out.
    private var studio: some View {
        ZStack {
            Color.black
                .overlay {
                    RemoteImage(url: vm.artwork, maxPoints: 500) { Color.black }
                        .blur(radius: 18, opaque: true)
                        .opacity(0.34)
                }
                .clipped()
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                VStack(spacing: 10) {
                    name
                    episode
                    HStack(spacing: 10) {
                        ProgressView().tint(Color.ink)
                        Text(status == "Loading…" ? "Preparing" : status)
                            .font(.studio(Studio.bodySize).monospacedDigit())
                            .foregroundStyle(Color.ink.opacity(0.75))
                            .contentTransition(.numericText())
                    }
                    .padding(.top, 12)
                    if let source { StudioArtPill(text: source).padding(.top, 4) }
                }
                .allowsHitTesting(false)
                .accessibilityElement(children: .combine)
                ways.padding(.top, 22)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: 560)
        }
    }

    @ViewBuilder private var name: some View {
        let text = Text(vm.title).font(.studio(30, .semibold)).foregroundStyle(Color.ink)
            .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.7)
        if let logo {
            RemoteImage(url: logo, contentMode: .fit, maxPoints: 300) { text.frame(maxWidth: .infinity, maxHeight: .infinity) }
                .frame(maxWidth: 270, maxHeight: 92)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(vm.title)
        } else { text }
    }

    @ViewBuilder private var episode: some View {
        let line = vm.studioLine(season: true)
        if line.lead != nil || line.rest != nil {
            HStack(spacing: 7) {
                if let lead = line.lead { Text(lead).fontWeight(.medium).foregroundStyle(Color.ink).fixedSize() }
                if let rest = line.rest { Text(rest).foregroundStyle(Color.ink.opacity(0.6)) }
            }
            .font(.studio(Studio.bodySize)).lineLimit(1)
        }
    }

    private var ways: some View {
        HStack(spacing: 10) {
            if !vm.sources.isEmpty {
                Button("Choose another source") { vm.open(.sources) }.buttonStyle(.studio())
            }
            Button("Cancel", action: close).buttonStyle(.studio())
        }
    }

    /// The same logo the title's own page shows, so it is usually in the picture cache already.
    private var logo: URL? {
        guard !vm.isLive, let media = vm.request.media, media.type == "movie" || media.type == "series",
              let id = [media.imdbId, media.metaId].compactMap({ $0 }).first(where: { $0.hasPrefix("tt") }) else { return nil }
        return URL(string: "https://images.metahub.space/logo/medium/\(id)/img")
    }

    private var source: String? {
        guard let source = vm.sources.first(where: { $0.id == vm.switchingSourceID ?? vm.currentSourceID }) else { return nil }
        return source.title.isEmpty ? source.detail.nilIfEmpty : source.title
    }

    // MARK: Classic

    private var classic: some View {
        ZStack {
            // The artwork lives in an overlay so its fill size never widens the screen's layout.
            Color.black
                .overlay {
                    if let artwork = vm.artwork {
                        AsyncImage(url: artwork) { phase in
                            if let image = phase.image {
                                image.resizable().aspectRatio(contentMode: .fill)
                                    .transition(.opacity)
                            }
                        }
                        .blur(radius: 28)
                        .opacity(0.55)
                    }
                }
                .clipped()
                .accessibilityHidden(true)
            LinearGradient(colors: [.black.opacity(0.35), .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)

            VStack(spacing: 14) {
                Text(vm.title)
                    .font(.display(28, weight: .semibold))
                    .foregroundStyle(Color.ink)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                if let subtitle = vm.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.inkMuted)
                        .lineLimit(1)
                }
                HStack(spacing: 10) {
                    ProgressView().tint(Color.ink)
                    Text(status)
                        .font(.system(size: 14, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color.inkMuted)
                        .contentTransition(.numericText())
                }
                .padding(.top, 6)
            }
            .padding(.horizontal, 40)
            .accessibilityElement(children: .combine)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private var status: String {
        if vm.reconnectAttempt > 0 { return "Reconnecting (\(vm.reconnectAttempt) of 3)…" }
        if vm.switchingSourceID != nil { return TorrentEngine.shared.finding ?? "Switching source…" }
        if TorrentEngine.shared.owns(vm.currentURL) { return TorrentEngine.shared.finding ?? TorrentEngine.shared.status ?? "Loading…" }
        if vm.bufferPercent > 0, vm.bufferPercent < 100 { return "Buffering \(vm.bufferPercent)%" }
        return "Loading…"
    }
}

/// Double-tap ripples, volume / brightness HUD, the 2× pill, toasts and the standalone spinner.
struct PlayerFeedbackOverlay: View {
    let vm: PlayerViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let feedback = vm.seekFeedback {
                HStack {
                    if feedback.forward { Spacer() }
                    SeekRipple(feedback: feedback, reduceMotion: reduceMotion)
                        .frame(maxWidth: 220)
                    if !feedback.forward { Spacer() }
                }
                .padding(.horizontal, 40)
                .transition(.opacity)
            }

            // Swipe-to-seek with the controls hidden: the same thumbnail and time the seek bar shows.
            if vm.isScrubbing, !vm.controlsVisible {
                VStack(spacing: 5) {
                    if let preview = vm.scrubPreview {
                        SeekPreviewThumbnail(image: preview, width: 200)
                    }
                    Text(vm.scrubPosition.clockString + " / " + vm.duration.clockString)
                        .font(.system(size: 15, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color.ink)
                }
                .padding(.horizontal, vm.scrubPreview == nil ? 14 : 6)
                .padding(.vertical, 6)
                .playerGlass(in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .transition(.opacity)
                .accessibilityHidden(true)
            }

            if vm.showSpinner, !vm.controlsVisible || vm.isLocked {
                ProgressView().controlSize(.large).tint(.white)
                    .transition(.opacity)
            }

            VStack(spacing: 8) {
                if vm.isBoosting {
                    HStack(spacing: 6) {
                        Text("2×").font(.system(size: 15, weight: Studio.on ? .semibold : .bold))
                        Image(systemName: "forward.fill").font(.system(size: 13, weight: Studio.on ? .semibold : .bold))
                    }
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .playerGlass(in: Capsule())
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    .accessibilityLabel("Playing at double speed")
                }
                if let hud = vm.hud {
                    LevelHUD(hud: hud)
                        .transition(.opacity)
                }
                if let toast = vm.toast {
                    Text(toast)
                        .font(.system(size: 14, weight: Studio.on ? .medium : .semibold))
                        .foregroundStyle(Color.ink)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 36)
                        .playerGlass(in: Capsule())
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }
                Spacer()
            }
            .padding(.top, 64)
        }
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.18), value: vm.seekFeedback)
        .animation(.easeOut(duration: 0.18), value: vm.hud != nil)
        .animation(.easeOut(duration: 0.18), value: vm.toast)
        .animation(.easeOut(duration: 0.18), value: vm.isBoosting)
        .animation(.easeOut(duration: 0.2), value: vm.showSpinner)
    }
}

private struct SeekRipple: View {
    let feedback: PlayerViewModel.SeekFeedback
    let reduceMotion: Bool
    @State private var pulse = false

    var body: some View {
        ZStack {
            if !reduceMotion {
                Circle()
                    .fill(Color.white.opacity(0.14))
                    .frame(width: 120, height: 120)
                    .scaleEffect(pulse ? 1.25 : 0.7)
                    .opacity(pulse ? 0 : 1)
            }
            VStack(spacing: 4) {
                Image(systemName: feedback.forward ? "forward.fill" : "backward.fill")
                    .font(.system(size: 22, weight: .semibold))
                Text("\(feedback.forward ? "+" : "−")\(feedback.seconds)s")
                    .font(.system(size: 16, weight: Studio.on ? .semibold : .bold).monospacedDigit())
                    .contentTransition(.numericText(value: Double(feedback.seconds)))
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.5), radius: 5)
        }
        .onChange(of: feedback.token, initial: true) {
            guard !reduceMotion else { return }
            pulse = false
            withAnimation(.easeOut(duration: 0.55)) { pulse = true }
        }
        .accessibilityHidden(true)
    }
}

private struct LevelHUD: View {
    let hud: PlayerViewModel.HUD

    private var level: Double {
        switch hud {
        case .volume(let v), .brightness(let v): return v
        }
    }

    private var symbol: String {
        switch hud {
        case .volume(let v):
            return v <= 0 ? "speaker.slash.fill" : (v < 0.34 ? "speaker.wave.1.fill" : (v < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"))
        case .brightness(let v):
            return v < 0.5 ? "sun.min.fill" : "sun.max.fill"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 24)
                .contentTransition(.symbolEffect(.replace))
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.22))
                    Capsule().fill(Color.white).frame(width: geo.size.width * level)
                }
            }
            .frame(width: 130, height: 5)
            Text("\(Int((level * 100).rounded()))")
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .frame(width: 30, alignment: .trailing)
        }
        .foregroundStyle(Color.ink)
        .padding(.horizontal, 14)
        .frame(height: 40)
        .playerGlass(in: Capsule())
        .accessibilityHidden(true)
    }
}

/// Bottom-trailing prompts: "Skip intro" pill and the "Up next" card.
struct PlayerPromptOverlay: View {
    let vm: PlayerViewModel
    @Environment(\.verticalSizeClass) private var height

    /// Room for the controls below. Studio has two lines under the bar in portrait, one in landscape.
    private var controlsRoom: CGFloat { Studio.on ? (height == .compact ? 116 : 200) : 128 }

    private var showsSkip: Bool {
        guard vm.phase == .playing, !vm.isLocked, vm.upNext == nil, AppSettings.shared.showSkipButton,
              let segment = vm.activeSegment else { return false }
        // With a next episode the credits belong to the "Up next" card.
        return !(segment.kind == .outro && vm.hasNext)
    }

    var body: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                if vm.upNext != nil, vm.phase == .playing, !vm.isLocked {
                    UpNextCard(vm: vm)
                        .transition(.opacity.combined(with: .move(edge: .trailing)))
                } else if showsSkip, let segment = vm.activeSegment {
                    SkipPill(title: segment.skipLabel, progress: vm.segmentProgress) { vm.skipActiveSegment() }
                        .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .bottomTrailing)))
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, vm.controlsVisible && vm.phase == .playing ? controlsRoom : 22)
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: vm.controlsVisible)
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: vm.upNext != nil)
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: showsSkip)
    }
}

private struct SkipPill: View {
    let title: String
    let progress: Double
    let action: () -> Void

    var body: some View {
        if Studio.on {
            StudioPromptPill(title: title, symbol: "forward.end.fill", progress: progress, action: action).accessibilityLabel(title)
        } else { classic }
    }

    private var classic: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Image(systemName: "forward.end.fill").font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(Color.ink)
            .padding(.horizontal, 18)
            .frame(minHeight: 46)
            .background(alignment: .leading) {
                GeometryReader { geo in
                    Rectangle()
                        .fill(Color.white.opacity(0.2))
                        .frame(width: geo.size.width * progress)
                        .animation(.linear(duration: 0.25), value: progress)
                }
            }
            .clipShape(Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .playerGlass(in: Capsule(), interactive: true)
        .accessibilityLabel(title)
    }
}

/// Studio's white pill on the picture. The part that has passed is a shade darker.
private struct StudioPromptPill: View {
    let title: String
    var symbol: String
    var note: String? = nil
    var progress: Double = 0
    var isLoading = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if isLoading { ProgressView().controlSize(.small).tint(Color.canvasBase) }
                else { Image(systemName: symbol).font(.system(size: 12, weight: .semibold)) }
                Text(title).font(.studio(15, .semibold))
                if let note {
                    Text(note).font(.studio(15, .medium).monospacedDigit()).foregroundStyle(Color.canvasBase.opacity(0.55))
                        .contentTransition(.numericText(countsDown: true))
                }
            }
            .lineLimit(1)
            .foregroundStyle(Color.canvasBase)
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
            .background(alignment: .leading) {
                GeometryReader { geo in
                    Rectangle()
                        .fill(Color.black.opacity(0.14))
                        .frame(width: geo.size.width * min(max(progress, 0), 1))
                        .animation(.linear(duration: 0.25), value: progress)
                }
            }
            .background(Color.ink)
            .clipShape(Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.pressScale)
    }
}

private struct UpNextCard: View {
    let vm: PlayerViewModel

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        let remaining = vm.upNext?.remaining
        return VStack(alignment: .leading, spacing: 10) {
            if let next { EpisodePicture(metaId: vm.request.media?.metaId ?? "", video: next.video, art: next.art, width: 152) }
            HStack(spacing: 6) {
                StudioPromptPill(title: "Next episode", symbol: "forward.end.fill",
                                 note: remaining.map { "\(Int($0.rounded(.up)))" },
                                 progress: remaining.map { 1 - $0 / PlayerViewModel.UpNext.countdown } ?? 0,
                                 isLoading: vm.isLoadingNext) { vm.playNext() }
                    .accessibilityLabel("Play next episode")
                    .accessibilityValue(caption)
                StudioIconButton(symbol: "xmark", label: "Stay on this episode", onArt: true) { vm.dismissUpNext() }
            }
        }
    }

    private var next: (video: Video, art: [URL])? {
        guard let episode = vm.request.episodes.first(where: { $0.id == vm.request.nextEpisodeId }), let video = episode.video else { return nil }
        return (video, episode.art)
    }

    private var classic: some View {
        HStack(spacing: 12) {
            Button {
                vm.playNext()
            } label: {
                HStack(spacing: 12) {
                    if let next { EpisodePicture(metaId: vm.request.media?.metaId ?? "", video: next.video, art: next.art, width: 96) }
                    ZStack {
                        Circle().stroke(Color.white.opacity(0.2), lineWidth: 3)
                        if let remaining = vm.upNext?.remaining {
                            Circle()
                                .trim(from: 0, to: 1 - remaining / PlayerViewModel.UpNext.countdown)
                                .stroke(Color.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                                .animation(.linear(duration: 0.1), value: remaining)
                        }
                        if vm.isLoadingNext {
                            ProgressView().tint(Color.ink)
                        } else {
                            Image(systemName: "play.fill")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Color.ink)
                        }
                    }
                    .frame(width: 40, height: 40)

                    VStack(alignment: .leading, spacing: 1) {
                        Text("Up next")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.inkMuted)
                        Text(caption)
                            .font(.system(size: 15, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Color.ink)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Play next episode")
            .accessibilityValue(caption)

            Button {
                vm.dismissUpNext()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color.inkMuted)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stay on this episode")
        }
        .padding(.leading, 12)
        .padding(.vertical, 8)
        .playerGlass(in: RoundedRectangle(cornerRadius: Radius.xl, style: .continuous))
    }

    private var caption: String {
        if let remaining = vm.upNext?.remaining { return "Next episode in \(Int(remaining.rounded(.up)))" }
        return "Next episode"
    }
}

/// Codec / resolution / frame rate / cache read-out.
struct PlayerStatsOverlay: View {
    let vm: PlayerViewModel

    var body: some View {
        VStack {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(vm.stats) { stat in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(stat.label)
                                .foregroundStyle(Color.inkMuted)
                                .frame(width: 104, alignment: .leading)
                            Text(stat.value)
                                .foregroundStyle(Color.ink)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if vm.stats.isEmpty {
                        Text("Collecting statistics…").foregroundStyle(Color.inkMuted)
                    }
                }
                .font(Studio.on ? .studio(12, .medium).monospacedDigit() : .system(size: 11, weight: .medium, design: .monospaced))
                .padding(10)
                .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                Spacer()
            }
            Spacer()
        }
        .padding(.top, 62)
        .padding(.horizontal, 16)
        .allowsHitTesting(false)
    }
}

/// Lock mode: nothing but an unlock button, shown on tap.
struct PlayerLockOverlay: View {
    let vm: PlayerViewModel

    var body: some View {
        VStack {
            Spacer()
            if vm.controlsVisible, Studio.on {
                Button { vm.setLocked(false) } label: { Label("Unlock", systemImage: "lock.fill") }
                    .buttonStyle(.studio(.secondary, size: .large))
                    .accessibilityLabel("Unlock controls")
                    .transition(.opacity)
            } else if vm.controlsVisible {
                Button {
                    vm.setLocked(false)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "lock.fill")
                        Text("Unlock")
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, 20)
                    .frame(minHeight: 48)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .playerGlass(in: Capsule(), interactive: true)
                .accessibilityLabel("Unlock controls")
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }
        }
        .padding(.bottom, 26)
    }
}

/// Shown when a stream cannot be played.
struct PlayerErrorView: View {
    let vm: PlayerViewModel
    let message: String
    let close: () -> Void

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        ZStack {
            Color.black.opacity(0.88).ignoresSafeArea()
            VStack(spacing: 8) {
                Text(vm.title).font(.studio(Studio.metaSize)).foregroundStyle(Color.inkMuted).lineLimit(1)
                Text("Can't play this").font(.title3.weight(.semibold)).foregroundStyle(Color.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(message).font(.subheadline).foregroundStyle(Color.inkMuted)
                    .multilineTextAlignment(.center).frame(maxWidth: 400)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { studioButtons }
                    VStack(spacing: 4) { studioButtons }
                }
                .padding(.top, 14)
            }
            .padding(28)
        }
    }

    @ViewBuilder private var studioButtons: some View {
        Button("Retry") { vm.retry() }.buttonStyle(.studio(.primary))
        if !vm.sources.isEmpty {
            Button("Try another source") { vm.open(.sources) }.buttonStyle(.studio())
        }
        if vm.isLive, vm.channels.count > 1 {
            Button("Channels") { vm.open(.channels) }.buttonStyle(.studio())
        }
        Button("Close", action: close).buttonStyle(.studio())
    }

    private var classic: some View {
        ZStack {
            Color.black.opacity(0.82).ignoresSafeArea()
            VStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(Color.harborGold)
                    .accessibilityHidden(true)
                Text("Can't play this")
                    .font(.display(24, weight: .semibold))
                    .foregroundStyle(Color.ink)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(Color.inkMuted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { buttons }
                    VStack(spacing: 10) { buttons }
                }
                .padding(.top, 6)
            }
            .padding(28)
        }
    }

    @ViewBuilder private var buttons: some View {
        Button {
            vm.retry()
        } label: {
            Label("Retry", systemImage: "arrow.clockwise")
        }
        .buttonStyle(PrimaryPillStyle())

        if !vm.sources.isEmpty {
            Button {
                vm.open(.sources)
            } label: {
                Label("Try another source", systemImage: "square.stack.3d.up")
            }
            .buttonStyle(GlassPillStyle())
        }
        if vm.isLive, vm.channels.count > 1 {
            Button {
                vm.open(.channels)
            } label: {
                Label("Channels", systemImage: "list.bullet")
            }
            .buttonStyle(GlassPillStyle())
        }
        Button("Close", action: close)
            .buttonStyle(GlassPillStyle())
    }
}
