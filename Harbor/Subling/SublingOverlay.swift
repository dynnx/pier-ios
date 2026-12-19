import SwiftUI
import UIKit
import WebKit

/// Subling's overlay over Harbor's video: a see-through web view running Subling's own content
/// scripts (dual subtitles, word colours, lookup cards, play modes, subtitle browser), fed straight
/// from the player instead of mpv's IPC socket.
///
/// This is the iPhone counterpart of Subling for Harbor's `Overlay.swift` / `Mpv.swift` (Mac): the
/// vendored `mac/mpv-glue.js` turns the page's `<video>` into a stand-in for mpv, and this class
/// sends it the same messages (`media`, `state`, `tracks`, `sub`, `rect`) and answers the same
/// requests (`seek`, `pause`, `speed`, `frame`). For Subling's extension code this web view is "the tab".
///
/// Created when a video starts with Subling on (or when it is switched on in the player) and torn
/// down with the player; nothing of Subling exists while it is off.
@MainActor
final class SublingOverlay: NSObject, SublingTab {
    let webView: WKWebView
    var frames: [WKFrameInfo] = []
    var micAllowedUntil = Date.distantPast
    /// What `PlayerScreen` shows: the web view inside a view that lets touches through everywhere
    /// except over Subling's own parts.
    let view = SublingPassthroughView()

    private weak var vm: PlayerViewModel?
    private let runtime = SublingRuntime.shared
    private let handler = SublingGlueHandler()
    private let ears = SublingEars()
    private let voice = SublingVoice()
    private(set) var pageReady = false
    private var mediaId: String?
    private var time = 0.0
    private var subText = ""
    private var subStart: Double?
    private var subEnd: Double?
    private var subTask: Task<Void, Never>?
    private var subPolling = false
    private var restartPending = false
    private var trackKey = ""
    private var textCache: [String: String] = [:]
    private var failedTexts: Set<String> = []
    private var langs: (target: String, native: String)?
    private var autoPickDone: String?
    private var lastRect: CGRect?
    private var lastChrome = ""
    private var tornDown = false

    #if DEBUG
    /// `-sublingLog YES` logs what is sent to the page.
    static let verbose = UserDefaults.standard.bool(forKey: "sublingLog")
    #endif

    struct Scripts: Decodable {
        let main: [String]
        let content: [String]
        let overlay: String
    }

    /// The overlay's script list (the vendored `mac/app.json`), with Subling's iPhone touch sheets
    /// (`ios/ios-content.js`: the lookup card as a bottom or side sheet, bigger touch targets) put
    /// back in right after `content/core.js`, as in the iPhone app.
    static func scripts() -> Scripts? {
        guard let data = try? Data(contentsOf: WebScheme.root.appendingPathComponent("mac/app.json")),
              let s = try? JSONDecoder().decode(Scripts.self, from: data) else { return nil }
        var content = s.content
        if !content.contains("ios/ios-content.js"), let at = content.firstIndex(of: "content/core.js") {
            content.insert("ios/ios-content.js", at: at + 1)
        }
        // Subtitles made from the sound (SublingEars.swift answers it).
        if !content.contains("ios/ios-ears.js"), let at = content.firstIndex(of: "content/made.js") {
            content.insert("ios/ios-ears.js", at: at + 1)
        }
        return Scripts(main: s.main, content: content, overlay: s.overlay)
    }

    private static var overlayPath: String { scripts()?.overlay ?? "mac/overlay.html" }

    init(vm: PlayerViewModel) {
        self.vm = vm
        time = vm.position
        let c = WKWebViewConfiguration()
        runtime.tabHandlers = [("mpv", handler), ("harbor", handler), ("ears", ears)]
        if let s = Self.scripts() { runtime.tabScripts = (s.main, s.content) }
        runtime.configureWatch(c)
        c.allowsPictureInPictureMediaPlayback = false
        c.userContentController.addUserScript(WKUserScript(source: SublingHarborScript.source, injectionTime: .atDocumentStart,
                                                           forMainFrameOnly: true, in: runtime.world))
        c.userContentController.addUserScript(WKUserScript(source: SublingSpeakScript.source, injectionTime: .atDocumentStart,
                                                           forMainFrameOnly: true, in: runtime.world))
        webView = WKWebView(frame: .zero, configuration: c)
        super.init()
        handler.overlay = self
        ears.vm = vm
        ears.webView = webView
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.delaysContentTouches = false
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.accessibilityIdentifier = "subling-overlay"
        #if DEBUG
        webView.isInspectable = true
        #endif
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.backgroundColor = .clear
        view.addSubview(webView)
        view.onLayout = { [weak self] in self?.layout() }

        runtime.watch = self
        runtime.captureTab = { [weak self] _ in
            guard let self else { throw SublingError.noPicture }
            return "data:image/jpeg;base64," + (try await self.frame(maxWidth: 1280))
        }
        SublingPages.wire()
        webView.load(URLRequest(url: WebScheme.url(Self.overlayPath)))
        applyMpvSubtitles()
    }

    /// Lets go of everything: the page, the message handlers (they hold this object) and mpv's own
    /// subtitles, which show again.
    func tearDown() {
        guard !tornDown else { return }
        tornDown = true
        subTask?.cancel()
        ears.stop()
        voice.hush()
        if let engine = vm?.engine {
            engine.set("sub-visibility", true)
            engine.set("secondary-sub-visibility", true)
        }
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.configuration.userContentController.removeAllUserScripts()
        webView.removeFromSuperview()
        if runtime.watch === self {
            runtime.watch = nil
            runtime.captureTab = nil
            runtime.tabHandlers = []
        }
        view.onLayout = nil
    }

    enum SublingError: LocalizedError {
        case noPicture
        var errorDescription: String? { "Couldn't take a picture of the video." }
    }

    // MARK: talking to the page

    @discardableResult
    private func recv(_ message: [String: Any]) async -> Any? {
        guard pageReady, !tornDown else { return nil }
        let js = "return globalThis.__slMpv ? globalThis.__slMpv.recv(m) : null;"
        return try? await webView.callAsyncJavaScript(js, arguments: ["m": message], in: nil, contentWorld: runtime.world)
    }

    private func post(_ message: [String: Any]) {
        Task { await recv(message) }
    }

    /// What the overlay shows right now (the line, its tracks, what can be touched): for checks.
    func status() async -> [String: Any]? {
        guard !tornDown else { return nil }
        let js = "return globalThis.__slHarbor ? globalThis.__slHarbor.status() : null;"
        return try? await webView.callAsyncJavaScript(js, arguments: [:], in: nil, contentWorld: runtime.world) as? [String: Any]
    }

    #if DEBUG
    /// For the debug driver: presses something of Subling's inside the page (see `press` in SublingHarborScript).
    func debugPress(_ selector: String, index: Int) async -> Any? {
        let js = "return globalThis.__slHarbor ? globalThis.__slHarbor.press(s, n) : null;"
        return try? await webView.callAsyncJavaScript(js, arguments: ["s": selector, "n": index], in: nil, contentWorld: runtime.world)
    }
    #endif

    /// The page asks something of the player (`mpv` handler, mac/mpv-glue.js) or tells Harbor about
    /// itself (`harbor` handler, SublingHarborScript).
    fileprivate func handle(_ m: [String: Any]) async -> Any? {
        guard let vm, !tornDown else { return nil }
        switch m["op"] as? String ?? "" {
        case "ready":
            pageReady = true
            mediaId = nil
            trackKey = ""
            lastRect = nil
            lastChrome = ""
            sync()
            layout()
            chromeChanged()
            return true
        case "seek":
            guard let t = (m["time"] as? NSNumber)?.doubleValue else { return nil }
            vm.sublingSeek(to: t)
            return true
        case "pause":
            vm.sublingSetPaused((m["on"] as? Bool) ?? true)
            return true
        case "speed":
            if let v = (m["value"] as? NSNumber)?.doubleValue { vm.setSpeed(v) }
            return true
        case "frame":
            let w = (m["maxW"] as? NSNumber)?.intValue ?? 640
            do {
                return ["data": try await frame(maxWidth: w)]
            } catch {
                return ["error": error.localizedDescription]
            }
        case "audio":
            // Not ported: cutting a line's sound needs ffmpeg, which the iPhone app doesn't carry.
            return ["error": "Cards made in Pier on iPhone get the picture and the line, without the sound."]
        case "voice":
            return await voice.handle(m)
        case "hit":
            let list = (m["rects"] as? [[NSNumber]]) ?? []
            view.rects = list.compactMap { r in
                r.count == 4 ? CGRect(x: r[0].doubleValue, y: r[1].doubleValue, width: r[2].doubleValue, height: r[3].doubleValue) : nil
            }
            view.modal = (m["modal"] as? Bool) ?? false
            return true
        case "langs":
            let target = m["target"] as? String ?? ""
            let native = m["native"] as? String ?? ""
            if langs?.target != target || langs?.native != native {
                langs = (target, native)
                sendTracks()
            }
            return true
        default:
            return nil
        }
    }

    // MARK: player → page

    /// Every mpv event, after the view model has dealt with it.
    func handle(_ event: MPVEvent) {
        guard let vm, !tornDown else { return }
        switch event {
        case .startFile:
            break
        case .fileLoaded:
            applyMpvSubtitles()
            sync()
        case .playbackRestart:
            restartPending = true
            if mediaId != currentMediaId { sync() }
            sendState()
        case .endFile, .endFileError:
            sendState()
        case .property(let name, let value):
            switch name {
            case "time-pos":
                guard let v = value.double else { return }
                time = max(0, v)
                sendState()
                pollSub()
            case "pause":
                // The position at the pause, exactly (position updates are thinned out on the way here).
                vm.engine?.read(["time-pos"]) { [weak self] out in
                    guard let self else { return }
                    if let t = out["time-pos"].flatMap(Double.init) { self.time = max(0, t) }
                    self.sendState()
                }
            case "speed", "eof-reached":
                sendState()
            case "duration":
                sync()
            case "track-list", "sid":
                sendTracks()
            case "sub-text":
                subText = value.string ?? ""
                scheduleSub()
            case "sub-start":
                subStart = value.double
                scheduleSub()
            case "sub-end":
                subEnd = value.double
                scheduleSub()
            case "video-params/aspect", "video-params/w", "video-params/h":
                layout()
            default:
                break
            }
        }
    }

    /// The video's identity for Subling (bookmarks, progress, the recap): the episode when Harbor
    /// knows it, else the address without its query (which may carry a token).
    private var currentMediaId: String? {
        guard let vm, vm.isReady, !vm.isLive else { return nil }
        if let media = vm.media { return Self.shortHash("harbor|" + media.videoId) }
        let path = vm.currentURL.absoluteString
        let base = path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? path
        return Self.shortHash(base + "|" + vm.title)
    }

    static func shortHash(_ s: String) -> String {
        var h: UInt64 = 1469598103934665603
        for b in s.utf8 {
            h ^= UInt64(b)
            h = h &* 1099511628211
        }
        return String(h, radix: 36)
    }

    /// Media changed (or the page just loaded): tell the page what plays, then its tracks.
    func sync() {
        guard pageReady, let vm, !tornDown else { return }
        guard let id = currentMediaId else {
            if mediaId != nil {
                mediaId = nil
                post(["t": "idle"])
            }
            return
        }
        var title = vm.title
        if let s = vm.subtitle, !s.isEmpty { title += " · " + s }
        var msg: [String: Any] = ["t": "media", "id": id, "title": title, "paused": vm.isPaused, "time": time]
        if vm.duration > 0 { msg["duration"] = vm.duration }
        if vm.videoSize.width > 1, vm.videoSize.height > 1 {
            msg["w"] = Double(vm.videoSize.width)
            msg["h"] = Double(vm.videoSize.height)
        }
        let changed = id != mediaId
        mediaId = id
        if changed {
            trackKey = ""
            textCache.removeAll()
            failedTexts.removeAll()
            subText = ""
            lastRect = nil
        }
        post(msg)
        if changed {
            sendTracks()
            layout()
        }
    }

    private func sendState() {
        guard pageReady, let vm, let id = mediaId, id == currentMediaId else { return }
        var msg: [String: Any] = ["t": "state", "time": time, "paused": vm.isPaused, "speed": vm.speed]
        if vm.duration > 0 { msg["duration"] = vm.duration }
        if vm.hasEnded { msg["eof"] = true }
        if restartPending {
            msg["restart"] = true
            restartPending = false
        }
        post(msg)
    }

    // MARK: subtitles

    private struct TrackItem {
        var key: String
        var lang: String
        var title: String
        var url: String?
    }

    /// Text subtitles (not pictures such as PGS or VobSub, which have no text to read).
    private static func isText(_ codec: String?) -> Bool {
        !["hdmv_pgs_subtitle", "dvd_subtitle", "dvb_subtitle", "xsub", "dvb_teletext"].contains(codec ?? "")
    }

    private static func two(_ lang: String) -> String {
        LanguageNames.twoLetter(String(lang.split(separator: "-").first ?? ""))
    }

    /// The subtitle tracks for the page: every subtitle file read whole (the ones mpv has loaded,
    /// and Harbor's addon subtitles in the languages Subling uses, which mpv only loads once
    /// picked), and which track inside the video file plays live, line by line.
    private func sendTracks() {
        guard pageReady, let id = mediaId, let vm, !tornDown else { return }
        let tracks = vm.subtitleTracks
        let sel = tracks.first(where: \.isSelected)
        var items: [TrackItem] = []
        var counts: [String: Int] = [:]
        func name(_ label: String?, _ lang: String) -> String {
            let language = LanguageNames.name(for: lang)
            if let label, !label.isEmpty, label.count <= 40, !label.hasPrefix(vm.title) { return label }
            counts[language, default: 0] += 1
            return counts[language] == 1 ? language : "\(language) \(counts[language]!)"
        }
        for t in tracks where Self.isText(t.codec) {
            if t.isExternal, let f = t.externalFilename {
                let known = vm.externalSubtitles.first { $0.url == f }
                items.append(TrackItem(key: "u" + Self.shortHash(f), lang: t.lang ?? known?.lang ?? "",
                                       title: name(known?.label ?? t.title, t.lang ?? known?.lang ?? ""), url: f))
            } else {
                items.append(TrackItem(key: String(t.id), lang: t.lang ?? "", title: t.title ?? "", url: nil))
            }
        }
        if let langs {
            var wanted: [String] = []
            for code in [langs.target, langs.native] where !code.isEmpty && !wanted.contains(Self.two(code)) { wanted.append(Self.two(code)) }
            for lang in wanted {
                var n = 0
                for s in vm.externalSubtitles where Self.two(s.lang) == lang && n < 3 {
                    n += 1
                    let key = "u" + Self.shortHash(s.url)
                    if !items.contains(where: { $0.key == key }) {
                        items.append(TrackItem(key: key, lang: s.lang, title: name(s.label, s.lang), url: s.url))
                    }
                }
            }
        }
        // Nothing picked in Harbor and no file in the language being learned: the track inside the
        // video in that language, so its lines flow (once per video; "Off" afterwards stays off).
        if autoPickDone != id, let langs, !langs.target.isEmpty, vm.isReady, !tracks.isEmpty || !vm.externalSubtitles.isEmpty {
            autoPickDone = id
            let target = Self.two(langs.target)
            if sel == nil, !items.contains(where: { $0.url != nil && Self.two($0.lang) == target }),
               let inside = tracks.first(where: { !$0.isExternal && Self.isText($0.codec) && Self.two($0.lang ?? "") == target }) {
                vm.selectSubtitle(inside)
                return // the track list changes, and this runs again
            }
        }
        let key = items.map { "\($0.key):\($0.url ?? "")" }.joined(separator: ",") + "|" + String(sel?.id ?? 0)
        #if DEBUG
        if Self.verbose { NSLog("[subling] tracks %@ (was %@)", key, trackKey) }
        #endif
        if key == trackKey { return }
        trackKey = key
        Task {
            var list: [[String: Any]] = []
            for item in items {
                var entry: [String: Any] = ["key": item.key, "lang": item.lang, "title": item.title]
                if let url = item.url, let text = await self.text(of: url) { entry["text"] = text }
                list.append(entry)
            }
            guard self.mediaId == id, self.trackKey == key, !self.tornDown else { return }
            var msg: [String: Any] = ["t": "tracks", "media": id, "list": list]
            // A selected track with no file (inside the video): its lines come as they play.
            if let sel, Self.isText(sel.codec) {
                let file = sel.isExternal ? sel.externalFilename : nil
                if file == nil || self.textCache[file!] == nil {
                    msg["liveKey"] = file.map { "u" + Self.shortHash($0) } ?? String(sel.id)
                }
            }
            await self.recv(msg)
            self.sendSub()
        }
    }

    private func text(of file: String) async -> String? {
        if let t = textCache[file] { return t }
        if failedTexts.contains(file) { return nil }
        var data: Data?
        if file.hasPrefix("http://") || file.hasPrefix("https://"), let url = URL(string: file) {
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            data = try? await URLSession.shared.data(for: request).0
        } else {
            let path = file.hasPrefix("file://") ? (URL(string: file)?.path ?? file) : file
            data = FileManager.default.contents(atPath: path)
        }
        guard let data, data.count < 20_000_000, let text = Self.decode(data) else {
            failedTexts.insert(file)
            return nil
        }
        textCache[file] = text
        return text
    }

    /// Subtitle files come in any encoding: UTF-8 first (with or without a BOM), then UTF-16 (BOM),
    /// then the Windows code page most subtitle sites used before UTF-8.
    static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(data: data.dropFirst(3), encoding: .utf8) }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16) }
        if let s = String(data: data, encoding: .utf8) { return s }
        return String(data: data, encoding: .windowsCP1252) ?? String(data: data, encoding: .isoLatin1)
    }

    /// With its subtitles hidden mpv doesn't announce a new line, but it still answers when asked:
    /// the line is read with every position update (a few times a second) while a track is selected.
    private func pollSub() {
        guard pageReady, mediaId != nil, let vm, vm.currentSubtitle != nil, !subPolling else { return }
        subPolling = true
        vm.engine?.read(["sub-text", "sub-start", "sub-end"]) { [weak self] out in
            guard let self else { return }
            self.subPolling = false
            #if DEBUG
            if Self.verbose { NSLog("[subling] poll %@", String(describing: out)) }
            #endif
            let text = out["sub-text"] ?? ""
            let start = out["sub-start"].flatMap(Double.init)
            guard !text.isEmpty, let start, text != self.subText || start != self.subStart else { return }
            self.subText = text
            self.subStart = start
            self.subEnd = out["sub-end"].flatMap(Double.init)
            self.sendSub()
        }
    }

    /// `sub-text`, `sub-start` and `sub-end` change one after the other: send the line once all three are in.
    private func scheduleSub() {
        subTask?.cancel()
        subTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled else { return }
            self?.sendSub()
        }
    }

    private func sendSub() {
        #if DEBUG
        if Self.verbose { NSLog("[subling] sub ready=%d media=%@ text=%@ start=%@ end=%@", pageReady ? 1 : 0, mediaId ?? "-", subText, String(describing: subStart), String(describing: subEnd)) }
        #endif
        guard pageReady, let id = mediaId, !subText.isEmpty, let start = subStart else { return }
        var msg: [String: Any] = ["t": "sub", "media": id, "text": subText, "start": start]
        if let end = subEnd { msg["end"] = end }
        post(msg)
    }

    /// Subling draws the subtitles, so mpv's own are hidden while it does. The track stays selected
    /// (its lines keep coming through `sub-text`). In picture in picture the overlay can't follow,
    /// so mpv draws them there.
    func applyMpvSubtitles() {
        guard let vm, let engine = vm.engine, !tornDown else { return }
        let ours = !vm.pipActive && !vm.pipStarting
        engine.set("sub-visibility", !ours)
        engine.set("secondary-sub-visibility", !ours)
    }

    // MARK: layout

    /// Where the picture is on screen (the page lays Subling out over it). In portrait the picture
    /// is a small strip, so the box goes on below it and the line sits under the picture, not on it.
    private func videoRect() -> CGRect? {
        guard let vm else { return nil }
        let b = view.bounds
        guard b.width > 10, b.height > 10 else { return nil }
        var aspect = vm.videoAspect
        if aspect <= 0, vm.videoSize.height > 1 { aspect = Double(vm.videoSize.width / vm.videoSize.height) }
        var r = b
        if vm.aspect == .fit, aspect > 0 {
            let w = min(b.width, b.height * aspect)
            let h = w / aspect
            r = CGRect(x: (b.width - w) / 2, y: (b.height - h) / 2, width: w, height: h)
        }
        if b.height > b.width {
            let below = b.maxY - r.maxY - (view.safeAreaInsets.bottom + Self.bottomBarHeight)
            if below > 0 { r.size.height += min(below, r.height * 0.45) }
        }
        return r.integral
    }

    /// Harbor's top bar and bottom bar (scrubber, times, the row of buttons), without the safe area.
    private static let topBarHeight: CGFloat = 64
    private static let bottomBarHeight: CGFloat = 90

    func layout() {
        guard pageReady, mediaId != nil, let rect = videoRect() else { return }
        if rect != lastRect {
            lastRect = rect
            post(["t": "rect", "x": rect.minX, "y": rect.minY, "w": rect.width, "h": rect.height])
        }
        chromeChanged()
    }

    /// Harbor's controls showed or hid, the player was locked, or a panel opened.
    func chromeChanged() {
        guard let vm, !tornDown else { return }
        view.touchable = !vm.isLocked && vm.panel == nil && vm.phase == .playing
        guard pageReady else { return }
        let insets = view.safeAreaInsets
        let shown = vm.controlsVisible && !vm.isLocked && vm.phase == .playing
        let top = insets.top + Self.topBarHeight
        let bottom = insets.bottom + Self.bottomBarHeight
        let key = "\(shown)|\(top)|\(bottom)|\(vm.isLocked)|\(insets.top)|\(lastRect ?? .zero)"
        if key == lastChrome { return }
        lastChrome = key
        let js = "return globalThis.__slHarbor ? globalThis.__slHarbor.chrome(m) : null;"
        let m: [String: Any] = ["shown": shown, "top": Double(top), "bottom": Double(bottom), "locked": vm.isLocked,
                                "safeTop": Double(insets.top)]
        webView.callAsyncJavaScript(js, arguments: ["m": m], in: nil, in: runtime.world, completionHandler: nil)
    }

    // MARK: pictures for cards

    /// The frame on screen as a JPEG (base64), from mpv itself (without subtitles). Cards made for a
    /// line get the picture of the moment they are made.
    func frame(maxWidth: Int) async throws -> String {
        #if targetEnvironment(simulator)
        // mpv's screenshot reads the frame back from the GPU, which the Simulator's Metal driver
        // can't do (it traps inside MTLSimDevice): no picture there.
        throw SublingError.noPicture
        #else
        guard let engine = vm?.engine else { throw SublingError.noPicture }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("subling-frame-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        engine.command(["screenshot-to-file", file.path, "video"])
        for _ in 0..<24 {
            try? await Task.sleep(for: .milliseconds(125))
            guard let image = UIImage(contentsOfFile: file.path), image.size.width > 0 else { continue }
            let scale = min(1, CGFloat(max(maxWidth, 160)) / image.size.width)
            let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
            guard let jpeg = small.jpegData(compressionQuality: 0.82) else { break }
            return jpeg.base64EncodedString()
        }
        throw SublingError.noPicture
        #endif
    }
}

extension SublingOverlay: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if url.scheme == WebScheme.scheme || url.scheme == "about" || url.scheme == "blob" || url.scheme == "data" {
            if action.targetFrame?.isMainFrame == true, url.scheme == WebScheme.scheme, url.path != WebScheme.url(Self.overlayPath).path {
                // A link to one of Subling's pages from the overlay (Words, Cards…): a sheet of its own.
                SublingPages.present(url)
                return .cancel
            }
            return .allow
        }
        if url.scheme == "http" || url.scheme == "https" { await UIApplication.shared.open(url) }
        return .cancel
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url {
            if url.scheme == WebScheme.scheme { SublingPages.present(url) } else if url.scheme == "http" || url.scheme == "https" { UIApplication.shared.open(url) }
        }
        return nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        pageReady = false
        frames.removeAll()
        view.rects = []
        view.modal = false
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        pageReady = false
        view.rects = []
        view.modal = false
        webView.load(URLRequest(url: WebScheme.url(Self.overlayPath)))
    }

    /// Shadowing asks for the microphone: Harbor declares no microphone use, so it is refused.
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }
}

/// The `mpv` and `harbor` message handlers of the overlay page.
final class SublingGlueHandler: NSObject, WKScriptMessageHandlerWithReply {
    weak var overlay: SublingOverlay?

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard let body = message.body as? [String: Any] else {
            replyHandler(nil, "Bad message")
            return
        }
        MainActor.assumeIsolated {
            guard let overlay else {
                replyHandler(nil, "No overlay")
                return
            }
            _ = Task { @MainActor in
                replyHandler(await overlay.handle(body), nil)
            }
        }
    }
}

/// Holds the overlay's web view and lets every touch through to Harbor's player (its gestures and
/// controls underneath) except over Subling's own parts: the page reports where its line, bar,
/// buttons, cards and panels are (SublingHarborScript), and only touches there reach the web view.
/// While a card, menu or sheet is open the page takes every touch, so a tap beside it closes it.
final class SublingPassthroughView: UIView {
    var rects: [CGRect] = []
    var modal = false
    var touchable = true
    var onLayout: (() -> Void)?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard touchable, !isHidden, alpha > 0.01, isUserInteractionEnabled else { return nil }
        guard modal || rects.contains(where: { $0.insetBy(dx: -4, dy: -4).contains(point) }) else { return nil }
        return super.hitTest(point, with: event)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard touchable, !isHidden, alpha > 0.01 else { return false }
        return modal || rects.contains(where: { $0.insetBy(dx: -4, dy: -4).contains(point) })
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        subviews.first?.frame = bounds
        onLayout?()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        onLayout?()
    }
}

/// The overlay inside `PlayerScreen`'s stack. Hidden in picture in picture and while nothing plays.
struct SublingOverlayLayer: View {
    let vm: PlayerViewModel
    let overlay: SublingOverlay

    var body: some View {
        let hidden = vm.pipActive || vm.pipStarting || vm.phase != .playing
        SublingOverlayHost(overlay: overlay)
            .opacity(hidden ? 0 : 1)
            .allowsHitTesting(!hidden && !vm.isLocked)
            .accessibilityHidden(hidden)
            .onChange(of: vm.controlsVisible) { overlay.chromeChanged() }
            .onChange(of: vm.isLocked) { overlay.chromeChanged() }
            .onChange(of: vm.panel) { overlay.chromeChanged() }
            .onChange(of: vm.phase) { overlay.chromeChanged() }
            .onChange(of: vm.aspect) { overlay.layout() }
            .onChange(of: vm.pipActive) { overlay.applyMpvSubtitles() }
            .onChange(of: vm.pipStarting) { overlay.applyMpvSubtitles() }
    }
}

private struct SublingOverlayHost: UIViewRepresentable {
    let overlay: SublingOverlay

    func makeUIView(context: Context) -> SublingPassthroughView { overlay.view }
    func updateUIView(_ view: SublingPassthroughView, context: Context) {}
}
