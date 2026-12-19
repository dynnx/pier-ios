import SwiftUI

/// A person's picture: their symbol or emoji on their colour.
struct ProfileAvatar: View {
    let avatar: String
    let color: Color
    var size: CGFloat = 44
    var isLocked = false

    init(avatar: String, color: Color, size: CGFloat = 44, isLocked: Bool = false) {
        self.avatar = avatar; self.color = color; self.size = size; self.isLocked = isLocked
    }
    init(_ profile: Profile, size: CGFloat = 44) {
        self.init(avatar: profile.avatar, color: profile.color, size: size, isLocked: ProfileStore.shared.hasPin(profile.id))
    }

    /// SF Symbol names are plain words joined by dots; anything else is an emoji.
    private var isSymbol: Bool {
        !avatar.isEmpty && avatar.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == ".") }
    }

    var body: some View {
        ZStack {
            if Studio.on {
                Circle().fill(color)
            } else {
                Circle().fill(LinearGradient(colors: [color, color.opacity(0.72)], startPoint: .top, endPoint: .bottom))
            }
            if isSymbol {
                Image(systemName: avatar).font(.system(size: size * 0.44, weight: .semibold)).foregroundStyle(.black.opacity(0.78))
            } else {
                Text(avatar.isEmpty ? "?" : avatar).font(.system(size: size * 0.5))
            }
        }
        .frame(width: size, height: size)
        .overlay(alignment: .bottomTrailing) {
            if isLocked, size >= 40 {
                Image(systemName: "lock.fill").font(.system(size: max(size * 0.14, 9), weight: .bold)).foregroundStyle(.white)
                    .padding(size * 0.07).background(.black.opacity(0.7), in: Circle())
            }
        }
        .accessibilityHidden(true)
    }
}

/// Covers the app with "Who's watching?" while `ProfileStore.isPicking`.
struct ProfilePickerGate: ViewModifier {
    private var store: ProfileStore { .shared }

    func body(content: Content) -> some View {
        content
            .id(store.generation)
            .defaultAppStorage(ProfileSpace(id: store.activeID).defaults)
            .accessibilityHidden(store.isPicking)
            .overlay {
                if store.isPicking {
                    ProfilePickerView().transition(.opacity)
                }
            }
            .animation(.harbor(), value: store.isPicking)
    }
}

/// "Who's watching?": one tile per person, a PIN for the locked ones, and a tile to add someone.
struct ProfilePickerView: View {
    private enum Ask: Identifiable {
        case enter(Profile), edit(Profile), new
        var id: String {
            switch self {
            case .enter(let p): "enter" + p.id
            case .edit(let p): "edit" + p.id
            case .new: "new"
            }
        }
    }
    private struct Editing: Identifiable { let id = UUID(); var profile: Profile? }

    @State private var asking: Ask?
    @State private var editing: Editing?
    @State private var isManaging = false
    @ScaledMetric(relativeTo: .body) private var tile: CGFloat = 104
    private var store: ProfileStore { .shared }

    var body: some View {
        GeometryReader { geo in
        ScrollView {
            VStack(spacing: 34) {
                VStack(spacing: 10) {
                    Image("HarborMark").renderingMode(.template).resizable().scaledToFit().frame(width: 40, height: 40)
                        .foregroundStyle(Studio.on ? Color.ink : Color.accent).accessibilityHidden(true)
                    Text(isManaging ? "Edit profiles" : "Who's watching?").font(Studio.on ? .studio(30, .semibold) : .display(30)).foregroundStyle(Color.ink)
                        .multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: min(tile, 150) + 16, maximum: 180), spacing: 12, alignment: .top)], spacing: 26) {
                    ForEach(store.profiles) { profile in
                        Button { pick(profile) } label: { label(profile) }.buttonStyle(.pressScale)
                    }
                    Button { add() } label: {
                        VStack(spacing: 10) {
                            Image(systemName: "plus").font(.system(size: 32, weight: .medium)).foregroundStyle(Color.inkMuted)
                                .frame(width: 92, height: 92).background(Color.elevated, in: Circle())
                                .overlay(Circle().strokeBorder(Studio.on ? Color.clear : Color.edgeSoft, lineWidth: 1))
                            Text("Add someone").font(Studio.on ? .studio(Studio.bodySize, .medium) : .subheadline.weight(.semibold)).foregroundStyle(Color.inkMuted)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.pressScale)
                }
                .frame(maxWidth: 620)
                if Studio.on {
                    manageButton.buttonStyle(.studio(isManaging ? .primary : .secondary))
                } else {
                    manageButton.buttonStyle(GlassPillStyle())
                }
            }
            .padding(.horizontal, Spacing.page).padding(.vertical, 40)
            .frame(maxWidth: .infinity, minHeight: geo.size.height)
        }
        .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color.canvas.ignoresSafeArea())
        .sheet(item: $asking) { ask in
            switch ask {
            case .enter(let p):
                ProfilePinSheet(title: p.name, message: "Enter the PIN for this profile", check: { store.checkPin($0, for: p.id) }) { store.switchTo(p.id) }
            case .edit(let p):
                ProfilePinSheet(title: p.name, message: "Enter the PIN to edit this profile",
                                check: { store.hasPin(p.id) ? store.checkPin($0, for: p.id) : store.checkGrownUpPin($0) }) { open(p) }
            case .new:
                ProfilePinSheet(title: "Add someone", message: "Enter a grown-up's PIN", check: store.checkGrownUpPin) { open(nil) }
            }
        }
        .sheet(item: $editing) { edit in
            NavigationStack { ProfileEditorView(profile: edit.profile, isSheet: true) }.presentationBackground(Color.canvas)
        }
    }

    private var manageButton: some View {
        Button(isManaging ? "Done" : "Edit profiles") { withAnimation(.harbor()) { isManaging.toggle() } }
    }

    private func label(_ profile: Profile) -> some View {
        VStack(spacing: 10) {
            ProfileAvatar(profile, size: 92)
                .overlay {
                    if isManaging {
                        Circle().fill(.black.opacity(0.45))
                        Image(systemName: "pencil").font(.system(size: 26, weight: .semibold)).foregroundStyle(.white)
                    } else if profile.id == store.activeID {
                        Circle().strokeBorder(Color.ink, lineWidth: Studio.on ? 2 : 3).padding(-5)
                    }
                }
            VStack(spacing: 2) {
                Text(profile.name).font(Studio.on ? .studio(Studio.bodySize, .medium) : .subheadline.weight(.semibold)).foregroundStyle(Color.ink).lineLimit(1)
                if let kid = profile.kid { Text("Kids, \(kid.age)+").font(.caption).foregroundStyle(Color.inkSubtle) }
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(profile.name + (profile.isKid ? ", kids profile" : "") + (store.hasPin(profile.id) ? ", locked" : ""))
        .accessibilityAddTraits(profile.id == store.activeID ? [.isButton, .isSelected] : .isButton)
    }

    private func pick(_ profile: Profile) {
        Haptics.tap()
        if isManaging {
            if store.hasPin(profile.id) || store.hasGrownUpPin, !(store.active.id == profile.id && !profile.isKid && !store.hasPin(profile.id)) {
                asking = .edit(profile)
            } else { open(profile) }
        } else if store.hasPin(profile.id) {
            asking = .enter(profile)
        } else {
            store.switchTo(profile.id)
        }
    }

    private func add() {
        Haptics.tap()
        if store.hasGrownUpPin { asking = .new } else { open(nil) }
    }

    private func open(_ profile: Profile?) {
        Task {
            // The PIN sheet has to be gone before another can come up.
            try? await Task.sleep(for: .milliseconds(450))
            editing = Editing(profile: profile)
        }
    }
}

/// Asks for a PIN that isn't the parental controls' own.
struct ProfilePinSheet: View {
    let title: String
    let message: String
    let check: (String) -> Bool
    let onUnlocked: () -> Void

    private static let maxTries = 5
    @State private var pin = ""
    @State private var error: String?
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss
    @AppStorage("harbor.profiles.misses", store: .standard) private var misses = 0
    @AppStorage("harbor.profiles.waitUntil", store: .standard) private var waitUntil = 0.0

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Text(title).font(Studio.on ? .studio(24, .semibold) : .display(26)).foregroundStyle(Color.ink).multilineTextAlignment(.center)
                TimelineView(.periodic(from: .now, by: 1)) { time in
                    let left = Int((waitUntil - time.date.timeIntervalSince1970).rounded(.up))
                    Text(left > 0 ? "Too many tries. Wait \(left) seconds." : error ?? message)
                        .font(.subheadline).foregroundStyle(left > 0 || error != nil ? Color.danger : Color.inkMuted)
                        .multilineTextAlignment(.center)
                }
                PinDots(count: pin.count, length: max(4, pin.count))
                    .contentShape(Rectangle()).onTapGesture { focused = true }
                    .accessibilityLabel("PIN, \(pin.count) digits entered")
                TextField("", text: $pin)
                    .keyboardType(.numberPad).focused($focused)
                    .frame(width: 1, height: 1).opacity(0.01).accessibilityHidden(true)
                    .onChange(of: pin) { _, new in
                        let digits = String(new.filter { $0.isASCII && $0.isNumber }.prefix(ParentalStore.pinLengthRange.upperBound))
                        if digits != new { pin = digits } else if !digits.isEmpty { error = nil }
                    }
                Button("Unlock") { submit() }.buttonStyle(AccentButtonStyle()).frame(maxWidth: 320)
                    .disabled(pin.count < ParentalStore.pinLengthRange.lowerBound)
                Spacer(minLength: 0)
            }
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .harborBackground()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onAppear { focused = true }
        }
        .tint(Color.accent)
        .presentationDetents([.large])
    }

    private func submit() {
        guard waitUntil < Date().timeIntervalSince1970 else { return }
        if check(pin) {
            misses = 0
            Haptics.success()
            dismiss()
            onUnlocked()
        } else {
            Haptics.warn()
            pin = ""
            error = "That PIN isn't right. Try again."
            misses += 1
            if misses >= Self.maxTries { misses = 0; waitUntil = Date().timeIntervalSince1970 + 30 }
        }
    }
}

/// Makes or changes a profile. Nothing is saved until Save.
struct ProfileEditorView: View {
    let profile: Profile?
    var isSheet = false

    @State private var draft = Profile(id: "", name: "")
    @State private var loaded = false
    @State private var isKid = false
    @State private var kid = KidSettings()
    /// nil: leave as it is, "": remove it.
    @State private var newPin: String?
    @State private var settingPin = false
    @State private var confirmDelete = false
    @Environment(\.dismiss) private var dismiss
    private var store: ProfileStore { .shared }

    static let avatars = ["person.fill", "face.smiling.inverse", "star.fill", "heart.fill", "bolt.fill", "moon.stars.fill",
                          "sun.max.fill", "leaf.fill", "flame.fill", "pawprint.fill", "gamecontroller.fill", "music.note",
                          "film.fill", "popcorn.fill", "sparkles", "teddybear.fill", "crown.fill", "globe.americas.fill"]

    private var name: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var hasPin: Bool { newPin.map { !$0.isEmpty } ?? (profile.map { store.hasPin($0.id) } ?? false) }
    /// The first profile holds the phone's own accounts and settings, so it stays a grown-up's.
    private var canBeKid: Bool { profile?.id != ProfileSpace.firstID }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 16) {
                    ProfileAvatar(avatar: draft.avatar, color: draft.color, size: 96)
                    TextField("Name", text: $draft.name)
                        .font(.title3.weight(.semibold)).multilineTextAlignment(.center)
                        .textContentType(.name).submitLabel(.done).settingsField()
                }
                .frame(maxWidth: .infinity).padding(.vertical, 8)
            }
            .harborRows()

            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 46), spacing: 8)], spacing: 8) {
                    ForEach(Self.avatars, id: \.self) { symbol in
                        Button { Haptics.select(); draft.avatar = symbol } label: {
                            Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(draft.avatar == symbol ? Color.onAccent : Color.ink)
                                .frame(width: 44, height: 44)
                                .background(draft.avatar == symbol ? Color.accent : Color.raised, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(symbol.replacingOccurrences(of: ".fill", with: "").replacingOccurrences(of: ".", with: " "))
                        .accessibilityAddTraits(draft.avatar == symbol ? .isSelected : [])
                    }
                }
                .padding(.vertical, 4)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 46), spacing: 8)], spacing: 8) {
                    ForEach(Profile.avatarColors.indices, id: \.self) { i in
                        Button { Haptics.select(); draft.colorIndex = i } label: {
                            Circle().fill(Profile.avatarColors[i]).frame(width: 34, height: 34)
                                .overlay { if draft.colorIndex == i { Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(.black.opacity(0.75)) } }
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Colour \(i + 1)")
                        .accessibilityAddTraits(draft.colorIndex == i ? .isSelected : [])
                    }
                }
                .padding(.vertical, 4)
            } header: {
                SettingsHeader("Picture")
            }
            .harborRows()

            if canBeKid {
                Section {
                    SettingToggle(title: "Kids profile", detail: "Opens on a page made for children and keeps everything else away.", isOn: $isKid.animation(.harbor()))
                    if isKid {
                        Picker(selection: $kid.age) {
                            ForEach(KidsGate.ages, id: \.self) { Text("\($0) and up").tag($0) }
                        } label: { SettingLabel(title: "Age", detail: KidsGate.explains(age: kid.age)) }
                        SettingToggle(title: "Search", detail: "Finds family titles only.", isOn: $kid.canSearch)
                        SettingToggle(title: "Library", detail: "Their own watchlist and history.", isOn: $kid.canOpenLibrary)
                        Picker(selection: $kid.dailyMinutes) {
                            Text("No limit").tag(Int?.none)
                            ForEach([30, 60, 90, 120, 180], id: \.self) { Text(KidsGate.minutes($0)).tag(Int?.some($0)) }
                        } label: { SettingLabel(title: "Time a day", detail: "After that Pier asks for a grown-up's PIN.") }
                    }
                } header: {
                    SettingsHeader("Kids")
                } footer: {
                    if isKid, !store.hasGrownUpPin {
                        Text("Set a PIN on your own profile or in Parental controls, so leaving the kids page needs a grown-up.")
                    }
                }
                .harborRows()
            }

            Section {
                Button { settingPin = true } label: {
                    SettingLabel(title: hasPin ? "Change the PIN" : "Set a PIN", detail: "Asked for when this profile is picked.")
                }
                if hasPin {
                    Button("Remove the PIN", role: .destructive) { newPin = "" }.foregroundStyle(Color.danger)
                }
            } header: {
                SettingsHeader("PIN")
            }
            .harborRows()

            if let profile, store.canDelete(profile.id) {
                Section {
                    Button("Delete this profile", role: .destructive) { confirmDelete = true }.foregroundStyle(Color.danger)
                }
                .harborRows()
            }
        }
        .formStyle(.grouped).harborList().scrollDismissesKeyboard(.interactively)
        .navigationTitle(profile == nil ? "New profile" : "Edit profile")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isSheet { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.fontWeight(.semibold).disabled(name.isEmpty) }
        }
        .onAppear(perform: load)
        .sheet(isPresented: $settingPin) { PinSetupSheet(isChange: hasPin) { newPin = $0 } }
        .alert("Delete \(profile?.name ?? "this profile")?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { if let profile { store.delete(profile.id) }; dismiss() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Their watchlist, history, settings and sign-ins on this \(CastHere.name) are removed." + (CloudSync.shared.isSignedIn ? " The profile goes on your other devices too." : "") + " Accounts on Stremio, Trakt and other services are not touched.")
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let profile {
            draft = profile
            isKid = profile.isKid
            kid = profile.kid ?? KidSettings()
        } else {
            draft.colorIndex = store.profiles.count % Profile.avatarColors.count
        }
    }

    private func save() {
        draft.name = name
        draft.kid = isKid && canBeKid ? kid : nil
        let saved: Profile
        if profile == nil { saved = store.add(draft) } else { store.update(draft); saved = draft }
        if let newPin { store.setPin(newPin.isEmpty ? nil : newPin, for: saved.id) }
        Haptics.success()
        dismiss()
    }
}

/// Settings → Profiles.
struct ProfilesSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppRouter.self) private var router
    @State private var unlocking: Profile?
    @State private var editing: Profile?
    @State private var toldAll = false
    private var store: ProfileStore { .shared }

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                ForEach(store.profiles) { profile in
                    Button {
                        if store.hasPin(profile.id) { unlocking = profile } else { editing = profile }
                    } label: {
                        HStack(spacing: 12) {
                            ProfileAvatar(profile, size: 44)
                            SettingLabel(title: profile.name, detail: facts(profile))
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.inkSubtle).accessibilityHidden(true)
                        }
                    }
                }
                NavigationLink { ProfileEditorView(profile: nil) } label: { Label("Add a profile", systemImage: "plus.circle") }
            } footer: {
                Text("Each person has their own watchlist, history, lists, manga, accounts, theme and settings. What you had before profiles belongs to the first one. Debrid services, media servers, Live TV, downloads and metadata keys are shared by everyone on this \(CastHere.name).")
            }
            .harborRows()
            Section {
                Button("Switch profile") {
                    router.sheet = nil
                    withAnimation(.harbor()) { store.isPicking = true }
                }
                SettingToggle(title: "Ask who's watching when Pier opens", detail: "Only when there is more than one profile. One with a PIN always asks for it.", isOn: $store.asksAtLaunch)
                    .onChange(of: store.asksAtLaunch) { toldAll = false }
                if CloudSync.shared.isSignedIn {
                    Button("Use on all my devices") {
                        CloudSync.shared.askEverywhere()
                        toldAll = true
                    }
                }
            } footer: {
                if toldAll { Text("Done. Your other devices change the next time they sync.") }
            }
            .harborRows()
        }
        .formStyle(.grouped).harborList()
        .navigationTitle("Profiles").navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $editing) { ProfileEditorView(profile: $0) }
        .sheet(item: $unlocking) { p in
            ProfilePinSheet(title: p.name, message: "Enter the PIN to edit this profile", check: { store.checkPin($0, for: p.id) }) { editing = p }
        }
    }

    private func facts(_ p: Profile) -> String? {
        var parts: [String] = []
        if p.id == store.activeID { parts.append("Watching now") }
        if let kid = p.kid { parts.append("Kids, \(kid.age) and up") }
        if store.hasPin(p.id) { parts.append("PIN") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// The person watching, as a toolbar button. Only there once there is more than one.
struct ProfileButton: View {
    var size: CGFloat = 28
    private var store: ProfileStore { .shared }
    var body: some View {
        Button { withAnimation(.harbor()) { store.isPicking = true } } label: { ProfileAvatar(avatar: store.active.avatar, color: store.active.color, size: size) }
            .accessibilityLabel("Profiles. \(store.active.name) is watching")
    }
}
