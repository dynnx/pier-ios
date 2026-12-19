import SwiftUI

/// The AltStore / SideStore sources of this app. AltStore and SideStore update Pier in the background for anyone who
/// added one; the beta source also lists the betas.
enum UpdateSources {
    static func json(_ channel: UpdateChannel) -> URL {
        URL(string: "https://raw.githubusercontent.com/dynnx/pier-ios/main/\(channel == .beta ? "altstore-beta.json" : "altstore.json")")!
    }
    /// `altstore://source?url=…` or `sidestore://source?url=…`: opens the store on the page that adds the source.
    static func addLink(_ store: String, _ channel: UpdateChannel) -> URL {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let value = json(channel).absoluteString.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return URL(string: "\(store)://source?url=\(value)")!
    }
}

/// Settings → Updates: the channel, this version and "Check now".
struct UpdatesSettingsSection: View {
    @Environment(\.openURL) private var openURL
    @State private var missingStore: String?

    var body: some View {
        @Bindable var updates = UpdateChecker.shared
        Section {
            Picker(selection: $updates.channel) {
                ForEach(UpdateChannel.allCases) { Text($0.title).tag($0) }
            } label: {
                SettingLabel(title: "Channel", detail: updates.channel.detail)
            }
            LabeledContent {
                Text(updates.current.description).foregroundStyle(Color.inkMuted)
            } label: {
                SettingLabel(title: "This version")
            }
            if let found = updates.found {
                Button { updates.showFound() } label: {
                    HStack {
                        SettingLabel(title: "Pier \(found.version?.description ?? found.tag) is ready", detail: "See what's new and update")
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.inkSubtle)
                            .accessibilityHidden(true)
                    }
                }
            }
            Button {
                Task { await updates.check(manual: true) }
            } label: {
                HStack {
                    SettingLabel(title: "Check now", detail: statusLine(updates))
                    Spacer(minLength: 0)
                    if updates.status == .checking { ProgressView() }
                }
            }
            .disabled(updates.status == .checking)
            Menu {
                Button("AltStore") { open("altstore", "AltStore", updates.channel) }
                Button("SideStore") { open("sidestore", "SideStore", updates.channel) }
            } label: {
                SettingLabel(title: "Update by itself",
                             detail: missingStore.map { "\($0) isn't on this device" } ?? "Add Pier's \(updates.channel == .beta ? "beta " : "")source to AltStore or SideStore")
            }
        } header: {
            SettingsHeader("Updates")
        } footer: {
            Text("Pier looks on GitHub for a new version when it opens, at most every 6 hours. Beta gets new versions first and more often. With the AltStore or SideStore source added, Pier updates in the background.")
        }
        .harborRows()
    }

    private func statusLine(_ updates: UpdateChecker) -> String {
        switch updates.status {
        case .failed(let message): return message
        case .checking: return "Looking on GitHub…"
        default:
            guard let last = updates.lastCheck else { return "Not checked yet" }
            let when = last.formatted(.relative(presentation: .named))
            return updates.found == nil ? "Up to date · checked \(when)" : "Checked \(when)"
        }
    }

    private func open(_ scheme: String, _ name: String, _ channel: UpdateChannel) {
        missingStore = nil
        openURL(UpdateSources.addLink(scheme, channel)) { accepted in if !accepted { missingStore = name } }
    }
}

/// What a newer Harbor brings, and the ways to get it.
struct UpdateSheet: View {
    let release: UpdateRelease
    @Environment(\.openURL) private var openURL
    @State private var missingStore: String?
    private var updates: UpdateChecker { .shared }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if Studio.on { studioTitle } else { HStack(spacing: 14) {
                        SettingsIcon(symbol: "arrow.down.circle.fill", tint: Color.accent)
                            .scaleEffect(1.4).frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text("Pier \(release.version?.description ?? release.tag)")
                                    .font(.title3.weight(.bold)).foregroundStyle(Color.ink)
                                if release.isBeta {
                                    Text("BETA").font(.system(size: 11, weight: .heavy)).tracking(0.8)
                                        .foregroundStyle(Color.onAccent)
                                        .padding(.horizontal, 7).padding(.vertical, 3)
                                        .background(Color.accent, in: Capsule())
                                }
                            }
                            Text(subtitle).font(.footnote).foregroundStyle(Color.inkMuted)
                        }
                    } }
                    if !release.notes.isEmpty {
                        Text(notes).font(Studio.on ? .studio(Studio.bodySize) : .callout).foregroundStyle(Color.ink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    VStack(spacing: 10) {
                        Button("Update with AltStore") { open("altstore", "AltStore") }
                            .buttonStyle(AccentButtonStyle())
                        Button("Update with SideStore") { open("sidestore", "SideStore") }
                            .buttonStyle(AccentButtonStyle(quiet: true))
                        if let asset = release.asset {
                            Button("Download .ipa") { openURL(asset) }
                                .buttonStyle(AccentButtonStyle(quiet: true))
                        }
                        if let missingStore {
                            Text("\(missingStore) isn't on this \(CastHere.name). Download the .ipa, or open the release page.")
                                .font(.footnote).foregroundStyle(Color.inkMuted)
                        }
                        Button("Later") { updates.close() }
                            .font(.headline).foregroundStyle(Color.inkMuted)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    Link(destination: release.page) {
                        Label("Release page on GitHub", systemImage: "arrow.up.right")
                            .font(.footnote)
                    }
                    .frame(maxWidth: .infinity)
                }
                .padding(20)
            }
            .navigationTitle("Update")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color.canvas)
    }

    private var studioTitle: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Pier \(release.version?.description ?? release.tag)")
                .font(.studio(Studio.titleSize, .semibold)).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
            Text((release.isBeta ? "Beta · " : "") + subtitle).font(.studio(Studio.metaSize)).foregroundStyle(Color.inkMuted)
        }
    }

    private var subtitle: String {
        var parts = ["You have \(updates.current)"]
        if let date = release.published { parts.append(date.formatted(date: .abbreviated, time: .omitted)) }
        if let size = release.assetSize { parts.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)) }
        return parts.joined(separator: " · ")
    }

    private var notes: AttributedString {
        (try? AttributedString(markdown: release.notes, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(release.notes)
    }

    private func open(_ scheme: String, _ name: String) {
        missingStore = nil
        openURL(UpdateSources.addLink(scheme, updates.channel)) { accepted in if !accepted { missingStore = name } }
    }
}

extension View {
    /// Checks for a newer Harbor at launch and when the app comes back (at most every 6 hours), and shows the update
    /// sheet when one is found. Not over the player, in offline mode or on a kid profile.
    func harborUpdateOffer() -> some View { modifier(UpdateOfferModifier()) }
}

private struct UpdateOfferModifier: ViewModifier {
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        let updates = UpdateChecker.shared
        content
            .sheet(item: Binding(get: { PlayerPresenter.shared.current == nil && !ProfileStore.shared.active.isKid ? updates.offer : nil },
                                 set: { if $0 == nil, updates.offer != nil { updates.close() } })) { UpdateSheet(release: $0) }
            .task { await checkIfDue() }
            .onChange(of: phase) { _, phase in if phase == .active { Task { await checkIfDue() } } }
    }

    private func checkIfDue() async {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "debugRoute") != nil, UserDefaults.standard.string(forKey: "debugUpdatesFeed") == nil { return }
        #endif
        guard !OfflineMode.shared.isOn else { return }
        await UpdateChecker.shared.checkIfDue()
    }
}
