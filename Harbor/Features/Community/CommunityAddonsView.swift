import SwiftUI

/// Addons other people made, for every app whose addons Pier can run: the Stremio store and the public lists, under one search.
/// Adding goes through the same paths as the rest of the addon screens.
struct CommunityAddonsView: View {
    /// What to show, and which to start on when it isn't everything.
    let kinds: [CommunityKind]
    private let showsStremio: Bool
    @State private var kind: CommunityKind?
    @State private var language: String? = CommunityLists.mine
    @State private var searchText: String
    @State private var model = CommunityAddonsModel()
    @State private var installer = CommunityInstaller()
    @State private var stremioCount = 6
    @State private var count = 30
    @State private var installing: Set<String> = []
    @State private var preview: InstallLink?
    @State private var configureTarget: ConfigureTarget?
    @State private var alertMessage: String?

    private let lists = CommunityLists.shared
    private var store: AddonStore { AddonStore.shared }

    init(kinds: [CommunityKind] = CommunityKind.allCases, stremio: Bool = true, search: String = "") {
        self.kinds = kinds
        showsStremio = stremio
        _kind = State(initialValue: kinds.count == CommunityKind.allCases.count ? nil : kinds.first)
        _searchText = State(initialValue: search)
    }

    /// Everything a reload depends on, so one `.task(id:)` covers mode, category, search and the adult setting.
    private struct ReloadKey: Hashable {
        var mode: CommunityAddonsModel.Mode
        var category: String?
        var query: String
        var adult: Bool
    }

    private var open: [CommunityKind] { CommunityKind.allCases.filter { kinds.contains($0) && !$0.isBlocked } }
    private var words: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var hasStremio: Bool { showsStremio && (kind == nil || kind == .video || kind == .anime) }
    private var failures: [String] {
        lists.failed(for: kind.map { [$0] } ?? open) + (hasStremio && model.phase == .failed ? ["stremio-addons.net"] : [])
    }

    private func found(_ kind: CommunityKind?, _ language: String?) -> [CommunityAddon] {
        let open = open
        return lists.search(searchText, kind: kind, language: language, adult: ParentalStore.shared.allowsAdult)
            .filter { $0.kinds.contains(where: open.contains) }
    }

    var body: some View {
        List {
            Section {
                Text("Made by other people, not by Pier.").font(.footnote).foregroundStyle(Color.inkMuted)
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
                if open.count > 1 { chips }
                languagePicker
            }
            .listSectionSpacing(14)

            if OfflineMode.shared.isOn {
                Section { StatusLine(kind: .info, text: "Pier is in offline mode, so the lists can't be read.") }.harborRows()
            } else {
                if hasStremio { stremio }
                others
                failureLine
            }
            if open.count < kinds.count {
                Section {
                    StatusLine(kind: .info, text: "Some kinds are off while parental controls lock adult content, because Pier can't check what they show.")
                }
                .harborRows()
            }
        }
        .listStyle(.insetGrouped)
        .harborList()
        .scrollDismissesKeyboard(.immediately)
        .navigationTitle("Community addons")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search community addons")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .task { if !OfflineMode.shared.isOn { await lists.load(kinds: open) } }
        .task { if showsStremio { await model.loadCategories() } }
        .task(id: searchText) {
            // Debounce typing before it becomes a request.
            if !searchText.isEmpty { try? await Task.sleep(for: .milliseconds(350)) }
            if !Task.isCancelled { model.setQuery(searchText) }
        }
        .task(id: ReloadKey(mode: model.mode, category: model.category?.slug, query: model.query, adult: model.allowsAdult)) {
            if showsStremio { await model.reload() }
        }
        .onChange(of: searchText) { _, _ in (stremioCount, count) = (6, 30) }
        .onChange(of: kind) { _, kind in
            (stremioCount, count) = (kind == nil ? 6 : 20, 30)
            if kind == .anime { model.category = model.visibleCategories.first { $0.slug == "anime" } }
            else if model.category?.slug == "anime" { model.category = nil }
            if let kind, let language, language != CommunityLists.mine, !lists.languages(kind: kind).contains(language) { self.language = CommunityLists.mine }
        }
        .refreshable { await again() }
        .sheet(item: $preview) { AddonInstallSheet(url: $0.url) }
        .sheet(item: $configureTarget) { AddonConfigureView(configureURL: $0.url, name: $0.name) }
        .alert("Couldn't install addon", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
        .communityInstalls(installer)
    }

    private func again() async {
        guard !OfflineMode.shared.isOn else { return }
        async let a: () = lists.load(force: true, kinds: open)
        if showsStremio { await model.reload() }
        await a
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Chip(title: "All", isSelected: kind == nil) { withAnimation(.harbor()) { kind = nil } }
                ForEach(open, id: \.self) { k in
                    Chip(title: k.title, isSelected: kind == k) { withAnimation(.harbor()) { kind = kind == k ? nil : k } }
                }
            }
            .padding(.horizontal, Studio.on ? 0 : Spacing.page)
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    @ViewBuilder private var languagePicker: some View {
        let codes = lists.languages(kind: kind)
        if codes.count > 1 {
            Picker("Language", selection: $language) {
                Text("Your languages").tag(String?.some(CommunityLists.mine))
                Text("All languages").tag(String?.none)
                ForEach(codes, id: \.self) { Text(MangaFormat.languageName($0)).tag(String?.some($0)) }
            }
            .pickerStyle(.menu)
            .harborRows()
        }
    }

    // MARK: Stremio

    @ViewBuilder private var stremio: some View {
        @Bindable var model = model
        if model.phase != .failed, model.phase == .loading || !model.items.isEmpty || model.mode != .top || model.category != nil {
            Section {
                if model.phase == .loading {
                    ForEach(0..<4, id: \.self) { _ in DirectoryRowSkeleton().harborRows() }.accessibilityLabel("Loading")
                } else if model.items.isEmpty {
                    Text("Nothing here matches.").foregroundStyle(Color.inkMuted).harborRows()
                }
                ForEach(model.items.prefix(stremioCount)) { addon in
                    CommunityAddonRow(addon: addon,
                                      showsRecent: model.mode == .trending,
                                      isInstalled: store.isInstalled(addon.manifestUrl) || store.isInstalled(manifestId: addon.manifest.id),
                                      isInstalling: installing.contains(addon.id),
                                      onOpen: { preview = InstallLink(url: addon.manifestUrl) },
                                      onInstall: { install(addon) },
                                      onConfigure: { configure(addon) })
                        .harborRows()
                }
                if model.isLoadingMore {
                    ProgressView().frame(maxWidth: .infinity).harborRows().accessibilityLabel("Loading more")
                } else if model.items.count > stremioCount || model.hasMore {
                    Button("Show more") {
                        stremioCount += 20
                        if stremioCount > model.items.count, let last = model.items.last { Task { await model.loadMoreIfNeeded(after: last) } }
                    }
                    .harborRows()
                }
            } header: {
                HStack {
                    SettingsHeader("Made for Stremio")
                    Spacer()
                    Menu {
                        Picker("Sort", selection: $model.mode) { ForEach(CommunityAddonsModel.Mode.allCases) { Text($0.rawValue).tag($0) } }
                        Picker("Category", selection: $model.category) {
                            Text("All").tag(CommunityCategory?.none)
                            ForEach(model.visibleCategories) { Text($0.title).tag(CommunityCategory?.some($0)) }
                        }
                        .pickerStyle(.menu)
                    } label: {
                        Text([model.mode.rawValue, model.category?.title].compactMap { $0 }.joined(separator: ", ")).font(.footnote).textCase(nil)
                    }
                    .accessibilityLabel("Sort and category")
                }
            }
        }
    }

    // MARK: The other lists

    @ViewBuilder private var others: some View {
        if kind == nil, words.isEmpty, open.count > 1 {
            ForEach(open, id: \.self) { k in
                let rows = found(k, language)
                if !rows.isEmpty {
                    Section {
                        ForEach(rows.prefix(5)) { CommunityListRow(addon: $0, installer: installer) }
                        if rows.count > 5 { Button("See all \(rows.count)") { withAnimation(.harbor()) { kind = k } }.harborRows() }
                    } header: {
                        SettingsHeader(LocalizedStringKey(k.title))
                    }
                }
            }
            if lists.loading { waiting }
        } else {
            let rows = found(kind, language)
            let hidden = language == nil ? 0 : found(kind, nil).count - rows.count
            if !rows.isEmpty || hidden > 0 {
                Section {
                    ForEach(rows.prefix(count)) { CommunityListRow(addon: $0, installer: installer) }
                    if rows.count > count { Button("Show more") { count += 30 }.harborRows() }
                    if hidden > 0 { Button("\(hidden) more in other languages") { language = nil }.harborRows() }
                } header: {
                    if hasStremio { SettingsHeader("Made for other apps") } else { Text(rows.count == 1 ? "1 addon" : "\(rows.count) addons").textCase(nil) }
                }
            }
            if lists.loading { waiting } else if rows.isEmpty, hidden == 0, failures.isEmpty, !hasStremio || model.phase == .loaded && model.items.isEmpty {
                Section { Text("Nothing here matches.").foregroundStyle(Color.inkMuted) }.harborRows()
            }
        }
    }

    private var waiting: some View {
        Section { ForEach(0..<3, id: \.self) { _ in DirectoryRowSkeleton().harborRows() } }.accessibilityLabel("Loading")
    }

    @ViewBuilder private var failureLine: some View {
        let names = failures
        if !names.isEmpty, !lists.loading {
            Section {
                HStack(spacing: 12) {
                    Text("\(names.formatted(.list(type: .and))) did not answer.").font(.footnote).foregroundStyle(Color.inkMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Try again") { Task { await again() } }.readingSmallButton()
                }
            }
            .harborRows()
        }
    }

    private func configure(_ addon: StremioCommunityAddon) {
        if let raw = addon.configureUrl, let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            configureTarget = ConfigureTarget(url: url, name: addon.manifest.name)
        } else {
            configureTarget = ConfigureTarget(transportUrl: addon.manifestUrl, name: addon.manifest.name)
        }
    }

    private func install(_ addon: StremioCommunityAddon) {
        guard !installing.contains(addon.id) else { return }
        installing.insert(addon.id)
        Task {
            defer { installing.remove(addon.id) }
            do {
                try await store.install(from: addon.manifestUrl)
                Haptics.success()
            } catch {
                Haptics.warn()
                alertMessage = "\(addon.manifest.name): \(ManageError.describe(error, addon: true))"
            }
        }
    }
}

private struct CommunityAddonRow: View {
    let addon: StremioCommunityAddon
    let showsRecent: Bool
    let isInstalled: Bool
    let isInstalling: Bool
    let onOpen: () -> Void
    let onInstall: () -> Void
    let onConfigure: () -> Void

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        let recent = showsRecent ? (addon.recentStars ?? 0) : 0
        let host = URL(string: addon.manifestUrl)?.host ?? "v\(addon.manifest.version)"
        return StudioAddonListing(manifest: addon.manifest,
                                  caption: recent > 0 ? "\(recent) new · \(host)"
                                      : addon.stars > 0 ? "\(addon.stars.formatted(.number.notation(.compactName))) · \(host)" : host,
                                  captionSymbol: recent > 0 || addon.stars > 0 ? "star" : nil,
                                  captionLabel: recent > 0 ? "\(recent) new stars, \(host)" : addon.stars > 0 ? "\(addon.stars) stars, \(host)" : nil,
                                  isInstalled: isInstalled, isInstalling: isInstalling,
                                  onOpen: onOpen, onInstall: onInstall, onConfigure: onConfigure)
    }

    private var classic: some View {
        HStack(alignment: .center, spacing: 10) {
            Button(action: onOpen) {
                HStack(alignment: .top, spacing: 12) {
                    AddonLogo(manifest: addon.manifest, size: 46)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(addon.manifest.name).font(.headline).foregroundStyle(Color.ink).lineLimit(1)
                            starLabel
                        }
                        if let d = addon.manifest.description, !d.isEmpty {
                            Text(d).font(.footnote).foregroundStyle(Color.inkMuted).lineLimit(2)
                        }
                        CapabilityBadges(manifest: addon.manifest)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressScale)
            .accessibilityHint("Shows details")

            action
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var starLabel: some View {
        if showsRecent, let recent = addon.recentStars, recent > 0 {
            Label("+\(recent)", systemImage: "arrow.up.right")
                .font(.caption.weight(.semibold)).foregroundStyle(Color.success)
                .labelStyle(.titleAndIcon).fixedSize()
                .accessibilityLabel("\(recent) new stars")
        } else if addon.stars > 0 {
            Label(addon.stars.formatted(.number.notation(.compactName)), systemImage: "star.fill")
                .font(.caption.weight(.semibold)).foregroundStyle(Color.harborGold)
                .labelStyle(.titleAndIcon).fixedSize()
                .accessibilityLabel("\(addon.stars) stars")
        }
    }

    @ViewBuilder
    private var action: some View {
        if isInstalled {
            Label("Installed", systemImage: "checkmark")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.inkSubtle)
                .labelStyle(.titleAndIcon)
                .fixedSize()
        } else if isInstalling {
            ProgressView().frame(width: 76, height: 44).accessibilityLabel("Installing")
        } else if addon.manifest.needsConfiguration {
            pill("Configure", filled: false, action: onConfigure)
                .accessibilityHint("Opens this addon's setup page")
        } else {
            pill("Install", filled: true, action: onInstall)
        }
    }

    private func pill(_ title: String, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(filled ? Color.onAccent : Color.accent)
                .padding(.horizontal, 14)
                .frame(minHeight: 34)
                .background(filled ? AnyShapeStyle(Color.accent) : AnyShapeStyle(Color.accentSoft), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressScale)
        .fixedSize()
        .accessibilityLabel("\(title) \(addon.manifest.name)")
    }
}
