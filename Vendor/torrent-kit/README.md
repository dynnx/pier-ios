# PierTorrent

Plays torrents on iPhone, iPad and Apple TV over a web address on the device itself,
`http://127.0.0.1:<port>/<random token>/...`, which any player can open and seek in.
Built on [librqbit](https://github.com/ikatson/rqbit) (Apache-2.0).

## Use it in an app

Add `PierTorrent.xcframework` (a static library: "Do Not Embed") and copy
`Swift/TorrentKit.swift` into the app. iOS 26.0 and tvOS 18.0 or later, arm64.

```swift
let kit = TorrentKit.shared                                   // final class, Sendable

try await kit.start(_ options: Options = Options()) -> Int    // port; does nothing while it runs
await kit.stop()
kit.isRunning                                                 // Bool
try await kit.revive() -> Revived                             // port, portChanged, restarted

try await kit.add(_ link: String, trackers: [String] = [], fileIdx: Int? = nil,
                  filename: String? = nil, season: Int? = nil, episode: Int? = nil,
                  timeoutSeconds: Int = 45) -> Torrent
    // infoHash, name, files [idx, name, length], fileIdx, streamURL
try await kit.stats(_ infoHash: String) -> Stats
    // state (.starting .live .finished .paused .error), error, peers, seeders, peersKnown,
    // downloadSpeed, uploadSpeed (bytes/s), fileIdx, downloaded, total, progress (0...1),
    // fetched, readers
try await kit.streamURL(for infoHash: String, fileIdx: Int? = nil) -> URL
try await kit.pause(_ infoHash: String)
try await kit.resume(_ infoHash: String)
try await kit.remove(_ infoHash: String, deleteFiles: Bool = false)
try await kit.sweep(maxBytes: Int64? = nil) -> Swept          // cacheBytes, freedBytes, removed
```

Errors are `TorrentKit.Failure` with a `code` and a `message` that can be shown, such as
"No one is sharing this right now.". A cancelled `add` throws `CancellationError`.

What the app has to do:

1. `start()` before the first torrent.
2. `add(...)`, then give `streamURL` to the player. `link` is a magnet link or a 40 digit
   info hash. The file is chosen by `filename`, then `fileIdx`, then the episode, then size.
3. `remove(infoHash)` when the player closes. The files stay, so it opens again quickly.
4. `revive()` every time the app comes back to the front. If `restarted` is true, open the
   address again in the player; if `portChanged` is true, get it from `streamURL(for:)`.

If nobody sends anything, the address answers with an error after 30 seconds (60 while
something arrives) and names the reason in the header `x-pier-error`.

## Limits

| Option | Default | |
|---|---|---|
| `cacheDir` | Caches/PierTorrent | the system may clear it |
| `maxCacheBytes` | 1 GiB | a longer film plays, what was watched makes room |
| `uploadLimit` | 256 KiB/s | 0 for none |
| `downloadLimit` | none | |
| `maxPeers` | 70 per torrent | |
| `dht` | on | finds people without a tracker |
| `allowInbound` | off | no open port, no router setup |
| `idlePauseSeconds` | 300 | unwatched torrents stop using the network |

500 MB of the device stay free where possible. The oldest torrents go first, never the one
that plays. Other people's devices in the home network are never contacted.

## Build

    rustup target add aarch64-apple-ios aarch64-apple-ios-sim aarch64-apple-tvos aarch64-apple-tvos-sim
    ./build-xcframework.sh          # JOBS=4 for fewer cores

The C functions behind the Swift file are described in `include/PierTorrent/pier_torrent.h`.
Only those are visible in the library, so it does not clash with other Rust libraries.

Checks: `cargo test`, `scripts/check-link.sh` (links a program for every slice),
`scripts/check-panics.sh`, and `scripts/check-live.sh` (streams Sintel over the internet).

## Licenses

Apache-2.0. `THIRD-PARTY.txt` lists every Rust crate inside. `vendor/` has changed copies
of librqbit, librqbit-dht, librqbit-tracker-comms and librqbit-sha1-wrapper (Apache-2.0).
