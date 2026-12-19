import SafariServices
import SwiftUI
import WebKit

// Twitch and YouTube inside Harbor: each site's own embedded player (the only player either allows) on a Harbor screen,
// with Twitch chat under the picture. Anything that isn't a video still opens as a page.

/// A stream, replay or page to show over the app.
struct SportsWebVideo: Identifiable, Hashable {
    enum Kind: Hashable {
        case twitch(login: String)
        case kick(channel: String)
        case youtube(id: String, start: Int)
        case page
    }

    var url: URL
    var title: String
    var kind: Kind
    var id: String { url.absoluteString }

    init(url: URL, title: String = "") {
        self.url = url
        self.title = title
        kind = Self.kind(of: url)
    }

    static func twitch(_ channel: SportsTwitchChannel) -> SportsWebVideo { .init(url: channel.url, title: channel.name) }
    static func youtube(_ video: SportsEsportsGame.Video, title: String = "") -> SportsWebVideo? {
        URL(string: "https://www.youtube.com/watch?v=\(video.youtubeID)" + (video.start > 0 ? "&t=\(video.start)s" : "")).map { .init(url: $0, title: title) }
    }

    /// twitch.tv/<channel> and YouTube watch, short and embed links play here; everything else is a page.
    private static func kind(of url: URL) -> Kind {
        let host = (url.host ?? "").lowercased().replacingOccurrences(of: "www.", with: "").replacingOccurrences(of: "m.", with: "")
        let parts = url.pathComponents.filter { $0 != "/" }
        let safe = { (s: String) in !s.isEmpty && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") } }
        if host == "twitch.tv", parts.count == 1, safe(parts[0]), !parts[0].contains("-") {
            return .twitch(login: parts[0].lowercased())
        }
        if host == "kick.com", parts.count == 1, let channel = SportsKick.channel(from: parts[0]) { return .kick(channel: channel) }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let start = query.first { $0.name == "t" || $0.name == "start" }?.value.flatMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "s"))) } ?? 0
        var youtubeID: String?
        if host == "youtube.com" || host == "youtube-nocookie.com" {
            if parts.first == "watch" { youtubeID = query.first { $0.name == "v" }?.value }
            else if ["embed", "live", "shorts"].contains(parts.first ?? ""), parts.count > 1 { youtubeID = parts[1] }
        } else if host == "youtu.be", let first = parts.first { youtubeID = first }
        if let youtubeID, youtubeID.count == 11, safe(youtubeID) { return .youtube(id: youtubeID, start: start) }
        return .page
    }
}

extension View {
    func sportsWebPlayer(_ video: Binding<SportsWebVideo?>) -> some View {
        fullScreenCover(item: video) { item in
            switch item.kind {
            case .page: SportsWebPage(url: item.url).ignoresSafeArea()
            default: SportsStreamScreen(video: item)
            }
        }
    }
}

/// Opens the Twitch app on a channel, for anyone signed in there. Falls back to the page.
@MainActor
func openTwitchApp(_ channel: SportsTwitchChannel) { openTwitchApp(login: channel.login) }

@MainActor
func openTwitchApp(login: String) {
    guard let app = URL(string: "twitch://stream/\(login)"), let page = URL(string: "https://www.twitch.tv/\(login)") else { return }
    UIApplication.shared.open(app) { opened in
        if !opened { Task { @MainActor in await UIApplication.shared.open(page) } }
    }
}

// MARK: - Screen

/// The picture on top, then (for Twitch) the chat. Turned sideways, the picture fills the screen.
struct SportsStreamScreen: View {
    let video: SportsWebVideo
    @Environment(\.dismiss) private var dismiss
    @State private var store = SportsEsportsStore.shared
    @State private var showsChat = true
    /// A second Twitch channel beside the first, muted until its own player is unmuted.
    @State private var second: String?
    @State private var alerts = SportsLiveAlerts.shared

    private var login: String? { if case .twitch(let login) = video.kind { login } else { nil } }
    private var kickChannel: String? { if case .kick(let channel) = video.kind { channel } else { nil } }
    private var channel: SportsTwitchChannel? { login.flatMap { l in SportsTwitch.channels.first { $0.login == l } } }
    private var name: String { video.title.isEmpty ? channel?.name ?? login ?? kickChannel ?? "Video" : video.title }
    private var onAir: Bool { login.map { store.liveChannels?.contains($0) == true } ?? false }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            VStack(spacing: 0) {
                if !wide { bar }
                if let second, wide {
                    HStack(spacing: 2) {
                        SportsEmbedView(page: .player(video.kind)).background(.black)
                        SportsEmbedView(page: .player(.twitch(login: second), muted: true)).id(second).background(.black)
                    }
                } else {
                    SportsEmbedView(page: .player(video.kind))
                        .aspectRatio(wide ? nil : 16 / 9, contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: wide ? .infinity : nil)
                        .background(.black)
                }
                if !wide, let second {
                    secondBar(second)
                    SportsEmbedView(page: .player(.twitch(login: second), muted: true)).id(second)
                        .aspectRatio(16 / 9, contentMode: .fit).frame(maxWidth: .infinity).background(.black)
                    Text("The second stream starts muted. Tap its speaker to hear it.")
                        .font(.system(size: 12.5)).foregroundStyle(Color.inkSubtle).padding(Spacing.page)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else if !wide {
                    if let login, showsChat {
                        SportsEmbedView(page: .chat(login: login))
                            .overlay(alignment: .top) { Rectangle().fill(Color.edgeSoft).frame(height: 1) }
                    } else if let kickChannel, showsChat {
                        SportsEmbedView(page: .kickChat(channel: kickChannel))
                            .overlay(alignment: .top) { Rectangle().fill(Color.edgeSoft).frame(height: 1) }
                    } else {
                        details.frame(maxHeight: .infinity, alignment: .top)
                    }
                }
            }
            .overlay(alignment: .topLeading) {
                if wide { closeButton.padding(.leading, 12).padding(.top, 8) }
            }
        }
        .background(Color.canvas.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .statusBarHidden(false)
        .onAppear { PlayerOrientation.readerOpened(rotates: true) }
        .onDisappear { PlayerOrientation.readerClosed() }
    }

    /// The picture of a round button in the bar.
    @ViewBuilder
    private func icon(_ symbol: String, size: CGFloat = 15, isOn: Bool = false) -> some View {
        if Studio.on { StudioIcon(symbol: symbol, isOn: isOn) } else {
            Image(systemName: symbol).font(.system(size: size, weight: .semibold)).foregroundStyle(isOn ? Color.accent : Color.ink)
                .frame(width: 40, height: 40).background(Color.surface, in: Circle())
        }
    }

    private var closeButton: some View {
        Button { dismiss() } label: {
            if Studio.on { StudioIcon(symbol: "xmark", size: 38, onArt: true) } else {
                Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 38, height: 38).background(.black.opacity(0.55), in: Circle())
            }
        }
        .accessibilityLabel("Close")
    }

    private var bar: some View {
        HStack(spacing: Studio.on ? 4 : 12) {
            Button { dismiss() } label: {
                icon("chevron.down", size: 16)
            }
            .accessibilityLabel("Close")
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.ink).lineLimit(1)
                HStack(spacing: 6) {
                    if onAir, Studio.on { SportsLivePill() } else if onAir {
                        Text("LIVE").font(.system(size: 10, weight: .sportsHeavy)).foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2).background(Color.danger, in: Capsule())
                    }
                    Text(login != nil ? "Twitch" : kickChannel != nil ? "Kick" : "YouTube").font(.system(size: 12.5)).foregroundStyle(Color.inkMuted)
                }
            }
            Spacer(minLength: 8)
            addSecond
            if let login {
                let on = alerts.follows(login)
                Button { Task { await alerts.toggle(login) } } label: {
                    icon(on ? "bell.fill" : "bell", isOn: on)
                }
                .accessibilityLabel(on ? "Stop live alerts for \(name)" : "Tell me when \(name) goes live")
            }
            if login != nil || kickChannel != nil, second == nil {
                Button { withAnimation(.harbor()) { showsChat.toggle() } } label: {
                    icon(showsChat ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right", isOn: showsChat)
                }
                .accessibilityLabel(showsChat ? "Hide chat" : "Show chat")
            }
            Menu {
                if let login {
                    Button("Open in the Twitch app", systemImage: "arrow.up.forward.app") { openTwitchApp(login: login) }
                } else if kickChannel != nil {
                    Button("Open on Kick", systemImage: "arrow.up.forward.app") { UIApplication.shared.open(video.url) }
                } else {
                    Button("Open in YouTube", systemImage: "arrow.up.forward.app") { UIApplication.shared.open(video.url) }
                }
                ShareLink(item: video.url) { Label("Share", systemImage: "square.and.arrow.up") }
            } label: {
                icon("ellipsis", size: 16)
            }
            .accessibilityLabel("More")
        }
        .padding(.horizontal, Spacing.page).padding(.vertical, 8)
    }

    /// Picks an official channel that is on air now to watch alongside.
    private var addSecond: some View {
        let others = SportsTwitch.channels.filter { store.liveChannels?.contains($0.login) == true && $0.login != login && $0.login != second }
        return Menu {
            if others.isEmpty {
                Text("No other official channel is live right now")
            } else {
                Section {
                    ForEach(others) { channel in
                        Button(channel.name) { withAnimation(.harbor()) { second = channel.login } }
                    }
                } header: {
                    SettingsHeader("Watch two at once")
                }
            }
        } label: {
            icon("rectangle.split.1x2", isOn: second != nil)
        }
        .accessibilityLabel("Add a second stream")
    }

    private func secondBar(_ login: String) -> some View {
        HStack(spacing: 10) {
            Text(SportsTwitch.channels.first { $0.login == login }?.name ?? login).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.ink).lineLimit(1)
            Text("Second stream").font(.system(size: 12)).foregroundStyle(Color.inkMuted)
            Spacer()
            Button { withAnimation(.harbor()) { second = nil } } label: {
                if Studio.on { StudioIcon(symbol: "xmark", size: 32) } else {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Color.ink).frame(width: 32, height: 32).background(Color.surface, in: Circle())
                }
            }
            .accessibilityLabel("Close the second stream")
        }
        .padding(.horizontal, Spacing.page).padding(.vertical, 6)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(login != nil || kickChannel != nil ? "Chat is hidden. Turn the phone sideways for a bigger picture." : "Turn the phone sideways for a bigger picture.")
                .font(.system(size: 13.5)).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            Text("Plays in \(login != nil ? "Twitch" : kickChannel != nil ? "Kick" : "YouTube")'s own player, so their ads and quality menu stay.")
                .font(.system(size: 12.5)).foregroundStyle(Color.inkSubtle).fixedSize(horizontal: false, vertical: true)
        }
        .padding(Spacing.page)
    }
}

// MARK: - Web views

/// One embedded player or chat. Links that lead out of it open in Safari instead of replacing the picture.
struct SportsEmbedView: UIViewRepresentable {
    enum Page: Equatable {
        case player(SportsWebVideo.Kind, muted: Bool = false)
        case chat(login: String)
        case kickChat(channel: String)
    }
    let page: Page
    /// Hears from YouTube's player how it is doing.
    var onYouTube: ((YouTubeReport) -> Void)? = nil
    /// Each one more asks YouTube's player to play, for when it sits there without starting.
    var nudges = 0
    #if DEBUG
    /// `-debugYouTubeHang 1`: so many of the first players never get their picture, as when YouTube's player hangs.
    private static var hangs = UserDefaults.standard.integer(forKey: "debugYouTubeHang")
    #endif

    /// Twitch only plays inside a page whose address it is told about ("parent"); a local page counts.
    private static let twitchBase = URL(string: "https://localhost/")!
    /// YouTube wants to know which app embeds it.
    private static var youtubeBase: URL { URL(string: "https://\(Bundle.main.bundleIdentifier ?? "harbor.app")/")! }

    func makeCoordinator() -> Coordinator { Coordinator(onYouTube: onYouTube) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsPictureInPictureMediaPlayback = true
        config.preferences.isElementFullscreenEnabled = true
        if onYouTube != nil { config.userContentController.add(context.coordinator, name: "youtube") }
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.backgroundColor = .black
        switch page {
        case .chat, .kickChat: view.scrollView.isScrollEnabled = true
        case .player: view.scrollView.isScrollEnabled = false
        }
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        #if DEBUG
        if onYouTube != nil, Self.hangs > 0 {
            Self.hangs -= 1
            let rule = #"[{"trigger":{"url-filter":"googlevideo\\.com"},"action":{"type":"block"}}]"#
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "hang", encodedContentRuleList: rule) { list, error in
                print("youtube: made to hang, \(error.map { "\($0)" } ?? "rule in place")")
                if let list { config.userContentController.add(list); view.configuration.userContentController.add(list) }
                load(view)
            }
            return view
        }
        #endif
        load(view)
        if case .player(.youtube(let id, _), _) = page { Self.applySponsorBlock(id, to: view) }
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.onYouTube = onYouTube
        guard context.coordinator.nudges != nudges else { return }
        context.coordinator.nudges = nudges
        view.evaluateJavaScript("window.__play&&window.__play()")
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeAllScriptMessageHandlers()
        // Stops the sound at once instead of when the view is freed.
        view.pauseAllMediaPlayback()
        view.loadHTMLString("", baseURL: nil)
    }

    /// SponsorBlock for YouTube's embedded player: the page listens to the player's time through YouTube's iframe API
    /// (enablejsapi) and asks it to seek past the community's sponsor spans. If the lookup or the API fails, nothing changes.
    private static let sponsorScript = """
    <script>
    (function(){
      var f=document.getElementById('yt'),spans=[],last=-1,playing=false,note=document.createElement('div');
      note.style.cssText='position:fixed;left:50%;top:14px;transform:translateX(-50%);padding:6px 12px;border-radius:14px;background:rgba(0,0,0,.65);color:#fff;font:600 13px -apple-system;opacity:0;transition:opacity .25s;pointer-events:none';
      note.textContent='Skipped a sponsor';document.body.appendChild(note);
      window.__sb=function(s){spans=s||[];};
      function say(m){f.contentWindow.postMessage(JSON.stringify(m),'*');}
      function listen(){say({event:'listening',id:1,channel:'widget'});}
      f.addEventListener('load',function(){listen();setInterval(listen,2000);});
      window.addEventListener('message',function(e){
        if(e.source!==f.contentWindow||typeof e.data!=='string')return;
        var d;try{d=JSON.parse(e.data);}catch(_){return;}
        // Until it plays, the embed reports 0 even when it is about to start further in.
        if(d.info&&typeof d.info.playerState==='number')playing=d.info.playerState===1;
        var t=d.info&&d.info.currentTime;if(!playing||typeof t!=='number')return;
        for(var i=0;i<spans.length;i++){var s=spans[i];
          if(t>=s[0]&&t<s[1]-0.6&&Math.abs(t-last)>0.4){last=t;
            say({event:'command',func:'seekTo',args:[s[1],true]});
            note.style.opacity=1;setTimeout(function(){note.style.opacity=0;},1800);break;}}
      });
    })();
    </script>
    """

    /// Passes on what YouTube's iframe API says: state, time, length and errors (101, 150 and 153 mean no embedding).
    private static let reportScript = """
    <script>
    (function(){
      var f=document.getElementById('yt');
      function say(m){m.id=1;m.channel='widget';f.contentWindow.postMessage(JSON.stringify(m),'*');}
      function listen(){say({event:'listening'});say({event:'command',func:'addEventListener',args:['onError']});}
      window.__play=function(){say({event:'command',func:'playVideo',args:[]});};
      f.addEventListener('load',function(){listen();setInterval(listen,2000);});
      window.addEventListener('message',function(e){
        if(e.source!==f.contentWindow||typeof e.data!=='string')return;
        var d;try{d=JSON.parse(e.data);}catch(_){return;}
        var i=d.info,out={};
        if(d.event==='onError')out.error=typeof i==='number'?i:0;
        else if(i&&typeof i==='object'){
          if(typeof i.playerState==='number')out.state=i.playerState;
          if(typeof i.currentTime==='number')out.time=i.currentTime;
          if(typeof i.duration==='number')out.duration=i.duration;
        }
        window.webkit.messageHandlers.youtube.postMessage(out);
      });
    })();
    </script>
    """

    private static func applySponsorBlock(_ id: String, to view: WKWebView) {
        Task { @MainActor [weak view] in
            let spans = await SponsorBlock.spans(videoID: id)
            guard !spans.isEmpty, let view else { return }
            let json = "[" + spans.map { "[\($0.start),\($0.end)]" }.joined(separator: ",") + "]"
            // The lookup can answer before the page is up, so ask until the script is there.
            for _ in 0..<40 {
                if let ok = try? await view.evaluateJavaScript("window.__sb ? (window.__sb(\(json)), true) : false") as? Bool, ok { return }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private func load(_ view: WKWebView) {
        let frame: String, base: URL
        var isYouTube = false
        var page = page
        #if DEBUG
        // `-debugMuted YES`: for tests on a Mac that somebody is using.
        if UserDefaults.standard.bool(forKey: "debugMuted"), case .player(let kind, _) = page { page = .player(kind, muted: true) }
        #endif
        switch page {
        case .player(.twitch(let login), let muted):
            frame = "https://player.twitch.tv/?channel=\(login)&parent=localhost&autoplay=true&muted=\(muted)"
            base = Self.twitchBase
        case .player(.kick(let channel), let muted):
            frame = "https://player.kick.com/\(channel)?autoplay=true&muted=\(muted)"
            base = Self.youtubeBase
        case .kickChat(let channel):
            frame = "https://kick.com/popout/\(channel)/chat"
            base = Self.youtubeBase
        case .player(.youtube(let id, let start), let muted):
            frame = "https://www.youtube.com/embed/\(id)?enablejsapi=1&playsinline=1&autoplay=1&rel=0&modestbranding=1\(start > 0 ? "&start=\(start)" : "")\(muted ? "&mute=1" : "")"
            base = Self.youtubeBase
            isYouTube = SponsorBlock.isOn
        case .chat(let login):
            frame = "https://www.twitch.tv/embed/\(login)/chat?parent=localhost&darkpopout"
            base = Self.twitchBase
        case .player(.page, _):
            return
        }
        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,viewport-fit=cover">
        <meta name="referrer" content="strict-origin-when-cross-origin">
        <style>html,body{margin:0;height:100%;background:#000;overflow:hidden}iframe{position:fixed;inset:0;width:100%;height:100%;border:0}</style>
        </head><body><iframe id="yt" src="\(frame)" allow="autoplay; fullscreen; picture-in-picture; encrypted-media" allowfullscreen referrerpolicy="strict-origin-when-cross-origin"></iframe>\(isYouTube ? Self.sponsorScript : "")\(onYouTube != nil ? Self.reportScript : "")</body></html>
        """
        view.loadHTMLString(html, baseURL: base)
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var onYouTube: ((YouTubeReport) -> Void)?
        var nudges = 0

        init(onYouTube: ((YouTubeReport) -> Void)?) { self.onYouTube = onYouTube }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any] else { return }
            onYouTube?(YouTubeReport(body))
        }

        /// The embed's own frames may load anything; a tap that would take the whole page elsewhere opens in Safari.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let isMain = action.targetFrame?.isMainFrame ?? true
            if isMain, action.navigationType == .linkActivated || action.targetFrame == nil, let url = action.request.url, url.scheme?.hasPrefix("http") == true {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        /// "Watch on Twitch" and similar open a new window; send those to Safari too.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url, url.scheme?.hasPrefix("http") == true { UIApplication.shared.open(url) }
            return nil
        }
    }
}

/// A page that isn't a video, such as the publisher's own match page.
private struct SportsWebPage: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let config = SFSafariViewController.Configuration()
        config.barCollapsingEnabled = true
        let page = SFSafariViewController(url: url, configuration: config)
        page.dismissButtonStyle = .close
        page.preferredControlTintColor = UIColor(Color.accent)
        return page
    }
    func updateUIViewController(_ page: SFSafariViewController, context: Context) {}
}
