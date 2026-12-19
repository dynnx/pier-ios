import SwiftUI

struct MangaImportRoute: Hashable {}

/// Brings the library of another manga app into Pier, from a backup made there.
struct MangaImportView: View {
    @State private var model = MangaImport()
    @State private var isChoosing = false

    var body: some View {
        List {
            switch model.step {
            case .choose(let problem): choose(problem)
            case .working(let done, let total): working(done, total)
            case .done(let app, let outcome, let missing, let hidden): finished(app, outcome, missing, hidden)
            }
        }
        .listStyle(.insetGrouped)
        .harborList()
        .navigationTitle("Import from another app")
        .navigationBarTitleDisplayMode(.inline)
        // Leaving halfway is done with Cancel.
        .navigationBarBackButtonHidden(model.isWorking)
        .interactiveDismissDisabled(model.isWorking)
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.data]) { if case .success(let file) = $0 { model.start(file) } }
        .task {
            #if DEBUG
            if let path = UserDefaults.standard.string(forKey: "debugImportFile") { model.start(URL(fileURLWithPath: path)) }
            #endif
        }
    }

    @ViewBuilder private func choose(_ problem: MangaImport.Problem?) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Text("Brings over the manga you follow and the chapter you reached in each.").foregroundStyle(Color.ink)
                Text("Make a backup in the other app, then choose that file here. What is already in your library stays as it is.")
                    .font(.subheadline).foregroundStyle(Color.inkMuted)
                if let problem { StatusLine(kind: .failure, text: Self.words(problem)) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 6)
        } footer: {
            Text("Works with Mihon, Tachiyomi and the apps based on them, Suwayomi, Aidoku, Paperback, Kotatsu, Mangayomi and Tachimanga.")
        }
        .harborRows()
        Section { button("Choose backup") { isChoosing = true } }
    }

    @ViewBuilder private func working(_ done: Int, _ total: Int) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                if total == 0 { Text("Reading the backup").foregroundStyle(Color.ink); ProgressView().tint(Color.accent) }
                else {
                    Text("Finding your manga: \(done) of \(total)").monospacedDigit().foregroundStyle(Color.ink)
                    ProgressView(value: Double(min(done, total)), total: Double(total)).tint(Color.accent)
                }
                Text("A big library takes a few minutes. Keep Pier open.").font(.subheadline).foregroundStyle(Color.inkMuted)
            }
            .padding(.vertical, 6)
        }
        .harborRows()
        Section { button("Cancel", quiet: true) { model.stop() } }
    }

    @ViewBuilder private func finished(_ app: String, _ outcome: MangaImport.Outcome, _ missing: [ImportedManga], _ hidden: [ImportedManga]) -> some View {
        Section {
            LabeledContent("Added to your library", value: outcome.added.formatted())
            LabeledContent("Already in your library", value: outcome.already.formatted())
            LabeledContent("Reading places brought over", value: outcome.places.formatted())
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if app == "Kotatsu" { Text("Kotatsu only saves how far you are in percent, so each chapter is a close guess.") }
                Text("Categories are not brought over.")
                if outcome.added + outcome.places > 0, MangaExtensionStore.shared.installed.isEmpty { Text("Your library is saved. Add a manga source to start reading.") }
            }
        }
        .harborRows()
        if !missing.isEmpty { titles(missing, "Not found", "You can still search for these.") }
        if !hidden.isEmpty { titles(hidden, "Left out", "Adult titles and novels, which Pier does not list with manga.") }
        Section { button("Choose another backup", quiet: true) { isChoosing = true } }
    }

    private func titles(_ list: [ImportedManga], _ name: LocalizedStringKey, _ why: LocalizedStringKey) -> some View {
        Section {
            DisclosureGroup {
                ForEach(Array(list.enumerated()), id: \.offset) { Text($0.element.title).foregroundStyle(Color.inkMuted) }
            } label: {
                LabeledContent(name, value: list.count.formatted())
            }
        } footer: { Text(why) }
        .harborRows()
    }

    private func button(_ name: LocalizedStringKey, quiet: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(name) }
            .buttonStyle(AccentButtonStyle(quiet: quiet))
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
    }

    private static func words(_ problem: MangaImport.Problem) -> String {
        switch problem {
        case .file(.unknown): "Pier does not know this file. Choose a backup made by one of the apps below."
        case .file(.damaged): "This backup is damaged. Make a new one and try again."
        case .file(.locked): "This backup has a password. Make one without a password and try again."
        case .file(.tooBig): "This file is too big to be a library backup."
        case .empty: "There is no manga in this backup."
        case .offline: "The import did not finish, so nothing was added. Check your connection and try again."
        }
    }
}

struct MangaImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            MangaImportView()
                .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() }.fontWeight(.semibold) } }
        }
        .tint(Color.accent)
    }
}
