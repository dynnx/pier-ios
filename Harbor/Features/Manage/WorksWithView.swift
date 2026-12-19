import SwiftUI

/// Which apps' add-ons and libraries Pier can use, as plain lines.
struct WorksWithView: View {
    private let kinds: [(title: String, names: String)] = [
        ("Films, shows and anime", "Stremio, Nuvio, Seanime, Sora, Luna"),
        ("Manga and comics", "Seanime, Mangayomi, Aidoku, Suwayomi"),
        ("Novels and books", "LNReader, Pier"),
        ("Video sites", "Grayjay"),
        ("Your own servers", "Plex, Jellyfin, Emby, Komga, Kavita, OPDS, Audiobookshelf"),
        ("Bring your library from", "Mihon, Tachiyomi, Suwayomi, Aidoku, Paperback, Kotatsu, Mangayomi, Tachimanga"),
    ]

    var body: some View {
        List {
            Section {
                ForEach(kinds, id: \.title) { kind in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(kind.title).font(.footnote).foregroundStyle(Color.inkSubtle)
                        Text(kind.names).font(.body).foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                }
            } footer: {
                Text("Find addons for all of these under Community addons, or add one by link under Extensions from other apps. To bring a library over, open the menu in Manga. Extensions made for Mihon and Tachiyomi don't work in Pier. CloudStream extensions only work in the Mac app.")
            }
            .harborRows()
        }
        .listStyle(.insetGrouped)
        .harborList()
        .navigationTitle("What works with Pier")
        .navigationBarTitleDisplayMode(.inline)
    }
}
