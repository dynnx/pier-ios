import SwiftUI

extension ForeignEntry {
    /// What it adds, in a word or two.
    var brings: String {
        switch kind {
        case .manga: "Manga"
        case .novels: "Novels"
        default: format == "seanime-torrent" ? "Anime torrents" : animeOnly ? "Anime" : "Films and shows"
        }
    }
    /// Lists give languages as codes or in words.
    var languages: [String] {
        lang.map { l in
            let code = l.replacingOccurrences(of: "_", with: "-")
            if ["all", "multi"].contains(code.lowercased()) { return "Multiple languages" }
            return l.count <= 3 || code.contains("-") ? MangaFormat.languageName(code) : l
        }
    }
    var languageName: String? { languages.prefix(3).joined(separator: ", ").nilIfEmpty }
    var about: String {
        [brings, languageName, author?.nilIfEmpty.map { "by " + $0 }, version.nilIfEmpty.map { "v" + $0 }].compactMap { $0 }.joined(separator: " · ")
    }
}

/// An extension from another app in the list of added ones.
struct ForeignAddonRow: View {
    let addon: ForeignAddon
    let isBusy: Bool
    var update: () -> Void

    var body: some View {
        let store = ForeignAddons.shared, needsSetup = store.needsSetup(addon)
        ExtensionRow(icon: addon.entry.icon, name: addon.entry.name, isOn: addon.isOn,
                     detail: needsSetup ? "Needs setting up" : !addon.isOn ? "Off" : addon.isPaused ? "Paused after several failures" : addon.entry.about,
                     isUrgent: addon.isOn && (needsSetup || addon.isPaused), hasUpdate: addon.update != nil, isBusy: isBusy, update: update)
    }
}
struct ExtensionRow: View {
    var icon: String?
    var name: String
    var isOn: Bool
    var detail: String
    var isUrgent = false
    var hasUpdate = false
    var isBusy = false
    var update: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            MangaExtensionIcon(url: icon)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 16, weight: .medium)).foregroundStyle(isOn ? Color.ink : Color.inkSubtle)
                Text(detail).font(.system(size: 13)).foregroundStyle(isUrgent ? Color.accent : Color.inkSubtle).lineLimit(1)
            }
            Spacer(minLength: 8)
            if hasUpdate {
                Button(action: update) { if isBusy { ProgressView() } else { Text("Update") } }.readingSmallButton()
            }
        }
    }
}

/// One extension from another app: its state, its own settings, and removal.
struct ForeignAddonDetail: View {
    let id: String
    @State private var values: [String: ForeignJSON] = [:]
    @State private var isUpdating = false
    @State private var failure: String?
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss
    private let store = ForeignAddons.shared

    var body: some View {
        if let a = store.addon(id) {
            Form {
                Section {
                    HStack(spacing: 12) {
                        MangaExtensionIcon(url: a.entry.icon)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(a.entry.name).font(.headline).foregroundStyle(Color.ink)
                            Text(a.entry.about).font(.footnote).foregroundStyle(Color.inkMuted)
                        }
                    }
                    if let d = a.entry.description?.nilIfEmpty { Text(d).font(.subheadline).foregroundStyle(Color.inkMuted) }
                    if a.entry.format == "seanime-torrent" {
                        Text("It finds torrents. They play through your debrid account, or on this device without one.").font(.footnote).foregroundStyle(Color.inkMuted)
                    }
                    Toggle("Use this extension", isOn: Binding(get: { a.isOn }, set: { store.setOn(id, $0) }))
                    if a.kind == .manga { SourceHoldsPicker(sourceID: ForeignAddons.mangaPrefix + a.id) }
                    if a.isPaused {
                        StatusLine(kind: .failure, text: "It failed several times in a row, so Pier stopped asking it.")
                        Button("Try again") { store.tryAgain(id) }
                    }
                    if let problem = a.lastProblem { Text("Last problem: \(problem)").font(.footnote).foregroundStyle(Color.inkMuted).lineLimit(6) }
                }
                .readingRows()
                if a.update != nil || failure != nil {
                    Section {
                        if let version = a.update {
                            Button { update() } label: { HStack { Text("Update to v\(version)"); if isUpdating { Spacer(); ProgressView() } } }.disabled(isUpdating)
                        }
                        if let failure { StatusLine(kind: .failure, text: failure) }
                    }
                    .readingRows()
                }
                if !a.fields.isEmpty {
                    Section {
                        ForEach(a.fields) { field($0) }
                    } header: {
                        SettingsHeader("Settings")
                    } footer: {
                        Text("These are given to the extension, so only enter what its author asks for.")
                    }
                    .readingRows()
                }
                Section {
                    Button("Remove extension", role: .destructive) { dismiss(); store.remove(id) }
                } footer: {
                    Text((a.home.map { "Added from \($0)\n\n" } ?? "") + (a.kind == .streams ? "Your library and history stay." : "What you follow, your history and your place stay."))
                }
                .readingRows()
            }
            .formStyle(.grouped)
            .harborList()
            .navigationTitle(a.entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                if !values.isEmpty, values != store.values(a) {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Save") { Haptics.success(); focused = false; store.setValues(id, values) }.fontWeight(.semibold)
                    }
                }
            }
            .onAppear { if values.isEmpty { values = store.values(a) } }
        }
    }

    private func update() {
        isUpdating = true
        failure = nil
        Task {
            do { try await store.update(id); Haptics.success() } catch { failure = error.localizedDescription }
            if let a = store.addon(id) { values = store.values(a).merging(values) { $1 } }
            isUpdating = false
        }
    }

    @ViewBuilder
    private func field(_ f: ForeignField) -> some View {
        let text = Binding(get: { (values[f.key] ?? f.defaultValue).text ?? "" }, set: { values[f.key] = .string($0) })
        VStack(alignment: .leading, spacing: 4) {
            switch f.type {
            case .toggle:
                Toggle(f.label, isOn: Binding(get: { (values[f.key] ?? f.defaultValue).isTrue }, set: { values[f.key] = .bool($0) }))
            case .select:
                Picker(f.label, selection: text) {
                    ForEach(f.options ?? [], id: \.value) { Text($0.label).tag($0.value) }
                    if f.options?.contains(where: { $0.value == text.wrappedValue }) != true { Text("Choose").tag(text.wrappedValue) }
                }
            case .text:
                Text(f.label).font(.footnote).foregroundStyle(Color.inkMuted)
                Group {
                    if f.isSecret { SecureField("Not set", text: text) } else { TextField(f.defaultValue.text ?? "Not set", text: text) }
                }
                .autocorrectionDisabled().textInputAutocapitalization(.never).focused($focused)
            }
            if let d = f.description?.nilIfEmpty { Text(d).font(.footnote).foregroundStyle(Color.inkSubtle) }
        }
    }
}

/// Paste a link, agree to look there, see what there is, and add it. Takes every kind of extension Harbor can run.
struct ExtensionAddSheet: View {
    private enum Item: Identifiable {
        case manga(MangaExtensionManifest), foreign(ForeignEntry), site(ForeignSite.Entry)
        var id: String {
            switch self {
            case .manga(let m): "manga:" + m.id
            case .foreign(let e): e.key
            case .site(let s): "site:" + s.address
            }
        }
        var name: String {
            switch self { case .manga(let m): m.name; case .foreign(let e): e.name; case .site(let s): s.name }
        }
        var languages: [String] {
            switch self { case .manga(let m): m.languageName.map { [$0] } ?? []; case .foreign(let e): e.languages; case .site: [] }
        }
        var kind: String {
            switch self { case .manga: "Manga"; case .foreign(let e): e.brings; case .site: "Video site" }
        }
    }

    @State private var text = ""
    @State private var asking: String?
    @State private var listed: String?
    @State private var found: [Item] = []
    @State private var hiddenAdult = 0
    @State private var isLooking = false
    @State private var installing: Set<String> = []
    @State private var errors: [String: String] = [:]
    @State private var failure: String?
    @State private var filter = ""
    @State private var language: String?
    @State private var settingUp: String?
    @State private var offer: ForeignSite.Offer?
    @State private var work: Task<Void, Never>?
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss
    private let manga = MangaExtensionStore.shared
    private let foreign = ForeignAddons.shared

    private var languages: [String] { Set(found.flatMap(\.languages)).sorted() }
    private var shown: [Item] {
        let words = filter.trimmingCharacters(in: .whitespaces)
        return found.filter { item in
            (language == nil || item.languages.contains(language!)) &&
                (words.isEmpty || ([item.name, item.kind] + item.languages).contains { $0.localizedCaseInsensitiveContains(words) })
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 8) {
                        TextField("https://example.com/index.json", text: $text)
                            .font(.callout.monospaced())
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .submitLabel(.go).focused($focused).onSubmit(look)
                        PasteButton(payloadType: String.self) { strings in
                            guard let s = strings.first else { return }
                            Task { @MainActor in text = s.trimmingCharacters(in: .whitespacesAndNewlines); look() }
                        }
                        .labelStyle(.iconOnly).buttonBorderShape(.capsule).accessibilityLabel("Paste")
                    }
                    Button(action: look) {
                        HStack { Text("Continue"); if isLooking { Spacer(); ProgressView() } }
                    }
                    .disabled(isLooking || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } footer: {
                    Text("The link to an extension, or to a list of them, made for Pier (books), Seanime, Nuvio, Sora, Mangayomi, Aidoku, LNReader or Grayjay. Nothing is added until you choose it.")
                }
                .readingRows()
                if let failure { Section { StatusLine(kind: .failure, text: failure) }.readingRows() }
                if !found.isEmpty || hiddenAdult > 0 {
                    Section {
                        if found.count > 8 {
                            TextField("Search by name", text: $filter).autocorrectionDisabled()
                            if languages.count > 1 {
                                Picker("Language", selection: $language) {
                                    Text("All").tag(String?.none)
                                    ForEach(languages, id: \.self) { Text($0).tag(String?.some($0)) }
                                }
                                .pickerStyle(.menu)
                            }
                        }
                        ForEach(shown) { row($0) }
                        if shown.isEmpty, !found.isEmpty { Text("Nothing here matches.").foregroundStyle(Color.inkMuted) }
                    } header: {
                        Text(shown.count == 1 ? "1 extension" : "\(shown.count) extensions")
                    } footer: {
                        VStack(alignment: .leading, spacing: 8) {
                            if hiddenAdult > 0 { Text(hiddenAdult == 1 ? "1 adult extension is hidden." : "\(hiddenAdult) adult extensions are hidden.") }
                            Text("Written by the people named here. Add only what you trust.")
                        }
                    }
                    .readingRows()
                }
            }
            .harborList()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Add extension")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() }.fontWeight(.semibold) } }
            .onAppear { focused = found.isEmpty }
            .onDisappear { if offer == nil, settingUp == nil { work?.cancel() } }
            .alert("Look for extensions at this address?", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { address in
                Button("Continue") { read(address) }
                Button("Cancel", role: .cancel) {}
            } message: { address in
                Text("\(address)\n\nExtensions are small programs made by other people, and Pier hasn't checked these. Only continue if you trust where the link came from. You choose what is added next.")
            }
            .navigationDestination(item: $settingUp) { id in
                if foreign.addon(id) != nil { ForeignAddonDetail(id: id) } else { MangaExtensionDetail(id: id) }
            }
            .navigationDestination(isPresented: Binding(get: { offer != nil }, set: { if !$0 { offer = nil } })) {
                if let offer { VideoSiteOfferView(offer: offer) { self.offer = nil } }
            }
        }
        .tint(Color.accent)
    }

    private func row(_ item: Item) -> some View {
        HStack(alignment: .top, spacing: 12) {
            MangaExtensionIcon(url: icon(item))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.system(size: 16, weight: .medium)).foregroundStyle(Color.ink)
                Text(detail(item)).font(.system(size: 13)).foregroundStyle(Color.inkSubtle)
                if let d = about(item)?.nilIfEmpty { Text(d).font(.footnote).foregroundStyle(Color.inkMuted).lineLimit(3) }
                if let p = problem(item) { Text(p).font(.footnote).foregroundStyle(Color.inkMuted) }
                if let e = errors[item.id] { StatusLine(kind: .failure, text: e).lineLimit(5) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            button(item)
        }
        .padding(.vertical, 2)
    }
    private func icon(_ item: Item) -> String? {
        switch item { case .manga(let m): m.icon; case .foreign(let e): e.icon; case .site(let s): s.icon }
    }
    private func detail(_ item: Item) -> String {
        switch item {
        case .manga(let m): ["Manga", m.languageName, m.author.map { "by " + $0 }, m.version.nilIfEmpty.map { "v" + $0 }].compactMap { $0 }.joined(separator: " · ")
        case .foreign(let e): e.about
        case .site: item.kind
        }
    }
    private func about(_ item: Item) -> String? {
        switch item { case .manga(let m): m.description; case .foreign(let e): e.description; case .site(let s): s.about }
    }
    /// Why it can't be added here.
    private func problem(_ item: Item) -> String? {
        let locked = "Off while parental controls lock adult content."
        switch item {
        case .manga: return manga.isBlocked ? locked : nil
        case .foreign(let e): return e.problem ?? (e.kind.map(foreign.isBlocked) == true ? locked : nil)
        case .site: return VideoSites.shared.isBlocked ? locked : nil
        }
    }

    @ViewBuilder private func button(_ item: Item) -> some View {
        if installing.contains(item.id) {
            ProgressView()
        } else if problem(item) != nil {
            Text("Can't run").font(.footnote).foregroundStyle(Color.inkSubtle)
        } else {
            switch item {
            case .manga(let m):
                if manga.installed.first(where: { $0.id == m.id })?.needsSetup == true { setUp(m.id) } else if manga.isInstalled(m.id) { added } else { add(item) }
            case .foreign(let e):
                if let a = foreign.addon(e.key) { if foreign.needsSetup(a) { setUp(a.id) } else { added } } else { add(item) }
            case .site(let s):
                if VideoSites.shared.installed.contains(where: { $0.address == s.address }) { added } else { add(item) }
            }
        }
    }
    private var added: some View { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.success).accessibilityLabel("Added") }
    private func setUp(_ id: String) -> some View { Button("Set up") { settingUp = id }.readingSmallButton() }
    private func add(_ item: Item) -> some View {
        Button("Add") { install(item) }.readingSmallButton().accessibilityLabel("Add \(item.name)")
    }

    private func look() {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isLooking, !typed.isEmpty else { return }
        focused = false
        failure = nil
        // A manifest pasted as it is has no address to ask about.
        if typed.hasPrefix("{") || typed.hasPrefix("[") { return start { try await pasted(typed) } }
        Task {
            if let address = await ForeignAddons.formats.address(typed) { asking = address } else { failure = "That isn't a web address." }
        }
    }
    private func read(_ address: String) { start { try await load(address) } }
    private func start(_ job: @escaping () async throws -> Void) {
        isLooking = true
        (found, listed, hiddenAdult, filter, language, errors) = ([], nil, 0, "", nil, [:])
        work = Task {
            do { try await job() } catch { if !Task.isCancelled { failure = error.localizedDescription } }
            isLooking = false
        }
    }
    private func pasted(_ json: String) async throws { found = try await manga.lookUp(json).map(Item.manga) }

    private func load(_ address: String) async throws {
        if OfflineMode.shared.isOn { throw ForeignError(message: "Pier is in offline mode.") }
        var entries: [ForeignEntry] = [], place = address, body: String?, problem: Error?
        do {
            let there = try await ForeignAddons.formats.lookUp(address, web: ForeignAddons.webForLinks)
            (entries, place, body) = (there.entries, there.address, there.text)
        } catch { problem = error }
        var seanime: [MangaExtensionManifest] = []
        if let body, body.contains("manga-provider") || body.contains("\"urls\"") { seanime = (try? await manga.lookUp(place)) ?? [] }
        if entries.isEmpty, seanime.isEmpty, body?.isEmpty == false || address.lowercased().contains("grayjay") {
            // Lists of video sites, and the sites themselves, look like none of the others.
            do {
                switch try await VideoSites.sites.look(place, text: body, installed: VideoSites.shared.installed) {
                case .offer(let o):
                    if VideoSites.shared.isBlocked { throw ForeignError(message: "Video sites are off while parental controls lock adult content.") }
                    offer = o
                    return
                case .list(let sites): found = sites.map(Item.site)
                }
            } catch let e as ForeignError { problem = problem ?? (e.message.hasPrefix("That address is not") ? nil : e) }
        }
        guard !Task.isCancelled else { return }
        listed = place
        let adult = ParentalStore.shared.allowsAdult
        let fit = entries.filter { adult || !$0.nsfw }
        hiddenAdult = entries.count - fit.count
        found += seanime.map(Item.manga) + fit.filter { $0.problem == nil }.map(Item.foreign) + fit.filter { $0.problem != nil }.map(Item.foreign)
        if found.isEmpty, hiddenAdult == 0 { throw problem ?? ForeignError(message: "There is nothing at that link that Pier can run.") }
    }

    private func install(_ item: Item) {
        installing.insert(item.id)
        errors[item.id] = nil
        let list = listed
        Task {
            do {
                switch item {
                case .manga(let m): try await manga.install(m)
                case .foreign(let e):
                    try await foreign.add(e, from: list)
                    if let a = foreign.addon(e.key), foreign.needsSetup(a) { settingUp = a.id }
                case .site(let s):
                    if case .offer(let o) = try await VideoSites.sites.look(s.address, installed: VideoSites.shared.installed) { offer = o }
                    else { throw ForeignError(message: "That address is not a video site.") }
                }
                if case .site = item {} else { Haptics.success() }
            } catch { errors[item.id] = error.localizedDescription }
            installing.remove(item.id)
        }
    }
}
