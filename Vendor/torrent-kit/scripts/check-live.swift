// scripts/check-live.sh builds this for the Mac with Swift/TorrentKit.swift and the
// release library: a free film, over the internet, like a player reads it.
import CryptoKit
import Foundation

func say(_ text: String) { print(text); fflush(stdout) }

func get(_ url: URL, _ range: String? = nil, method: String = "GET") async throws -> (HTTPURLResponse, Data) {
    var request = URLRequest(url: url, timeoutInterval: 90)
    request.httpMethod = method
    if let range { request.setValue("bytes=\(range)", forHTTPHeaderField: "Range") }
    let (data, answer) = try await URLSession.shared.data(for: request)
    return (answer as! HTTPURLResponse, data)
}

@main struct Check {
    static func main() async throws {
        let link = CommandLine.arguments[1]
        let cache = CommandLine.arguments[2]
        let kit = TorrentKit.shared
        var options = TorrentKit.Options()
        options.cacheDir = cache
        say("version \(kit.version), port \(try await kit.start(options))")
        let begun = Date()
        let torrent = try await kit.add(link, trackers: Array(CommandLine.arguments.dropFirst(3)))
        let file = torrent.files.first { $0.idx == torrent.fileIdx }!
        say(String(format: "opened in %.1f s: %@, %d files, plays %@ (%lld bytes)",
                   Date().timeIntervalSince(begun), torrent.name, torrent.files.count, file.name, file.length))

        let (head, _) = try await get(torrent.streamURL, method: "HEAD")
        precondition(head.expectedContentLength == file.length || head.value(forHTTPHeaderField: "Content-Length") == "\(file.length)")
        say("HEAD \(head.statusCode), \(head.value(forHTTPHeaderField: "Content-Type") ?? "-")")

        for (name, start, count) in [
            ("start", Int64(0), Int64(1 << 20)),
            ("near the end", file.length - 300_000, 300_000),
            ("middle", file.length / 2, 1 << 20),
        ] {
            let asked = Date()
            let (answer, data) = try await get(torrent.streamURL, "\(start)-\(start + count - 1)")
            precondition(answer.statusCode == 206, "\(answer.statusCode)")
            precondition(answer.value(forHTTPHeaderField: "Content-Range") == "bytes \(start)-\(start + count - 1)/\(file.length)")
            precondition(Int64(data.count) == count, "\(data.count)")
            let sum = SHA256.hash(data: data).prefix(6).map { String(format: "%02x", $0) }.joined()
            say(String(format: "%@: 206, %d bytes in %.1f s, sha256 %@, first bytes %@", name, data.count,
                       Date().timeIntervalSince(asked), sum,
                       data.prefix(12).map { String(format: "%02x", $0) }.joined()))
        }
        let (bad, _) = try await get(torrent.streamURL, "\(file.length)-")
        precondition(bad.statusCode == 416)
        say("past the end: 416")
        let stats = try await kit.stats(torrent.infoHash)
        say("stats: \(stats)")
        try await kit.pause(torrent.infoHash)
        say("paused: \(try await kit.stats(torrent.infoHash).state)")
        say("revive: \(try await kit.revive())")
        // Reading again starts it again.
        let (again, _) = try await get(torrent.streamURL, "\(file.length / 4)-\(file.length / 4 + 99_999)")
        say("read after pause: \(again.statusCode), state \(try await kit.stats(torrent.infoHash).state)")
        try await kit.remove(torrent.infoHash, deleteFiles: true)
        say("swept: \(try await kit.sweep(maxBytes: 0))")

        // Cancelling, and an answer when nobody is there.
        let nobody = String(repeating: "ab", count: 20)
        let waiting = Task { try await kit.add(nobody) }
        try await Task.sleep(for: .seconds(1))
        let cancelled = Date()
        waiting.cancel()
        do { _ = try await waiting.value; preconditionFailure() } catch is CancellationError {
            say(String(format: "cancelled after %.2f s", Date().timeIntervalSince(cancelled)))
        }
        do { _ = try await kit.add(nobody, timeoutSeconds: 10); preconditionFailure() } catch { say("nobody there: \(error.localizedDescription)") }
        do { _ = try await kit.add("hello"); preconditionFailure() } catch { say("not a link: \(error.localizedDescription)") }
        await kit.stop()
        precondition(!kit.isRunning)
        say("ALL GOOD")
    }
}
