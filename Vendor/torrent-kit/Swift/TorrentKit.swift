//  Plays torrents over a local web address. Needs PierTorrent.xcframework.
//
//      try await TorrentKit.shared.start()
//      let torrent = try await TorrentKit.shared.add(magnet, season: 1, episode: 2)
//      player.open(torrent.streamURL)
//      ...
//      try await TorrentKit.shared.remove(torrent.infoHash)   // when the player closes
//
//  When the app comes back to the front, call `revive()`: iOS cuts all connections of
//  an app that sleeps. If `restarted` is true, the player has to open its address
//  again, and if `portChanged` is true, too, `streamURL(for:)` has the new one.

import Foundation
import os
import PierTorrent

final class TorrentKit: Sendable {
    static let shared = TorrentKit()

    struct Options: Codable, Sendable {
        /// Kept by the system's rules for caches: it may delete it while the app is closed.
        var cacheDir = URL.cachesDirectory.appending(path: "PierTorrent").path(percentEncoded: false)
        /// For all torrents together. A longer film plays, too: what was watched makes room.
        var maxCacheBytes: Int64 = 1 << 30
        /// Bytes per second, 0 for no limit.
        var uploadLimit: UInt32 = 256 * 1024
        var downloadLimit: UInt32 = 0
        /// Connections per torrent.
        var maxPeers = 70
        /// Find people without a tracker.
        var dht = true
        /// Let other people connect to this device.
        var allowInbound = false
        /// A torrent that nobody watches stops using the network after this. 0 for never.
        var idlePauseSeconds = 300
    }

    struct File: Codable, Sendable, Hashable, Identifiable {
        let idx: Int
        let name: String
        let length: Int64
        var id: Int { idx }
    }

    struct Torrent: Codable, Sendable, Hashable, Identifiable {
        let infoHash: String
        let name: String
        let files: [File]
        /// The file that was chosen.
        let fileIdx: Int
        let streamURL: URL
        var id: String { infoHash }

        private enum CodingKeys: String, CodingKey {
            case infoHash, name, files, fileIdx
            case streamURL = "streamUrl"
        }
    }

    struct Stats: Codable, Sendable, Hashable {
        enum State: String, Codable, Sendable {
            case starting, live, finished, paused, error
        }

        let infoHash: String
        let state: State
        let error: String?
        let peers: Int
        let seeders: Int
        /// Addresses known, connected or not.
        let peersKnown: Int
        /// Bytes per second.
        let downloadSpeed: Int64
        let uploadSpeed: Int64
        let fileIdx: Int?
        /// Bytes of the chosen file on this device, and how many it has.
        let downloaded: Int64
        let total: Int64
        /// 0 to 1.
        let progress: Double
        /// Bytes that came over the network since the torrent was opened.
        let fetched: Int64
        /// Players that read right now.
        let readers: Int
    }

    struct Revived: Codable, Sendable, Hashable {
        let port: Int
        /// Addresses from before no longer work.
        let portChanged: Bool
        /// Connections were cut, so a player has to open its address again.
        let restarted: Bool
    }

    struct Swept: Codable, Sendable, Hashable {
        let cacheBytes: Int64
        let freedBytes: Int64
        let removed: Int
    }

    struct Failure: LocalizedError, Sendable, Hashable {
        enum Code: String, Sendable {
            case badRequest = "bad_request"
            case badLink = "bad_link"
            case notRunning = "not_running"
            case notFound = "not_found"
            case noPeers = "no_peers"
            case noSpace = "no_space"
            case noVideo = "no_video"
            case episodeNotFound = "episode_not_found"
            case cancelled
            case timedOut = "timed_out"
            case failed
        }

        let code: Code
        /// Short and can be shown.
        let message: String
        var errorDescription: String? { message }
    }

    // MARK: - The engine

    /// Returns the port. While it runs already, nothing changes, the options included.
    @discardableResult
    func start(_ options: Options = Options()) async throws -> Int {
        struct Port: Decodable, Sendable { let port: Int }
        let text = try Self.text(options)
        let port: Port = try await Self.run { pier_torrent_start(text) }
        return port.port
    }

    func stop() async {
        do {
            let _: Nothing? = try await Self.runOptional { pier_torrent_stop() }
        } catch {}
    }

    var isRunning: Bool { pier_torrent_is_running() }

    /// For every time the app comes back to the front.
    @discardableResult
    func revive() async throws -> Revived {
        try await Self.run { pier_torrent_revive() }
    }

    // MARK: - Torrents

    /// Opens a magnet link or an info hash and chooses the file to play: `filename`, else
    /// `fileIdx`, else the episode, else the largest video. A name or number that clearly
    /// belongs to another episode than the one asked for does not count.
    /// Cancelling the task ends it at once.
    func add(
        _ link: String,
        trackers: [String] = [],
        fileIdx: Int? = nil,
        filename: String? = nil,
        season: Int? = nil,
        episode: Int? = nil,
        timeoutSeconds: Int = 45
    ) async throws -> Torrent {
        struct Request: Encodable {
            let link: String
            let trackers: [String]
            let fileIdx: Int?
            let filename: String?
            let season: Int?
            let episode: Int?
            let timeoutSeconds: Int
            let requestId: String
        }
        try Task.checkCancellation()
        let id = UUID().uuidString
        let text = try Self.text(Request(
            link: link, trackers: trackers, fileIdx: fileIdx, filename: filename,
            season: season, episode: episode, timeoutSeconds: timeoutSeconds, requestId: id
        ))
        let done = OSAllocatedUnfairLock(initialState: false)
        defer { done.withLock { $0 = true } }
        do {
            return try await withTaskCancellationHandler {
                try await Self.run { pier_torrent_add(text) }
            } onCancel: {
                // It may not have begun yet, so this asks until it is over.
                Self.queue.async {
                    while !done.withLock({ $0 }) {
                        let found = try? Self.read(pier_torrent_cancel_add(id)) as Bool
                        if found != false { return }
                        Thread.sleep(forTimeInterval: 0.05)
                    }
                }
            }
        } catch let failure as Failure where failure.code == .cancelled {
            throw CancellationError()
        }
    }

    func stats(_ infoHash: String) async throws -> Stats {
        try await Self.run { pier_torrent_stats(infoHash) }
    }

    /// The address as it is now, for the file chosen last or another one.
    func streamURL(for infoHash: String, fileIdx: Int? = nil) async throws -> URL {
        try await Self.run { pier_torrent_stream_url(infoHash, Int64(fileIdx ?? -1)) }
    }

    /// Stops all network use. The player starts it again when it reads on.
    func pause(_ infoHash: String) async throws {
        let _: Nothing? = try await Self.runOptional { pier_torrent_pause(infoHash) }
    }

    func resume(_ infoHash: String) async throws {
        let _: Nothing? = try await Self.runOptional { pier_torrent_resume(infoHash) }
    }

    /// Closes a torrent. With its files still there, it opens again quickly.
    func remove(_ infoHash: String, deleteFiles: Bool = false) async throws {
        let _: Nothing? = try await Self.runOptional { pier_torrent_remove(infoHash, deleteFiles) }
    }

    /// Deletes what was not watched for the longest time until the cache fits, never what
    /// plays. 0 clears everything else. Happens by itself, too, with the limit from `start`.
    @discardableResult
    func sweep(maxBytes: Int64? = nil) async throws -> Swept {
        try await Self.run { pier_torrent_sweep(maxBytes ?? -1) }
    }

    var version: String { (try? Self.read(pier_torrent_version()) as String) ?? "" }

    // MARK: - Talking to the library

    private struct Nothing: Decodable, Sendable {}

    private struct Answer<Value: Decodable>: Decodable {
        let ok: Bool
        let value: Value?
        let code: String?
        let error: String?
    }

    /// The library's functions wait, and Swift's own threads must not.
    private static let queue = DispatchQueue(
        label: "TorrentKit", qos: .userInitiated, attributes: .concurrent
    )

    private static func run<Value: Decodable & Sendable>(
        _ call: @escaping @Sendable () -> UnsafeMutablePointer<CChar>
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try read(call()) })
            }
        }
    }

    private static func runOptional<Value: Decodable & Sendable>(
        _ call: @escaping @Sendable () -> UnsafeMutablePointer<CChar>
    ) async throws -> Value? {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try readOptional(call()) })
            }
        }
    }

    private static func read<Value: Decodable>(_ text: UnsafeMutablePointer<CChar>) throws -> Value {
        guard let value: Value = try readOptional(text) else {
            throw Failure(code: .failed, message: "Torrent streaming failed.")
        }
        return value
    }

    private static func readOptional<Value: Decodable>(
        _ text: UnsafeMutablePointer<CChar>
    ) throws -> Value? {
        defer { pier_torrent_free_string(text) }
        let answer = try JSONDecoder().decode(Answer<Value>.self, from: Data(String(cString: text).utf8))
        guard answer.ok else {
            throw Failure(
                code: answer.code.flatMap(Failure.Code.init) ?? .failed,
                message: answer.error ?? "Torrent streaming failed."
            )
        }
        return answer.value
    }

    private static func text(_ value: some Encodable) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }
}
