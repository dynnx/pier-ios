import SwiftUI

/// Every extension that was added, for manga, novels, films and shows, and video sites: switch, set up, update, remove, and add more from a link.
struct MangaExtensionsView: View {
    /// What the community addons here are for, starting on the first when it isn't everything.
    var kinds = CommunityKind.allCases
    @State private var showAdd = false
    @State private var isChecking = false
    @State private var busy: Set<String> = []
    @State private var failure: String?
    private let store = MangaExtensionStore.shared
    private let foreign = ForeignAddons.shared
    private let sites = VideoSites.shared
    private var isEmpty: Bool { store.installed.isEmpty && foreign.installed.isEmpty && sites.installed.isEmpty }

    var body: some View {
        List {
            if store.isBlocked {
                Section {
                    StatusLine(kind: .info, text: "Manga, novel and video site extensions are off while parental controls lock adult content, because Pier can't check what they show.")
                }
                .readingRows()
            }
            Section {
                NavigationLink { CommunityAddonsView(kinds: kinds, stremio: false) } label: { Text("Community addons") }
            }
            .readingRows()
            if isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Add extensions made for other apps").font(.headline).foregroundStyle(Color.ink)
                        Text("Pick one from Community addons, or paste the link to an extension or a list of them. Pier runs its own book extensions and those for Seanime, Nuvio, Sora, Mangayomi, Aidoku, LNReader and Grayjay. They bring manga, books, novels, streams for films and shows, and video sites.")
                            .font(.subheadline).foregroundStyle(Color.inkMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 4)
                }
                .readingRows()
            } else {
                foreignSection("Films and shows", .streams)
                if !sites.installed.isEmpty {
                    Section {
                        ForEach(sites.installed) { s in
                            NavigationLink { VideoSiteSettingsView(id: s.id) } label: {
                                ExtensionRow(icon: s.icon, name: s.name, isOn: s.isOn, detail: !s.isOn ? "Off" : s.update.map { "v\($0) is ready" } ?? "v" + s.version, isUrgent: s.isOn && s.update != nil) {}
                            }
                            .swipeActions { Button(role: .destructive) { sites.remove(s.id) } label: { Label("Remove", systemImage: "trash") } }
                        }
                    } header: {
                        SettingsHeader("Video sites")
                    }
                    .readingRows()
                }
                foreignSection("Novels", .novels)
                foreignSection("Manga", .manga)
                if !store.installed.isEmpty {
                    Section {
                        ForEach(store.installed) { e in
                            NavigationLink { MangaExtensionDetail(id: e.id) } label: { row(e) }
                                .accessibilityActions { if e.update != nil { Button("Update") { update(e) } } }
                                .swipeActions { Button(role: .destructive) { store.remove(e.id) } label: { Label("Remove", systemImage: "trash") } }
                        }
                    } header: {
                        SettingsHeader("Manga, made for Seanime")
                    }
                    .readingRows()
                }
            }
            if !store.isBlocked { MangaRecommendedSection() }
            FreeLibrarySection(showsAdded: false)
            Section {
                Button { showAdd = true } label: { Label("Add from a link", systemImage: "plus") }
                NavigationLink { WorksWithView() } label: { Label("What works with Pier", systemImage: "info.circle") }
                if !isEmpty {
                    Button {
                        isChecking = true
                        Task {
                            async let a: () = store.checkForUpdates(force: true)
                            async let b: () = foreign.checkForUpdates(force: true)
                            async let c: () = sites.checkForUpdates(force: true)
                            _ = await (a, b, c)
                            isChecking = false
                        }
                    } label: {
                        HStack {
                            Label("Check for updates", systemImage: "arrow.clockwise")
                            if isChecking { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(isChecking)
                }
            } footer: {
                Text("Extensions are written by other people, not by Pier or the apps they were made for. Each one runs on its own: it can load web pages, but it can't see your accounts, your files or your home network. Pier's adult filter can't check their titles.")
            }
            .readingRows()
            if let failure { Section { StatusLine(kind: .failure, text: failure) }.readingRows() }
        }
        .harborList()
        .navigationTitle("Extensions")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showAdd = true } label: { Image(systemName: "plus") }.accessibilityLabel("Add from a link")
            }
        }
        .task { await store.checkForUpdates(); await foreign.checkForUpdates(); await sites.checkForUpdates() }
        .sheet(isPresented: $showAdd) { ExtensionAddSheet().presentationBackground(Color.canvas) }
    }

    @ViewBuilder private func foreignSection(_ title: String, _ kind: ForeignKind) -> some View {
        let rows = foreign.installed.filter { $0.kind == kind }
        if !rows.isEmpty {
            Section {
                ForEach(rows) { a in
                    NavigationLink { ForeignAddonDetail(id: a.id) } label: { ForeignAddonRow(addon: a, isBusy: busy.contains(a.id)) { update(a) } }
                        .accessibilityActions { if a.update != nil { Button("Update") { update(a) } } }
                        .swipeActions { Button(role: .destructive) { foreign.remove(a.id) } label: { Label("Remove", systemImage: "trash") } }
                }
            } header: {
                if Studio.on { SettingsHeader(LocalizedStringKey(title)) } else { Text(title) }
            }
            .readingRows()
        }
    }
    private func update(_ a: ForeignAddon) {
        guard busy.insert(a.id).inserted else { return }
        failure = nil
        Task {
            do { try await foreign.update(a.id) } catch { failure = "\(a.entry.name): \(error.localizedDescription)" }
            busy.remove(a.id)
        }
    }

    private func update(_ e: MangaExtensionStore.Installed) {
        guard busy.insert(e.id).inserted else { return }
        failure = nil
        Task {
            do { try await store.install(e.manifest) } catch { failure = "\(e.manifest.name): \(error.localizedDescription)" }
            busy.remove(e.id)
        }
    }

    private func row(_ e: MangaExtensionStore.Installed) -> some View {
        HStack(spacing: 12) {
            MangaExtensionIcon(url: e.manifest.icon)
            VStack(alignment: .leading, spacing: 2) {
                Text(e.manifest.name).font(.system(size: 16, weight: .medium)).foregroundStyle(e.isEnabled ? Color.ink : Color.inkSubtle)
                Text(e.needsSetup ? "Needs setting up" : !e.isEnabled ? "Off" : ["v" + e.manifest.version, e.manifest.languageName].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 13)).foregroundStyle(e.needsSetup ? Color.accent : Color.inkSubtle).lineLimit(1)
            }
            Spacer(minLength: 8)
            if e.update != nil {
                Button { update(e) } label: { if busy.contains(e.id) { ProgressView() } else { Text("Update") } }
                    .readingSmallButton()
            }
        }
    }
}

/// The extensions list on its own, from the Manga tab's menu.
struct MangaExtensionsSheet: View {
    var kinds = CommunityKind.allCases
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            MangaExtensionsView(kinds: kinds)
                .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() }.fontWeight(.semibold) } }
        }
        .tint(Color.accent)
    }
}

struct MangaExtensionIcon: View {
    let url: String?
    var body: some View {
        RemoteImage(url: url.flatMap(URL.init(string:)), contentMode: .fill, maxPoints: 40) {
            Image(systemName: "puzzlepiece.extension").foregroundStyle(Color.inkMuted)
        }
        .frame(width: 36, height: 36)
        .background(Color.elevated)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// One extension: who made it, its own settings, and removal.
struct MangaExtensionDetail: View {
    let id: String
    @State private var values: [String: String] = [:]
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss
    private let store = MangaExtensionStore.shared

    var body: some View {
        if let e = store.installed.first(where: { $0.id == id }) {
            Form {
                Section {
                    HStack(spacing: 12) {
                        MangaExtensionIcon(url: e.manifest.icon)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.manifest.name).font(.headline).foregroundStyle(Color.ink)
                            Text("by \(e.manifest.author?.nilIfEmpty ?? "an unknown author") · v\(e.manifest.version)").font(.footnote).foregroundStyle(Color.inkMuted)
                        }
                    }
                    if let d = e.manifest.description?.nilIfEmpty { Text(d).font(.subheadline).foregroundStyle(Color.inkMuted) }
                    if let n = e.manifest.notes?.nilIfEmpty { Text(n).font(.footnote).foregroundStyle(Color.inkMuted) }
                    Toggle("Use this extension", isOn: Binding(get: { e.isEnabled }, set: { store.setEnabled(id, $0) }))
                    SourceHoldsPicker(sourceID: e.serverId)
                }
                .readingRows()
                if let fields = e.manifest.userConfig?.fields, !fields.isEmpty {
                    Section {
                        ForEach(fields) { field($0) }
                    } header: {
                        SettingsHeader("Settings")
                    } footer: {
                        Text("These are given to the extension, so only enter what its author asks for.")
                    }
                    .readingRows()
                }
                Section {
                    if let site = e.manifest.website.flatMap(URL.init(string:)), site.scheme?.hasPrefix("http") == true { Link("Website", destination: site) }
                    Button("Remove extension", role: .destructive) { dismiss(); store.remove(id) }
                } footer: { Text("Your favourites, reading history and downloaded chapters stay.") }
                .readingRows()
            }
            .formStyle(.grouped)
            .harborList()
            .navigationTitle(e.manifest.name)
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                if !values.isEmpty, values != e.preferences {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Save") { Haptics.success(); focused = false; store.setValues(id, values) }.fontWeight(.semibold)
                    }
                }
            }
            .onAppear { values = e.preferences }
        }
    }

    @ViewBuilder
    private func field(_ f: MangaExtensionManifest.Field) -> some View {
        let value = Binding(get: { values[f.name] ?? f.default }, set: { values[f.name] = $0 })
        switch f.type {
        case "switch":
            Toggle(f.label, isOn: Binding(get: { value.wrappedValue == "true" }, set: { value.wrappedValue = $0 ? "true" : "false" }))
        case "select":
            Picker(f.label, selection: value) {
                ForEach(f.options, id: \.value) { Text($0.label).tag($0.value) }
                if !f.options.contains(where: { $0.value == value.wrappedValue }) { Text("Choose").tag(value.wrappedValue) }
            }
        default:
            VStack(alignment: .leading, spacing: 4) {
                Text(f.label).font(.footnote).foregroundStyle(Color.inkMuted)
                TextField(f.default.isEmpty ? "Not set" : f.default, text: value)
                    .autocorrectionDisabled().textInputAutocapitalization(.never).focused($focused)
            }
        }
    }
}
