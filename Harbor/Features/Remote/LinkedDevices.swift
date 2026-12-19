import SwiftUI

/// Settings, TV remote: every paired screen, what it shares with this phone and when that last happened.
struct LinkedDevicesSection: View {
    private var store: TVRemoteStore { .shared }

    var body: some View {
        if !store.targets.isEmpty {
            Section {
                ForEach(store.targets) { device in
                    NavigationLink { LinkedDeviceView(id: device.id) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: Studio.on ? device.symbol : device.symbol + ".fill").foregroundStyle(Studio.on ? Color.ink : Color.accent).frame(width: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.name).foregroundStyle(Color.ink)
                                Text(LinkedDeviceView.status(device)).font(.footnote).foregroundStyle(Color.inkMuted)
                            }
                        }
                    }
                }
            } header: {
                SettingsHeader("Linked devices")
            } footer: {
                Text("Your teams, channels, lists, reading choices and where you left off stay the same on all of them while Pier is open on both.")
            }
            .harborRows()
        }
    }
}

struct LinkedDeviceView: View {
    let id: String
    @State private var forgetting: TVRemoteTarget?
    @Environment(\.dismiss) private var dismiss
    private var store: TVRemoteStore { .shared }
    private var center: LinkCenter { .shared }

    static func status(_ device: TVRemoteTarget) -> String {
        guard LinkCenter.shared.isMine(device) else { return "Paired from another profile" }
        guard device.keepsInSync else { return "Not kept in sync" }
        let standing = LinkCenter.shared.standings[device.id]
        if let note = standing?.note { return note }
        return standing?.syncedAt.map { "Last synced \($0.formatted(.relative(presentation: .named)))" } ?? "Not synced yet"
    }

    var body: some View {
        Form {
            if let device = store.targets.first(where: { $0.id == id }) {
                let standing = center.standings[id], isMine = center.isMine(device)
                Section {
                    LabeledContent("Last synced") {
                        if center.isSyncing { ProgressView() } else {
                            Text(standing?.syncedAt?.formatted(date: .abbreviated, time: .shortened) ?? "Not yet")
                        }
                    }
                    if isMine {
                        Toggle("Keep in sync", isOn: Binding(get: { device.keepsInSync }, set: { center.setSync(id, $0) })).tint(Color.accent)
                        if device.keepsInSync { Button("Sync Now") { Haptics.tap(); center.sync() }.disabled(center.isSyncing) }
                    }
                    if let note = standing?.note, device.keepsInSync { Text(note).font(.footnote).foregroundStyle(Color.inkMuted) }
                } footer: {
                    Text(isMine ? "It happens by itself while Pier is open here and on \(device.name)."
                         : "It was paired from another profile on this \(CastHere.name) and only shares things with that one. You can still use it as a remote.")
                }
                .harborRows()
                if isMine, device.keepsInSync {
                    Section {
                        if device.key == nil {
                            Button("Pair Again to Share") { store.isAdding = true; isPairing = true }
                        } else {
                            Toggle("Channel lists and keys", isOn: Binding(get: { device.share == true }, set: { center.setShare(id, $0) })).tint(Color.accent)
                        }
                    } footer: {
                        Text(shareNote(device, standing))
                    }
                    .harborRows()
                }
                Section { Button("Forget \(device.name)", role: .destructive) { forgetting = device } }
                    .harborRows()
            }
        }
        .formStyle(.grouped)
        .harborList()
        .navigationTitle(store.targets.first { $0.id == id }?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $isPairing) { TVRemoteView() }
        .forgetQuestion($forgetting) { dismiss() }
    }

    @State private var isPairing = false

    private func shareNote(_ device: TVRemoteTarget, _ standing: LinkCenter.Standing?) -> String {
        if device.key == nil { return "It was paired before channel lists and keys could be shared. Pair it once more to turn that on." }
        let what = "Your channel lists, TMDB and debrid keys, the sign-ins for your own servers and the Watch Together address. They travel sealed, straight to \(device.name)."
        guard device.share == true, standing?.keepsOwn == true else { return what }
        return what + " It gives none back: turn that on for this \(CastHere.name) in Pier's settings there."
    }
}

extension View {
    /// Asked once, right after pairing.
    func linkShareQuestion() -> some View {
        let center = LinkCenter.shared
        return alert("Share your channel lists and keys with \(center.asking?.name ?? "it")?",
                     isPresented: Binding(get: { center.asking != nil }, set: { if !$0 { center.answerShare(false) } }), presenting: center.asking) { _ in
            Button("Share") { center.answerShare(true) }
            Button("Not Now", role: .cancel) { center.answerShare(false) }
        } message: { _ in
            Text("Then you don't have to set them up there. The sign-ins for your own servers go along. They go straight to it, sealed. Only do this with a device of your own.")
        }
    }

    func forgetQuestion(_ screen: Binding<TVRemoteTarget?>, then: @escaping () -> Void = {}) -> some View {
        confirmationDialog("Forget \(screen.wrappedValue?.name ?? "it")?", isPresented: Binding(get: { screen.wrappedValue != nil }, set: { if !$0 { screen.wrappedValue = nil } }),
                           titleVisibility: .visible, presenting: screen.wrappedValue) { device in
            Button("Forget", role: .destructive) {
                then()
                TVRemoteStore.shared.forget(device.id)
            }
        } message: { _ in Text("This iPhone can't control it or keep things in sync with it until you pair it again.") }
    }
}
