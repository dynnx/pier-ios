import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Appearance → "Your themes": the ones brought over from other devices, read from a file, or made here.
struct CustomThemesSection: View {
    @State private var choosingFile = false
    @State private var editing: ThemeDraft?
    @State private var removing: PortableTheme?
    @State private var isReading = false
    @State private var failure: String?
    private var store: ThemeStore { .shared }

    var body: some View {
        @Bindable var store = store
        Section {
            if store.customThemes.isEmpty {
                Text("None yet. Make one here, or add a theme file exported from Pier on a computer.")
                    .font(Studio.on ? .studio(Studio.labelSize) : .subheadline).foregroundStyle(Color.inkMuted)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 10)], alignment: .leading, spacing: 10) {
                    ForEach(store.customThemes) { theme in
                        ThemeSwatchCard(title: theme.name, palette: theme.palette, isLight: theme.isLight, isSelected: store.activeID == theme.id) {
                            Haptics.select()
                            withAnimation(.harbor()) { _ = store.use(theme.id) }
                        }
                        .contextMenu {
                            Button { editing = ThemeDraft(theme) } label: { Label("Edit", systemImage: "slider.horizontal.3") }
                            Button(role: .destructive) { removing = theme } label: { Label("Delete", systemImage: "trash") }
                        }
                        .accessibilityAction(named: "Edit") { editing = ThemeDraft(theme) }
                        .accessibilityAction(named: "Delete") { removing = theme }
                    }
                }
                .padding(.vertical, 6)
            }
            Button { editing = ThemeDraft.fromCurrent() } label: { Label("Make your own", systemImage: "paintbrush") }
            Button { choosingFile = true } label: {
                HStack {
                    Label("Add from a file", systemImage: "doc.badge.plus")
                    if isReading { Spacer(); ProgressView() }
                }
            }
            .disabled(isReading)
            .fileImporter(isPresented: $choosingFile, allowedContentTypes: ThemeImport.types) { result in
                switch result {
                case .success(let url): read(url)
                case .failure(let error): failure = error.localizedDescription
                }
            }
            .sheet(item: $editing) { draft in
                NavigationStack { ThemeEditorView(draft: draft) }.presentationBackground(Color.canvas)
            }
            .alert("Delete \(removing?.name ?? "this theme")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
                Button("Delete", role: .destructive) { if let removing { withAnimation(.harbor()) { store.remove(removing.id) } }; removing = nil }
                Button("Cancel", role: .cancel) { removing = nil }
            } message: { Text("It goes away on your linked devices too.") }
            if let failure { StatusLine(kind: .failure, text: failure) }
            SettingToggle(title: "Use the same theme on all devices",
                          detail: "Follows the theme you pick on your linked devices. Turn it on there too.", isOn: $store.followsOthers)
        } header: {
            SettingsHeader("Your themes")
        } footer: {
            Text("Colors and background. The layout stays this app's own. Hold a theme to edit or delete it.")
        }
        .harborRows()
    }

    private func read(_ url: URL) {
        failure = nil
        isReading = true
        Task {
            do { try await ThemeImport.add(url) } catch { failure = error.localizedDescription }
            isReading = false
        }
    }
}

/// Takes in a theme file from Files, AirDrop or the share sheet, and puts the theme on.
@MainActor
enum ThemeImport {
    static let types: [UTType] = [UTType(importedAs: "app.harbor.style"), .json, .plainText]

    static func isTheme(_ url: URL) -> Bool {
        url.isFileURL && ["harborstyle", "json", "txt"].contains(url.pathExtension.lowercased())
    }

    static func add(_ url: URL) async throws {
        let open = url.startAccessingSecurityScopedResource()
        defer { if open { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { throw ThemeFile.Failure(text: "Pier couldn't open that file.") }
        var (theme, image) = try ThemeFile.read(data)
        var art: Data?
        if let image { art = await ThemeFile.picture(image).flatMap { ThemeArt.prepared($0, anyFormat: true) } }
        if art == nil { theme.background = nil }
        guard ThemeStore.shared.save(theme, art: art) else { throw ThemeFile.Failure(text: "Pier couldn't use that theme.") }
        Haptics.success()
        withAnimation(.harbor()) { _ = ThemeStore.shared.use(theme.id) }
    }
}

// MARK: - Make your own

struct ThemeDraft: Identifiable {
    var id: String
    var name: String
    var credit: String?
    var canvas, surface, ink, accent: Color
    var serif: Bool
    var art: Data?
    var dim: Double
    /// The colours of the theme it came from, kept as they are until the colours they go with are changed.
    var original: PortableTheme?

    init(_ t: PortableTheme) {
        id = t.id; name = t.name; credit = t.credit; serif = t.serif; original = t
        canvas = RGBA(hex: t.colors.canvas)?.color ?? .black
        surface = RGBA(hex: t.colors.surface)?.color ?? .black
        ink = RGBA(hex: t.colors.ink)?.color ?? .white
        accent = RGBA(hex: t.colors.accent)?.color ?? .orange
        dim = t.background?.dim ?? 0.65
        art = t.background == nil ? nil : ThemeStore.shared.artData(t.id)
    }

    private init(canvas: Color, surface: Color, ink: Color, accent: Color, serif: Bool, art: Data?, dim: Double) {
        id = PortableTheme.newID("theme"); name = ""
        self.canvas = canvas; self.surface = surface; self.ink = ink; self.accent = accent
        self.serif = serif; self.art = art; self.dim = dim
    }

    /// Starts from what is on screen now.
    @MainActor static func fromCurrent() -> ThemeDraft {
        let store = ThemeStore.shared
        if let own = store.custom {
            var d = ThemeDraft(own)
            d.id = PortableTheme.newID("theme"); d.name = ""; d.credit = nil
            return d
        }
        let p = store.preset.palette
        return ThemeDraft(canvas: p.canvas, surface: p.surface, ink: p.ink, accent: Color.accent, serif: true, art: nil, dim: 0.65)
    }

    /// The whole theme: the four colours picked, and the ones in between worked out from them.
    var theme: PortableTheme {
        let canvas = RGBA(canvas).solid, surface = RGBA(surface).solid, ink = RGBA(ink).solid, accent = RGBA(accent).solid
        var colors = PortableTheme.Colors(
            canvas: canvas.hex, surface: surface.hex, elevated: surface.mixed(with: ink, 0.06).hex, raised: surface.mixed(with: ink, 0.12).hex,
            ink: ink.hex, inkMuted: ink.mixed(with: canvas, 0.3).hex, inkSubtle: ink.mixed(with: canvas, 0.42).hex,
            edge: RGBA(r: ink.r, g: ink.g, b: ink.b, a: 0.16).hex, edgeSoft: RGBA(r: ink.r, g: ink.g, b: ink.b, a: 0.08).hex,
            accent: accent.hex, danger: original?.colors.danger ?? "#ef5a5aff")
        if let o = original?.colors, o.canvas == colors.canvas, o.surface == colors.surface, o.ink == colors.ink {
            let picked = colors.accent
            colors = o
            colors.accent = picked
        }
        return PortableTheme(id: id, name: name.isEmpty ? "My theme" : name, credit: credit, colors: colors,
                             background: art == nil ? nil : .init(dim: dim), serif: serif)
    }
}

/// The colours with a live preview. Nothing changes in the app until Save.
struct ThemeEditorView: View {
    @State var draft: ThemeDraft
    @State private var picked: PhotosPickerItem?
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let theme = draft.theme.checked ?? draft.theme
        Form {
            Section { ThemePreview(theme: theme, art: draft.art.flatMap(UIImage.init(data:))).listRowInsets(EdgeInsets()) }
                .listRowBackground(Color.clear)
            Section {
                TextField("Name", text: $draft.name).submitLabel(.done)
            }
            .harborRows()
            Section {
                ColorPicker("Background", selection: $draft.canvas, supportsOpacity: false)
                ColorPicker("Cards", selection: $draft.surface, supportsOpacity: false)
                ColorPicker("Text", selection: $draft.ink, supportsOpacity: false)
                ColorPicker("Accent", selection: $draft.accent, supportsOpacity: false)
                Toggle("Serif headings", isOn: $draft.serif)
            } header: {
                SettingsHeader("Colors")
            } footer: {
                Text("Pier works out the colors in between, and makes text lighter or darker where it would be hard to read.")
            }
            .harborRows()
            Section {
                PhotosPicker(selection: $picked, matching: .images) { Label(draft.art == nil ? "Choose a picture" : "Change the picture", systemImage: "photo") }
                if draft.art != nil {
                    VStack(alignment: .leading) {
                        Text("Dim the picture").foregroundStyle(Color.ink)
                        Slider(value: $draft.dim, in: (theme.isLight ? 0.7 : 0.5)...0.95).accessibilityLabel("Dim the picture")
                    }
                    Button("Remove the picture", role: .destructive) { draft.art = nil; picked = nil }.foregroundStyle(Color.danger)
                }
                if failed { StatusLine(kind: .failure, text: "That picture couldn't be used. Try another one.") }
            } header: {
                SettingsHeader("Background picture")
            }
            .harborRows()
        }
        .formStyle(.grouped).harborList().scrollDismissesKeyboard(.interactively)
        .navigationTitle(draft.original == nil || draft.name.isEmpty ? "Make your own" : "Edit theme")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.fontWeight(.semibold) }
        }
        .onChange(of: picked) { _, item in
            guard let item else { return }
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                draft.art = data.flatMap { ThemeArt.prepared($0, anyFormat: true) } ?? draft.art
                failed = data == nil || draft.art == nil
            }
        }
    }

    private func save() {
        draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ThemeStore.shared.save(draft.theme, art: draft.art) else { failed = true; return }
        Haptics.success()
        withAnimation(.harbor()) { _ = ThemeStore.shared.use(draft.id) }
        dismiss()
    }
}

/// A small Harbor page in a theme's colours.
private struct ThemePreview: View {
    let theme: PortableTheme
    let art: UIImage?

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 12) {
            Text("Tonight on Pier").font(.system(size: 24, weight: .medium, design: theme.serif ? .serif : .default)).foregroundStyle(p.ink)
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 8).fill(p.raised).frame(width: 52, height: 76)
                VStack(alignment: .leading, spacing: 5) {
                    Text("A film you saved").font(.subheadline.weight(.semibold)).foregroundStyle(p.ink)
                    Text("1 h 52 min left").font(.footnote).foregroundStyle(p.inkMuted)
                    Text("Added yesterday").font(.caption).foregroundStyle(p.inkSubtle)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(p.surface, in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous).strokeBorder(Studio.on ? Color.clear : p.edgeSoft, lineWidth: 1))
            HStack(spacing: 8) {
                Text("Play").font(.footnote.weight(.semibold)).foregroundStyle(theme.onAccent)
                    .padding(.horizontal, 16).padding(.vertical, 9).background(p.accent, in: Capsule())
                Text("Watchlist").font(.footnote.weight(.semibold)).foregroundStyle(p.ink)
                    .padding(.horizontal, 16).padding(.vertical, 9).background(p.elevated, in: Capsule())
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            p.canvas
            if let art {
                Image(uiImage: art).resizable().scaledToFill()
                Color.black.opacity(theme.isLight ? 0 : 0.45)
                p.canvas.opacity(max(theme.background?.dim ?? 0.65, theme.isLight ? 0.7 : 0.5))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Radius.xl, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.xl, style: .continuous).strokeBorder(Studio.on ? Color.clear : Color.edge, lineWidth: 1))
        .environment(\.colorScheme, theme.isLight ? .light : .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview of the theme")
    }
}
