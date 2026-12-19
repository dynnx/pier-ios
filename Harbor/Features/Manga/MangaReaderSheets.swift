import SwiftUI

/// How pages look and turn. Layout is kept per title, the rest for every title.
struct MangaReaderSettingsSheet: View {
    @Bindable var model: MangaReaderModel
    @Environment(\.dismiss) private var dismiss
    private let store = MangaStore.shared

    private func time(_ key: WritableKeyPath<MangaReaderPrefs, Int>) -> Binding<Date> {
        Binding(get: { Calendar.current.date(bySettingHour: store.prefs[keyPath: key] / 60, minute: store.prefs[keyPath: key] % 60, second: 0, of: Date()) ?? Date() },
                set: { let c = Calendar.current.dateComponents([.hour, .minute], from: $0); store.prefs[keyPath: key] = (c.hour ?? 0) * 60 + (c.minute ?? 0) })
    }

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            Form {
                Section {
                    HarborSegments("Layout", selection: Binding(get: { store.layout(for: model.manga.id) }, set: { store.setLayout($0, for: model.manga.id) }),
                                   options: [(MangaReaderMode?.none, "Auto"), (MangaReaderMode?.some(.long), "Scroll"), (MangaReaderMode?.some(.paged), "Pages")])
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                } header: {
                    SettingsHeader("Layout for this title")
                } footer: {
                    Text(store.layout(for: model.manga.id) == nil ? (model.isComic ? "Auto turns pages for comics." : "Auto scrolls webtoons and turns pages for manga.") + " Now: \(model.mode.title.lowercased())." : "Remembered for this title.")
                }
                if Studio.on {
                    Section {
                        HarborSegments("Background", selection: $store.prefs.bg, options: MangaReaderBackground.allCases.map { ($0, $0.title) })
                            .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                    } header: { SettingsHeader("Background") }
                }
                Section {
                    LabeledContent("Dim") { Slider(value: $store.prefs.dim, in: 0...1).frame(maxWidth: 200).accessibilityLabel("Dim") }
                    LabeledContent("Warmth") { Slider(value: $store.prefs.warmth, in: 0...1).frame(maxWidth: 200).accessibilityLabel("Warmth") }
                    Toggle("Inverted pages", isOn: $store.prefs.invert)
                    Toggle("Only at night", isOn: $store.prefs.nightOnly)
                    if store.prefs.nightOnly {
                        DatePicker("From", selection: time(\.nightStart), displayedComponents: .hourAndMinute)
                        DatePicker("Until", selection: time(\.nightEnd), displayedComponents: .hourAndMinute)
                    }
                } header: {
                    SettingsHeader("Comfort")
                } footer: {
                    Text("Inverted pages turn white paper black." + (store.prefs.nightOnly ? " Outside these hours pages look normal." : ""))
                }
                .readingRows()
                Section {
                    Toggle("Black and white", isOn: $store.prefs.blackAndWhite)
                    if !Studio.on {
                        Picker("Background", selection: $store.prefs.bg) {
                            ForEach(MangaReaderBackground.allCases) { Text($0.title).tag($0) }
                        }
                    }
                } header: {
                    SettingsHeader("Look")
                }
                .readingRows()
                Section {
                    if model.mode == .paged { Toggle("Crop blank borders", isOn: $store.prefs.cropMargins) }
                    if model.mode == .long {
                        Toggle("Gap between pages", isOn: $store.prefs.pageGap)
                        LabeledContent("Auto-scroll speed") {
                            Slider(value: $store.prefs.scrollSpeed, in: 20...260).frame(maxWidth: 160).accessibilityLabel("Auto-scroll speed")
                        }
                    } else {
                        if model.isComic {
                            Toggle("Read right to left", isOn: Binding(get: { model.isRTL }, set: { Comics.shared.setRightToLeft($0, for: model.manga.id) }))
                        } else { Toggle("Read right to left", isOn: $store.prefs.rtl) }
                        Toggle("Two pages when sideways", isOn: $store.prefs.spreads)
                        if store.prefs.spreads {
                            Toggle("Cover on its own", isOn: $store.prefs.singleCover)
                            if !model.isComic { Toggle("Wide pages on their own", isOn: $store.prefs.smartSpreads) }
                        }
                    }
                    Toggle("Go on to the next chapter", isOn: $store.prefs.autoNextChapter)
                } header: {
                    SettingsHeader("Pages")
                }
                .readingRows()
                Section {
                    if UIDevice.current.userInterfaceIdiom == .phone { Toggle("Turn with the phone", isOn: $store.prefs.rotates) }
                    Toggle("Keep screen awake", isOn: $store.prefs.keepAwake)
                    Toggle("Private reading", isOn: $model.isPrivate)
                } footer: {
                    Text("Private reading lasts until you close the reader. What you read isn't kept here" + (model.isComic ? "." : " or sent to AniList or MyAnimeList."))
                }
                .readingRows()
            }
            .formStyle(.grouped)
            .harborList()
            .navigationTitle("Reader")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.fontWeight(.semibold) } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .presentationBackground(Color.canvas)
    }
}

/// Every chapter, opened at the one being read.
struct MangaReaderChaptersSheet: View {
    let model: MangaReaderModel
    var changeSource: () -> Void
    @State private var query = ""
    /// Studio keeps the bookmarks under their own tab.
    @State private var showsMarks = false
    @Environment(\.dismiss) private var dismiss
    private let store = MangaStore.shared

    var body: some View {
        let words = query.trimmingCharacters(in: .whitespaces)
        let rows = Array(model.chapters.enumerated().reversed()).filter { MangaChapterSearch.matches($0.element, words) }
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    if store.servers.count > 1, !model.isComic, !showsMarks {
                        Button { changeSource() } label: {
                            HStack {
                                Label("Source", systemImage: "books.vertical").foregroundStyle(Color.ink)
                                Spacer()
                                Text(store.server(model.manga.serverId)?.name ?? "").foregroundStyle(Color.inkMuted)
                                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.inkSubtle)
                            }
                        }
                        .harborRows()
                    }
                    let marks = store.bookmarks.filter { mark in model.chapters.contains { $0.id == mark.chapterId } }
                    if showsMarks, marks.isEmpty {
                        StudioEmpty(symbol: "bookmark", title: "No bookmarks yet", message: "The bookmark at the top of the page keeps your place here.")
                            .frame(maxWidth: .infinity).listRowBackground(Color.clear).listRowSeparator(.hidden)
                    }
                    if Studio.on ? showsMarks : words.isEmpty, !marks.isEmpty {
                        Section {
                            ForEach(marks) { mark in
                                Button {
                                    dismiss()
                                    if mark.chapterId == model.chapter?.id { model.jump(to: mark.page) }
                                    else if let i = model.chapters.firstIndex(where: { $0.id == mark.chapterId }) { Task { await model.open(i, at: mark.page) } }
                                } label: { LabeledContent(mark.chapterLabel) { Text("Page \(mark.page + 1)") }.foregroundStyle(Color.ink) }
                                .swipeActions { Button("Remove", role: .destructive) { store.removeBookmark(mark) } }
                            }
                        } header: {
                            if !Studio.on { SettingsHeader("Bookmarks") }
                        }
                        .harborRows()
                    }
                    if !showsMarks { ForEach(rows, id: \.element.id) { i, c in
                        let here = c.id == model.chapter?.id
                        Button {
                            dismiss()
                            if !here { Task { await model.open(i) } }
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(c.label).font(.system(size: 16, weight: here ? .semibold : .regular))
                                        .foregroundStyle(here ? Color.accent : store.isRead(model.manga.id, c) ? Color.inkSubtle : Color.ink)
                                    if let name = c.subtitle { Text(name).font(.system(size: 13)).foregroundStyle(Color.inkMuted).lineLimit(1) }
                                }
                                Spacer()
                                if MangaDownloads.shared.isSaved(c.id) { Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.inkSubtle).accessibilityLabel("Saved") }
                                if here { Image(systemName: "book.fill").foregroundStyle(Color.accent).accessibilityLabel("Reading") }
                            }
                        }
                        .harborRows()
                        .id(c.id)
                    } }
                }
                .harborList()
                .onAppear { if let id = model.chapter?.id { proxy.scrollTo(id, anchor: .center) } }
                .onChange(of: showsMarks) {
                    guard !showsMarks, query.isEmpty, let id = model.chapter?.id else { return }
                    Task { proxy.scrollTo(id, anchor: .center) }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if Studio.on {
                    StudioTabs(options: [(false, "Contents"), (true, "Marks")], selection: $showsMarks).padding(.top, 4).background(Color.canvas)
                }
            }
            .onChange(of: query) { if !query.isEmpty { showsMarks = false } }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Number or name")
            .keyboardType(.default)
            .navigationTitle("Chapters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.fontWeight(.semibold) } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color.canvas)
    }
}

enum MangaChapterSearch {
    /// "12" finds 12 and 12.5, not 112; anything else is looked for in the chapter's name.
    static func matches(_ c: MangaChapter, _ text: String) -> Bool {
        guard !text.isEmpty else { return true }
        if Double(text) != nil, let n = c.chapter.map(MangaFormat.number) { return n == text || n.hasPrefix(text + ".") || (text.contains(".") && n.hasPrefix(text)) }
        return (c.label + " " + (c.title ?? "")).localizedCaseInsensitiveContains(text)
    }
}

/// Goes on reading the same chapter from another source.
struct MangaReaderSourcesSheet: View {
    let model: MangaReaderModel
    @State private var sources = MangaSourcesModel()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                MangaSourcesSection(model: sources, picked: model.manga.serverId, pick: { m in
                    dismiss()
                    guard m.id != model.manga.id else { return }
                    Task { await model.move(to: m) }
                }, addSources: nil, title: model.manga.title)
                .padding(.vertical, 12)
            }
            .harborBackground()
            .navigationTitle("Read from")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.fontWeight(.semibold) } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color.canvas)
        .task {
            let tracking = MangaTracking.shared, manga = model.manga
            let listing = await tracking.listing(for: manga) ?? AniListEntry(id: 0, kind: .manga, title: manga.title, altTitles: manga.altTitles ?? [])
            await sources.load(listing, known: [manga] + (listing.id > 0 ? tracking.known(listing.id) : []))
            if listing.id > 0 { for row in sources.rows { if let hit = row.hit { tracking.attach(listing, to: hit.id) } } }
        }
    }
}
