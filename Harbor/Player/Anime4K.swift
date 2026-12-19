import Foundation

// Anime4K, the upscaler for drawn pictures (Resources/Anime4K). The modes, their files and their order are
// the Mac app's (mac/src/lib/player/anime4k-modes.ts). It works the graphics chip hard, so it is off until chosen.

enum Anime4K {
    enum Mode: String, CaseIterable, Identifiable {
        case a = "A", b = "B", c = "C", aa = "AA", bb = "BB", ca = "CA"
        var id: String { rawValue }

        var title: String {
            switch self {
            case .a: return "Mode A"
            case .b: return "Mode B"
            case .c: return "Mode C"
            case .aa: return "Mode A+A"
            case .bb: return "Mode B+B"
            case .ca: return "Mode C+A"
            }
        }
        var detail: String {
            switch self {
            case .a: return "Restore and upscale. Good for most anime."
            case .b: return "Softer restore, for compressed or noisy video."
            case .c: return "Denoise and upscale. The lightest one."
            case .aa: return "Double restore. Sharpest, for good sources."
            case .bb: return "Double soft restore, for heavy compression."
            case .ca: return "Denoise, then restore."
            }
        }

        /// The second pass only helps a picture that is being enlarged.
        var single: Mode {
            switch self {
            case .aa: return .a
            case .bb: return .b
            case .ca: return .c
            default: return self
            }
        }

        func files(best: Bool) -> [String] {
            let big = best ? "VL" : "M"
            let restore = "Restore_CNN_\(big)", soft = "Restore_CNN_Soft_\(big)", upscale = "Upscale_CNN_x2_\(big)"
            let denoise = "Upscale_Denoise_CNN_x2_\(big)"
            let last = best ? "Upscale_CNN_x2_M" : "Upscale_CNN_x2_S"
            let fit = ["AutoDownscalePre_x2", "AutoDownscalePre_x4"]
            let chain: [String]
            switch self {
            case .a: chain = [restore, upscale] + fit + [last]
            case .b: chain = [soft, upscale] + fit + [last]
            case .c: chain = [denoise] + fit + [last]
            case .aa: chain = [restore, upscale, "Restore_CNN_S"] + fit + [last]
            case .bb: chain = [soft, upscale] + fit + ["Restore_CNN_Soft_S", last]
            case .ca: chain = [denoise] + fit + ["Restore_CNN_S", last]
            }
            return (["Clamp_Highlights"] + chain).map { "Anime4K_\($0).glsl" }
        }
    }

    /// What the viewer picked in the player for this title.
    enum Choice: Hashable {
        case automatic, off, mode(Mode)
    }

    // MARK: Settings (this device only: what a phone can draw says nothing about another one)

    static let onKey = "playerAnime4k", animeOnlyKey = "playerAnime4kAnimeOnly"
    static let modeKey = "playerAnime4kMode", tierKey = "playerAnime4kTier"

    static var isOn: Bool { UserDefaults.standard.bool(forKey: onKey) }
    static var animeOnly: Bool { UserDefaults.standard.object(forKey: animeOnlyKey) as? Bool ?? true }
    static var savedMode: Mode { UserDefaults.standard.string(forKey: modeKey).flatMap(Mode.init) ?? .a }
    static var isBest: Bool { UserDefaults.standard.string(forKey: tierKey) == "hq" }

    static func reset() {
        for key in [onKey, animeOnlyKey, modeKey, tierKey] { UserDefaults.standard.removeObject(forKey: key) }
    }

    /// The mode Settings asks for with this title, or nil.
    static func automatic(isAnime: Bool, lowPower: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled) -> Mode? {
        isOn && !lowPower && (isAnime || !animeOnly) ? savedMode : nil
    }

    /// The mode to draw with, or nil for none. `source` and `screen` are widths in pixels, 0 when unknown.
    static func mode(for choice: Choice, isAnime: Bool, source: Double, screen: Double,
                     lowPower: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled) -> Mode? {
        let wanted: Mode?
        switch choice {
        case .off: wanted = nil
        case .mode(let mode): wanted = mode
        case .automatic: wanted = automatic(isAnime: isAnime, lowPower: lowPower)
        }
        return source > 0 && screen > 0 && source >= screen ? wanted?.single : wanted
    }

    /// Full paths of a mode's files, or nothing when one is missing.
    static func chain(_ mode: Mode, best: Bool) -> [String] {
        guard let folder = Bundle.main.resourceURL?.appendingPathComponent("Anime4K", isDirectory: true) else { return [] }
        let paths = mode.files(best: best).map { folder.appendingPathComponent($0).path }
        return paths.allSatisfy(FileManager.default.fileExists(atPath:)) ? paths : []
    }
}

#if DEBUG
/// `-debugRoute shadertest`
enum Anime4KSelfTest {
    static func run() {
        var passed = 0, failed = 0
        func check(_ name: String, _ ok: Bool) {
            if ok { passed += 1 } else { failed += 1; print("[ShaderTest] FAILED \(name)") }
        }
        for mode in Anime4K.Mode.allCases {
            for best in [true, false] {
                check("files of \(mode.rawValue) best=\(best)", Anime4K.chain(mode, best: best).count == mode.files(best: best).count)
            }
        }
        check("order of A", Anime4K.Mode.a.files(best: true) == [
            "Anime4K_Clamp_Highlights.glsl", "Anime4K_Restore_CNN_VL.glsl", "Anime4K_Upscale_CNN_x2_VL.glsl",
            "Anime4K_AutoDownscalePre_x2.glsl", "Anime4K_AutoDownscalePre_x4.glsl", "Anime4K_Upscale_CNN_x2_M.glsl"])
        check("off wins", Anime4K.mode(for: .off, isAnime: true, source: 1280, screen: 2556) == nil)
        check("picked by hand works for a film", Anime4K.mode(for: .mode(.ca), isAnime: false, source: 1280, screen: 2556, lowPower: true) == .ca)
        check("one pass when not enlarged", Anime4K.mode(for: .mode(.aa), isAnime: true, source: 3840, screen: 2556) == .a)
        let defaults = UserDefaults.standard
        let before = [Anime4K.onKey, Anime4K.animeOnlyKey, Anime4K.modeKey].map { ($0, defaults.object(forKey: $0)) }
        Anime4K.reset()
        check("off at first", Anime4K.automatic(isAnime: true, lowPower: false) == nil)
        defaults.set(true, forKey: Anime4K.onKey)
        defaults.set("B", forKey: Anime4K.modeKey)
        check("anime only", Anime4K.automatic(isAnime: false, lowPower: false) == nil && Anime4K.automatic(isAnime: true, lowPower: false) == .b)
        check("rests in Low Power Mode", Anime4K.automatic(isAnime: true, lowPower: true) == nil)
        defaults.set(false, forKey: Anime4K.animeOnlyKey)
        check("everything", Anime4K.automatic(isAnime: false, lowPower: false) == .b)
        for (key, value) in before { defaults.set(value, forKey: key) }
        print("[ShaderTest] \(passed) passed, \(failed) failed")
    }
}
#endif
