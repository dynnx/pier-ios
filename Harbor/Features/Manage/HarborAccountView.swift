import SwiftUI

/// The Harbor account: sign in with GitHub, and everything this person chose is the same on every device.
struct HarborAccountView: View {
    private var cloud: CloudSync { .shared }
    @Bindable private var theme = ThemeStore.shared
    @Environment(\.openURL) private var openURL
    @State private var confirmSignOut = false
    @State private var copied = false
    @State private var passphrase = ""
    @State private var changing = false
    @State private var confirmLock = false
    @FocusState private var typing: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let code = cloud.code { waiting(code) } else if let account = cloud.account { signedIn(account) } else { signedOut }
                if let problem = cloud.problem { StatusLine(kind: .failure, text: problem) }
                Text("Keys, sign-ins, PINs and addons only go to GitHub locked with your sync passphrase. GitHub, and anyone without the passphrase, can't read them.")
                    .font(.footnote).foregroundStyle(Color.inkSubtle).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, Spacing.page).padding(.vertical, 20)
            .frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .harborBackground()
        .tint(Color.accent)
        .navigationTitle("Pier account").navigationBarTitleDisplayMode(.inline)
        .animation(.harbor(0.3), value: cloud.account)
        .animation(.harbor(0.3), value: cloud.code?.user)
        .animation(.harbor(0.3), value: cloud.sealState)
        .onChange(of: cloud.sealState) { _, state in if state == .ready { passphrase = ""; changing = false } }
        .confirmationDialog("Lock sync on this \(CastHere.name)?", isPresented: $confirmLock, titleVisibility: .visible) {
            Button("Lock", role: .destructive) { cloud.lock() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Keys and sign-ins already here stay. New ones stop coming until you enter the passphrase again.")
        }
        .confirmationDialog("Sign out of GitHub?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { cloud.signOut() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Syncing stops. Everything on this \(CastHere.name) stays.")
        }
    }

    private var signedOut: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Your Pier, everywhere").font(Studio.on ? .studio(Studio.titleSize, .semibold) : .display(28, weight: .medium)).foregroundStyle(Color.ink)
                Text("Keeps your settings, themes and profiles the same on all your devices, saved privately on your own GitHub.")
                    .font(.subheadline).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            }
            signInButton("Sign in with GitHub")
        }
    }

    private func signInButton(_ title: String) -> some View {
        Button { copied = false; cloud.signIn() } label: {
            HStack(spacing: 8) {
                if cloud.isStarting { ButtonSpinner() }
                Text(title)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(AccentButtonStyle())
        .disabled(cloud.isStarting)
    }

    private func waiting(_ code: CloudCode) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Enter this code at github.com/login/device").font(.headline).foregroundStyle(Color.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(code.user)
                .font(.system(size: 40, weight: .semibold, design: .monospaced)).foregroundStyle(Color.ink)
                .minimumScaleFactor(0.5).lineLimit(1).textSelection(.enabled)
                .frame(maxWidth: .infinity).padding(.vertical, 22)
                .settingsPanel()
                .accessibilityLabel("Code \(code.user.map(String.init).joined(separator: " "))")
            Button(copied ? "Code copied" : "Copy code and open GitHub") {
                UIPasteboard.general.string = code.user
                Haptics.tap()
                copied = true
                openURL(code.address)
            }
            .buttonStyle(AccentButtonStyle())
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Waiting for you to approve…").font(.footnote).foregroundStyle(Color.inkMuted)
            }
            Button("Cancel") { cloud.cancelSignIn() }.buttonStyle(AccentButtonStyle(quiet: true))
        }
    }

    @ViewBuilder
    private func signedIn(_ account: CloudAccount) -> some View {
        HStack(spacing: 14) {
            RemoteImage(url: account.pictureURL, maxPoints: 52) {
                Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(Color.inkSubtle)
            }
            .frame(width: 52, height: 52).clipShape(Circle()).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(account.login).font(.headline).foregroundStyle(Color.ink).lineLimit(1).truncationMode(.middle)
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    Text(Self.status(cloud)).font(.footnote).foregroundStyle(Color.inkMuted)
                }
            }
            Spacer(minLength: 0)
            if cloud.isSyncing { ProgressView() }
        }
        .padding(16)
        .settingsPanel()
        .accessibilityElement(children: .combine)

        if cloud.needsSignIn {
            signInButton("Sign in again")
        } else {
            Button("Sync now") { Haptics.tap(); cloud.sync(asked: true) }
                .buttonStyle(AccentButtonStyle(quiet: Studio.on && (cloud.sealState != .ready || changing))).disabled(cloud.isSyncing)
        }
        if !cloud.needsSignIn { sealSection }
        SettingToggle(title: "Use the same theme on all devices", detail: "Follows the theme you pick on your other devices.", isOn: $theme.followsOthers)
            .padding(16).settingsPanel()
        NavigationLink { ProfilesSettingsView() } label: {
            HStack(spacing: 12) {
                SettingLabel(title: "Profiles", detail: ProfileStore.shared.profiles.map(\.name).joined(separator: ", "))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.inkSubtle).accessibilityHidden(true)
            }
            .padding(16).settingsPanel()
        }
        .buttonStyle(.plain)
        Button("Sign out") { confirmSignOut = true }.buttonStyle(AccentButtonStyle(quiet: true))
    }

    // MARK: The sync passphrase

    @ViewBuilder
    private var sealSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: Studio.on ? (cloud.sealState == .ready ? "lock.open" : "lock") : cloud.sealState == .ready ? "lock.open.fill" : "lock.fill")
                    .foregroundStyle(cloud.sealState == .ready && !Studio.on ? Color.success : Color.inkMuted).accessibilityHidden(true)
                Text("Sync passphrase").font(.headline).foregroundStyle(Color.ink)
                Spacer(minLength: 0)
            }
            Text(Self.sealText(cloud.sealState, changing: changing))
                .font(.subheadline).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            if cloud.sealState == .wrong && !cloud.isUnlocking {
                StatusLine(kind: .failure, text: "That passphrase doesn't open what is on GitHub. Nothing was changed.")
            }
            if cloud.sealState != .ready || changing {
                SecureField(changing ? "New passphrase" : "Passphrase", text: $passphrase)
                    .textContentType(changing ? .newPassword : .password)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($typing)
                    .submitLabel(.go)
                    .onSubmit(enter)
                    .settingsField()
                if !passphrase.isEmpty && CloudSeal.normalized(passphrase).count < CloudSeal.shortest {
                    Text("At least \(CloudSeal.shortest) characters.").font(.footnote).foregroundStyle(Color.inkMuted)
                }
                Button(action: enter) {
                    HStack(spacing: 8) {
                        if cloud.isUnlocking { ButtonSpinner() }
                        Text(changing ? "Change passphrase" : "Unlock")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(AccentButtonStyle())
                .disabled(cloud.isUnlocking || CloudSeal.normalized(passphrase).count < CloudSeal.shortest)
                if changing {
                    Button("Cancel") { changing = false; passphrase = "" }.buttonStyle(AccentButtonStyle(quiet: true))
                }
            } else {
                HStack(spacing: 10) {
                    Button("Change passphrase") { changing = true; typing = true }.buttonStyle(AccentButtonStyle(quiet: true))
                    Button("Lock") { confirmLock = true }.buttonStyle(AccentButtonStyle(quiet: true))
                }
            }
        }
        .padding(16)
        .settingsPanel()
    }

    private func enter() {
        guard CloudSeal.normalized(passphrase).count >= CloudSeal.shortest, !cloud.isUnlocking else { return }
        Haptics.tap()
        typing = false
        if changing { cloud.startOver(passphrase) } else { cloud.unlock(passphrase) }
    }

    static func sealText(_ state: CloudSync.SealState, changing: Bool) -> String {
        if changing { return "Your other devices will ask for the new one. Keys only kept under the old passphrase are replaced with what this \(CastHere.name) has." }
        switch state {
        case .locked: return "Enter your sync passphrase to bring keys and sign-ins: debrid and API keys, Trakt and other trackers, PINs, addons and channel lists. If you haven't made one yet, what you type here becomes it."
        case .wrong: return "Enter your sync passphrase to bring keys and sign-ins."
        case .changed: return "The passphrase was changed on another device. Enter the new one to keep keys and sign-ins in sync."
        case .ready: return "Keys, sign-ins, PINs and addons are kept in sync, locked with your passphrase."
        }
    }

    static func status(_ cloud: CloudSync) -> String {
        if cloud.needsSignIn { return "Signed out by GitHub" }
        if cloud.isSyncing { return "Syncing…" }
        guard let at = cloud.syncedAt else { return "Not synced yet" }
        return Date().timeIntervalSince(at) < 60 ? "Last synced just now" : "Last synced " + at.formatted(.relative(presentation: .named))
    }
}

/// A spinner inside the main button, dark on Studio's white pill.
private struct ButtonSpinner: View {
    var body: some View {
        if Studio.on { ProgressView().tint(Color.canvasBase) } else { ProgressView() }
    }
}
