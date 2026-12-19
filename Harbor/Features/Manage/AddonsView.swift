import SwiftUI

/// Loads and holds the community directory for the Discover tab.
@MainActor
@Observable
final class AddonDirectoryModel {
    enum Phase { case idle, loading, loaded, failed }
    private(set) var entries: [AddonStore.DirectoryEntry] = []
    private(set) var phase: Phase = .idle

    func load(force: Bool = false) async {
        guard phase != .loading, force || entries.isEmpty else { return }
        if entries.isEmpty { phase = .loading }
        let result = await AddonStore.shared.fetchDirectory()
        if result.isEmpty {
            if entries.isEmpty { phase = .failed }
        } else {
            entries = result
            phase = .loaded
        }
    }
}

/// Addons: what's installed (in priority order) and the store.
struct AddonsView: View {
    enum Segment: String, CaseIterable, Identifiable {
        case installed = "Installed", discover = "Discover"
        var id: String { rawValue }
    }

    @State private var segment: Segment
    @State private var directory = AddonDirectoryModel()
    @State private var editMode: EditMode = .inactive
    @State private var query = ""
    @State private var category: AddonCategory = .all
    @State private var installing: Set<String> = []
    @State private var showAddURL = false
    @State private var configureTarget: ConfigureTarget?
    @State private var preview: InstallLink?
    @State private var alertMessage: String?
    @State private var installedCategory: AddonCategory = .all
    @State private var orderNext = false
    @State private var showCommunity = false
    @State private var showExtensions = false
    @State private var installer = CommunityInstaller()

    private var store: AddonStore { AddonStore.shared }
    private var settings: AppSettings { AppSettings.shared }

    init(initialSegment: Segment = .installed) {
        _segment = State(initialValue: initialSegment)
    }

    var body: some View {
        page
            .environment(\.editMode, $editMode)
            .scrollDismissesKeyboard(.immediately)
            .refreshable {
                if segment == .installed { await store.refreshManifests() } else { await directory.load(force: true) }
            }
            .task(id: segment) {
                if segment == .discover { await directory.load() }
            }
            .task(id: query.isEmpty) {
                if !query.isEmpty, !OfflineMode.shared.isOn { await CommunityLists.shared.load() }
            }
            .communityInstalls(installer)
            .onChange(of: segment) { _, _ in
                withAnimation(.harbor()) { editMode = orderNext ? .active : .inactive }
                orderNext = false
            }
            .sheet(isPresented: $showAddURL) { AddonURLSheet() }
            .sheet(item: $configureTarget) { AddonConfigureView(configureURL: $0.url, name: $0.name) }
            .sheet(item: $preview) { AddonInstallSheet(url: $0.url) }
            .alert("Couldn't install addon", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
    }

    @ViewBuilder
    private var page: some View {
        if Studio.on { studio } else { classic }
    }

    private var classic: some View {
        List {
            Section {
                HarborSegments("Section", selection: $segment, options: Segment.allCases.map { ($0, $0.rawValue) })
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)

                addByURLRow
                communityRow
                extensionsRow
                worksWithRow
            }
            .listSectionSpacing(14)

            switch segment {
            case .installed: installedSection
            case .discover: discoverSections
            }
        }
        .listStyle(.insetGrouped)
        .harborList()
        .navigationTitle("Addons")
        .toolbar { toolbar }
    }

    // MARK: Studio

    private var studio: some View {
        List {
            Section {
                studioHeader
                StudioTabs(options: [(Segment.installed, "Installed"), (Segment.discover, "Browse")], selection: $segment, inset: 0)
                    .padding(.bottom, 24) // clear of the group's rounded corners, which would cut the line
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            .listSectionSpacing(0)

            switch segment {
            case .installed: studioInstalled
            case .discover: studioBrowse
            }
        }
        .listStyle(.insetGrouped)
        .harborList()
        .contentMargins(.top, 4, for: .scrollContent)
        .studioBarTitle("Addons")
        .toolbar {
            // The header can be out of sight while the list is being ordered.
            if editMode.isEditing {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { setOrdering(false) } label: { Image(systemName: "checkmark") }
                        .accessibilityLabel("Finish changing the order")
                }
            }
        }
        .navigationDestination(isPresented: $showCommunity) { CommunityAddonsView() }
        .navigationDestination(isPresented: $showExtensions) { MangaExtensionsView() }
    }

    private var studioHeader: some View {
        StudioPageHeader(title: "Addons", count: store.addons.count) {
            if editMode.isEditing {
                Button("Done") { setOrdering(false) }.buttonStyle(.studio(.primary, size: .small))
            } else {
                Menu { studioMenu } label: { StudioIcon(symbol: "ellipsis") }
                    .accessibilityLabel("More")
                Button { showAddURL = true } label: { HStack(spacing: 6) { Image(systemName: "plus"); Text("Add") } }
                    .buttonStyle(.studio(.primary, size: .small))
                    .accessibilityLabel("Add addon by URL")
            }
        }
        .studioHeaderRow()
        .moveDisabled(true)
    }

    @ViewBuilder
    private var studioMenu: some View {
        Button { showAddURL = true } label: { Label("Add by URL", systemImage: "link") }
        if store.addons.count > 1 {
            Button { setOrdering(true) } label: { Label("Change the order", systemImage: "arrow.up.arrow.down") }
        }
        Button { Task { await store.refreshManifests() } } label: { Label("Check for updates", systemImage: "arrow.clockwise") }
            .disabled(store.isRefreshing)
        Divider()
        Button { showCommunity = true } label: { Label("Community addons", systemImage: "square.grid.2x2") }
        Button { showExtensions = true } label: { Label("Extensions from other apps", systemImage: "puzzlepiece.extension") }
    }

    private func setOrdering(_ on: Bool) {
        Haptics.select()
        installedCategory = .all
        if on, segment != .installed {
            orderNext = true   // switching the tab ends ordering, so it starts from there
            withAnimation(.studioBase) { segment = .installed }
        } else {
            withAnimation(.harbor()) { editMode = on ? .active : .inactive }
        }
    }

    /// Only the kinds that something installed belongs to.
    private var installedCategories: [AddonCategory] {
        AddonCategory.allCases.filter { c in c == .all || store.addons.contains { c.matches($0.manifest) } }
    }

    /// The chosen kind. Without its chip on screen everything shows, so no addon gets stuck behind a filter.
    private var shownCategory: AddonCategory {
        store.addons.count > 3 && installedCategories.contains(installedCategory) ? installedCategory : .all
    }

    @ViewBuilder
    private var studioInstalled: some View {
        if store.addons.count > 3, !editMode.isEditing {
            Section {
                AddonChipRow(categories: installedCategories, selection: Binding(get: { shownCategory }, set: { installedCategory = $0 }))
            }
            .listSectionSpacing(14)
        }
        Section {
            ForEach(store.addons.filter { shownCategory.matches($0.manifest) }) { addon in
                NavigationLink {
                    AddonDetailView(addon: addon)
                } label: {
                    InstalledAddonRow(addon: addon)
                }
                .harborRows()
                .moveDisabled(shownCategory != .all)
                .swipeActions(edge: .leading) { offButton(addon) }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if !addon.isProtected {
                        Button(role: .destructive) { remove(addon) } label: { Label("Remove", systemImage: "trash") }
                    }
                }
            }
            .onMove { if shownCategory == .all { store.move(from: $0, to: $1) } }
        } footer: {
            Text("Order is priority. Addons higher in the list are asked first, and their results lead when Respect addon order is on in Settings. Choose Change the order in the menu to drag them into place.")
        }
        studioPlaces
    }

    @ViewBuilder
    private func offButton(_ addon: Addon) -> some View {
        if !addon.isProtected {
            let isOff = store.isOff(addon)
            Button {
                Haptics.select()
                withAnimation(.harbor()) { store.setOff(!isOff, addon) }
            } label: { Label(isOff ? "Turn on" : "Turn off", systemImage: isOff ? "power.circle.fill" : "power") }
            .tint(Color.gray)
        }
    }

    private func remove(_ addon: Addon) {
        Haptics.warn()
        withAnimation(.harbor()) { store.remove(addon) }
    }

    @ViewBuilder
    private var studioBrowse: some View {
        studioPlaces
        discoverSections
    }

    /// The other places addons come from.
    private var studioPlaces: some View {
        Section {
            NavigationLink { CommunityAddonsView() } label: {
                SettingsLinkLabel(title: "Community addons", detail: "For films, anime, manga, comics, books and video sites", symbol: "square.grid.2x2")
            }
            .moveDisabled(true)
            NavigationLink { MangaExtensionsView() } label: {
                SettingsLinkLabel(title: "Extensions from other apps", detail: "The ones you added, and adding one by link",
                                  symbol: "puzzlepiece.extension")
            }
            .moveDisabled(true)
            NavigationLink { WorksWithView() } label: {
                SettingsLinkLabel(title: "What works with Pier", detail: "Every app whose addons or library you can use here",
                                  symbol: "info.circle")
            }
            .moveDisabled(true)
        }
        .harborRows()
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button { showAddURL = true } label: { Image(systemName: "plus") }
                .accessibilityLabel("Add addon by URL")
        }
        if segment == .installed, store.addons.count > 1 {
            ToolbarItem(placement: .topBarLeading) {
                Button(editMode.isEditing ? "Done" : "Edit") {
                    withAnimation(.harbor()) { editMode = editMode.isEditing ? .inactive : .active }
                }
                .fontWeight(editMode.isEditing ? .semibold : .regular)
            }
        }
    }

    private var addByURLRow: some View {
        Button { showAddURL = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "link.badge.plus")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.onAccent)
                    .frame(width: 40, height: 40)
                    .background(Color.accent, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Add by URL").font(.headline).foregroundStyle(Color.ink)
                    Text("Paste a manifest, stremio:// or configure link")
                        .font(.footnote).foregroundStyle(Color.inkMuted)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold)).foregroundStyle(Color.inkSubtle)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressScale)
        .harborRows()
        .moveDisabled(true)
    }

    /// Opens the community store (stremio-addons.net): top, trending and new addons with search and categories.
    private var communityRow: some View {
        NavigationLink {
            CommunityAddonsView()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.accent)
                    .frame(width: 40, height: 40)
                    .background(Color.accentSoft, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Browse community addons").font(.headline).foregroundStyle(Color.ink)
                    Text("For films, anime, manga, comics, books and video sites")
                        .font(.footnote).foregroundStyle(Color.inkMuted)
                }
            }
            .padding(.vertical, 4)
        }
        .harborRows()
        .moveDisabled(true)
    }

    private var worksWithRow: some View {
        NavigationLink("What works with Pier") { WorksWithView() }
            .font(.headline).foregroundStyle(Color.ink)
            .harborRows()
            .moveDisabled(true)
    }

    private var extensionsRow: some View {
        NavigationLink {
            MangaExtensionsView()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "puzzlepiece.extension.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.accent)
                    .frame(width: 40, height: 40)
                    .background(Color.accentSoft, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Extensions from other apps").font(.headline).foregroundStyle(Color.ink)
                    Text("The ones you added, and adding one by link")
                        .font(.footnote).foregroundStyle(Color.inkMuted)
                }
            }
            .padding(.vertical, 4)
        }
        .harborRows()
        .moveDisabled(true)
    }

    // MARK: Installed

    private var installedSection: some View {
        Section {
            ForEach(store.addons) { addon in
                NavigationLink {
                    AddonDetailView(addon: addon)
                } label: {
                    InstalledAddonRow(addon: addon)
                }
                .harborRows()
                .swipeActions(edge: .leading) { offButton(addon) }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if !addon.isProtected {
                        Button(role: .destructive) {
                            Haptics.warn()
                            withAnimation(.harbor()) { store.remove(addon) }
                        } label: {
                            Label("Remove", systemImage: "trash")
                        }
                    }
                }
            }
            .onMove { store.move(from: $0, to: $1) }
        } header: {
            SettingsHeader("\(store.addons.count) installed")
        } footer: {
            Text("Order is priority. Addons higher in the list are asked first, and their results lead when Respect addon order is on in Settings. Tap Edit to drag them into place.")
        }
    }

    // MARK: Discover

    private var visibleEntries: [AddonStore.DirectoryEntry] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let hideAdult = !ParentalStore.shared.allowsAdult
        return directory.entries.filter { e in
            if hideAdult, e.manifest.isAdult { return false }
            guard category.matches(e.manifest) else { return false }
            guard !q.isEmpty else { return true }
            return e.manifest.name.lowercased().contains(q)
                || (e.manifest.description?.lowercased().contains(q) ?? false)
                || e.transportUrl.lowercased().contains(q)
        }
    }

    /// The same search in the public lists for the other apps.
    private var otherMatches: [CommunityAddon] {
        guard category == .all, !query.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        return CommunityLists.shared.search(query, kind: nil, language: CommunityLists.mine, adult: ParentalStore.shared.allowsAdult)
            .filter { !$0.kinds.allSatisfy(\.isBlocked) }
    }

    @ViewBuilder
    private func otherSection(_ others: [CommunityAddon]) -> some View {
        if !others.isEmpty {
            Section {
                ForEach(others.prefix(8)) { CommunityListRow(addon: $0, installer: installer) }
                if others.count > 8 { NavigationLink("See all \(others.count)") { CommunityAddonsView(search: query) }.harborRows() }
            } header: {
                SettingsHeader("Made for other apps")
            } footer: {
                Text("Made by other people, not by Pier.")
            }
        }
    }

    @ViewBuilder
    private var discoverSections: some View {
        let others = otherMatches
        Section {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.inkSubtle).accessibilityHidden(true)
                TextField("Search addons", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Color.inkSubtle)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .frame(minHeight: 44)
            .harborRows()

            if !Studio.on { AddonChipRow(categories: AddonCategory.allCases, selection: $category) }
        }
        .listSectionSpacing(Studio.on ? 14 : 18)

        if Studio.on {
            Section { AddonChipRow(categories: AddonCategory.allCases, selection: $category) }
                .listSectionSpacing(14)
        }

        switch directory.phase {
        case .idle, .loading:
            Section {
                ForEach(0..<8, id: \.self) { _ in DirectoryRowSkeleton().harborRows() }
            }
            .accessibilityLabel("Loading the addon directory")
        case .failed:
            Section {
                EmptyStateView(symbol: "wifi.exclamationmark", title: "The directory didn't load",
                               message: "Pier couldn't reach the Stremio addon directory. Check your connection and try again. You can still add an addon by URL.",
                               actionTitle: "Try again") {
                    Task { await directory.load(force: true) }
                }
                .padding(.vertical, 28)
                .listRowBackground(Color.clear)
            }
        case .loaded:
            let entries = visibleEntries
            if entries.isEmpty, !others.isEmpty {
            } else if entries.isEmpty {
                Section {
                    EmptyStateView(symbol: "magnifyingglass", title: "No addons match",
                                   message: query.isEmpty ? "Nothing in this category yet. Try another filter."
                                       : "Nothing in the directory matches \u{201C}\(query)\u{201D}. If you have the addon's link, add it by URL.")
                        .padding(.vertical, 28)
                        .listRowBackground(Color.clear)
                }
            } else {
                Section {
                    ForEach(entries) { entry in
                        DirectoryRow(entry: entry,
                                     isInstalled: store.isInstalled(entry.transportUrl) || store.isInstalled(manifestId: entry.manifest.id),
                                     isInstalling: installing.contains(entry.id),
                                     onOpen: { preview = InstallLink(url: entry.transportUrl) },
                                     onInstall: { install(entry) },
                                     onConfigure: { configureTarget = ConfigureTarget(transportUrl: entry.transportUrl, name: entry.manifest.name) })
                            .harborRows()
                    }
                } header: {
                    if Studio.on {
                        Text("\(entries.count) \(entries.count == 1 ? "addon" : "addons")").textCase(nil)
                            .font(.studio(Studio.metaSize)).foregroundStyle(Color.inkSubtle)
                    } else {
                        Text("\(entries.count) \(entries.count == 1 ? "addon" : "addons")")
                    }
                } footer: {
                    Text("This is the public Stremio community directory. Pier doesn't vet, host or endorse these addons or what they provide.")
                }
            }
        }
        otherSection(others)
    }

    private func install(_ entry: AddonStore.DirectoryEntry) {
        guard !installing.contains(entry.id) else { return }
        installing.insert(entry.id)
        Task {
            defer { installing.remove(entry.id) }
            do {
                try await store.install(from: entry.transportUrl)
                Haptics.success()
            } catch {
                Haptics.warn()
                alertMessage = "\(entry.manifest.name): \(ManageError.describe(error, addon: true))"
            }
        }
    }
}

/// The kinds of addon as chips, on the page itself.
private struct AddonChipRow: View {
    let categories: [AddonCategory]
    @Binding var selection: AddonCategory

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(categories) { c in
                    Chip(title: c.title, isSelected: selection == c) {
                        withAnimation(.harbor()) { selection = c }
                    }
                }
            }
            .padding(.horizontal, Studio.on ? 0 : Spacing.page)
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }
}

// MARK: - Studio parts

/// An addon's logo without the edge the classic look draws around it.
struct StudioAddonLogo: View {
    let manifest: AddonManifest
    var size: CGFloat = 44

    var body: some View {
        RemoteImage(manifest.logo, contentMode: .fit, maxPoints: size) {
            ZStack {
                Color.elevated
                Text(String(manifest.name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased())
                    .font(.studio(size * 0.4, .semibold)).foregroundStyle(Color.inkMuted)
            }
        }
        .frame(width: size, height: size)
        .background(Color.elevated)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// What an addon offers, as small quiet tags.
struct StudioAddonTags: View {
    let manifest: AddonManifest

    private var words: [String] {
        manifest.capabilities.map(\.title) + (manifest.usesP2P ? ["P2P"] : []) + (manifest.isAdult ? ["18+"] : [])
    }

    var body: some View {
        if !words.isEmpty {
            FlowLayout(spacing: 5) {
                ForEach(words, id: \.self) { word in
                    Text(word).font(.studio(Studio.microSize, .medium)).foregroundStyle(Color.inkMuted)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Color.elevated, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Provides " + ListFormatter.localizedString(byJoining: words))
        }
    }
}

/// The reminder that addons come from other people, as plain small text.
struct StudioAddonNote: View {
    var body: some View {
        Text("Addons are made and run by third parties. Pier doesn't vet, host or control what they provide. Only install addons you trust and sources you're authorised to use.")
            .font(.studio(Studio.metaSize)).foregroundStyle(Color.inkSubtle)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// An addon you can add: logo, name, a grey line, two lines of what it does, and a dark pill.
struct StudioAddonListing: View {
    let manifest: AddonManifest
    let caption: String
    var captionSymbol: String? = nil
    var captionLabel: String? = nil
    let isInstalled: Bool
    let isInstalling: Bool
    let onOpen: () -> Void
    let onInstall: () -> Void
    let onConfigure: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button(action: onOpen) { info }
                .buttonStyle(StudioDimStyle())
                .accessibilityHint("Shows details")
            action
        }
        .padding(.vertical, 6)
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                StudioAddonLogo(manifest: manifest)
                VStack(alignment: .leading, spacing: 2) {
                    Text(manifest.name).font(.studio(16, .medium)).foregroundStyle(Color.ink).lineLimit(1)
                    HStack(spacing: 4) {
                        if let captionSymbol { Image(systemName: captionSymbol).font(.system(size: 10)).accessibilityHidden(true) }
                        Text(caption).lineLimit(1).truncationMode(.middle)
                    }
                    .font(.studio(Studio.metaSize)).foregroundStyle(Color.inkSubtle)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(captionLabel ?? caption)
                }
            }
            if let d = manifest.description, !d.isEmpty {
                Text(d).font(.studio(Studio.metaSize)).foregroundStyle(Color.inkMuted).lineLimit(2).multilineTextAlignment(.leading)
            }
            StudioAddonTags(manifest: manifest)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var action: some View {
        if isInstalled {
            Text("Installed").font(.studio(Studio.metaSize, .medium)).foregroundStyle(Color.inkSubtle)
                .fixedSize().frame(minHeight: 44)
        } else if isInstalling {
            ProgressView().frame(width: 76, height: 44).accessibilityLabel("Installing")
        } else if manifest.needsConfiguration {
            pill("Configure", action: onConfigure).accessibilityHint("Opens this addon's setup page")
        } else {
            pill("Install", action: onInstall)
        }
    }

    private func pill(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.studio(.secondary, size: .small))
            .fixedSize()
            .frame(minHeight: 44)
            .accessibilityLabel("\(title) \(manifest.name)")
    }
}

// MARK: - Rows

struct InstalledAddonRow: View {
    let addon: Addon
    private var isOff: Bool { AddonStore.shared.isOff(addon) }

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                StudioAddonLogo(manifest: addon.manifest)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(addon.manifest.name).font(.studio(16, .medium)).foregroundStyle(Color.ink).lineLimit(1)
                        if addon.isProtected {
                            Image(systemName: "lock").font(.system(size: 11)).foregroundStyle(Color.inkSubtle)
                                .accessibilityLabel("Built in")
                        }
                    }
                    Text("v\(addon.manifest.version) · \(addon.host)")
                        .font(.studio(Studio.metaSize)).foregroundStyle(Color.inkSubtle).lineLimit(1).truncationMode(.middle)
                }
                if isOff {
                    Spacer(minLength: 0)
                    Text("Off").font(.studio(Studio.metaSize, .medium)).foregroundStyle(Color.inkMuted)
                }
            }
            .opacity(isOff ? 0.6 : 1)
            if let d = addon.manifest.description, !d.isEmpty {
                Text(d).font(.studio(Studio.metaSize)).foregroundStyle(Color.inkMuted).lineLimit(2)
            }
            StudioAddonTags(manifest: addon.manifest)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private var classic: some View {
        HStack(alignment: .top, spacing: 12) {
            AddonLogo(manifest: addon.manifest, size: 46)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(addon.manifest.name).font(.headline).foregroundStyle(Color.ink).lineLimit(1)
                    Text("v\(addon.manifest.version)").font(.caption).foregroundStyle(Color.inkSubtle).lineLimit(1)
                    if isOff { Text("Off").font(.caption.weight(.semibold)).foregroundStyle(Color.inkMuted) }
                    if addon.isProtected {
                        Image(systemName: "lock.fill").font(.caption2).foregroundStyle(Color.inkSubtle)
                            .accessibilityLabel("Built in")
                    }
                }
                CapabilityBadges(manifest: addon.manifest)
                Text(addon.host).font(.caption).foregroundStyle(Color.inkSubtle).lineLimit(1).truncationMode(.middle)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

struct DirectoryRow: View {
    let entry: AddonStore.DirectoryEntry
    let isInstalled: Bool
    let isInstalling: Bool
    let onOpen: () -> Void
    let onInstall: () -> Void
    let onConfigure: () -> Void

    var body: some View {
        if Studio.on {
            StudioAddonListing(manifest: entry.manifest, caption: URL(string: entry.transportUrl)?.host ?? "v\(entry.manifest.version)",
                               isInstalled: isInstalled, isInstalling: isInstalling,
                               onOpen: onOpen, onInstall: onInstall, onConfigure: onConfigure)
        } else {
            classic
        }
    }

    private var classic: some View {
        HStack(alignment: .center, spacing: 10) {
            Button(action: onOpen) {
                HStack(alignment: .top, spacing: 12) {
                    AddonLogo(manifest: entry.manifest, size: 46)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.manifest.name).font(.headline).foregroundStyle(Color.ink).lineLimit(1)
                        if let d = entry.manifest.description, !d.isEmpty {
                            Text(d).font(.footnote).foregroundStyle(Color.inkMuted).lineLimit(2)
                        }
                        CapabilityBadges(manifest: entry.manifest)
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
    private var action: some View {
        if isInstalled {
            Label("Installed", systemImage: "checkmark")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.inkSubtle)
                .labelStyle(.titleAndIcon)
                .fixedSize()
        } else if isInstalling {
            ProgressView().frame(width: 76, height: 44).accessibilityLabel("Installing")
        } else if entry.manifest.needsConfiguration {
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
        .accessibilityLabel("\(title) \(entry.manifest.name)")
    }
}

struct DirectoryRowSkeleton: View {
    var body: some View {
        HStack(spacing: 12) {
            Skeleton(radius: 11).frame(width: 46, height: 46)
            VStack(alignment: .leading, spacing: 7) {
                Skeleton(radius: 4).frame(width: 140, height: 13)
                Skeleton(radius: 4).frame(height: 11)
                Skeleton(radius: 4).frame(width: 90, height: 11)
            }
            Skeleton(radius: 17).frame(width: 70, height: 34)
        }
        .padding(.vertical, 6)
    }
}
