# Third-party code

| What | Where | License |
| --- | --- | --- |
| [Harbor](https://github.com/HarborCommunity/Harbor) | The app this is a port of: design, artwork, data files and behaviour | MIT |
| [Subling](https://github.com/dynnx/subling) | `Harbor/Subling` | MIT |
| Manga extension runtime (TypeScript, cheerio and others) | `Harbor/Resources/MangaExtensions` | Listed in [LICENSES.txt](Harbor/Resources/MangaExtensions/LICENSES.txt) |
| [Anime4K](https://github.com/bloc97/Anime4K) | `Harbor/Resources/Anime4K` | MIT, (c) 2019-2021 bloc97; the text is in each file |
| [MPVKit](https://github.com/mpvkit/MPVKit) 1.0.0, LGPL build | mpv, FFmpeg and the libraries they use, as separate frameworks in the app | LGPL, and each library's own |
| [librqbit](https://github.com/ikatson/rqbit) and other Rust crates, changed copies in places | Torrent playing: `PierTorrent.xcframework`, `Harbor/Core/Torrents/TorrentKit.swift` | Apache-2.0, and each crate's own: [TorrentLicenses.txt](Harbor/Core/Torrents/TorrentLicenses.txt) |
| [SponsorBlock](https://sponsor.ajay.app) data (queried live, never bundled) | `Harbor/Core/SponsorBlock.swift` | CC BY-NC-SA 4.0: free, non-commercial use only, credit to the SponsorBlock community |

The player's source code and build scripts are on [MPVKit's page](https://github.com/mpvkit/MPVKit) and in the
repositories it links to. To use your own build of it, change the package in `Vendor/MPVKitLite/Package.swift` and build the app again.

Names and logos of streaming services, channels and teams belong to their owners.
