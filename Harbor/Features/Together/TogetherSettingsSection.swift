import SwiftUI

/// Watch Together settings: the relay, how you appear, and the room itself.
///
///     SettingsPageLink(title: "Watch Together", detail: "Relay, nickname, chat", symbol: "person.2.fill") {
///         TogetherSettingsSection()
///     }
struct TogetherSettingsSection: View {
    @State private var store = TogetherStore.shared
    @State private var relayDraft = ""
    @State private var health: TogetherClient.Health?
    @State private var testing = false
    @State private var confirmForget = false
    @FocusState private var relayFocused: Bool

    private var draftChanged: Bool {
        relayDraft.trimmingCharacters(in: .whitespacesAndNewlines) != store.relayURL
    }

    var body: some View {
        @Bindable var store = store

        Section {
            TextField("wss://your-relay.workers.dev", text: $relayDraft, axis: .vertical)
                .font(.system(size: 15, design: Studio.on ? .default : .monospaced))
                .lineLimit(1...3)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .focused($relayFocused)
                .accessibilityLabel("Relay address")

            Button {
                save()
            } label: {
                LabeledContent {
                    if testing { ProgressView().controlSize(.small) }
                } label: {
                    Label(draftChanged ? "Save and test" : "Test connection", systemImage: "antenna.radiowaves.left.and.right")
                }
            }
            .disabled(testing || relayDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if let health {
                Label(health.message, systemImage: health.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(health.ok ? (Studio.on ? Color.inkMuted : Color.success) : Color.danger)
            }

            if !TogetherRelayURL.isPublic(store.relayURL) || !store.hasRelay {
                Button {
                    relayDraft = TogetherWire.publicRelay
                    save()
                } label: {
                    Label("Use the public relay", systemImage: "globe")
                }
                .disabled(testing)
            }

            if store.hasRelay {
                Button(role: .destructive) {
                    confirmForget = true
                } label: {
                    Label("Forget this relay", systemImage: "trash")
                }
                .confirmationDialog("Forget this relay?", isPresented: $confirmForget, titleVisibility: .visible) {
                    Button("Forget relay", role: .destructive) {
                        if store.isInRoom { store.leave() }
                        store.relayURL = ""
                        relayDraft = ""
                        health = nil
                    }
                } message: {
                    Text("The relay itself keeps running in your Cloudflare account. You can paste its address again later.")
                }
            }
        } header: {
            SettingsHeader("Relay")
        } footer: {
            Text("Rooms run on a small relay in your own Cloudflare account. Deploy it once from Pier on your computer (Settings, Relay), then paste its address or an invite link here.")
        }
        .harborRows()
        .onAppear { relayDraft = store.relayURL }

        Section {
            TogetherProfileEditor()
        } header: {
            SettingsHeader("How you appear")
        }
        .harborRows()

        Section {
            SettingToggle(title: "Show chat over the video",
                          detail: "New messages appear briefly while you watch.", isOn: $store.chatInPlayer)
            NavigationLink {
                TogetherView()
            } label: {
                LabeledContent {
                    Text(store.room ?? "")
                        .font(.system(.body, design: Studio.on ? .default : .monospaced))
                } label: {
                    Label(store.isInRoom ? "Open room" : "Start or join a room", systemImage: Studio.on ? "person.2" : "person.2.fill")
                }
            }
            if store.isInRoom {
                Button(role: .destructive) {
                    store.leave()
                } label: {
                    Label("Leave room", systemImage: "rectangle.portrait.and.arrow.right")
                }
            }
        } header: {
            SettingsHeader("Room")
        }
        .harborRows()
    }

    private func save() {
        relayFocused = false
        switch store.interpret(relayDraft) {
        case .invite(let link):
            relayDraft = link.relayURL
            test(link.relayURL)
        case .relay(let url):
            relayDraft = url
            test(url)
        default:
            health = .init(ok: false, version: nil, message: "Paste a relay address (wss://…) or an invite link.")
            Haptics.warn()
        }
    }

    private func test(_ url: String) {
        testing = true
        health = nil
        Task {
            let result = await TogetherClient.health(relay: url)
            testing = false
            health = result
            if result.ok {
                store.relayURL = url
                Haptics.success()
            } else {
                Haptics.warn()
            }
        }
    }
}
