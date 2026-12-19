import SwiftUI

/// First-launch setup: welcome, optional Stremio sign-in, optional TMDB key, then sources.
/// Every step after the first can be skipped. Calls `onFinish` when done; the shell records that.
struct OnboardingView: View {
    private enum Step: Int, CaseIterable {
        case welcome, stremio, tmdb, sources, debrid, look
    }

    private let onFinish: () -> Void
    @State private var step: Step = .welcome
    @State private var forward = true
    @State private var showStore = false
    @State private var showAddURL = false
    @State private var showDebrid = false
    @Bindable private var settings = AppSettings.shared
    @ReducedMotion private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var headline: CGFloat = 34

    private var account: StremioAccount { StremioAccount.shared }
    private var store: AddonStore { AddonStore.shared }

    init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ZStack {
                page
                    .id(step)
                    .transition(transition)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
        .background(backdrop.ignoresSafeArea())
        .tint(Color.accent)
        .preferredColorScheme(ThemeStore.shared.colorScheme)
        .sheet(isPresented: $showDebrid) {
            NavigationStack {
                DebridSettingsView()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showDebrid = false } } }
            }
            .tint(Color.accent).presentationBackground(Color.canvas)
        }
        .sheet(isPresented: $showStore) {
            NavigationStack {
                AddonsView(initialSegment: .discover)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { showStore = false } }
                    }
            }
            .tint(Color.accent)
        }
        .sheet(isPresented: $showAddURL) { AddonURLSheet() }
    }

    private var backdrop: some View {
        ZStack(alignment: .top) {
            Color.canvas
            if !Studio.on {
                RadialGradient(colors: [Color.harborGold.opacity(0.16), .clear], center: .top, startRadius: 0, endRadius: 420)
                    .frame(height: 420)
                    .accessibilityHidden(true)
            }
        }
    }

    private var transition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
            removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity))
    }

    private func go(to target: Step) {
        guard target != step else { return }
        forward = target.rawValue > step.rawValue
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        Haptics.select()
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .harbor(0.45)) { step = target }
    }

    private func advance() {
        if let next = Step(rawValue: step.rawValue + 1) { go(to: next) } else { Haptics.success(); onFinish() }
    }

    // MARK: Chrome

    private var topBar: some View {
        ZStack {
            HStack(spacing: 7) {
                ForEach(Step.allCases, id: \.rawValue) { s in
                    Capsule()
                        .fill(s == step ? Color.accent : Color.raised)
                        .frame(width: s == step ? 22 : 7, height: 7)
                }
            }
            .animation(reduceMotion ? nil : .harbor(0.35), value: step)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(step.rawValue + 1) of \(Step.allCases.count)")

            HStack {
                if let previous = Step(rawValue: step.rawValue - 1) {
                    Button { go(to: previous) } label: {
                        Image(systemName: "chevron.backward")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Color.ink)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Back")
                    .transition(.opacity)
                }
                Spacer()
                if step != .welcome {
                    Button("Skip setup") { Haptics.tap(); onFinish() }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.inkMuted)
                        .frame(minHeight: 44)
                        .transition(.opacity)
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 52)
    }

    private var stepDone: Bool {
        switch step {
        case .welcome: true
        case .stremio: account.isSignedIn
        case .tmdb: settings.hasTMDB
        case .sources: store.hasAnyStreamAddon
        case .debrid: DebridStore.shared.hasLinked
        case .look: true
        }
    }

    private var primaryTitle: String {
        switch step {
        case .welcome: "Get started"
        case .stremio: account.isSignedIn ? "Continue" : "Continue without an account"
        case .tmdb: settings.hasTMDB ? "Continue" : "Skip for now"
        case .sources: store.hasAnyStreamAddon ? "Continue" : "Skip for now"
        case .debrid: DebridStore.shared.hasLinked ? "Continue" : "Skip for now"
        case .look: store.hasAnyStreamAddon ? "Start watching" : "Finish and browse"
        }
    }

    private var bottomBar: some View {
        Button(primaryTitle) { advance() }
            .buttonStyle(AccentButtonStyle(quiet: !stepDone))
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 10)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
            .background(Color.canvas.opacity(Studio.on ? 1 : 0.94))
    }

    // MARK: Pages

    @ViewBuilder
    private var page: some View {
        switch step {
        case .welcome: welcome
        case .stremio: stremio
        case .tmdb: tmdb
        case .sources: sources
        case .debrid: debrid
        case .look: look
        }
    }

    private var debrid: some View {
        pageScroll {
            heading("Step 4 · Debrid", "Link a debrid service",
                    "A debrid service keeps popular files ready on fast servers, so torrent streams start at once. It's a paid account you get yourself. Without one, this device plays torrents itself.")
            VStack(alignment: .leading, spacing: 10) {
                if DebridStore.shared.hasLinked {
                    ForEach(DebridStore.shared.linked) { StatusLine(kind: .success, text: "\($0.name) is linked.") }
                } else {
                    StatusLine(kind: .info, text: "Works with \(DebridService.allCases.map(\.name).formatted(.list(type: .or))).")
                }
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading).settingsPanel()
            Button { showDebrid = true } label: { Label(DebridStore.shared.hasLinked ? "Change debrid services" : "Link a service", systemImage: "bolt.circle") }
                .buttonStyle(AccentButtonStyle(quiet: DebridStore.shared.hasLinked))
            Text("Keys stay in this device's Keychain and go only to the service they belong to.")
                .font(.footnote).foregroundStyle(Color.inkSubtle).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var look: some View {
        pageScroll {
            heading("Step 5 · Look", "Pick a theme", "Pier changes as you tap. You can make your own later in Settings, under Appearance.")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 10)], alignment: .leading, spacing: 10) {
                ForEach(ThemePreset.offered) { preset in
                    ThemeSwatchCard(title: preset.title, palette: preset.palette, isSelected: ThemeStore.shared.activeID == preset.rawValue) {
                        Haptics.select()
                        withAnimation(.harbor()) { ThemeStore.shared.select(preset) }
                    }
                }
            }
        }
    }

    private func pageScroll<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) { content() }
                .padding(.horizontal, 24)
                .padding(.top, 12)
                .padding(.bottom, 24)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder
    private func heading(_ eyebrow: String, _ title: String, _ body: String) -> some View {
        if Studio.on {
            VStack(spacing: 10) {
                Text(eyebrow).font(.studio(Studio.metaSize, .medium)).foregroundStyle(Color.inkSubtle)
                Text(title).font(.studio(headline - 6, .semibold)).foregroundStyle(Color.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(body).font(.studio(Studio.bodySize)).foregroundStyle(Color.inkMuted)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .padding(.top, 16).padding(.bottom, 8)
        } else {
            classicHeading(eyebrow, title, body)
        }
    }

    private func classicHeading(_ eyebrow: String, _ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(eyebrow.uppercased())
                .font(.caption.weight(.semibold)).tracking(1.2).foregroundStyle(Color.harborGold)
            Text(title)
                .font(.display(headline, weight: .medium)).foregroundStyle(Color.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(body)
                .font(.body).foregroundStyle(Color.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var welcome: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 22) {
                    Image("HarborMark")
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: Studio.on ? 64 : 96, height: Studio.on ? 64 : 96)
                        .foregroundStyle(Studio.on ? Color.ink : Color.harborGold)
                        .accessibilityHidden(true)
                    VStack(spacing: 12) {
                        Text("Welcome aboard")
                            .font(Studio.on ? .studio(headline, .semibold) : .display(headline + 6, weight: .medium)).foregroundStyle(Color.ink)
                            .multilineTextAlignment(.center)
                            .accessibilityAddTraits(.isHeader)
                        Text("Pier is a calm home for everything you watch. It browses, tracks and plays through the open Stremio addon protocol, keeps your place across devices, and carries no content of its own. You bring the sources; Pier makes them a pleasure to use.")
                            .font(Studio.on ? .studio(Studio.bodySize) : .body).foregroundStyle(Color.inkMuted)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: Studio.on ? 16 : 12) {
                        point("person.crop.circle", "Bring your Stremio account, or don't")
                        point("sparkles.tv", "Add a free TMDB key for richer rows")
                        point("puzzlepiece.extension", "Choose the addons you trust")
                        point("paintpalette", "Link a debrid service and pick a theme")
                    }
                    .modifier(WelcomePoints())
                    Text("Five short steps. Each one is optional.")
                        .font(.footnote).foregroundStyle(Color.inkSubtle)
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(Studio.on ? Color.inkMuted : Color.accent).frame(width: 26)
                .accessibilityHidden(true)
            Text(text).font(.subheadline).foregroundStyle(Color.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var stremio: some View {
        pageScroll {
            heading("Step 1 · Account", "Bring your Stremio account",
                    "Sign in and Pier imports your addons and mirrors your library, so you pick up where you left off. No account? Skip this; everything else still works.")
            if account.isSignedIn {
                VStack(alignment: .leading, spacing: 10) {
                    StatusLine(kind: .success, text: "Signed in as \(account.email ?? "your Stremio account").")
                    if account.isSyncing {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Importing your addons and library…").font(.footnote).foregroundStyle(Color.inkMuted)
                        }
                    } else if let error = account.lastError {
                        StatusLine(kind: .failure, text: "Signed in, but the first sync failed: \(error) You can sync again from Settings.")
                    } else {
                        Text("\(store.addons.count) addons are ready.").font(.footnote).foregroundStyle(Color.inkMuted)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .settingsPanel()
            } else {
                StremioSignInForm()
                Text("Your password goes to Stremio once, over HTTPS, and is never stored. Pier keeps only the session key, in the Keychain.")
                    .font(.footnote).foregroundStyle(Color.inkSubtle)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var tmdb: some View {
        pageScroll {
            heading("Step 2 · Metadata", "Add a TMDB key",
                    "Out of the box Pier browses Cinemeta's catalog. A free TMDB key adds trending rows, cast, trailers and recommendations.")
            TMDBKeyEditor(settings: settings)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .settingsPanel()
            VStack(alignment: .leading, spacing: 10) {
                if Studio.on {
                    Text("How to get one").font(.studio(17, .semibold)).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
                } else {
                    Text("HOW TO GET ONE").font(.caption.weight(.semibold)).tracking(0.6).foregroundStyle(Color.inkSubtle)
                }
                numbered(1, "Create a free account at themoviedb.org.")
                numbered(2, "Open Settings, then API, and request a key for personal use.")
                numbered(3, "Copy the API key and paste it above.")
                Link(destination: URL(string: "https://www.themoviedb.org/settings/api")!) {
                    Label("Open themoviedb.org", systemImage: "arrow.up.right")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                }
            }
            Text("The key stays on this device and is sent only to TMDB. You can add or change it later in Settings.")
                .font(.footnote).foregroundStyle(Color.inkSubtle)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func numbered(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)").font(Studio.on ? .studio(Studio.metaSize, .medium) : .footnote.weight(.bold)).foregroundStyle(Studio.on ? Color.inkSubtle : Color.accent).frame(width: 16)
            Text(text).font(.subheadline).foregroundStyle(Color.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var sources: some View {
        pageScroll {
            heading("Step 3 · Sources", "Add your sources",
                    "Pier ships with no content and no content addons. Addons are small third-party services that supply catalogs, streams and subtitles. Add the ones you trust and are authorised to use.")

            VStack(alignment: .leading, spacing: 8) {
                StatusLine(kind: .success,
                           text: "\(store.addons.count) \(store.addons.count == 1 ? "addon" : "addons") installed, including Pier's built-in catalog.")
                StatusLine(kind: store.hasAnyStreamAddon ? .success : .info,
                           text: store.hasAnyStreamAddon ? "You have a stream addon, so titles can play."
                               : "No stream addon yet. You can browse and track, but nothing will play until you add one.")
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .settingsPanel()

            VStack(spacing: 10) {
                Button { showStore = true } label: {
                    Label("Browse the addon store", systemImage: "square.grid.2x2")
                }
                .buttonStyle(AccentButtonStyle(quiet: Studio.on && store.hasAnyStreamAddon))
                Button { showAddURL = true } label: {
                    Label("Paste an addon URL", systemImage: "link")
                }
                .buttonStyle(AccentButtonStyle(quiet: true))
            }

            if Studio.on { StudioAddonNote() } else { ThirdPartyNotice() }
            Text("You can manage addons at any time from the Addons tab.")
                .font(.footnote).foregroundStyle(Color.inkSubtle)
        }
    }
}

/// The welcome page's four points: on a flat card in Studio, straight on the page in the classic look.
private struct WelcomePoints: ViewModifier {
    func body(content: Content) -> some View {
        if Studio.on {
            content.padding(18).frame(maxWidth: .infinity, alignment: .leading).studioGroup()
        } else {
            content.padding(.top, 4)
        }
    }
}
