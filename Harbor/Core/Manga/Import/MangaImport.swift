import Foundation
import UIKit

/// Brings the library of another manga app into the open profile.
@MainActor @Observable
final class MangaImport {
    struct Outcome: Equatable {
        /// Newly in the library, in it before, and titles whose reading place came along.
        var added = 0, already = 0, places = 0
    }
    enum Problem: Equatable { case file(ImportProblem), empty, offline }
    enum Step: Equatable {
        case choose(Problem?)
        /// The total is 0 while the file is being read.
        case working(done: Int, total: Int)
        case done(app: String, Outcome, missing: [ImportedManga], hidden: [ImportedManga])
    }

    private(set) var step = Step.choose(nil)
    var isWorking: Bool { if case .working = step { true } else { false } }
    @ObservationIgnored private var running: Task<Void, Never>?

    func start(_ file: URL, lookups: ImportLookups = .live) {
        stop()
        step = .working(done: 0, total: 0)
        let space = ProfileSpace.current.id
        UIApplication.shared.isIdleTimerDisabled = true
        running = Task {
            let next = await run(file, lookups, space)
            guard !Task.isCancelled else { return }
            UIApplication.shared.isIdleTimerDisabled = false
            step = next
        }
    }
    func stop() {
        guard running != nil else { return }
        running?.cancel()
        running = nil
        UIApplication.shared.isIdleTimerDisabled = false
        if isWorking { step = .choose(nil) }
    }

    private func run(_ file: URL, _ lookups: ImportLookups, _ space: String) async -> Step {
        let library: ImportedLibrary
        do { library = try await Self.read(file) } catch { return .choose(.file(error as? ImportProblem ?? .damaged)) }
        guard !library.titles.isEmpty else { return .choose(.empty) }
        step = .working(done: 0, total: library.titles.count)
        do {
            let found = try await MangaImportMatcher.match(library.titles, lookups) { [weak self] done, total in await self?.tell(done, total) }
            try Task.checkCancellation()
            // Someone else's library by now.
            guard ProfileSpace.current.id == space else { return .choose(nil) }
            return .done(app: library.app, Self.apply(found.matched), missing: found.missing, hidden: found.hidden)
        } catch { return .choose(.offline) }
    }
    private func tell(_ done: Int, _ total: Int) { if isWorking, !Task.isCancelled { step = .working(done: done, total: total) } }

    @concurrent nonisolated private static func read(_ file: URL) async throws -> ImportedLibrary {
        let isOutside = file.startAccessingSecurityScopedResource()
        defer { if isOutside { file.stopAccessingSecurityScopedResource() } }
        if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > MangaBackupReader.maxUnpacked { throw ImportProblem.tooBig }
        return try MangaBackupReader.read(Data(contentsOf: file))
    }

    // MARK: Into the library

    /// What is there already stays, and a place only ever moves forward. AniList, MyAnimeList and servers are told nothing.
    static func apply(_ matched: [MatchedManga]) -> Outcome {
        let now = MangaShelf.now
        let shelf = MangaShelf.shared, store = MangaStore.shared, tracking = MangaTracking.shared
        let followed = Set(store.favorites.map { tracking.series($0.id) })
        // Titles AniList was never asked about are known by name alone.
        let names = Set(store.favorites.filter { tracking.anilistId($0.id) == nil }.map { MangaTitleKey.of($0.title) }).subtracting([""])
        let places = Dictionary(grouping: store.progress) { tracking.series($0.id) }
        var out = Outcome(), follows: [LibraryTitle] = [], reading: [LibraryTitle] = []
        for one in joined(matched) {
            let (from, to) = (one.from, one.to), series = "a:\(to.id)"
            var title = LibraryTitle(id: nil, anilistID: to.id, malID: to.malID, title: to.title, cover: to.cover ?? from.cover, at: now)
            // Taken off once and now brought back: that is the newer wish.
            func wasRemoved(_ list: LibraryTitle.List) -> Bool { shelf.removals.times[list.rawValue + "|" + series] != nil }
            if from.saved {
                if followed.contains(series) || names.contains(MangaTitleKey.of(to.title)) || names.contains(MangaTitleKey.of(from.title)) { out.already += 1 }
                else {
                    title.at = wasRemoved(.follow) || from.addedAt == 0 ? now : from.addedAt
                    follows.append(title)
                    out.added += 1
                }
            }
            guard let chapter = from.chapter else { continue }
            let held = (places[series] ?? []).sorted { $0.updatedAt > $1.updatedAt }
            guard !held.contains(where: { $0.chapterNumber.flatMap(Double.init) ?? -1 >= chapter }) else { continue }
            let number = chapter == chapter.rounded() ? String(Int(chapter)) : String(chapter)
            // Stays in the source it is being read from.
            title.id = held.first.flatMap { TVMangaLink.needsSource($0.id) ? nil : $0.id }
            title.cover = held.first?.cover ?? title.cover
            title.at = !held.isEmpty || wasRemoved(.reading) ? now : [from.readAt, from.addedAt, now].first { $0 > 0 } ?? now
            title.reading = .init(chapterID: nil, number: number, label: "Chapter \(number)", page: 0, pages: 0, isDone: true)
            reading.append(title)
            out.places += 1
        }
        if shelf.takeIn(reading: reading, follows: follows, removals: shelf.removals, now: now) {
            TVMangaLink.shared.sync()
            CloudSync.shared.changedLibrary()
        }
        return out
    }

    /// The same title saved from two sources is one title here.
    private static func joined(_ matched: [MatchedManga]) -> [MatchedManga] {
        var out: [MatchedManga] = [], places: [Int: Int] = [:]
        for one in matched {
            guard let at = places[one.to.id] else { places[one.to.id] = out.count; out.append(one); continue }
            let other = one.from
            out[at].from.chapter = ImportValue.higher(out[at].from.chapter, other.chapter)
            out[at].from.readAt = max(out[at].from.readAt, other.readAt)
            out[at].from.addedAt = out[at].from.addedAt > 0 && other.addedAt > 0 ? min(out[at].from.addedAt, other.addedAt) : max(out[at].from.addedAt, other.addedAt)
            out[at].from.saved = out[at].from.saved || other.saved
        }
        return out
    }
}
