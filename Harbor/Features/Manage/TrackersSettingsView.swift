import SwiftUI

// Trackers: the iOS counterpart of desktop Harbor's Settings → Trackers
// (Trakt, Simkl, AniList, MyAnimeList).

/// The row in Settings that opens the trackers screen.
struct SettingsTrackersSection: View {
    private var hub: TrackerHub { TrackerHub.shared }

    var body: some View {
        Section {
            NavigationLink {
                TrackersSettingsView()
            } label: {
                HStack(spacing: 12) {
                    SettingsIcon(symbol: "arrow.trianglehead.2.clockwise", tint: hub.hasLinked ? Color.accent : Color.ink)
                    SettingsRowText(title: "Trackers", detail: hub.hasLinked ? hub.linkedNames.joined(separator: ", ") : "None connected")
                }
                .padding(.vertical, 2)
            }
        } header: {
            SettingsHeader("Trackers")
        } footer: {
            Text("Connect Trakt, Simkl, AniList or MyAnimeList to keep what you watch in sync, or Letterboxd to see your lists.")
        }
        .harborRows()
    }
}

/// The same row in Studio, where the Settings page groups it with the other services.
struct SettingsTrackersLink: View {
    private var hub: TrackerHub { TrackerHub.shared }

    var body: some View {
        NavigationLink { TrackersSettingsView() } label: {
            SettingsLinkLabel(title: "Trackers",
                              detail: hub.hasLinked ? hub.linkedNames.joined(separator: ", ") : "Trakt, Simkl, AniList, MyAnimeList or Letterboxd",
                              symbol: "arrow.trianglehead.2.clockwise", value: hub.hasLinked ? "\(hub.linkedNames.count)" : "None")
        }
    }
}

struct TrackersSettingsView: View {
    var body: some View {
        Form {
            TraktSettingsSection()
            SimklSettingsSection()
            AniListSettingsSection()
            MALSettingsSection()
            LetterboxdSettingsSection()
            WatchedPointSection()
            Section {
                StatusLine(kind: .info, text: "Sign-ins are stored in this device's Keychain. Trakt and Simkl follow films and shows as you play them. AniList and MyAnimeList follow anime opened from an anime catalog (Kitsu, MAL or AniList ids).")
            }
            .listRowBackground(Color.clear)
        }
        .harborList()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Trackers")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Shared rows

/// "Connected as …" header row.
private struct TrackerAccountRow: View {
    var name: String?
    var detail: String
    var busy = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: Studio.on ? "checkmark" : "checkmark.seal.fill")
                .font(Studio.on ? .system(size: 16, weight: .medium) : .title2)
                .foregroundStyle(Studio.on ? Color.ink : Color.success)
                .frame(width: Studio.on ? 26 : nil)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name ?? "Connected").font(Studio.on ? .studio(16, .medium) : nil).foregroundStyle(Color.ink).lineLimit(1)
                Text(detail).font(.footnote).foregroundStyle(Color.inkMuted)
            }
            Spacer(minLength: 0)
            if busy { ProgressView() }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// Destructive "Disconnect" with a confirmation.
private struct TrackerDisconnectButton: View {
    var service: String
    var action: () -> Void
    @State private var confirm = false

    var body: some View {
        Button("Disconnect \(service)", role: .destructive) { confirm = true }
            .confirmationDialog("Disconnect \(service)?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Disconnect", role: .destructive) {
                    Haptics.tap()
                    withAnimation(.harbor()) { action() }
                }
            } message: {
                Text("Syncing stops until you connect again. Nothing on your \(service) account is removed.")
            }
    }
}

/// The code to type on the service's site, with copy and open actions, while the app waits.
private struct TrackerCodeRows: View {
    var service: String
    var code: TrackerDeviceCode
    var cancel: () -> Void
    @Environment(\.openURL) private var openURL
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Enter this code at \(code.verificationURL.host() ?? service)")
                .font(.footnote).foregroundStyle(Color.inkMuted)
            HStack {
                Text(code.userCode)
                    .font(.system(.title, design: .monospaced).weight(.semibold))
                    .foregroundStyle(Color.ink)
                    .textSelection(.enabled)
                    .accessibilityLabel("Code \(code.userCode.map(String.init).joined(separator: " "))")
                Spacer(minLength: 8)
                Button {
                    UIPasteboard.general.string = code.userCode
                    Haptics.tap()
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(copied ? "Code copied" : "Copy code")
            }
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Waiting for you to approve…").font(.footnote).foregroundStyle(Color.inkMuted)
            }
        }
        .padding(.vertical, 4)

        Button {
            UIPasteboard.general.string = code.userCode
            openURL(code.directURL ?? code.verificationURL)
        } label: {
            Label("Open \(service)", systemImage: "arrow.up.right.square")
        }
        Button("Cancel", role: .cancel, action: cancel)
            .foregroundStyle(Color.inkMuted)
    }
}

/// A monospaced, non-correcting text field for ids, secrets and pasted codes.
private struct TrackerField: View {
    var title: String
    @Binding var text: String
    var secure = false

    var body: some View {
        Group {
            if secure { SecureField(title, text: $text) } else { TextField(title, text: $text) }
        }
        .font(.callout.monospaced())
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .frame(minHeight: 44)
        .accessibilityLabel(title)
    }
}

/// Sends what was watched before the account was connected.
private struct AnimeSyncButton: View {
    let list: TrackerHub.AnimeList
    @State private var working = false
    @State private var note: String?

    var body: some View {
        Button {
            Haptics.tap()
            working = true; note = nil
            Task {
                let (sent, failed) = await TrackerHub.shared.sendAnime(to: list)
                working = false
                note = sent + failed == 0 ? "No watched anime here yet."
                    : failed == 0 ? "\(sent) anime \(sent == 1 ? "is" : "are") up to date."
                    : "\(sent) up to date, \(failed) couldn't be matched or sent."
            }
        } label: {
            HStack {
                Label("Send what I watched", systemImage: "arrow.clockwise")
                Spacer(minLength: 0)
                if working { ProgressView() }
            }
        }
        .disabled(working)
        if let note { StatusLine(kind: .info, text: note) }
    }
}

private struct WatchedPointSection: View {
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        Section {
            Picker(selection: $settings.finishedPercent) {
                ForEach([70, 80, 85, 90, 92, 95], id: \.self) { Text("\($0)%").tag($0) }
            } label: {
                SettingLabel(title: "Count as watched at", detail: "How far through a title has to be before Pier and your trackers mark it watched.")
            }
        } header: {
            SettingsHeader("Watched")
        }
        .harborRows()
    }
}

// MARK: - Trakt

private struct TraktSettingsSection: View {
    @State private var pushing = false
    @State private var pushNote: String?
    @Environment(\.openURL) private var openURL

    private var store: TraktStore { TraktStore.shared }

    var body: some View {
        @Bindable var store = TraktStore.shared
        Section {
            if store.isConnected {
                TrackerAccountRow(name: store.username, detail: syncLine, busy: store.isSyncing)
                if let error = store.lastError { StatusLine(kind: .failure, text: error) }
                SettingToggle(title: "Scrobble playback", detail: "Show what you're watching on Trakt and add it to your history when you finish.",
                              isOn: $store.scrobbleEnabled)
                SettingToggle(title: "Sync watchlist", detail: "Watchlist changes go to Trakt, and your Trakt watchlist is added here.",
                              isOn: $store.syncWatchlist)
                SettingToggle(title: "Import history and progress", detail: "Bring watched films, episodes, paused playback and your next episodes from Trakt into your library.",
                              isOn: $store.importLibrary)
                Button {
                    Haptics.tap()
                    Task { await store.sync() }
                } label: {
                    Label("Sync now", systemImage: "arrow.clockwise")
                }
                .disabled(store.isSyncing)
                Button {
                    pushing = true
                    pushNote = nil
                    Task {
                        let n = await store.pushLocalWatchlist()
                        pushing = false
                        pushNote = n > 0 ? "\(n) watchlist \(n == 1 ? "title is" : "titles are") on Trakt." : "Nothing could be copied."
                        if n > 0 { Haptics.success() } else { Haptics.warn() }
                    }
                } label: {
                    HStack {
                        Label("Copy Pier watchlist to Trakt", systemImage: "square.and.arrow.up")
                        Spacer(minLength: 0)
                        if pushing { ProgressView() }
                    }
                }
                .disabled(pushing)
                if let pushNote { StatusLine(kind: .info, text: pushNote) }
                TrackerDisconnectButton(service: "Trakt") { store.signOut() }
            } else if case .waiting(let code) = store.signIn {
                TrackerCodeRows(service: "Trakt", code: code) { store.cancelSignIn() }
            } else {
                Picker(selection: $store.useOwnApp) {
                    Text("Pier's").tag(false)
                    Text("My own").tag(true)
                } label: {
                    SettingLabel(title: "Trakt API app")
                }
                if store.useOwnApp {
                    TrackerField(title: "Client ID", text: $store.ownClientId)
                    TrackerField(title: "Client secret", text: $store.ownClientSecret, secure: true)
                    Button {
                        openURL(URL(string: "https://trakt.tv/oauth/applications")!)
                    } label: {
                        Label("Create a Trakt API app", systemImage: "arrow.up.right.square")
                    }
                    .font(.callout)
                }
                if let failure = store.signIn.failure { StatusLine(kind: .failure, text: failure) }
                Button {
                    Haptics.tap()
                    store.beginSignIn()
                } label: {
                    HStack {
                        Text("Connect Trakt").fontWeight(.semibold)
                        Spacer(minLength: 0)
                        if store.signIn.isBusy { ProgressView() }
                    }
                }
                .disabled(store.signIn.isBusy || (store.useOwnApp && !store.hasOwnCredentials))
            }
        } header: {
            SettingsHeader("Trakt")
        } footer: {
            if !store.isConnected {
                Text(store.useOwnApp
                     ? "Use the redirect URI urn:ietf:wg:oauth:2.0:oob when creating the app. The ID and secret stay in this device's Keychain and are only sent to Trakt."
                     : "Track what you watch, bring in your watchlist and get recommendations. You connect with a short code at trakt.tv; the sign-in is completed through the same Trakt service as the desktop app.")
            }
        }
        .harborRows()
    }

    private var syncLine: String {
        if store.isSyncing { return "Syncing…" }
        if let last = store.lastSync { return "Synced \(last.formatted(.relative(presentation: .named)))" }
        return "Connected to Trakt"
    }
}

// MARK: - Simkl

private struct SimklSettingsSection: View {
    private var store: SimklStore { SimklStore.shared }

    var body: some View {
        @Bindable var store = SimklStore.shared
        Section {
            if store.isConnected {
                TrackerAccountRow(name: store.username, detail: syncLine, busy: store.isSyncing)
                if let error = store.lastError { StatusLine(kind: .failure, text: error) }
                SettingToggle(title: "Scrobble playback", detail: "Show what you're watching on Simkl and mark it watched when you finish.",
                              isOn: $store.scrobbleEnabled)
                SettingToggle(title: "Import watchlist", detail: "Adds your Plan to watch list from Simkl to the watchlist here.",
                              isOn: $store.importWatchlist)
                SettingToggle(title: "Import history and progress", detail: "Bring watched films, episodes and your next episodes from Simkl into your library.",
                              isOn: $store.importLibrary)
                Button {
                    Haptics.tap()
                    Task { await store.sync(everything: true) }
                } label: {
                    Label("Sync now", systemImage: "arrow.clockwise")
                }
                .disabled(store.isSyncing || !(store.importLibrary || store.importWatchlist))
                TrackerDisconnectButton(service: "Simkl") { store.signOut() }
            } else if case .waiting(let code) = store.signIn {
                TrackerCodeRows(service: "Simkl", code: code) { store.cancelSignIn() }
            } else {
                if let failure = store.signIn.failure { StatusLine(kind: .failure, text: failure) }
                Button {
                    Haptics.tap()
                    store.beginSignIn()
                } label: {
                    HStack {
                        Text("Connect Simkl").fontWeight(.semibold)
                        Spacer(minLength: 0)
                        if store.signIn.isBusy { ProgressView() }
                    }
                }
                .disabled(store.signIn.isBusy)
                DisclosureGroup("Use my own Simkl app") {
                    TrackerField(title: "Client ID (optional)", text: $store.ownClientId)
                }
                .font(.callout)
                .tint(Color.inkMuted)
            }
        } header: {
            SettingsHeader("Simkl")
        } footer: {
            if !store.isConnected { Text("Films, shows and anime. You connect with a short PIN at simkl.com.") }
        }
        .harborRows()
    }

    private var syncLine: String {
        if store.isSyncing { return "Syncing…" }
        if let last = store.lastSync { return "Synced \(last.formatted(.relative(presentation: .named)))" }
        return "Connected to Simkl"
    }
}

// MARK: - AniList

private struct AniListSettingsSection: View {
    @State private var pasted = ""
    @State private var opened = false
    @Environment(\.openURL) private var openURL

    private var store: AniListStore { AniListStore.shared }

    var body: some View {
        @Bindable var store = AniListStore.shared
        Section {
            if store.isConnected {
                TrackerAccountRow(name: store.username, detail: store.lastUpdate ?? "Connected to AniList")
                SettingToggle(title: "Update episode progress", detail: "Finishing an anime episode moves your AniList progress forward.",
                              isOn: $store.syncEnabled)
                SettingToggle(title: "Update reading progress", detail: "Finishing a manga chapter moves your AniList progress forward.",
                              isOn: $store.mangaSyncEnabled)
                SettingToggle(title: "Show my lists on Home", detail: "Adds what you're watching and reading on AniList to Continue Watching and Continue Reading.",
                              isOn: $store.showOnHome)
                AnimeSyncButton(list: .aniList).disabled(!store.syncEnabled)
                TrackerDisconnectButton(service: "AniList") { store.signOut() }
            } else {
                Button {
                    Haptics.tap()
                    opened = true
                    store.clearFailure()
                    openURL(store.authorizeURL)
                } label: {
                    Label(opened ? "Open AniList again" : "Authorize Pier on AniList", systemImage: "arrow.up.right.square")
                }
                if opened {
                    HStack(spacing: 10) {
                        TrackerField(title: "Paste the text from AniList", text: $pasted, secure: true)
                            .submitLabel(.done)
                            .onSubmit(connect)
                        if store.isWorking {
                            ProgressView().frame(minWidth: 44, minHeight: 44)
                        } else {
                            Button("Connect", action: connect)
                                .buttonStyle(.borderless)
                                .fontWeight(.semibold)
                                .frame(minHeight: 44)
                                .disabled(pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    Button {
                        if let text = UIPasteboard.general.string { pasted = text; connect() }
                    } label: {
                        Label("Paste and connect", systemImage: "doc.on.clipboard")
                    }
                    .font(.callout)
                }
                if let failure = store.failure { StatusLine(kind: .failure, text: failure) }
                DisclosureGroup("Use my own AniList client") {
                    TrackerField(title: "Client ID (optional)", text: $store.ownClientId)
                }
                .font(.callout)
                .tint(Color.inkMuted)
            }
        } header: {
            SettingsHeader("AniList")
        } footer: {
            if !store.isConnected {
                Text("AniList shows a long token after you approve. Copy all of it and paste it here. Your own client needs the redirect URL https://anilist.co/api/v2/oauth/pin.")
            }
        }
        .harborRows()
    }

    private func connect() {
        let text = pasted
        guard !store.isWorking, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task {
            await store.connect(pasted: text)
            if store.isConnected {
                pasted = ""
                opened = false
                Haptics.success()
            } else if store.failure != nil {
                Haptics.warn()
            }
        }
    }
}

// MARK: - MyAnimeList

private struct MALSettingsSection: View {
    @State private var pasted = ""
    @Environment(\.openURL) private var openURL

    private var store: MALStore { MALStore.shared }

    var body: some View {
        @Bindable var store = MALStore.shared
        Section {
            if store.isConnected {
                TrackerAccountRow(name: store.username, detail: store.lastUpdate ?? "Connected to MyAnimeList")
                SettingToggle(title: "Update episode progress", detail: "Finishing an anime episode moves your MyAnimeList progress forward.",
                              isOn: $store.syncEnabled)
                SettingToggle(title: "Update reading progress", detail: "Finishing a manga chapter moves your MyAnimeList progress forward.",
                              isOn: $store.mangaSyncEnabled)
                AnimeSyncButton(list: .myAnimeList).disabled(!store.syncEnabled)
                TrackerDisconnectButton(service: "MyAnimeList") { store.signOut() }
            } else {
                Button {
                    Haptics.tap()
                    openURL(store.beginAuthorization())
                } label: {
                    Label(store.awaitingCode ? "Open MyAnimeList again" : "Authorize Pier on MyAnimeList",
                          systemImage: "arrow.up.right.square")
                }
                if store.awaitingCode {
                    HStack(spacing: 10) {
                        TrackerField(title: "Paste the code or page URL", text: $pasted, secure: true)
                            .submitLabel(.done)
                            .onSubmit(connect)
                        if store.isWorking {
                            ProgressView().frame(minWidth: 44, minHeight: 44)
                        } else {
                            Button("Connect", action: connect)
                                .buttonStyle(.borderless)
                                .fontWeight(.semibold)
                                .frame(minHeight: 44)
                                .disabled(pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    Button {
                        if let text = UIPasteboard.general.string { pasted = text; connect() }
                    } label: {
                        Label("Paste and connect", systemImage: "doc.on.clipboard")
                    }
                    .font(.callout)
                }
                if let failure = store.failure { StatusLine(kind: .failure, text: failure) }
                if !store.awaitingCode {
                    DisclosureGroup("Use my own MyAnimeList app") {
                        TrackerField(title: "Client ID (optional)", text: $store.ownClientId)
                    }
                    .font(.callout)
                    .tint(Color.inkMuted)
                }
            }
        } header: {
            SettingsHeader("MyAnimeList")
        } footer: {
            if !store.isConnected {
                Text("After you approve, copy the code (or the whole address of the page you land on) and paste it here. Your own app must use App Type “other”.")
            }
        }
        .harborRows()
    }

    private func connect() {
        let text = pasted
        guard !store.isWorking, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task {
            await store.connect(pasted: text)
            if store.isConnected {
                pasted = ""
                Haptics.success()
            } else if store.failure != nil {
                Haptics.warn()
            }
        }
    }
}

// MARK: - Letterboxd

private struct LetterboxdSettingsSection: View {
    @State private var typed = ""
    private var store: LetterboxdStore { LetterboxdStore.shared }

    var body: some View {
        Section {
            if store.isConnected {
                TrackerAccountRow(name: store.displayName ?? store.username, detail: "letterboxd.com/\(store.username)")
                ForEach(LetterboxdStore.Shelf.allCases) { shelf in
                    SettingToggle(title: "\(shelf.title) on Home", isOn: Binding(
                        get: { store.homeShelves.contains(shelf.rawValue) },
                        set: { _ in store.homeShelves.toggle(shelf.rawValue) }))
                }
                TrackerDisconnectButton(service: "Letterboxd") { store.disconnect(); typed = "" }
            } else {
                HStack(spacing: 10) {
                    TrackerField(title: "Letterboxd username", text: $typed).submitLabel(.done).onSubmit(connect)
                    if store.isWorking {
                        ProgressView().frame(minWidth: 44, minHeight: 44)
                    } else {
                        Button("Connect", action: connect)
                            .buttonStyle(.borderless).fontWeight(.semibold).frame(minHeight: 44)
                            .disabled(typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                if let failure = store.failure { StatusLine(kind: .failure, text: failure) }
            }
        } header: {
            SettingsHeader("Letterboxd")
        } footer: {
            Text(store.isConnected ? "Your lists are in the Library too. Pier only reads them."
                 : "Your watchlist and liked films, read from your public profile. No password needed. Lists come through stremboxd.com, which sees the username.")
        }
        .harborRows()
    }

    private func connect() { Task { await store.connect(typed) } }
}
