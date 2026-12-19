import SwiftUI

/// Hosts the player's panels: a trailing drawer in landscape, a bottom sheet in portrait.
struct PlayerPanelHost: View {
    let vm: PlayerViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            ZStack(alignment: landscape ? .trailing : .bottom) {
                if vm.panel == nil, LiveRecorder.shared.isRecording(vm) {
                    RecordingBadge()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .padding(.top, 6)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
                if vm.panel != nil {
                    Color.black.opacity(0.4)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { vm.closePanel() }
                        .transition(.opacity)
                        .accessibilityLabel("Close panel")
                        .accessibilityAddTraits(.isButton)
                }
                if let panel = vm.panel {
                    PlayerPanel(vm: vm, panel: panel)
                        .frame(width: landscape ? min(380, geo.size.width * 0.56) : nil)
                        .frame(maxWidth: landscape ? nil : .infinity,
                               maxHeight: landscape ? .infinity : geo.size.height * 0.64)
                        .padding(landscape ? .vertical : .horizontal, 8)
                        .padding(landscape ? .trailing : .bottom, 4)
                        .transition(reduceMotion ? .opacity
                                    : .move(edge: landscape ? .trailing : .bottom).combined(with: .opacity))
                        .id(panel)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: landscape ? .trailing : .bottom)
            .animation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.36, dampingFraction: 0.88),
                       value: vm.panel)
        }
        // The engine is shut down with the player, which closes the file; file the recording now.
        .onDisappear { LiveRecorder.shared.playerClosed(vm) }
    }
}

/// Small "REC 1:23" marker at the top of the picture while a recording runs.
private struct RecordingBadge: View {
    @State private var recorder = LiveRecorder.shared

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color.danger)
                .frame(width: 8, height: 8)
            Text("REC \(recorder.elapsed.clockString)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(Color.ink)
        }
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(Studio.on ? Studio.onArt : Color.black.opacity(0.55), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Recording")
    }
}

private struct PlayerPanel: View {
    let vm: PlayerViewModel
    let panel: PlayerViewModel.Panel

    private var title: String {
        switch panel {
        case .audio: "Audio"
        case .subtitles: "Subtitles"
        case .sources: "Sources"
        case .speed: "Playback speed"
        case .more: "More"
        case .channels: "Channels"
        case .picture: "Picture"
        case .harbors: "Play on another Pier"
        case .episodes: "Episodes"
        }
    }

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    /// A flat dark sheet over the dimmed picture.
    private var studio: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                // These two open from More, so they lead back there.
                if panel == .picture || panel == .harbors {
                    Button { vm.open(.more) } label: {
                        Image(systemName: "chevron.left").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.ink)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.pressScale).accessibilityLabel("Back to More").padding(.leading, -14)
                }
                Text(title).font(.headline).foregroundStyle(Color.ink).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                StudioIconButton(symbol: "xmark", label: "Close", size: 32) { vm.closePanel() }
            }
            .padding(.leading, 20).padding(.trailing, 10).padding(.top, 8)

            ScrollView {
                VStack(spacing: 0) { content }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 16)
            }
            .scrollIndicators(.hidden)
            .modifier(OpensAtCurrentEpisode(vm: vm, panel: panel))
        }
        .background(Color.surface)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .modifier(StudioToggles())
        .accessibilityAddTraits(.isModal)
    }

    @ViewBuilder private var content: some View {
        switch panel {
        case .audio: AudioPanel(vm: vm)
        case .subtitles: SubtitlesPanel(vm: vm)
        case .sources: SourcesPanel(vm: vm)
        case .speed: SpeedPanel(vm: vm)
        case .more: MorePanel(vm: vm)
        case .channels: ChannelsPanel(vm: vm)
        case .picture: PicturePanel(vm: vm)
        case .harbors: HarborsPanel(vm: vm)
        case .episodes: EpisodesPanel(vm: vm)
        }
    }

    private var classic: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .fontDesign(.serif)
                    .foregroundStyle(Color.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    vm.closePanel()
                } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(Color.inkMuted)
                        .frame(width: 44, height: 44)
                        .background(Color.white.opacity(0.1), in: Circle().inset(by: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            .padding(.leading, 18)
            .padding(.trailing, 8)
            .padding(.top, 8)

            ScrollView {
                VStack(spacing: 2) { content }
                .padding(.horizontal, 6)
                .padding(.bottom, 16)
            }
            .scrollIndicators(.hidden)
            .modifier(OpensAtCurrentEpisode(vm: vm, panel: panel))
        }
        .background(Color.canvasBase.opacity(0.72))
        .clipShape(RoundedRectangle(cornerRadius: Radius.xxl, style: .continuous))
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: Radius.xxl, style: .continuous))
        .accessibilityAddTraits(.isModal)
    }
}

// MARK: Audio & subtitles

private struct AudioPanel: View {
    let vm: PlayerViewModel

    var body: some View {
        if vm.audioTracks.isEmpty {
            EmptyPanelNote(text: "No audio tracks")
        }
        ForEach(vm.audioTracks) { track in
            PlayerPanelRow(title: track.title ?? track.languageName, detail: track.panelDetail,
                           isSelected: track.isSelected) {
                vm.selectAudio(track)
            }
        }
        PlayerSectionHeader(title: "Sync")
        PlayerStepperRow(title: "Audio delay", value: vm.audioDelay.delayString,
                         decrement: { vm.nudgeAudioDelay(-0.05) }, increment: { vm.nudgeAudioDelay(0.05) },
                         reset: vm.audioDelay == 0 ? nil : { vm.nudgeAudioDelay(-vm.audioDelay) })
    }
}

private extension PlayerTrack {
    var panelDetail: String {
        var parts: [String] = []
        if title != nil { parts.append(languageName) }
        if let codec = codecLabel { parts.append(codec) }
        if kind == .audio, let channels = channelLabel { parts.append(channels) }
        if isDefault { parts.append("Default") }
        if isForced { parts.append("Forced") }
        if isExternal { parts.append("External") }
        return parts.joined(separator: " · ")
    }
}

private struct SubtitlesPanel: View {
    let vm: PlayerViewModel
    @State private var tab = Tab.subtitles

    enum Tab: String, CaseIterable, Identifiable {
        case subtitles = "Subtitles", style = "Style"
        var id: String { rawValue }
    }

    var body: some View {
        if Studio.on {
            StudioTabs(options: Tab.allCases.map { ($0, $0.rawValue) }, selection: $tab, inset: 14).padding(.bottom, 6)
        } else {
            Picker("Section", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }

        switch tab {
        case .subtitles: subtitles
        case .style: style
        }
    }

    @ViewBuilder private var subtitles: some View {
        PlayerPanelRow(title: "Off", isSelected: vm.currentSubtitle == nil && vm.loadingExternalSubtitleID == nil) {
            vm.selectSubtitle(nil)
        }
        if !vm.embeddedSubtitles.isEmpty {
            PlayerSectionHeader(title: "In this file")
            ForEach(vm.embeddedSubtitles) { track in
                PlayerPanelRow(title: track.title ?? track.languageName, detail: track.panelDetail,
                               isSelected: track.isSelected) {
                    vm.selectSubtitle(track)
                }
            }
        }
        ForEach(vm.externalSubtitleGroups, id: \.lang) { group in
            PlayerSectionHeader(title: group.name)
            ForEach(Array(group.tracks.enumerated()), id: \.element.id) { index, track in
                PlayerPanelRow(title: track.label ?? "\(group.name) \(index + 1)",
                               detail: URL(string: track.url)?.host,
                               isSelected: vm.selectedExternalURL == track.url,
                               isLoading: vm.loadingExternalSubtitleID == track.id) {
                    vm.selectExternalSubtitle(track)
                }
            }
        }
        PlayerSectionHeader(title: "Sync")
        PlayerStepperRow(title: "Subtitle delay", value: vm.subtitleDelay.delayString,
                         decrement: { vm.nudgeSubtitleDelay(-0.1) }, increment: { vm.nudgeSubtitleDelay(0.1) },
                         reset: vm.subtitleDelay == 0 ? nil : { vm.nudgeSubtitleDelay(-vm.subtitleDelay) })
        if !vm.isLive, !vm.subtitleTracks.isEmpty, MadeSound.isSupported {
            PlayerPanelRow(title: "Match subtitles to the sound", detail: vm.soundSync.detail, isLoading: vm.soundSync.isOn) { vm.toggleSoundSync() }
        }
        if vm.subtitleTracks.count > 1 {
            PlayerSectionHeader(title: "Second subtitle (top of screen)")
            PlayerPanelRow(title: "Off", isSelected: vm.secondarySubtitleID == nil) {
                vm.selectSecondarySubtitle(nil)
            }
            ForEach(vm.subtitleTracks.filter { !$0.isSelected }) { track in
                PlayerPanelRow(title: track.title ?? track.languageName, detail: track.panelDetail,
                               isSelected: vm.secondarySubtitleID == track.id) {
                    vm.selectSecondarySubtitle(track)
                }
            }
        }
    }

    @ViewBuilder private var style: some View {
        PlayerStepperRow(title: "Size", value: "\(Int((vm.subtitleScale * 100).rounded()))%",
                         decrement: { vm.setSubtitleScale(vm.subtitleScale - 0.1) },
                         increment: { vm.setSubtitleScale(vm.subtitleScale + 0.1) },
                         reset: abs(vm.subtitleScale - 1) < 0.01 ? nil : { vm.setSubtitleScale(1) })
        PlayerStepperRow(title: "Position", value: vm.subtitlePosition >= 100 ? "Bottom" : "Raised \(Int(100 - vm.subtitlePosition))%",
                         decrement: { vm.setSubtitlePosition(vm.subtitlePosition + 5) },
                         increment: { vm.setSubtitlePosition(vm.subtitlePosition - 5) },
                         reset: vm.subtitlePosition >= 100 ? nil : { vm.setSubtitlePosition(100) })
        Toggle(isOn: Binding(get: { vm.subtitleBackground }, set: { vm.setSubtitleBackground($0) })) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Background box").font(.playerRow).foregroundStyle(Color.ink)
                Text("A dark box behind the text").font(.footnote).foregroundStyle(Color.inkMuted)
            }
        }
        .tint(Color.accent)
        .padding(.horizontal, 14)
        .frame(minHeight: 52)
    }
}

private struct EmptyPanelNote: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(Color.inkMuted)
            .frame(maxWidth: .infinity, minHeight: 60)
    }
}

// MARK: Sources

private struct SourcesPanel: View {
    let vm: PlayerViewModel

    var body: some View {
        ForEach(vm.sources) { source in
            PlayerPanelRow(title: source.title, detail: source.detail,
                           isSelected: source.id == vm.currentSourceID,
                           isLoading: source.id == vm.switchingSourceID) {
                vm.switchSource(source)
            }
            .disabled(vm.switchingSourceID != nil)
            .alert("Play this torrent?", isPresented: Binding(get: { vm.asking?.source == source.id }, set: { if !$0 { vm.asking = nil } })) {
                Button("Play") { TorrentEngine.isAllowed = true; vm.switchSource(source) }
                Button("Cancel", role: .cancel) {}
            } message: { Text([vm.asking?.because, TorrentEngine.notice].compactMap { $0 }.joined(separator: "\n\n")) }
        }
    }
}

// MARK: Speed

private struct SpeedPanel: View {
    let vm: PlayerViewModel
    private let presets: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 8)], spacing: 8) {
            ForEach(presets, id: \.self) { preset in
                let selected = abs(vm.speed - preset) < 0.001
                Button {
                    vm.setSpeed(preset)
                    Haptics.select()
                } label: {
                    Text(preset.speedString)
                        .font((Studio.on ? Font.subheadline.weight(.medium) : .body.weight(.semibold)).monospacedDigit())
                        .foregroundStyle(selected ? Color.onAccent : Color.ink)
                        .frame(maxWidth: .infinity, minHeight: Studio.on ? 44 : 46)
                        .background(selected ? Color.accent : Studio.on ? Color.elevated : Color.white.opacity(0.1),
                                    in: RoundedRectangle(cornerRadius: Studio.on ? 22 : Radius.md, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(preset.speedString) speed")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)

        PlayerSectionHeader(title: "Custom")
        VStack(spacing: 4) {
            Text(vm.speed.speedString)
                .font((Studio.on ? Font.title3 : .title2).weight(.semibold).monospacedDigit())
                .foregroundStyle(Color.ink)
                .contentTransition(.numericText(value: vm.speed))
            Slider(value: Binding(get: { vm.speed }, set: { vm.setSpeed(($0 * 20).rounded() / 20) }),
                   in: 0.5...3) {
                Text("Custom speed")
            } minimumValueLabel: {
                Text("0.5×").font(.caption).foregroundStyle(Color.inkMuted)
            } maximumValueLabel: {
                Text("3×").font(.caption).foregroundStyle(Color.inkMuted)
            }
            .tint(Color.accent)
            .accessibilityValue(vm.speed.speedString)
        }
        .padding(.horizontal, 14)
    }
}

// MARK: More

private struct MorePanel: View {
    let vm: PlayerViewModel

    var body: some View {
        if vm.isLive {
            PlayerSectionHeader(title: "Recording")
            RecordRow(vm: vm)
        }

        if !vm.isLive {
            PlayerSectionHeader(title: "Language learning")
            Toggle(isOn: Binding(get: { vm.subling != nil }, set: { vm.setSublingEnabled($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Subling").font(.playerRow).foregroundStyle(Color.ink)
                    Text("Dual subtitles, tap a word to look it up").font(.footnote).foregroundStyle(Color.inkMuted)
                }
            }
            .tint(Color.accent)
            .padding(.horizontal, 14)
            .frame(minHeight: 52)
        }

        PlayerSectionHeader(title: "Sleep timer")
        sleepRow("Off", .off)
        ForEach([15, 30, 45, 60], id: \.self) { minutes in
            sleepRow("\(minutes) minutes", .minutes(minutes))
        }
        if !vm.isLive {
            sleepRow("End of this episode", .endOfEpisode)
        }

        PlayerSectionHeader(title: "Picture")
        aspects
        PlayerPanelRow(title: "Brightness, color and sharpness", detail: vm.picture.isNeutral ? "The video as it is" : "Adjusted",
                       opens: true) {
            vm.open(.picture)
        }

        PlayerSectionHeader(title: "Sync")
        PlayerStepperRow(title: "Subtitle delay", value: vm.subtitleDelay.delayString,
                         decrement: { vm.nudgeSubtitleDelay(-0.1) }, increment: { vm.nudgeSubtitleDelay(0.1) },
                         reset: vm.subtitleDelay == 0 ? nil : { vm.nudgeSubtitleDelay(-vm.subtitleDelay) })
        if !vm.isLive, !vm.subtitleTracks.isEmpty, MadeSound.isSupported {
            PlayerPanelRow(title: "Match subtitles to the sound", detail: vm.soundSync.detail, isLoading: vm.soundSync.isOn) { vm.toggleSoundSync() }
        }
        PlayerStepperRow(title: "Audio delay", value: vm.audioDelay.delayString,
                         decrement: { vm.nudgeAudioDelay(-0.05) }, increment: { vm.nudgeAudioDelay(0.05) },
                         reset: vm.audioDelay == 0 ? nil : { vm.nudgeAudioDelay(-vm.audioDelay) })
        PlayerStepperRow(title: "Subtitle size", value: "\(Int((vm.subtitleScale * 100).rounded()))%",
                         decrement: { vm.setSubtitleScale(vm.subtitleScale - 0.1) },
                         increment: { vm.setSubtitleScale(vm.subtitleScale + 0.1) })

        PlayerSectionHeader(title: "Tools")
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("AirPlay audio").font(.playerRow).foregroundStyle(Color.ink)
                Text("Send sound to a speaker or TV").font(.footnote).foregroundStyle(Color.inkMuted)
            }
            Spacer()
            AirPlayRouteButton().frame(width: 44, height: 44)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 52)
        if vm.castTitle != nil {
            PlayerPanelRow(title: "Play on another Pier", detail: "Goes on from here on a TV, computer or iPhone", opens: true) { vm.open(.harbors) }
        }
        if vm.canOpenInSystemPlayer {
            PlayerPanelRow(title: "Open in system player", detail: "For AirPlay video") {
                vm.openInSystemPlayer()
            }
        }
        if !vm.isLive {
            PlayerPanelRow(title: "A/B loop", detail: vm.abLoopLabel, isSelected: vm.abLoopB != nil) {
                vm.cycleABLoop()
            }
        }
        PlayerPanelRow(title: "Save frame to Photos") { vm.grabFrame() }

        PlayerSectionHeader(title: "Diagnostics")
        Toggle(isOn: Binding(get: { vm.showStats }, set: { vm.setStats($0) })) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Playback statistics").font(.playerRow).foregroundStyle(Color.ink)
                Text("Codec, resolution, frame rate, cache").font(.footnote).foregroundStyle(Color.inkMuted)
            }
        }
        .tint(Color.accent)
        .padding(.horizontal, 14)
        .frame(minHeight: 52)
    }

    /// How the picture fills the screen.
    @ViewBuilder private var aspects: some View {
        if Studio.on {
            StudioSegments(options: AspectMode.allCases.map { ($0, $0.title) },
                           selection: Binding(get: { vm.aspect }, set: { vm.setAspect($0) }), fill: true, onArt: true)
                .padding(.horizontal, 10)
                .accessibilityLabel("Picture size")
        } else {
            aspectTiles
        }
    }

    private var aspectTiles: some View {
        HStack(spacing: 8) {
            ForEach(AspectMode.allCases) { mode in
                let selected = vm.aspect == mode
                Button {
                    vm.setAspect(mode)
                    Haptics.select()
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: mode.symbol).font(.body.weight(.semibold))
                        Text(mode.title).font(.footnote.weight(.semibold))
                    }
                    .foregroundStyle(selected ? Color.onAccent : Color.ink)
                    .frame(maxWidth: .infinity, minHeight: 58)
                    .background(selected ? Color.accent : Color.white.opacity(0.1),
                                in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(mode.title) picture")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 10)
    }

    private func sleepRow(_ title: String, _ timer: PlayerViewModel.SleepTimer) -> some View {
        var detail: String?
        if timer == vm.sleepTimer, let deadline = vm.sleepDeadline {
            detail = "Pauses at " + deadline.formatted(date: .omitted, time: .shortened)
        }
        return PlayerPanelRow(title: title, detail: detail, isSelected: vm.sleepTimer == timer) {
            vm.setSleepTimer(timer)
            Haptics.select()
        }
    }
}

// MARK: Recording

/// "Record" / "Stop recording" for the live stream that is playing.
private struct RecordRow: View {
    let vm: PlayerViewModel
    @State private var recorder = LiveRecorder.shared

    var body: some View {
        let recording = recorder.isRecording(vm)
        PlayerPanelRow(title: recording ? "Stop recording" : "Record", detail: detail(recording)) {
            recorder.toggle(vm)
            if recording { Haptics.tap() }
        } accessory: {
            Image(systemName: recording ? "stop.circle.fill" : "record.circle")
                .font(.title2)
                .foregroundStyle(Color.danger)
                .symbolEffect(.pulse, isActive: recording)
                .frame(width: 30)
                .accessibilityHidden(true)
        }
        .accessibilityValue(recording ? "Recording, \(recorder.elapsed.clockString)" : "")
        if let error = recorder.lastError, !recording {
            Text(error)
                .font(.footnote)
                .foregroundStyle(Color.danger)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.bottom, 6)
        }
    }

    private func detail(_ recording: Bool) -> String {
        if recording {
            return "\(recorder.elapsed.clockString) · \(recorder.bytesWritten.formatted(.byteCount(style: .file))) · stops when you leave the channel"
        }
        var text = "Saves this channel to Recordings while you watch"
        if let free = LiveRecorder.freeSpace { text += " · \(free.formatted(.byteCount(style: .file))) free" }
        return text
    }
}

// MARK: Channels

private struct ChannelsPanel: View {
    let vm: PlayerViewModel

    var body: some View {
        ScrollViewReader { proxy in
            ForEach(Array(vm.channels.enumerated()), id: \.element.id) { index, channel in
                PlayerPanelRow(title: channel.name, detail: channel.nowPlaying, isSelected: index == vm.channelIndex) {
                    vm.zap(to: index)
                    vm.closePanel()
                } accessory: {
                    PlayerChannelLogo(url: channel.logo, name: channel.name)
                }
                .id(channel.id)
            }
            .onAppear {
                if let current = vm.currentChannel { proxy.scrollTo(current.id, anchor: .center) }
            }
        }
    }
}

private struct PlayerChannelLogo: View {
    let url: URL?
    let name: String

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08))
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().aspectRatio(contentMode: .fit).padding(4)
                } else {
                    Text(String(name.prefix(1)).uppercased())
                        .font(.headline)
                        .foregroundStyle(Color.inkMuted)
                }
            }
        }
        .frame(width: 44, height: 44)
        .accessibilityHidden(true)
    }
}
