import SwiftUI

// Picture dials, looks and the episodes list inside the player. The dials match the Apple TV app's.

/// The viewer's picture dials. Everything at 0 leaves the video as it is.
struct PlayerPicture: Codable, Hashable {
    /// -50…50
    var brightness = 0.0
    var contrast = 0.0
    var saturation = 0.0
    var gamma = 0.0
    var hue = 0.0
    /// 0…2
    var sharpness = 0.0

    var isNeutral: Bool { self == PlayerPicture() }

    init() {}
    init(brightness: Double = 0, contrast: Double = 0, saturation: Double = 0, gamma: Double = 0, hue: Double = 0, sharpness: Double = 0) {
        self.brightness = brightness; self.contrast = contrast; self.saturation = saturation
        self.gamma = gamma; self.hue = hue; self.sharpness = sharpness
    }
}

enum PlayerPictureDial: String, CaseIterable, Identifiable {
    case brightness, contrast, saturation, gamma, hue, sharpness
    var id: String { rawValue }

    var title: String {
        switch self {
        case .brightness: return "Brightness"
        case .contrast: return "Contrast"
        case .saturation: return "Color"
        case .gamma: return "Dark areas"
        case .hue: return "Tint"
        case .sharpness: return "Sharpness"
        }
    }
    var detail: String {
        switch self {
        case .brightness: return "Lifts or lowers the whole picture"
        case .contrast: return "The distance between dark and light"
        case .saturation: return "Stronger or calmer colors"
        case .gamma: return "Opens up or deepens the shadows (gamma)"
        case .hue: return "Turns all colors, for a picture with a wrong tint (hue)"
        case .sharpness: return "Crisper edges"
        }
    }
    var keyPath: WritableKeyPath<PlayerPicture, Double> {
        switch self {
        case .brightness: return \.brightness
        case .contrast: return \.contrast
        case .saturation: return \.saturation
        case .gamma: return \.gamma
        case .hue: return \.hue
        case .sharpness: return \.sharpness
        }
    }
    var range: ClosedRange<Double> { self == .sharpness ? 0...2 : -50...50 }
    var step: Double { self == .sharpness ? 0.1 : 2 }

    func label(_ value: Double) -> String {
        if abs(value) < 0.001 { return self == .sharpness ? "Off" : "0" }
        return self == .sharpness ? String(format: "%.0f%%", value * 100) : String(format: "%+.0f", value)
    }
}

/// One click looks (the desktop's presets).
struct PlayerPictureLook: Identifiable, Hashable {
    var id: String
    var name: String
    var detail: String
    var picture: PlayerPicture

    static let all: [PlayerPictureLook] = [
        PlayerPictureLook(id: "original", name: "Original", detail: "The video as it is", picture: PlayerPicture()),
        PlayerPictureLook(id: "dark", name: "Brighten dark movies", detail: "Shows more in night scenes",
                          picture: PlayerPicture(brightness: 4, gamma: 12)),
        PlayerPictureLook(id: "punchy", name: "Punchier color", detail: "Stronger colors and contrast",
                          picture: PlayerPicture(contrast: 8, saturation: 15)),
        PlayerPictureLook(id: "easy", name: "Easy on the eyes", detail: "A calmer picture for late evenings",
                          picture: PlayerPicture(brightness: -4, saturation: -5, gamma: -6)),
        PlayerPictureLook(id: "crisp", name: "Crisp", detail: "Sharper lines for anime and cartoons",
                          picture: PlayerPicture(saturation: 8, sharpness: 0.6)),
    ]
}

extension PlayerPicture {
    static var saved: PlayerPicture {
        get {
            UserDefaults.standard.data(forKey: "playerPicture").flatMap { try? JSONDecoder().decode(PlayerPicture.self, from: $0) } ?? PlayerPicture()
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "playerPicture") }
    }
}

extension MPVPlayerEngine {
    func apply(_ picture: PlayerPicture) {
        set("brightness", String(format: "%.0f", picture.brightness))
        set("contrast", String(format: "%.0f", picture.contrast))
        set("saturation", String(format: "%.0f", picture.saturation))
        set("gamma", String(format: "%.0f", picture.gamma))
        set("hue", String(format: "%.0f", picture.hue))
    }
}

extension PlayerViewModel {
    func setPicture(_ new: PlayerPicture) {
        picture = new
        PlayerPicture.saved = new
        engine?.apply(new)
        updateShaders()
    }

    func setAnime4K(_ choice: Anime4K.Choice) {
        anime4K = choice
        updateShaders()
    }

    var isAnime: Bool { request.media?.isAnime == true }

    /// Upscaling first, then sharpening. Picture in picture draws without the graphics chip, so it shows neither.
    func updateShaders() {
        guard let engine else { return }
        let screen = Double(surfaceLayer?.drawableSize.width ?? 0)
        var files: [String] = []
        if let mode = Anime4K.mode(for: anime4K, isAnime: isAnime, source: Double(videoSize.width), screen: screen) {
            files = Anime4K.chain(mode, best: Anime4K.isBest)
        }
        var options = ""
        if picture.sharpness > 0, let sharpen = MPVSharpenShader.path {
            files.append(sharpen)
            options = String(format: "harbor_sharpness=%.2f", picture.sharpness)
        }
        if options != shaderOptions {
            shaderOptions = options
            engine.set("glsl-shader-opts", options)
        }
        // Setting the list again makes mpv build every shader anew.
        guard files != shaderFiles else { return }
        shaderFiles = files
        engine.set("glsl-shaders", files.joined(separator: ":"))
    }

    func setDeinterlace(_ on: Bool) {
        deinterlace = on
        engine?.set("deinterlace", on)
    }

    /// "Prefer subtitles for the deaf and hard of hearing": swaps the chosen track for its SDH twin.
    func applySDHPreference() {
        guard settings.preferSDH, let current = currentSubtitle, !Self.isSDH(current),
              let twin = embeddedSubtitles.first(where: { $0.lang == current.lang && Self.isSDH($0) }) else { return }
        engine?.set("sid", String(twin.id))
    }

    private static func isSDH(_ track: PlayerTrack) -> Bool {
        let title = (track.title ?? "").lowercased()
        return title.contains("sdh") || title.contains("hearing") || title.split(separator: " ").contains("cc")
    }

    /// Plays another episode of the same show without leaving the player.
    func playEpisode(_ episode: PlaybackEpisode) {
        guard !episode.isCurrent, !isLoadingNext, !closed else { return }
        closePanel()
        isLoadingNext = true
        cancelUpNext()
        Task { [weak self] in
            let next = await episode.load()
            guard let self, !self.closed else { return }
            self.isLoadingNext = false
            guard let next else {
                self.showToast("Nothing to play for that episode")
                return
            }
            self.replace(with: next)
        }
    }
}

struct PicturePanel: View {
    let vm: PlayerViewModel

    var body: some View {
        PlayerSectionHeader(title: "Looks")
        ForEach(PlayerPictureLook.all) { look in
            PlayerPanelRow(title: look.name, detail: look.detail, isSelected: vm.picture == look.picture) {
                vm.setPicture(look.picture)
                Haptics.select()
            }
        }
        PlayerSectionHeader(title: "Adjust")
        ForEach(PlayerPictureDial.allCases) { dial in
            let value = vm.picture[keyPath: dial.keyPath]
            PlayerStepperRow(title: dial.title, value: dial.label(value),
                             decrement: { nudge(dial, -dial.step) }, increment: { nudge(dial, dial.step) },
                             reset: abs(value) < 0.001 ? nil : { nudge(dial, -value) })
        }
        PlayerSectionHeader(title: "Upscaling for anime")
        PlayerPanelRow(title: "Automatic", detail: automaticDetail, isSelected: vm.anime4K == .automatic) { pick(.automatic) }
        PlayerPanelRow(title: "Off", detail: nil, isSelected: vm.anime4K == .off) { pick(.off) }
        ForEach(Anime4K.Mode.allCases) { mode in
            PlayerPanelRow(title: mode.title, detail: mode.detail, isSelected: vm.anime4K == .mode(mode)) { pick(.mode(mode)) }
        }
        Text("Anime4K redraws every frame, so it uses more battery and warms the \(CastHere.name).")
            .font(.footnote)
            .foregroundStyle(Color.inkMuted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        PlayerSectionHeader(title: "Repair")
        PlayerPanelRow(title: "Fix striped motion", detail: "For older TV recordings (deinterlace)", isSelected: vm.deinterlace) {
            vm.setDeinterlace(!vm.deinterlace)
            Haptics.select()
        }
    }

    private var automaticDetail: String {
        guard Anime4K.isOn else { return "As in Settings: off" }
        guard let mode = Anime4K.automatic(isAnime: vm.isAnime) else {
            return ProcessInfo.processInfo.isLowPowerModeEnabled ? "As in Settings: off in Low Power Mode" : "As in Settings: off, this is not anime"
        }
        return "As in Settings: \(mode.title)"
    }

    private func pick(_ choice: Anime4K.Choice) {
        vm.setAnime4K(choice)
        Haptics.select()
    }

    private func nudge(_ dial: PlayerPictureDial, _ delta: Double) {
        var picture = vm.picture
        let next = picture[keyPath: dial.keyPath] + delta
        picture[keyPath: dial.keyPath] = abs(next) < 0.001 ? 0 : min(max(next, dial.range.lowerBound), dial.range.upperBound)
        vm.setPicture(picture)
    }
}

struct EpisodesPanel: View {
    let vm: PlayerViewModel

    private var seasons: [Int] { Array(Set(vm.request.episodes.map(\.season))).sorted { ($0 == 0 ? .max : $0) < ($1 == 0 ? .max : $1) } }

    var body: some View {
        // Long shows have hundreds of rows, each with a picture.
        LazyVStack(spacing: 0) { list }
    }

    @ViewBuilder private var list: some View {
        ForEach(seasons, id: \.self) { season in
            if seasons.count > 1 { PlayerSectionHeader(title: season == 0 ? "Specials" : "Season \(season)") }
            ForEach(vm.request.episodes.filter { $0.season == season }) { episode in
                PlayerPanelRow(title: episode.title, detail: episode.isCurrent ? "Playing now" : episode.detail, isSelected: episode.isCurrent) {
                    vm.playEpisode(episode)
                } accessory: {
                    if let video = episode.video, let metaId = vm.request.media?.metaId {
                        EpisodePicture(metaId: metaId, video: video, art: episode.art, isCurrent: episode.isCurrent)
                    }
                }
            }
        }
    }
}

/// Opens the episode list at the one playing.
struct OpensAtCurrentEpisode: ViewModifier {
    let vm: PlayerViewModel
    let panel: PlayerViewModel.Panel

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content.onAppear {
                guard panel == .episodes, let current = vm.request.episodes.first(where: \.isCurrent) else { return }
                proxy.scrollTo(current.id, anchor: .center)
            }
        }
    }
}

/// Harbor's sharpening shader. mpv reads shaders from files, so it is written out once.
private enum MPVSharpenShader {
    static let path: String? = {
        guard let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let file = folder.appendingPathComponent("harbor-sharpen.glsl")
        do {
            try source.write(to: file, atomically: true, encoding: .utf8)
            return file.path
        } catch { return nil }
    }()

    /// Pushes a pixel away from the average of its four neighbours. Flat areas are left alone, so noise is not
    /// sharpened, and the result stays close to the neighbours' range, so edges get no bright rim.
    private static let source = """
        //!PARAM harbor_sharpness
        //!DESC How much sharper
        //!TYPE float
        //!MINIMUM 0.0
        //!MAXIMUM 2.0
        0.5

        //!HOOK LUMA
        //!BIND HOOKED
        //!DESC Harbor sharpening

        vec4 hook() {
            vec4 pixel = HOOKED_tex(HOOKED_pos);
            float c = pixel.x;
            float l = HOOKED_texOff(vec2(-1.0, 0.0)).x;
            float r = HOOKED_texOff(vec2(1.0, 0.0)).x;
            float u = HOOKED_texOff(vec2(0.0, -1.0)).x;
            float d = HOOKED_texOff(vec2(0.0, 1.0)).x;
            float low = min(c, min(min(l, r), min(u, d)));
            float high = max(c, max(max(l, r), max(u, d)));
            float range = high - low;
            float amount = harbor_sharpness * smoothstep(0.006, 0.03, range);
            float slack = 0.2 * range * harbor_sharpness;
            pixel.x = clamp(c + (c - 0.25 * (l + r + u + d)) * amount, low - slack, high + slack);
            return pixel;
        }
        """
}
