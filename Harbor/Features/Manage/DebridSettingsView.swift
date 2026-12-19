import SwiftUI

// Debrid accounts: the iOS counterpart of desktop Harbor's Settings → Streaming sources → Debrid.

/// The row in Settings that opens the debrid screen.
struct SettingsDebridSection: View {
    private var store: DebridStore { DebridStore.shared }

    var body: some View {
        Section {
            NavigationLink {
                DebridSettingsView()
            } label: {
                HStack(spacing: 12) {
                    SettingsIcon(symbol: "bolt.fill", tint: store.hasLinked ? Color.accent : Color.ink)
                    SettingsRowText(title: "Debrid services", detail: summary)
                }
                .padding(.vertical, 2)
            }
        } header: {
            SettingsHeader("Debrid")
        } footer: {
            Text("Link Real-Debrid, TorBox, AllDebrid, Premiumize or Debrid-Link so torrent streams play instantly from their cache.")
        }
        .harborRows()
    }

    private var summary: String {
        store.hasLinked ? store.linked.map(\.name).joined(separator: ", ") : "None linked"
    }
}

/// The same row in Studio, where the Settings page groups it with the other services.
struct SettingsDebridLink: View {
    private var store: DebridStore { DebridStore.shared }

    var body: some View {
        NavigationLink { DebridSettingsView() } label: {
            SettingsLinkLabel(title: "Debrid services",
                              detail: store.hasLinked ? store.linked.map(\.name).joined(separator: ", ")
                                  : "Real-Debrid, TorBox, AllDebrid, Premiumize or Debrid-Link, so torrent streams play instantly",
                              symbol: "bolt", value: store.hasLinked ? "\(store.linked.count)" : "None")
        }
    }
}

struct DebridSettingsView: View {
    private var store: DebridStore { DebridStore.shared }

    var body: some View {
        List {
            ForEach(DebridService.allCases) { service in
                DebridServiceSection(service: service)
            }
            Section {
                StatusLine(kind: .info, text: "Keys are stored in this device's Keychain and are only ever sent to the service they belong to. Torrents play when your service already has them cached. If one isn't, some services keep it in your account and start downloading it, and Pier can play it on this device instead.")
            }
            .listRowBackground(Color.clear)
        }
        .harborList()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Debrid services")
        .navigationBarTitleDisplayMode(.inline)
        .task { await store.refresh() }
    }
}

private struct DebridServiceSection: View {
    let service: DebridService
    @State private var key = ""
    @State private var working = false
    @State private var failure: String?
    @State private var confirmUnlink = false
    @Environment(\.openURL) private var openURL

    private var store: DebridStore { DebridStore.shared }

    var body: some View {
        Section {
            if store.isLinked(service) {
                linkedRows
            } else {
                unlinkedRows
            }
        } header: {
            SettingsPlainHeader(service.name)
        }
        .harborRows()
    }

    // MARK: Linked

    @ViewBuilder private var linkedRows: some View {
        let account = store.accounts[service]
        HStack(spacing: 12) {
            Image(systemName: Studio.on ? "checkmark" : "checkmark.seal.fill")
                .font(Studio.on ? .system(size: 16, weight: .medium) : .title2)
                .foregroundStyle(account?.premium == false ? Color.inkSubtle : Studio.on ? Color.ink : Color.success)
                .frame(width: Studio.on ? 26 : nil)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(account?.displayName ?? "Linked").font(Studio.on ? .studio(16, .medium) : nil).foregroundStyle(Color.ink).lineLimit(1)
                Text(planLine(account)).font(.footnote).foregroundStyle(Color.inkMuted)
            }
            Spacer(minLength: 0)
            if store.status[service] == .checking { ProgressView() }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)

        if case .failed(let message) = store.status[service] {
            StatusLine(kind: .failure, text: message)
        } else if account?.premium == false {
            StatusLine(kind: .failure, text: "This account isn't premium, so \(service.name) won't serve streams until it is renewed.")
        }

        Button("Unlink \(service.name)", role: .destructive) { confirmUnlink = true }
            .confirmationDialog("Unlink \(service.name)?", isPresented: $confirmUnlink, titleVisibility: .visible) {
                Button("Unlink", role: .destructive) {
                    Haptics.tap()
                    withAnimation(.harbor()) { store.unlink(service) }
                }
            } message: {
                Text("The key is removed from this device. Your \(service.name) account isn't changed.")
            }
    }

    private func planLine(_ account: DebridAccount?) -> String {
        guard let account else { return "Checking account…" }
        guard account.premium else { return "No active premium" }
        if let until = account.premiumUntil {
            return "Premium until \(until.formatted(date: .abbreviated, time: .omitted))"
        }
        return "Premium"
    }

    // MARK: Not linked

    @ViewBuilder private var unlinkedRows: some View {
        HStack(spacing: 10) {
            SecureField(service.keyName, text: $key)
                .font(.callout.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textContentType(.password)
                .submitLabel(.done)
                .onSubmit(link)
                .onChange(of: key) { _, _ in failure = nil }
                .frame(minHeight: 44)
                .accessibilityLabel("\(service.name) \(service.keyName)")
            if working {
                ProgressView().frame(minWidth: 44, minHeight: 44)
            } else {
                Button("Link", action: link)
                    .buttonStyle(.borderless)
                    .fontWeight(.semibold)
                    .frame(minHeight: 44)
                    .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        if let failure { StatusLine(kind: .failure, text: failure) }
        Button {
            openURL(service.keyPage)
        } label: {
            Label("Get your \(service.keyName)", systemImage: "arrow.up.right.square")
        }
        .font(.callout)
    }

    private func link() {
        let entered = key
        guard !working, !entered.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        working = true
        failure = nil
        Task {
            defer { working = false }
            do {
                try await store.link(service, key: entered)
                key = ""
                Haptics.success()
            } catch is CancellationError {
            } catch {
                Haptics.warn()
                withAnimation(.harbor()) { failure = error.localizedDescription }
            }
        }
    }
}
