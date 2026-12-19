import SwiftUI

/// Everywhere books can come from: free libraries with one tap, extensions, and the person's own servers.
struct BookSourcesView: View {
    private let libraries = FreeLibraryStore.shared

    var body: some View {
        List {
            FreeLibrarySection(showsAdded: true)
            Section {
                if !libraries.isBlocked {
                    NavigationLink { CommunityAddonsView(kinds: [.books], stremio: false) } label: { Text("Community addons") }
                    NavigationLink { MangaExtensionsView(kinds: [.books]) } label: { Text("Extensions") }
                }
                NavigationLink { OwnServersView() } label: { Text("Your servers") }
            } header: {
                SettingsHeader("More")
            } footer: {
                Text(libraries.isBlocked ? "Free libraries and extensions are off while parental controls lock adult content, because Pier can't check what they hold."
                     : "Your own Komga, Kavita or OPDS server works too.")
            }
            .readingRows()
        }
        .harborList()
        .navigationTitle("Book sources")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The free libraries as rows of a list. `showsAdded` keeps the ones already added, with a way to take them out.
struct FreeLibrarySection: View {
    let showsAdded: Bool
    private let store = FreeLibraryStore.shared

    var body: some View {
        let rows = store.isBlocked ? [] : showsAdded ? FreeLibrary.allCases : store.missing
        if !rows.isEmpty {
            Section {
                ForEach(rows) { FreeLibraryRow(library: $0) }
            } header: {
                SettingsHeader("Free libraries")
            } footer: {
                Text("No account needed.")
            }
            .readingRows()
        }
    }
}

struct FreeLibraryRow: View {
    let library: FreeLibrary
    private let store = FreeLibraryStore.shared

    var body: some View {
        let isAdded = store.added.contains(library)
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(library.name).font(.system(size: 16, weight: .medium)).foregroundStyle(Color.ink)
                Text(library.about).font(.footnote).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            Button(isAdded ? "Remove" : "Add") {
                if isAdded { Haptics.tap() } else { Haptics.success() }
                withAnimation(.harbor()) { if isAdded { store.remove(library) } else { store.add(library) } }
            }
            .readingSmallButton()
            .accessibilityLabel("\(isAdded ? "Remove" : "Add") \(library.name)")
        }
        .padding(.vertical, 2)
    }
}
