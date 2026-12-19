import SwiftUI

/// What fills the banner at the top of Home: one of Pier's own lists, or a row of Home.
struct HomeBannerView: View {
    @State private var rows: [HomeRow] = []
    private var store: HomeRailsStore { .shared }

    /// "Trending", or the name of the chosen row.
    @MainActor static var current: String {
        let store = HomeRailsStore.shared
        guard let shared = store.bannerRow, let id = HomeRailsStore.names().own(shared),
              let row = HomeModel().outline().first(where: { $0.id == id }) else { return store.feed.title }
        return store.layout.names[id] ?? row.title
    }

    var body: some View {
        let names = HomeRailsStore.names()
        // A row that isn't here leaves the list above in charge.
        let chosen = store.bannerRow.flatMap(names.own).flatMap { id in rows.contains { $0.id == id } ? id : nil }
        List {
            Section {
                ForEach(HomeRailsStore.Feed.allCases) { feed in
                    choice(feed.title, isOn: chosen == nil && store.feed == feed) {
                        store.bannerRow = nil
                        store.feed = feed
                    }
                }
            } header: {
                SettingsHeader("Featured source")
            } footer: {
                Text("What fills the banner. Trending is a fresh top list from Pier. Classic uses your own Home rows.")
            }
            .harborRows()
            if !rows.isEmpty {
                Section {
                    ForEach(rows) { row in
                        choice(row.title, isOn: chosen == row.id) { store.bannerRow = names.shared(row.id) }
                    }
                } header: {
                    SettingsHeader("From a row")
                }
                .harborRows()
            }
        }
        .harborList()
        .navigationTitle("Banner").navigationBarTitleDisplayMode(.inline)
        .onAppear {
            let names = HomeRailsStore.names()
            rows = store.arranged(HomeModel().outline(), includingHidden: true)
                .filter { !HomeModel.isLive($0.id) && !HomeStreamingRow.isService($0) && !HomeAnime.rows.contains($0.id) && names.shared($0.id) != nil }
        }
    }

    private func choice(_ title: String, isOn: Bool, pick: @escaping () -> Void) -> some View {
        Button { Haptics.select(); pick() } label: {
            HStack {
                Text(title).foregroundStyle(Color.ink)
                Spacer(minLength: 8)
                if isOn { Image(systemName: "checkmark").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.accent) }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
