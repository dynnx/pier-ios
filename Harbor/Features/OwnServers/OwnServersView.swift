import SwiftUI

/// The person's Komga, Kavita, OPDS and Audiobookshelf servers: add, change, remove.
struct OwnServersView: View {
    /// Only the kinds with manga on them, for the manga sources screen.
    var manga = false
    @State private var form: OwnServerFormView.Start?
    @State private var removing: OwnServer?
    private let store = OwnServerStore.shared

    private var kinds: [OwnServerKind] { OwnServerKind.allCases.filter { !manga || $0.hasManga } }
    private var servers: [OwnServer] { store.servers.filter { kinds.contains($0.kind) } }

    var body: some View {
        List {
            if !servers.isEmpty {
                Section {
                    ForEach(servers) { s in
                        Button { Haptics.tap(); form = .edit(s) } label: { row(s.name, s.kind.name + " · " + s.host, s.kind.symbol) }
                            .accessibilityHint("Changes this server")
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) { removing = s } label: { Label("Remove", systemImage: "trash") }
                            }
                            .contextMenu { Button(role: .destructive) { removing = s } label: { Label("Remove", systemImage: "trash") } }
                    }
                } header: {
                    SettingsHeader("Your servers")
                }
                .harborRows()
            }
            Section {
                ForEach(kinds) { k in
                    Button { Haptics.tap(); form = .add(k) } label: { row(k.name, k.about, k.symbol) }
                }
            } header: {
                SettingsHeader("Add a server")
            } footer: {
                Text("Manga and comics show up in the Manga tab. Books and audiobooks are in the Library.")
            }
            .harborRows()
        }
        .harborList()
        .navigationTitle("Books and audio servers")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $form) { OwnServerFormView(start: $0).presentationBackground(Color.canvas) }
        .confirmationDialog("Remove \(removing?.name ?? "server")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { s in
            Button("Remove", role: .destructive) { Haptics.tap(); withAnimation(.harbor()) { store.remove(s.id) } }
        } message: { _ in Text("The sign-in is removed from this \(CastHere.name). Nothing on the server is changed.") }
    }

    private func row(_ title: String, _ detail: String, _ symbol: String) -> some View {
        HStack(spacing: 12) {
            if Studio.on {
                SettingsStudioSymbol(symbol: symbol)
            } else {
                Image(systemName: symbol).font(.title3).foregroundStyle(Color.accent).frame(width: 34).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Studio.on ? .studio(16, .medium) : nil).foregroundStyle(Color.ink)
                Text(detail).font(Studio.on ? .studio(Studio.metaSize) : .footnote).foregroundStyle(Color.inkMuted).lineLimit(Studio.on ? 2 : 1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.inkSubtle).accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// Connects a server, or changes one. Nothing is kept until the server has answered.
struct OwnServerFormView: View {
    enum Start: Identifiable {
        case add(OwnServerKind), edit(OwnServer)
        var id: String { switch self { case .add(let k): k.rawValue; case .edit(let s): s.id } }
    }

    let start: Start
    @State private var form: OwnServerForm
    @State private var result: (ok: Bool, text: String)?
    @State private var checked: (form: OwnServerForm, check: OwnServerCheck)?
    @State private var working: Task<Void, Never>?
    @State private var asksRemove = false
    @Environment(\.dismiss) private var dismiss

    init(start: Start) {
        self.start = start
        var f = OwnServerForm()
        switch start {
        case .add(let k): f.kind = k
        case .edit(let s):
            f.kind = s.kind; f.name = s.name; f.address = s.base; f.username = s.usesKey ? "" : s.username ?? ""; f.usesKey = s.usesKey
        }
        _form = State(initialValue: f)
    }

    private var editing: OwnServer? { if case .edit(let s) = start { s } else { nil } }
    /// An empty secret is fine while changing a server: the kept one is used.
    private var canConnect: Bool {
        if form.isReady { return true }
        return editing.map { $0.usesKey && form.usesKey && !form.address.trimmingCharacters(in: .whitespaces).isEmpty } ?? false
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(form.kind.example, text: $form.address)
                        .keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityLabel("Address")
                    TextField("Name (optional)", text: $form.name)
                } header: { SettingsPlainHeader(form.kind == .opds ? "Feed address" : "Address") } footer: { Text(addressHelp) }
                .harborRows()

                Section {
                    if let key = form.kind.keyName {
                        HarborSegments("Sign in with", selection: $form.usesKey.animation(.harbor()), options: [(false, "Password"), (true, key)])
                            .listRowSeparator(.hidden)
                    }
                    if form.usesKey {
                        SecureField(form.kind.keyName ?? "Key", text: $form.key).textContentType(.password).autocorrectionDisabled()
                    } else {
                        TextField(form.kind == .komga ? "Email" : "Username", text: $form.username)
                            .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .keyboardType(form.kind == .komga ? .emailAddress : .default)
                        SecureField("Password", text: $form.password).textContentType(.password)
                    }
                } header: { SettingsPlainHeader(form.kind == .opds ? "Sign in (if the feed needs it)" : "Sign in") } footer: {
                    Text(editing == nil ? "Kept in this \(CastHere.name)'s Keychain and only sent to this server." : "Leave the password or key empty to keep the one you have.")
                }
                .harborRows()

                Section {
                    if let result { StatusLine(kind: result.ok ? .success : .failure, text: result.text) }
                    HStack {
                        Button("Test connection") { run(saving: false) }.disabled(!canConnect || working != nil)
                        Spacer()
                        if working != nil { ProgressView() }
                    }
                    .frame(minHeight: 44)
                    if editing != nil { Button("Remove server", role: .destructive) { asksRemove = true }.frame(minHeight: 44) }
                }
                .harborRows()
            }
            .formStyle(.grouped)
            .harborList()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(editing?.name ?? form.kind.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) { Button(editing == nil ? "Add" : "Save") { run(saving: true) }.fontWeight(.semibold).disabled(!canConnect || working != nil) }
            }
            .onChange(of: form) { result = nil }
            .confirmationDialog("Remove this server?", isPresented: $asksRemove, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { if let editing { OwnServerStore.shared.remove(editing.id) }; dismiss() }
            } message: { Text("The sign-in is removed from this \(CastHere.name). Nothing on the server is changed.") }
        }
        .onDisappear { working?.cancel() }
    }

    private var addressHelp: String {
        switch form.kind {
        case .opds: "The address of the feed from your book server. Komga, Kavita and Calibre show it in their settings."
        default: "If you leave out the port, \(String(form.kind.defaultPort ?? 80)) is tried first."
        }
    }

    private func run(saving: Bool) {
        let form = form
        working = Task {
            defer { working = nil }
            do {
                let check: OwnServerCheck
                if let checked, checked.form == form { check = checked.check } else { check = try await OwnServerStore.shared.check(form, editing: editing) }
                guard !Task.isCancelled else { return }
                checked = (form, check)
                withAnimation(.harbor()) { result = (true, check.message) }
                if saving { try OwnServerStore.shared.save(check) }
                Haptics.success()
                if saving { dismiss() }
            } catch is CancellationError {} catch {
                guard !Task.isCancelled else { return }
                Haptics.warn()
                withAnimation(.harbor()) { result = (false, error.localizedDescription) }
            }
        }
    }
}

/// The same row in Studio, where the Settings page groups it with the other services.
struct OwnServersSettingsLink: View {
    private var count: Int { OwnServerStore.shared.servers.count }

    var body: some View {
        NavigationLink { OwnServersView() } label: {
            SettingsLinkLabel(title: "Books and audio servers", detail: "Komga, Kavita, OPDS or Audiobookshelf", symbol: "books.vertical",
                              value: count == 0 ? "None" : "\(count)")
        }
    }
}

/// The row in Settings that opens the servers screen. Drop it into a `Form`.
struct OwnServersSettingsSection: View {
    var body: some View {
        Section {
            NavigationLink { OwnServersView() } label: {
                LabeledContent {
                    Text(OwnServerStore.shared.servers.isEmpty ? "None" : "\(OwnServerStore.shared.servers.count)")
                } label: { SettingsTileLabel("Books and audio servers", symbol: "books.vertical.fill") }
            }
        } footer: {
            Text("Manga, books and audiobooks from your own Komga, Kavita, OPDS or Audiobookshelf server.")
        }
        .harborRows()
    }
}
