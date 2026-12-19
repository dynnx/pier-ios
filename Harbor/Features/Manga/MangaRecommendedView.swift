import SwiftUI

/// "Want these?" at the top of the Manga tab, until the recommended sources are added or turned down.
struct MangaRecommendedCard: View {
    @State private var justAdded = false
    @State private var showChoices = false
    private let picks = MangaRecommendations.shared
    private let store = MangaExtensionStore.shared

    var body: some View {
        if !store.isBlocked, !picks.isDismissed, justAdded || !picks.missing.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(justAdded ? "Sources added" : "Add recommended sources?")
                            .font(.headline).foregroundStyle(Color.ink)
                            .accessibilityAddTraits(.isHeader)
                        Text(justAdded ? "Open any manga to see which of your sources have it."
                             : "These community extensions had the most complete and fastest chapters of the ones tried for Pier.")
                            .font(.subheadline).foregroundStyle(Color.inkMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Button { withAnimation { picks.isDismissed = true } } label: {
                        Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.inkMuted)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .padding(.top, -12).padding(.trailing, -12)
                    .accessibilityLabel(justAdded ? "Close" : "Don't suggest sources")
                }
                if !justAdded {
                    ForEach(picks.missing) { MangaRecommendationRow(pick: $0, showsButton: false) }
                    HStack(spacing: 10) {
                        Button { addAll() } label: {
                            Group {
                                if picks.adding.isEmpty { Text(picks.missing.count == 1 ? "Add" : "Add all \(picks.missing.count)") } else { ProgressView() }
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .modifier(RecommendedButton(isMain: true))
                        Button { showChoices = true } label: { Text("Choose").frame(maxWidth: .infinity) }
                            .modifier(RecommendedButton(isMain: false))
                    }
                    .controlSize(.large)
                    .disabled(!picks.adding.isEmpty)
                }
            }
            .padding(16)
            .background(Studio.on ? Color.surface : Color.elevated, in: RoundedRectangle(cornerRadius: Studio.on ? 12 : 20, style: .continuous))
            .padding(.horizontal, Spacing.page)
            .sheet(isPresented: $showChoices) { MangaExtensionsSheet(kinds: [.manga, .comics]).presentationBackground(Color.canvas) }
        }
    }

    private func addAll() {
        Task {
            await picks.addAll()
            if picks.missing.isEmpty { Haptics.success(); withAnimation { justAdded = true } } else { Haptics.warn() }
        }
    }
}

private struct RecommendedButton: ViewModifier {
    let isMain: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if Studio.on { content.buttonStyle(.studio(isMain ? .primary : .secondary)) }
        else if isMain { content.buttonStyle(.borderedProminent).foregroundStyle(Color.onAccent) }
        else { content.buttonStyle(.bordered) }
    }
}

/// The same picks inside the extensions screen, one by one.
struct MangaRecommendedSection: View {
    private let picks = MangaRecommendations.shared

    var body: some View {
        if !picks.missing.isEmpty {
            Section {
                ForEach(picks.missing) { MangaRecommendationRow(pick: $0, showsButton: true) }
            } header: {
                SettingsHeader("Recommended")
            } footer: {
                Text("Community extensions that worked best when tried for Pier. They load chapters from unofficial sites, which can change or go down.")
            }
            .readingRows()
        }
    }
}

struct MangaRecommendationRow: View {
    let pick: MangaRecommendation
    let showsButton: Bool
    private let picks = MangaRecommendations.shared

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            MangaExtensionIcon(url: pick.icon)
            VStack(alignment: .leading, spacing: 2) {
                Text(pick.name).font(.system(size: 16, weight: .medium)).foregroundStyle(Color.ink)
                Text(pick.pitch).font(.footnote).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
                Text(pick.languages).font(.footnote).foregroundStyle(Color.inkSubtle).fixedSize(horizontal: false, vertical: true)
                if let e = picks.failures[pick.id] { StatusLine(kind: .failure, text: e) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if showsButton {
                if picks.adding.contains(pick.id) { ProgressView() } else {
                    Button("Add") { Task { await picks.add(pick); if picks.failures[pick.id] == nil { Haptics.success() } else { Haptics.warn() } } }
                        .readingSmallButton()
                        .accessibilityLabel("Add \(pick.name)")
                }
            }
        }
        .padding(.vertical, 2)
    }
}
