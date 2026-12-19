import SwiftUI

/// Watch Together: set up a relay, start or join a room, see who is there and chat.
/// Push it, or let `togetherHost()` present it as a sheet (`TogetherStore.shared.isPresented = true`).
struct TogetherView: View {
    @State private var store = TogetherStore.shared
    @State private var code = ""
    @State private var relayDraft = ""
    @State private var editingRelay = false
    @State private var health: TogetherClient.Health?
    @State private var testing = false
    @State private var copied = false
    @State private var confirmLeave = false
    @FocusState private var focus: Field?
    /// Studio only: the open pane of a room, and whether the keyboard is up for the chat.
    @State private var pane = Pane.chat
    @State private var typing = false
    @Environment(\.verticalSizeClass) private var height

    private enum Field { case code, relay, name, chat }
    private enum Pane: Hashable { case chat, people }

    var body: some View {
        page
            .confirmationDialog(store.isHost && store.participants.count > 1
                                    ? "You are the host. Leaving hands the room to someone else."
                                    : "Leave this room?",
                                isPresented: $confirmLeave, titleVisibility: .visible) {
                Button("Leave room", role: .destructive) { store.leave() }
            }
            .onAppear { relayDraft = store.relayURL }
            .animation(.harbor(0.3), value: store.isInRoom)
            .animation(.harbor(0.3), value: store.connection)
    }

    @ViewBuilder private var page: some View {
        if !Studio.on { classic } else if store.isInRoom { studioRoom } else { studioStart }
    }

    // MARK: Studio, not in a room

    private var studioStart: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 10) {
                    StudioPageHeader(title: "Watch Together")
                    Text("Everyone presses play on their own device and Pier keeps the picture in step. Play, pause and seek are shared, and there is a chat on the side.")
                        .font(.subheadline).foregroundStyle(Color.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, Spacing.page)
                }
                if let link = store.pendingLink { studioPending(link).padding(.horizontal, Spacing.page) }
                if store.hasRelay && !editingRelay {
                    studioOpen
                    studioSection("How you appear") { TogetherProfileEditor().padding(14).studioGroup() }
                    studioSection("Relay") { studioRelaySummary }
                } else {
                    studioSection("Your relay") { studioRelay }
                }
            }
            .padding(.top, 8).padding(.bottom, 28)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .harborBackground()
        .studioBarTitle("Watch Together")
    }

    private func studioSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Studio.headerGap) {
            StudioSectionTitle(title)
            content().padding(.horizontal, Spacing.page)
        }
    }

    private func studioPending(_ link: TogetherInviteLink) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("You were invited").font(.footnote).foregroundStyle(Color.inkMuted)
            Text("Join room \(link.room)?").font(.headline).foregroundStyle(Color.ink)
            Text("It runs on the relay at \(TogetherRelayURL.host(link.relayURL)). Joining saves that relay as yours. Only join rooms from people you know.")
                .font(.footnote).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Join") { store.join(link: link) }.buttonStyle(.studio(.primary))
                Button("Not now") { store.pendingLink = nil }.buttonStyle(.studio())
            }
            .padding(.top, 4)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioGroup()
    }

    private var studioOpen: some View {
        let tooShort = TogetherWire.normalizeRoomCode(code).count < TogetherWire.roomLength
        return VStack(alignment: .leading, spacing: 28) {
            VStack(spacing: 8) {
                Button("Start a room") { store.createRoom() }
                    .buttonStyle(.studio(store.pendingLink == nil ? .primary : .secondary, size: .large, fill: true))
                if let rejoin = store.rejoinCode {
                    Button("Rejoin \(rejoin)") { store.join(code: rejoin) }.buttonStyle(.studio(.secondary, size: .large, fill: true))
                }
            }
            .padding(.horizontal, Spacing.page)
            studioSection("Have a code?") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        TextField("ABC123", text: $code)
                            .font(.title3.weight(.semibold).monospacedDigit())
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .keyboardType(.asciiCapable)
                            .submitLabel(.join)
                            .focused($focus, equals: .code)
                            .frame(minHeight: 44)
                            .onChange(of: code) { _, value in codeChanged(value) }
                            .onSubmit(joinCode)
                            .accessibilityLabel("Room code")
                        Button("Join", action: joinCode).buttonStyle(.studio(.secondary, size: .small)).disabled(tooShort)
                    }
                    .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 4)
                    .studioGroup()
                    Text("You can also paste an invite link here.").font(.footnote).foregroundStyle(Color.inkSubtle)
                }
            }
        }
    }

    private var studioRelaySummary: some View {
        HStack(spacing: 12) {
            Text(TogetherRelayURL.host(store.relayURL)).font(.subheadline).foregroundStyle(Color.ink)
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Button("Change") {
                relayDraft = store.relayURL
                health = nil
                editingRelay = true
            }
            .buttonStyle(.studio(.secondary, size: .small))
            .accessibilityLabel("Change relay")
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 4)
        .studioGroup()
    }

    private var studioRelay: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rooms run on a small relay in your own Cloudflare account. Set it up once in Pier on your computer (Settings, Relay), then paste its address here. An invite link from a friend works too.")
                .font(.footnote).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            TextField("wss://your-relay.workers.dev", text: $relayDraft, axis: .vertical)
                .font(.subheadline)
                .lineLimit(1...3)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .focused($focus, equals: .relay)
                .padding(.horizontal, 14).padding(.vertical, 13)
                .studioGroup()
                .accessibilityLabel("Relay address")
            if let health {
                Label(health.message, systemImage: health.ok ? "checkmark" : "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(health.ok ? Color.inkMuted : Color.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Button { saveRelay() } label: {
                    if testing { ProgressView().tint(Color.canvasBase) } else { Text("Save") }
                }
                .buttonStyle(.studio(store.pendingLink == nil ? .primary : .secondary))
                .disabled(relayDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || testing)
                if UIPasteboard.general.hasStrings || UIPasteboard.general.hasURLs {
                    PasteButton(payloadType: String.self) { strings in
                        if let first = strings.first { relayDraft = first }
                    }
                    .labelStyle(.titleAndIcon)
                    .buttonBorderShape(.capsule)
                    .tint(Color.elevated)
                }
                if store.hasRelay { Button("Cancel") { editingRelay = false }.buttonStyle(.studio()) }
            }
            Button("Use the public relay instead") {
                relayDraft = TogetherWire.publicRelay
                saveRelay()
            }
            .font(.subheadline.weight(.medium)).foregroundStyle(Color.ink)
            .frame(minHeight: 44)
            .buttonStyle(StudioDimStyle())
        }
    }

    // MARK: Studio, in a room

    /// The room fills the screen: who runs it and the buttons on top, what is playing, then the chat or the people.
    private var studioRoom: some View {
        // On its side a phone is too low for both, so the chat goes beside the rest.
        let isLow = height == .compact
        let layout = isLow ? AnyLayout(HStackLayout(alignment: .top, spacing: 0)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
        return layout {
            if !isLow {
                studioRoomTop
            } else if !typing {
                ScrollView { studioRoomTop.padding(.bottom, 12) }.scrollBounceBehavior(.basedOnSize).frame(maxWidth: 340)
            }
            VStack(alignment: .leading, spacing: 0) {
                StudioTabs(options: panes, selection: $pane).padding(.top, isLow ? 0 : 10)
                switch pane {
                case .chat: studioChat
                case .people: studioPeople
                }
            }
        }
        .frame(maxWidth: isLow ? .infinity : 620)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .harborBackground()
        .navigationTitle("Watch Together")
        .navigationBarTitleDisplayMode(.inline)
        .animation(.studioBase, value: typing)
        .onChange(of: pane) { typing = false }
        .onDisappear { typing = false }
    }

    private var studioRoomTop: some View {
        VStack(alignment: .leading, spacing: 0) {
            studioRoomHeader.padding(.top, 4)
            if !typing {
                VStack(alignment: .leading, spacing: 12) {
                    studioRoomButtons
                    if let link = store.pendingLink { studioPending(link) }
                    studioRoomNotes
                    studioWatching
                }
                .padding(.horizontal, Spacing.page).padding(.top, 10)
                .transition(.opacity)
            }
        }
    }

    private var panes: [(Pane, String)] {
        let unread = store.unreadCount, people = store.participants.count
        return [(.chat, unread > 0 ? "Chat \(unread)" : "Chat"), (.people, people > 0 ? "People \(people)" : "People")]
    }

    private var studioRoomHeader: some View {
        let state = switch store.connection {
        case .joined: "Connected"
        case .connecting: "Connecting…"
        case .error, .disconnected: "Offline"
        }
        let host = store.isHost ? "Hosted by you" : store.hostName.map { "Hosted by \($0)" }
        let caption = [host, state].compactMap { $0 }.joined(separator: "  ·  ")
        return StudioPageHeader(title: "Room \(store.room ?? "")", caption: caption)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Room code \((store.room ?? "").map(String.init).joined(separator: " ")). \(caption)")
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var studioRoomButtons: some View {
        if store.connection == .error {
            VStack(alignment: .leading, spacing: 8) {
                Text(store.snapshot.lastError ?? "Could not connect to the relay.")
                    .font(.footnote).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Try again") { store.retry() }.buttonStyle(.studio(store.pendingLink == nil ? .primary : .secondary))
                    studioLeave
                }
            }
        } else {
            HStack(spacing: 8) {
                if let link = store.inviteLink, let url = URL(string: link.webURL) {
                    ShareLink(item: url, message: Text("Join my Pier room \(link.room)")) { Text("Invite") }
                        .buttonStyle(.studio(joinable == nil && store.pendingLink == nil ? .primary : .secondary))
                }
                Button(action: copyCode) { Text(copied ? "Copied" : "Copy code").contentTransition(.opacity) }
                    .buttonStyle(.studio())
                studioLeave
            }
        }
    }

    private var studioLeave: some View {
        Button("Leave") { confirmLeave = true }.buttonStyle(.studio(.danger)).accessibilityLabel("Leave room")
    }

    @ViewBuilder private var studioRoomNotes: some View {
        if let notice = store.syncNotice {
            Text(notice.text).font(.footnote).foregroundStyle(Color.inkMuted).accessibilityAddTraits(.updatesFrequently)
        }
        if store.relayOutdated {
            Text("This relay is out of date. Redeploy it from Pier on your computer to keep playback in step.")
                .font(.footnote).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// What the room is playing, when this phone is not playing it yet and somebody else started it.
    private var joinable: TogetherSyncState? {
        guard let state = store.snapshot.syncState, let mediaId = state.mediaId, state.updatedBy != store.clientId else { return nil }
        let playingHere = PlayerPresenter.shared.current?.media.map {
            $0.metaId == mediaId && $0.season == state.episode?.season && $0.episode == state.episode?.episode
        } ?? false
        return playingHere ? nil : state
    }

    @ViewBuilder private var studioWatching: some View {
        if let state = store.snapshot.syncState, let mediaId = state.mediaId {
            HStack(spacing: 12) {
                RemoteImage(url: state.posterUrl.flatMap(URL.init(string:)), maxPoints: 120) { Color.elevated }
                    .frame(width: 44, height: 66)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(state.playing ? "Now watching" : "Paused on").font(.caption).foregroundStyle(Color.inkMuted)
                    Text(state.mediaTitle ?? "A title").font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink).lineLimit(2)
                    if let episode = state.episode {
                        Text("Season \(episode.season), episode \(episode.episode)" + (episode.name.map { "  \($0)" } ?? ""))
                            .font(.footnote).foregroundStyle(Color.inkMuted).lineLimit(1)
                    }
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                if joinable != nil {
                    Button("Join in") { joinIn(state, mediaId: mediaId) }
                        .buttonStyle(.studio(store.pendingLink == nil && store.connection != .error ? .primary : .secondary))
                }
            }
            .padding(10).padding(.trailing, 4)
            .studioGroup()
        }
    }

    private var studioChat: some View {
        VStack(spacing: 0) {
            TogetherChatList(maxHeight: .infinity)
                .frame(maxHeight: .infinity)
                .padding(.horizontal, Spacing.page)
                .scrollDismissesKeyboard(.interactively)
                .contentShape(Rectangle())
                // A short chat can't be dragged, so a tap on it puts the keyboard away too.
                .simultaneousGesture(TapGesture().onEnded {
                    if typing { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
                })
            TogetherChatInput(onFocus: { typing = $0 })
                .padding(.leading, Spacing.page).padding(.trailing, 12).padding(.vertical, 8)
        }
    }

    private var studioPeople: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if store.participants.isEmpty {
                    Text(store.connection == .connecting ? "Joining…" : "Nobody here yet.")
                        .font(.subheadline).foregroundStyle(Color.inkSubtle).padding(.vertical, 16)
                }
                ForEach(store.participants) { person in studioPerson(person) }
                if store.participants.count == 1, store.isJoined {
                    Text("Share the code or the invite link so others can join.")
                        .font(.footnote).foregroundStyle(Color.inkSubtle).padding(.top, 8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Spacing.page).padding(.vertical, 8)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func studioPerson(_ person: TogetherParticipant) -> some View {
        HStack(spacing: 12) {
            TogetherAvatar(name: person.name, color: store.color(of: person), size: 36).opacity(person.away ? 0.45 : 1)
            HStack(spacing: 6) {
                Text(person.name).font(.subheadline.weight(.medium)).foregroundStyle(Color.ink).lineLimit(1)
                if person.id == store.clientId { Text("You").font(.footnote).foregroundStyle(Color.inkSubtle) }
                if person.id == store.snapshot.hostClientId {
                    Image(systemName: "crown.fill").font(.system(size: 11)).foregroundStyle(Color.inkMuted).accessibilityLabel("Host")
                }
            }
            Spacer(minLength: 8)
            if let status = status(of: person) { Text(status).font(.footnote).foregroundStyle(Color.inkMuted) }
        }
        .frame(minHeight: 54)
        .accessibilityElement(children: .combine)
    }

    private func copyCode() {
        UIPasteboard.general.string = store.room
        copied = true
        Haptics.success()
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            copied = false
        }
    }

    private func joinIn(_ state: TogetherSyncState, mediaId: String) {
        var invite = TogetherPlayInvite(mediaId: mediaId, mediaType: state.episode == nil ? "movie" : "series",
                                        mediaTitle: state.mediaTitle ?? "", posterUrl: state.posterUrl,
                                        episode: state.episode)
        invite.guestPick = state.guestPick
        store.accept(TogetherIncomingInvite(from: state.updatedBy, name: store.hostName ?? "Host", invite: invite))
    }

    // MARK: Classic

    private var classic: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let link = store.pendingLink { pendingCard(link) }
                if store.isInRoom {
                    roomCard
                    if let notice = store.syncNotice { noticeRow(notice.text, symbol: "clock") }
                    watchingCard
                    membersCard
                    chatCard
                } else {
                    intro
                    if store.hasRelay && !editingRelay {
                        startCard
                        profileCard
                        relaySummary
                    } else {
                        relayCard
                    }
                }
            }
            .padding(.horizontal, Spacing.page)
            .padding(.vertical, 16)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .harborBackground()
        .navigationTitle("Watch Together")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if store.isInRoom {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Leave", role: .destructive) { confirmLeave = true }
                }
            }
        }
    }

    // MARK: Not in a room

    private var intro: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Watch with friends")
                .font(.display(26, weight: .medium))
                .foregroundStyle(Color.ink)
            Text("Everyone presses play on their own device and Pier keeps the picture in step. Play, pause and seek are shared, and there is a chat on the side.")
                .font(.system(size: 15))
                .foregroundStyle(Color.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func pendingCard(_ link: TogetherInviteLink) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("You were invited", systemImage: "envelope.open.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.accent)
            Text("Join room \(link.room)?")
                .font(.display(22, weight: .medium))
                .foregroundStyle(Color.ink)
            Text("It runs on the relay at \(TogetherRelayURL.host(link.relayURL)). Joining saves that relay as yours. Only join rooms from people you know.")
                .font(.footnote)
                .foregroundStyle(Color.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Join") { store.join(link: link) }
                    .buttonStyle(PrimaryPillStyle(tint: .accent, foreground: .onAccent))
                Button("Not now") { store.pendingLink = nil }
                    .buttonStyle(GlassPillStyle())
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .harborCard(fill: .elevated)
    }

    private var startCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button {
                store.createRoom()
            } label: {
                Label("Start a room", systemImage: "plus")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryPillStyle(tint: .accent, foreground: .onAccent))

            if let rejoin = store.rejoinCode {
                Button {
                    store.join(code: rejoin)
                } label: {
                    Label("Rejoin \(rejoin)", systemImage: "arrow.uturn.backward")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(GlassPillStyle())
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Have a code?")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.inkMuted)
                HStack(spacing: 10) {
                    TextField("ABC123", text: $code)
                        .font(.system(size: 22, weight: .semibold, design: .monospaced))
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .keyboardType(.asciiCapable)
                        .submitLabel(.join)
                        .focused($focus, equals: .code)
                        .padding(.horizontal, 14)
                        .frame(height: 50)
                        .background(Color.elevated, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                        .onChange(of: code) { _, value in codeChanged(value) }
                        .onSubmit(joinCode)
                        .accessibilityLabel("Room code")
                    Button("Join", action: joinCode)
                        .buttonStyle(PrimaryPillStyle())
                        .disabled(TogetherWire.normalizeRoomCode(code).count < TogetherWire.roomLength)
                        .opacity(TogetherWire.normalizeRoomCode(code).count < TogetherWire.roomLength ? 0.4 : 1)
                }
                Text("You can also paste an invite link here.")
                    .font(.footnote)
                    .foregroundStyle(Color.inkSubtle)
            }
        }
        .padding(16)
        .harborCard()
    }

    private func codeChanged(_ value: String) {
        // A pasted invite link carries its own relay; ask before switching to it.
        if value.count > 8, case .invite(let link) = store.interpret(value) {
            code = ""
            store.pendingLink = link
            focus = nil
            return
        }
        let clean = TogetherWire.normalizeRoomCode(value)
        if clean != value { code = clean }
    }

    private func joinCode() {
        if store.join(code: code) {
            code = ""
            focus = nil
        } else {
            Haptics.warn()
        }
    }

    private var profileCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("How you appear")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.inkMuted)
            TogetherProfileEditor()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .harborCard()
    }

    private var relaySummary: some View {
        HStack(spacing: 12) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .foregroundStyle(Color.inkMuted)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Relay").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.inkMuted)
                Text(TogetherRelayURL.host(store.relayURL))
                    .font(.system(size: 14, design: .monospaced))
                    .foregroundStyle(Color.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button("Change") {
                relayDraft = store.relayURL
                health = nil
                editingRelay = true
            }
            .font(.system(size: 15, weight: .semibold))
            .frame(minHeight: 44)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .harborCard()
    }

    private var relayCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Your relay")
                .font(.display(20, weight: .medium))
                .foregroundStyle(Color.ink)
            Text("Rooms run on a small relay in your own Cloudflare account. Set it up once in Pier on your computer (Settings, Relay), then paste its address here. An invite link from a friend works too.")
                .font(.footnote)
                .foregroundStyle(Color.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
            TextField("wss://your-relay.workers.dev", text: $relayDraft, axis: .vertical)
                .font(.system(size: 15, design: .monospaced))
                .lineLimit(1...3)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .focused($focus, equals: .relay)
                .padding(12)
                .background(Color.elevated, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                .accessibilityLabel("Relay address")
            if let health {
                Label(health.message, systemImage: health.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(health.ok ? Color.success : Color.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Button {
                    saveRelay()
                } label: {
                    if testing { ProgressView().tint(Color.canvasBase) } else { Text("Save") }
                }
                .buttonStyle(PrimaryPillStyle())
                .disabled(relayDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || testing)
                if UIPasteboard.general.hasStrings || UIPasteboard.general.hasURLs {
                    PasteButton(payloadType: String.self) { strings in
                        if let first = strings.first { relayDraft = first }
                    }
                    .labelStyle(.titleAndIcon)
                    .buttonBorderShape(.capsule)
                }
                if store.hasRelay {
                    Button("Cancel") { editingRelay = false }
                        .buttonStyle(GlassPillStyle())
                }
            }
            Button("Use the public relay instead") {
                relayDraft = TogetherWire.publicRelay
                saveRelay()
            }
            .font(.system(size: 14, weight: .semibold))
            .frame(minHeight: 44)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .harborCard()
    }

    private func saveRelay() {
        focus = nil
        switch store.interpret(relayDraft) {
        case .invite(let link):
            relayDraft = link.relayURL
            store.pendingLink = link
            editingRelay = false
        case .relay(let url):
            testing = true
            Task {
                let result = await TogetherClient.health(relay: url)
                testing = false
                health = result
                guard result.ok else { Haptics.warn(); return }
                store.relayURL = url
                relayDraft = url
                editingRelay = false
                Haptics.success()
            }
        default:
            health = .init(ok: false, version: nil, message: "Paste a relay address (wss://…) or an invite link.")
            Haptics.warn()
        }
    }

    // MARK: In a room

    private var roomCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Room code")
                        .font(.system(size: 12, weight: .semibold))
                        .tracking(0.6)
                        .textCase(.uppercase)
                        .foregroundStyle(Color.inkMuted)
                    Text(store.room ?? "")
                        .font(.system(size: 34, weight: .semibold, design: .monospaced))
                        .tracking(4)
                        .foregroundStyle(Color.ink)
                        .textSelection(.enabled)
                        .accessibilityLabel("Room code \((store.room ?? "").map(String.init).joined(separator: " "))")
                }
                Spacer()
                statusBadge
            }
            if store.connection == .error {
                VStack(alignment: .leading, spacing: 10) {
                    Text(store.snapshot.lastError ?? "Could not connect to the relay.")
                        .font(.footnote)
                        .foregroundStyle(Color.danger)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Try again") { store.retry() }
                        .buttonStyle(PrimaryPillStyle())
                }
            } else {
                HStack(spacing: 10) {
                    Button(action: copyCode) {
                        Label(copied ? "Copied" : "Copy code", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(GlassPillStyle())
                    if let link = store.inviteLink, let url = URL(string: link.webURL) {
                        ShareLink(item: url, message: Text("Join my Pier room \(link.room)")) {
                            Label("Invite", systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(PrimaryPillStyle(tint: .accent, foreground: .onAccent))
                    }
                }
            }
            if store.relayOutdated {
                Label("This relay is out of date. Redeploy it from Pier on your computer to keep playback in step.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(Color.harborGold)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .harborCard()
    }

    private var statusBadge: some View {
        HStack(spacing: 6) {
            switch store.connection {
            case .joined:
                Circle().fill(Color.success).frame(width: 8, height: 8)
                Text("Connected")
            case .connecting:
                ProgressView().controlSize(.mini)
                Text("Connecting")
            case .error, .disconnected:
                Circle().fill(Color.danger).frame(width: 8, height: 8)
                Text("Offline")
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(Color.inkMuted)
        .accessibilityElement(children: .combine)
    }

    private func noticeRow(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Color.inkMuted)
            .padding(.horizontal, 4)
    }

    @ViewBuilder
    private var watchingCard: some View {
        if let state = store.snapshot.syncState, let mediaId = state.mediaId {
            let playingHere = PlayerPresenter.shared.current?.media.map {
                $0.metaId == mediaId && $0.season == state.episode?.season && $0.episode == state.episode?.episode
            } ?? false
            HStack(spacing: 12) {
                RemoteImage(url: state.posterUrl.flatMap(URL.init(string:)), maxPoints: 120) {
                    Color.elevated
                }
                .frame(width: 46, height: 68)
                .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(state.playing ? "Now watching" : "Paused on")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.accent)
                    Text(state.mediaTitle ?? "A title")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.ink)
                        .lineLimit(2)
                    if let episode = state.episode {
                        Text("S\(episode.season) · E\(episode.episode)" + (episode.name.map { " — \($0)" } ?? ""))
                            .font(.footnote)
                            .foregroundStyle(Color.inkMuted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if !playingHere, state.updatedBy != store.clientId {
                    Button("Join in") { joinIn(state, mediaId: mediaId) }
                    .buttonStyle(PrimaryPillStyle(tint: .accent, foreground: .onAccent))
                }
            }
            .padding(12)
            .harborCard()
        }
    }

    private var membersCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(store.participants.count == 1 ? "1 person" : "\(store.participants.count) people")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.inkMuted)
                .padding(.bottom, 6)
            if store.participants.isEmpty {
                Text(store.connection == .connecting ? "Joining…" : "Nobody here yet.")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.inkSubtle)
            }
            ForEach(store.participants) { person in
                HStack(spacing: 12) {
                    TogetherAvatar(name: person.name, color: store.color(of: person), size: 36)
                        .opacity(person.away ? 0.45 : 1)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(person.name)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Color.ink)
                                .lineLimit(1)
                            if person.id == store.clientId { Badge(text: "YOU") }
                            if person.id == store.snapshot.hostClientId { Badge(text: "HOST", tint: .accent) }
                        }
                        if let status = status(of: person) {
                            Text(status).font(.footnote).foregroundStyle(Color.inkMuted)
                        }
                    }
                    Spacer()
                }
                .frame(minHeight: 48)
                .accessibilityElement(children: .combine)
            }
            if store.participants.count == 1, store.isJoined {
                Text("Share the code or the invite link so others can join.")
                    .font(.footnote)
                    .foregroundStyle(Color.inkSubtle)
                    .padding(.top, 4)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .harborCard()
    }

    private func status(of person: TogetherParticipant) -> String? {
        if person.away { return "Lost connection" }
        if store.snapshot.participantStatus[person.id] == "buffering" { return "Loading" }
        if let offset = store.snapshot.participantOffset[person.id], abs(offset) >= 1 {
            let seconds = max(1, Int(abs(offset).rounded()))
            return offset < 0 ? "\(seconds) s behind" : "\(seconds) s ahead"
        }
        return person.ready && store.snapshot.syncState?.mediaId != nil ? "Ready" : nil
    }

    private var chatCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Chat")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.inkMuted)
            TogetherChatList(maxHeight: 300)
            TogetherChatInput()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .harborCard()
    }
}

// MARK: - Shared pieces

/// Initial on a coloured disc, as in the desktop room list.
struct TogetherAvatar: View {
    var name: String
    var color: Color
    var size: CGFloat = 32

    var body: some View {
        Text(String(name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased())
            .font(.system(size: size * 0.44, weight: Studio.on ? .semibold : .bold, design: Studio.on ? .default : .rounded))
            .foregroundStyle(Color.onAccent)
            .frame(width: size, height: size)
            .background(color, in: Circle())
            .accessibilityHidden(true)
    }
}

/// Nickname field and colour swatches. Changes reach the room at once.
struct TogetherProfileEditor: View {
    @State private var store = TogetherStore.shared
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                TogetherAvatar(name: name.isEmpty ? "?" : name, color: TogetherStore.color(hex: store.colorHex, name: name), size: 40)
                TextField("Nickname", text: $name)
                    .font(.system(size: 17, weight: .medium))
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onChange(of: name) { _, value in
                        let clipped = String(value.prefix(32))
                        if clipped != value { name = clipped; return }
                        let trimmed = clipped.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { store.nickname = trimmed }
                    }
                    .frame(minHeight: 44)
            }
            HStack(spacing: 0) {
                ForEach(TogetherStore.colors, id: \.self) { hex in
                    Button {
                        store.colorHex = hex
                        Haptics.select()
                    } label: {
                        Circle()
                            .fill(TogetherStore.color(hex: hex, name: ""))
                            .frame(width: 28, height: 28)
                            .overlay(Circle().strokeBorder(Color.ink, lineWidth: store.colorHex == hex ? 2.5 : 0).padding(-4))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Colour \((TogetherStore.colors.firstIndex(of: hex) ?? 0) + 1)")
                    .accessibilityAddTraits(store.colorHex == hex ? .isSelected : [])
                }
            }
        }
        .onAppear { name = store.nickname }
    }
}

/// The conversation, newest at the bottom, scrolled to the end as lines arrive.
struct TogetherChatList: View {
    var maxHeight: CGFloat
    /// Light text over video instead of themed text on a card.
    var onVideo = false
    @State private var store = TogetherStore.shared

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Studio.on && !onVideo ? 4 : 8) {
                    if store.chat.isEmpty {
                        Text("No messages yet. Say hello.")
                            .font(.system(size: 14))
                            .foregroundStyle(onVideo ? Color.white.opacity(0.6) : Color.inkSubtle)
                            .padding(.vertical, Studio.on ? 16 : 6)
                    }
                    ForEach(store.chat) { message in
                        if Studio.on, !onVideo, !message.isSystem { studioRow(message).id(message.id) }
                        else { row(message).id(message.id) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: maxHeight)
            .scrollBounceBehavior(.basedOnSize)
            .defaultScrollAnchor(.bottom)
            .onChange(of: store.chat.last?.id) { _, id in
                guard let id else { return }
                withAnimation(.harbor(0.25)) { proxy.scrollTo(id, anchor: .bottom) }
            }
        }
        .onAppear { store.chatAppeared() }
        .onDisappear { store.chatDisappeared() }
    }

    /// A small avatar, the name in grey and the words under it.
    private func studioRow(_ message: TogetherChatMessage) -> some View {
        let name = message.from == store.clientId ? "You" : message.name
        return HStack(alignment: .top, spacing: 10) {
            TogetherAvatar(name: message.name, color: store.color(ofSender: message.from, name: message.name), size: 28)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.footnote.weight(.medium)).foregroundStyle(Color.inkMuted)
                Text(message.text).font(.subheadline).foregroundStyle(Color.ink)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name): \(message.text)")
    }

    @ViewBuilder
    private func row(_ message: TogetherChatMessage) -> some View {
        if message.isSystem {
            Text(message.text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(onVideo ? Color.white.opacity(0.55) : Color.inkSubtle)
                .frame(maxWidth: .infinity, alignment: .center)
        } else {
            let mine = message.from == store.clientId
            let sender = Text(mine ? "You" : message.name)
                .font(.system(size: 14, weight: Studio.on ? .semibold : .bold))
                .foregroundStyle(store.color(ofSender: message.from, name: message.name))
            let body = Text(message.text)
                .font(.system(size: 15))
                .foregroundStyle(onVideo ? Color.white : Color.ink)
            Text("\(sender)  \(body)")
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .accessibilityLabel("\(mine ? "You" : message.name): \(message.text)")
        }
    }
}

struct TogetherChatInput: View {
    var onVideo = false
    /// The keyboard came up for this field or went away.
    var onFocus: ((Bool) -> Void)? = nil
    @State private var store = TogetherStore.shared
    @State private var text = ""
    @FocusState private var focused: Bool

    private var canSend: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(spacing: 8) {
            TextField("Message", text: $text, axis: .vertical)
                .font(.system(size: 16))
                .lineLimit(1...3)
                .focused($focused)
                .onChange(of: focused) { _, now in onFocus?(now) }
                .submitLabel(.send)
                .foregroundStyle(onVideo ? Color.white : Color.ink)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(onVideo ? Color.white.opacity(0.14) : Color.elevated,
                            in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .onChange(of: text) { _, value in
                    // Return sends, as in the desktop chat.
                    if value.hasSuffix("\n") {
                        text = String(value.dropLast())
                        send()
                    } else if value.count > 500 {
                        text = String(value.prefix(500))
                    }
                }
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 16, weight: Studio.on ? .semibold : .bold))
                    .foregroundStyle(Color.onAccent)
                    .frame(width: 40, height: 40)
                    .background(Color.accent.opacity(canSend ? 1 : 0.35), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressScale)
            .disabled(!canSend)
            .accessibilityLabel("Send")
        }
    }

    private func send() {
        guard canSend else { return }
        store.sendChat(text)
        text = ""
        Haptics.tap()
    }
}

// MARK: - Prompts

/// "Sam started Dune — Join" / "Sam wants you here". Used at the root and inside the player.
struct TogetherPromptBanner: View {
    @State private var store = TogetherStore.shared

    var body: some View {
        Group {
            if let invite = store.incomingInvite {
                banner(sender: invite.name, from: invite.from, eyebrow: "\(invite.name) is starting",
                       title: title(of: invite.invite), poster: invite.invite.posterUrl, accept: "Join") {
                    store.accept(invite)
                } dismiss: {
                    store.incomingInvite = nil
                }
            } else if let summon = store.incomingSummon {
                banner(sender: summon.name, from: summon.from, eyebrow: "\(summon.name) wants you here",
                       title: title(of: summon.target), poster: summon.target.posterUrl, accept: "Open") {
                    store.accept(summon)
                } dismiss: {
                    store.incomingSummon = nil
                }
            }
        }
        .animation(.harbor(0.35), value: store.incomingInvite?.id)
        .animation(.harbor(0.35), value: store.incomingSummon?.id)
    }

    private func title(of invite: TogetherPlayInvite) -> String {
        guard let episode = invite.episode else { return invite.mediaTitle }
        return "\(invite.mediaTitle) · S\(episode.season) E\(episode.episode)"
    }

    private func title(of target: TogetherSummonTarget) -> String {
        if target.addonId != nil { return target.label ?? "An addon" }
        if let view = target.view {
            return target.label ?? ["home": "Home", "discover": "Discover", "anime": "Anime", "queue": "My Library",
                                    "addons": "Addons"][view] ?? view.capitalized
        }
        return target.mediaTitle ?? "A title"
    }

    private func banner(sender: String, from: String, eyebrow: String, title: String, poster: String?, accept: String,
                        action: @escaping () -> Void, dismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            if let poster, let url = URL(string: poster) {
                RemoteImage(url: url, maxPoints: 100) { Color.elevated }
                    .frame(width: 36, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .accessibilityHidden(true)
            } else {
                TogetherAvatar(name: sender, color: store.color(ofSender: from, name: sender), size: 36)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(eyebrow)
                    .font(.system(size: Studio.on ? 12.5 : 11.5, weight: Studio.on ? .regular : .semibold))
                    .tracking(Studio.on ? 0 : 0.4)
                    .textCase(Studio.on ? nil : .uppercase)
                    .foregroundStyle(Studio.on ? Color.inkMuted : Color.accent)
                    .lineLimit(1)
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.ink)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            Button(accept, action: action)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.canvasBase)
                .padding(.horizontal, 16)
                .frame(height: 38)
                .background(Color.ink, in: Capsule())
                .frame(minHeight: 44)
                .buttonStyle(.pressScale)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: Studio.on ? .semibold : .bold))
                    .foregroundStyle(Color.inkMuted)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(.leading, 10)
        .padding(.vertical, 8)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.xl, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.xl, style: .continuous).strokeBorder(Color.edge, lineWidth: Studio.on ? 0 : 1))
        .shadow(color: .black.opacity(Studio.on ? 0.3 : 0.45), radius: Studio.on ? 12 : 24, y: Studio.on ? 4 : 12)
        .frame(maxWidth: 520)
        .padding(.horizontal, 12)
        .transition(.move(edge: .top).combined(with: .opacity))
        .accessibilityElement(children: .contain)
    }
}

private struct TogetherHostModifier: ViewModifier {
    @Environment(AppRouter.self) private var router
    @State private var store = TogetherStore.shared

    func body(content: Content) -> some View {
        @Bindable var store = store
        content
            .overlay(alignment: .top) {
                // Inside the player the chat overlay shows the same banner.
                if PlayerPresenter.shared.current == nil, !store.isPresented { TogetherPromptBanner().padding(.top, 4) }
            }
            .sheet(isPresented: $store.isPresented) {
                NavigationStack {
                    TogetherView().toolbar { DoneToolbar() }
                }
                .overlay(alignment: .top) { TogetherPromptBanner().padding(.top, 4) }
                .presentationBackground(Color.canvas)
            }
            .onChange(of: store.destination) { _, destination in
                guard let destination else { return }
                store.destination = nil
                router.sheet = nil
                switch destination {
                case .detail(let meta):
                    router.tab = .home
                    router.homePath.append(meta)
                case .play(let route):
                    router.tab = .home
                    router.homePath.append(route)
                case .tab(let tab):
                    router.show(tab)
                case .addons:
                    router.sheet = .addons
                }
            }
    }
}

extension View {
    /// Root-level plumbing for Watch Together: the sheet behind `TogetherStore.shared.isPresented`,
    /// the invite / summon banner, and navigation when one is accepted. Needs `AppRouter` in the environment.
    func togetherHost() -> some View { modifier(TogetherHostModifier()) }
}

/// A toolbar / row button that opens Watch Together, with a dot while a room is live.
struct TogetherButton: View {
    @State private var store = TogetherStore.shared

    var body: some View {
        Button {
            store.isPresented = true
        } label: {
            Image(systemName: store.isInRoom ? "person.2.fill" : "person.2")
                .overlay(alignment: .topTrailing) {
                    if store.unreadCount > 0 || store.isInRoom {
                        Circle()
                            .fill(store.unreadCount > 0 ? Color.danger : Color.success)
                            .frame(width: 8, height: 8)
                            .offset(x: 4, y: -3)
                    }
                }
        }
        .accessibilityLabel(store.isInRoom ? "Watch Together, room \(store.room ?? "") open" : "Watch Together")
    }
}
