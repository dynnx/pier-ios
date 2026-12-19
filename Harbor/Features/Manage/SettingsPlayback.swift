import SwiftUI

// Streams & ranking and Player sections of Settings.

struct SettingsStreamsSection: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Section {
            Picker(selection: $settings.qualityCap) {
                ForEach(QualityCap.allCases) { Text($0.title).tag($0) }
            } label: {
                SettingLabel(title: "Quality cap", detail: "Hides streams above this resolution.")
            }

            Picker(selection: $settings.minQuality) {
                Text("No minimum").tag("any")
                Text("720p").tag("p720")
                Text("1080p").tag("p1080")
            } label: {
                SettingLabel(title: "Minimum quality", detail: "Hides lower resolutions.")
            }

            sizeRow

            SettingToggle(title: "Hide CAM and TS rips",
                          detail: "Drops cinema recordings and telesyncs.", isOn: $settings.hideCamRips)
            SettingToggle(title: "Strict filtering",
                          detail: "Removes likely fakes and streams whose title, year or episode doesn't match.",
                          isOn: $settings.strictTrust)
            SettingToggle(title: "Prefer HDR and Dolby Vision",
                          detail: "Ranks HDR sources above SDR at the same resolution.", isOn: $settings.preferHDR)
            SettingToggle(title: "Respect addon order",
                          detail: "Keeps results grouped by addon, in your Addons order, instead of one ranked list.",
                          isOn: $settings.respectAddonOrder)

            languagesRow

            SettingToggle(title: "Only my languages",
                          detail: "Hides streams that are labelled with other languages only.",
                          isOn: $settings.requirePreferredLanguage)
        } header: {
            SettingsHeader("Streams & ranking")
        }
        .harborRows()

        Section {
            SettingToggle(title: "Cached and direct only",
                          detail: "Hides torrents that no debrid service reports as cached.",
                          isOn: $settings.cachedOnly)
            SettingToggle(title: "Allow season packs",
                          detail: "Keeps whole-season torrents in the list for single episodes.",
                          isOn: $settings.allowSeasonPacks)
            Picker(selection: $settings.addonTimeout) {
                ForEach([10, 15, 25, 40, 60], id: \.self) { Text("\($0) seconds").tag($0) }
            } label: {
                SettingLabel(title: "Addon timeout", detail: "Wait for slow addons.")
            }
            Picker(selection: $settings.bandwidthMbps) {
                Text("No limit").tag(0.0)
                ForEach([5.0, 10, 15, 25, 40, 60, 100, 250], id: \.self) { Text("\(Int($0)) Mbps").tag($0) }
            } label: {
                SettingLabel(title: "Connection speed", detail: "Streams that need more rank lower.")
            }
            NavigationLink {
                StreamFiltersView(settings: settings)
            } label: {
                SettingLabel(title: "My filters",
                             detail: settings.streamFilters.first { $0.id == settings.activeStreamFilter }?.name ?? "None in use")
            }
        } header: {
            SettingsHeader("Results")
        }
        .harborRows()

        TorrentSection()

        StreamingServerSection(settings: settings)
    }

    private var sizeRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Max file size").foregroundStyle(Color.ink)
                Spacer()
                Text(settings.maxSizeGB < 1 ? "No limit" : "\(Int(settings.maxSizeGB)) GB")
                    .foregroundStyle(Color.inkMuted).monospacedDigit()
            }
            Slider(value: $settings.maxSizeGB, in: 0...100, step: 1) {
                Text("Max file size")
            } minimumValueLabel: {
                Text(Image(systemName: "infinity")).font(.footnote).foregroundStyle(Color.inkSubtle).accessibilityHidden(true)
            } maximumValueLabel: {
                Text("100").font(.footnote).foregroundStyle(Color.inkSubtle).accessibilityHidden(true)
            }
            .accessibilityValue(settings.maxSizeGB < 1 ? "No limit" : "\(Int(settings.maxSizeGB)) gigabytes")
            Text("Hides larger files. Slide fully left for no limit.")
                .font(.footnote).foregroundStyle(Color.inkMuted)
        }
        .padding(.vertical, 2)
    }

    private var languagesRow: some View {
        NavigationLink {
            LanguageMultiPicker(selection: $settings.preferredLanguages)
        } label: {
            HStack {
                SettingLabel(title: "Preferred languages", detail: "Streams in these languages rank first.")
                Spacer(minLength: 8)
                Text(languageSummary).foregroundStyle(Color.inkMuted).lineLimit(1)
            }
        }
    }

    private var languageSummary: String {
        let langs = settings.preferredLanguages
        switch langs.count {
        case 0: return "Any"
        case 1: return LanguageCatalog.name(langs[0])
        default: return "\(LanguageCatalog.name(langs[0])) +\(langs.count - 1)"
        }
    }
}

/// Multi-select language list. Order of selection is order of preference.
struct LanguageMultiPicker: View {
    @Binding var selection: [String]

    var body: some View {
        List {
            Section {
                ForEach(LanguageCatalog.options(including: selection), id: \.self) { code in
                    let index = selection.firstIndex(of: code)
                    Button {
                        Haptics.select()
                        if let index { selection.remove(at: index) } else { selection.append(code) }
                    } label: {
                        HStack {
                            Text(LanguageCatalog.name(code)).foregroundStyle(Color.ink)
                            Spacer()
                            if let index {
                                if selection.count > 1 {
                                    Text("\(index + 1)").font(.footnote.weight(.semibold)).foregroundStyle(Color.inkMuted)
                                        .monospacedDigit()
                                }
                                Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Color.accent)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(index != nil ? .isSelected : [])
                }
            } footer: {
                Text("Pick one or more. The first you choose is preferred most. With none selected, language doesn't affect ranking.")
            }
            .harborRows()
        }
        .listStyle(.insetGrouped)
        .harborList()
        .navigationTitle("Preferred languages")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !selection.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { Button("Clear") { selection = [] } }
            }
        }
    }
}

/// Torrents on the device itself. Debrid and a streaming server come first when they are set up.
private struct TorrentSection: View {
    @AppStorage(TorrentEngine.onKey) private var isOn = true
    @AppStorage(TorrentEngine.wifiOnlyKey) private var wifiOnly = true
    @AppStorage(TorrentEngine.cacheKey) private var cacheMB = 1024
    @State private var cleared: String?
    @State private var isClearing = false

    var body: some View {
        Section {
            SettingToggle(title: "Play torrents on this \(CastHere.name)",
                          detail: "Used when no debrid service or streaming server plays them.", isOn: $isOn)
            if isOn {
                SettingToggle(title: "Only on Wi-Fi", detail: "Torrents never use mobile data.", isOn: $wifiOnly)
                Picker(selection: $cacheMB) {
                    ForEach(TorrentEngine.cacheSizes, id: \.self) { Text($0 < 1024 ? "\($0) MB" : "\($0 / 1024) GB").tag($0) }
                } label: {
                    SettingLabel(title: "Space for torrents", detail: "A longer film still plays.")
                }
                .onChange(of: cacheMB) { _, _ in TorrentEngine.shared.applyCacheSize() }
                HStack {
                    Button("Clear now") { clear() }.disabled(isClearing)
                    Spacer()
                    if isClearing { ProgressView() } else if let cleared { Text(cleared).foregroundStyle(Color.inkMuted) }
                }
                .font(.callout)
            }
        } header: {
            SettingsHeader("Torrents")
        } footer: {
            Text(TorrentEngine.notice)
        }
        .harborRows()
    }

    private func clear() {
        isClearing = true
        Task {
            let freed = await TorrentEngine.shared.clearCache()
            isClearing = false
            cleared = freed.map { $0 > 0 ? "\($0.formatted(.byteCount(style: .file))) freed" : "Nothing to clear" } ?? "Couldn't clear it"
        }
    }
}

struct StreamingServerSection: View {
    enum Probe: Equatable { case idle, testing, reachable, unreachable }
    @Bindable var settings: AppSettings
    @State private var probe: Probe = .idle

    var body: some View {
        Section {
            TextField("http://192.168.1.20:11470", text: $settings.streamingServerURL)
                .font(.callout.monospaced())
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onChange(of: settings.streamingServerURL) { _, _ in probe = .idle }
                .accessibilityLabel("Streaming server address")

            HStack {
                Button("Test connection") { test() }
                    .disabled(settings.streamingServerBase == nil || probe == .testing)
                Spacer()
                switch probe {
                case .idle: EmptyView()
                case .testing: ProgressView()
                case .reachable:
                    Label("Reachable", systemImage: "checkmark.circle.fill").foregroundStyle(Color.success)
                case .unreachable:
                    Label("Unreachable", systemImage: "xmark.circle.fill").foregroundStyle(Color.danger)
                }
            }
            .font(.callout)

            if probe == .unreachable {
                StatusLine(kind: .failure, text: "No Stremio server answered there. Check that the server is running, that this device is on the same network, and that the address includes the port (usually 11470).")
            }
        } header: {
            SettingsHeader("Streaming server")
        } footer: {
            Text("Debrid and direct HTTP streams play on their own. A Stremio streaming server on your network can play torrents instead of this device, for example http://192.168.1.20:11470. Leave this empty if you don't use one.")
        }
        .harborRows()
    }

    private func test() {
        guard let base = settings.streamingServerBase else { return }
        probe = .testing
        Task {
            let ok = await Self.reach(base)
            guard base == settings.streamingServerBase else { return }
            withAnimation(.harbor()) { probe = ok ? .reachable : .unreachable }
            if ok { Haptics.success() } else { Haptics.warn() }
        }
    }

    /// A Stremio server answers `/settings`; older builds answer `/stats.json`.
    static func reach(_ base: String) async -> Bool {
        for path in ["/settings", "/stats.json"] {
            guard let url = URL(string: base + path) else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 6
            request.cachePolicy = .reloadIgnoringLocalCacheData
            if let (_, response) = try? await URLSession.shared.data(for: request),
               let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                return true
            }
        }
        return false
    }
}

// MARK: - Player

struct SettingsPlayerSection: View {
    @Bindable var settings: AppSettings
    private static let speeds: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]

    var body: some View {
        Section {
            SettingToggle(title: "Auto-select best source",
                          detail: "Pressing Play starts the top-ranked source without showing the list.",
                          isOn: $settings.autoPlayBestStream)
            SettingToggle(title: "Try the next source if one fails",
                          detail: "When an automatically chosen source can't start, Pier moves on to the next best.",
                          isOn: $settings.tryNextSourceOnFail)
            SettingToggle(title: "Switch source when a stream stalls",
                          detail: "If playback freezes while buffering, Pier moves to the next source at the same spot.",
                          isOn: $settings.autoNextOnStall)
            Picker(selection: $settings.stallSeconds) {
                ForEach([10, 15, 20, 30, 45], id: \.self) { Text("\($0) seconds").tag($0) }
            } label: {
                SettingLabel(title: "Stall wait", detail: "Before switching.")
            }
            .disabled(!settings.autoNextOnStall)
            SettingToggle(title: "Resume where you left off",
                          detail: "Off always starts from the beginning.", isOn: $settings.resumePlayback)
            SettingToggle(title: "Open in landscape",
                          detail: "Turns the player sideways as soon as it opens.", isOn: $settings.startInLandscape)
            Picker(selection: $settings.defaultAspect) {
                Text("Fit").tag("fit")
                Text("Fill").tag("fill")
                Text("Stretch").tag("stretch")
            } label: {
                SettingLabel(title: "Picture", detail: "Fill crops to cover the screen.")
            }
        } header: {
            SettingsHeader("Starting playback")
        }
        .harborRows()

        Section {
            SettingToggle(title: "Auto-play next episode",
                          detail: "Starts the next episode when one ends.", isOn: $settings.autoPlayNext)
            Picker(selection: $settings.nextEpisodeCountdown) {
                ForEach([5, 10, 15, 20], id: \.self) { Text("\($0) seconds").tag($0) }
            } label: {
                SettingLabel(title: "Next episode countdown", detail: "How long the Up Next card waits.")
            }
            .disabled(!settings.autoPlayNext)
            SettingToggle(title: "Keep the same source",
                          detail: "The next episode uses the same release or addon when it can.",
                          isOn: $settings.keepSameSource)
            SettingToggle(title: "Show Skip Intro button",
                          detail: "Offers a button when an intro or recap is detected.",
                          isOn: $settings.showSkipButton)
            SettingToggle(title: "Skip intros automatically",
                          detail: "Jumps past detected intros without asking.", isOn: $settings.autoSkipIntro)
            SettingToggle(title: "Skip recaps automatically", isOn: $settings.autoSkipRecap)
            SettingToggle(title: "Skip credits automatically",
                          detail: "Goes straight to the next episode when there is one.", isOn: $settings.autoSkipCredits)
        } header: {
            SettingsHeader("Episodes")
        }
        .harborRows()

        Section {
            VStack(alignment: .leading, spacing: 8) {
                SettingLabel(title: "Seek step", detail: "Seconds jumped by the skip buttons and double-tap.")
                HarborSegments("Seek step", selection: $settings.seekStep, options: [5, 10, 15, 30].map { ($0, "\($0)s") })
                    .labelsHidden()
            }
            .padding(.vertical, 2)

            Picker(selection: $settings.seekBackStep) {
                Text("Same as forward").tag(0)
                ForEach([5, 10, 15, 30], id: \.self) { Text("\($0) seconds").tag($0) }
            } label: {
                SettingLabel(title: "Step back by")
            }

            Picker(selection: $settings.defaultSpeed) {
                ForEach(Self.speeds, id: \.self) { Text(Self.speedLabel($0)).tag($0) }
            } label: {
                SettingLabel(title: "Default speed")
            }
            Picker(selection: $settings.holdSpeed) {
                ForEach([1.5, 2.0, 2.5, 3.0], id: \.self) { Text(Self.speedLabel($0)).tag($0) }
            } label: {
                SettingLabel(title: "Hold to speed up", detail: "While pressing the video.")
            }
            SettingToggle(title: "Gesture controls",
                          detail: "Touch gestures on the video, such as double-tap to seek.",
                          isOn: $settings.gestureControls)
        } header: {
            SettingsHeader("Controls")
        }
        .harborRows()

        Section {
            SettingToggle(title: "Keep playing in the background",
                          detail: "Audio continues when you leave Pier or lock the screen.",
                          isOn: $settings.backgroundAudio)
            SettingToggle(title: "Hardware decoding",
                          detail: "Uses the video chip. Turn off only if a file shows glitches.",
                          isOn: $settings.hardwareDecoding)
            SettingToggle(title: "HDR passthrough",
                          detail: "Sends HDR to the display untouched. Off converts HDR to SDR.",
                          isOn: $settings.hdrPassthrough)
            Picker(selection: $settings.toneMapping) {
                Text("Automatic").tag("auto")
                Text("Reference").tag("bt.2390")
                Text("Broadcast").tag("bt.2446a")
                Text("Filmic").tag("hable")
                Text("Balanced").tag("mobius")
                Text("Soft").tag("reinhard")
            } label: {
                SettingLabel(title: "HDR to SDR look", detail: "Used when HDR has to be converted.")
            }
            SettingToggle(title: "Mix sound to stereo",
                          detail: "Helps when voices are too quiet in surround sound.", isOn: $settings.stereoDownmix)
            Picker(selection: $settings.bufferSize) {
                Text("Small").tag("small")
                Text("Normal").tag("normal")
                Text("Large").tag("large")
            } label: {
                SettingLabel(title: "Buffer", detail: "Large reads further ahead.")
            }
        } header: {
            SettingsHeader("Advanced")
        }
        .harborRows()

        Anime4KSection()
    }

    private static func speedLabel(_ speed: Double) -> String {
        speed == 1 ? "Normal" : String(format: "%g×", speed)
    }
}

/// Upscaling for anime. The player's Picture panel can change it for one title.
private struct Anime4KSection: View {
    @AppStorage(Anime4K.onKey) private var isOn = false
    @AppStorage(Anime4K.animeOnlyKey) private var animeOnly = true
    @AppStorage(Anime4K.modeKey) private var mode = Anime4K.Mode.a.rawValue
    @AppStorage(Anime4K.tierKey) private var tier = "fast"

    var body: some View {
        Section {
            SettingToggle(title: "Anime4K", detail: "Sharper lines when anime is enlarged to fill the screen.", isOn: $isOn)
            if isOn {
                SettingToggle(title: "Only for anime", detail: "Leaves films and live action alone.", isOn: $animeOnly)
                Picker(selection: $mode) {
                    ForEach(Anime4K.Mode.allCases) { Text($0.title).tag($0.rawValue) }
                } label: {
                    SettingLabel(title: "Mode", detail: Anime4K.Mode(rawValue: mode)?.detail)
                }
                Picker(selection: $tier) {
                    Text("Fast").tag("fast")
                    Text("Best").tag("hq")
                } label: {
                    SettingLabel(title: "Quality", detail: "Best needs a recent iPhone or iPad.")
                }
            }
        } header: {
            SettingsHeader("Upscaling")
        } footer: {
            Text("Uses more battery and warms the \(CastHere.name). It rests in Low Power Mode and in picture in picture.")
        }
        .harborRows()
    }
}

/// Live sample of subtitle size and background over a stand-in frame.
struct SubtitlePreview: View {
    var scale: Double
    var background: Bool

    var body: some View {
        ZStack(alignment: .bottom) {
            if Studio.on {
                Color.elevated
            } else {
                LinearGradient(colors: [Color.raised, Color.canvasBase], startPoint: .top, endPoint: .bottom)
            }
            Text("The tide waits for no one.")
                .font(.system(size: 15 * scale, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(background ? 0 : 0.9), radius: 1.5, y: 1)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, background ? 8 : 0)
                .padding(.vertical, background ? 3 : 0)
                .background(background ? Color.black.opacity(0.7) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
                .animation(.harbor(0.2), value: background)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 104)
        .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.md, style: .continuous).strokeBorder(Studio.on ? Color.clear : Color.edgeSoft, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Subtitle preview")
    }
}

/// Audio and subtitle defaults.
struct SettingsSubtitlesSection: View {
    @Bindable var settings: AppSettings

    private func look(_ color: String, bold: Bool, outline: Double, box: Bool) {
        settings.subtitleColor = color
        settings.subtitleBold = bold
        settings.subtitleOutline = outline
        settings.subtitleBackground = box
    }

    var body: some View {
        Section {
            Picker(selection: $settings.audioLanguage) {
                ForEach(LanguageCatalog.options(including: [settings.audioLanguage]), id: \.self) {
                    Text(LanguageCatalog.name($0)).tag($0)
                }
            } label: {
                SettingLabel(title: "Audio language", detail: "Chosen automatically when a file has it.")
            }

            Picker(selection: $settings.subtitleLanguage) {
                Text("Off").tag("")
                ForEach(LanguageCatalog.options(including: [settings.subtitleLanguage]), id: \.self) {
                    Text(LanguageCatalog.name($0)).tag($0)
                }
            } label: {
                SettingLabel(title: "Subtitle language", detail: "Off starts playback without subtitles.")
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Subtitle size").foregroundStyle(Color.ink)
                    Spacer()
                    Text("\(Int((settings.subtitleScale * 100).rounded()))%").foregroundStyle(Color.inkMuted).monospacedDigit()
                }
                Slider(value: $settings.subtitleScale, in: 0.6...2.0, step: 0.05) {
                    Text("Subtitle size")
                } minimumValueLabel: {
                    Image(systemName: "textformat.size.smaller").foregroundStyle(Color.inkSubtle).accessibilityHidden(true)
                } maximumValueLabel: {
                    Image(systemName: "textformat.size.larger").foregroundStyle(Color.inkSubtle).accessibilityHidden(true)
                }
                .accessibilityValue("\(Int((settings.subtitleScale * 100).rounded())) percent")
                SubtitlePreview(scale: settings.subtitleScale, background: settings.subtitleBackground)
            }
            .padding(.vertical, 4)

            SettingToggle(title: "Subtitle background",
                          detail: "Puts a dark box behind subtitle text.", isOn: $settings.subtitleBackground)
            Picker(selection: $settings.subtitleColor) {
                Text("White").tag("white")
                Text("Yellow").tag("yellow")
            } label: {
                SettingLabel(title: "Subtitle colour")
            }
            SettingToggle(title: "Bold subtitles", isOn: $settings.subtitleBold)
            Picker(selection: $settings.subtitleOutline) {
                Text("None").tag(0.0)
                Text("Thin").tag(1.5)
                Text("Normal").tag(3.0)
                Text("Thick").tag(5.0)
            } label: {
                SettingLabel(title: "Subtitle outline")
            }
            Menu {
                Button("Classic") { look("white", bold: false, outline: 3, box: false) }
                Button("Bold") { look("white", bold: true, outline: 5, box: false) }
                Button("Cinema yellow") { look("yellow", bold: false, outline: 3, box: false) }
                Button("Boxed") { look("white", bold: false, outline: 0, box: true) }
            } label: {
                SettingLabel(title: "Ready-made looks", detail: "Sets colour, outline and background in one go.")
            }
            Picker(selection: $settings.subtitleAssOverride) {
                Text("Keep their look").tag("no")
                Text("Only my size").tag("scale")
                Text("Use my look").tag("force")
            } label: {
                SettingLabel(title: "Styled subtitles", detail: "Common in anime.")
            }
            SettingToggle(title: "Prefer SDH subtitles",
                          detail: "For the deaf and hard of hearing.", isOn: $settings.preferSDH)
            SettingToggle(title: "Hide sound descriptions",
                          detail: "Removes [door slams] and speaker names.", isOn: $settings.hideSDH)
            SettingToggle(title: "Subtitles off by default",
                          detail: "Only forced subtitles show until you pick a track.",
                          isOn: $settings.subtitlesOffByDefault)
            Picker(selection: $settings.secondSubtitleLanguage) {
                Text("Off").tag("")
                ForEach(["en", "es", "fr", "de", "it", "pt", "ja", "ko", "zh", "ar", "ru", "hi"], id: \.self) { code in
                    Text(Locale.current.localizedString(forLanguageCode: code) ?? code).tag(code)
                }
            } label: {
                SettingLabel(title: "Second subtitle", detail: "Shown at the top when the file has it.")
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Subtitle height").foregroundStyle(Color.ink)
                    Spacer()
                    Text(settings.subtitlePosition >= 100 ? "Bottom" : "Raised \(Int(100 - settings.subtitlePosition))%")
                        .foregroundStyle(Color.inkMuted).monospacedDigit()
                }
                Slider(value: Binding(get: { 100 - settings.subtitlePosition }, set: { settings.subtitlePosition = 100 - $0 }),
                       in: 0...40, step: 1) {
                    Text("Subtitle height")
                }
                .accessibilityValue(settings.subtitlePosition >= 100 ? "Bottom" : "Raised \(Int(100 - settings.subtitlePosition)) percent")
            }
            .padding(.vertical, 4)
        } header: {
            SettingsHeader("Audio & subtitles")
        }
        .harborRows()
    }
}
