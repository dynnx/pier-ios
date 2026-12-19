<div align="center">

<img src="docs/images/icon.png" width="110" alt="Pier icon">

# Pier for iPhone and iPad

Movies, shows, anime, manga, books, sports and live TV from the Stremio addons you choose, in a native app.

[**Install**](#install) · [**Pier for Apple TV**](https://github.com/dynnx/pier-apple-tv) · [**Pier for Google TV**](https://github.com/dynnx/pier-google-tv) · [**Pier for Mac**](https://github.com/dynnx/pier-mac) · [**Pier Server**](https://github.com/dynnx/pier-server) · [**Discord**](https://discord.gg/XyCFpTjRcE)

<img src="docs/images/home.jpg" width="23%" alt="Home"> <img src="docs/images/discover.jpg" width="23%" alt="Discover"> <img src="docs/images/manga.jpg" width="23%" alt="Manga"> <img src="docs/images/detail.jpg" width="23%" alt="A movie page">

</div>

> [!NOTE]
> Pier is based on [Harbor](https://github.com/HarborCommunity/Harbor) by HarborCommunity (MIT license). It is not the official Harbor. Please report problems with the iPhone app [here](https://github.com/dynnx/pier-ios/issues), not there.

## The Pier apps

| Device | App | Get it |
| --- | --- | --- |
| iPhone, iPad | **Pier for iPhone and iPad** (you are here) | [Install](#install) |
| Mac | [Pier for Mac](https://github.com/dynnx/pier-mac) | [Install](https://github.com/dynnx/pier-mac#install) |
| Apple TV | [Pier for Apple TV](https://github.com/dynnx/pier-apple-tv) | [Install](https://github.com/dynnx/pier-apple-tv#install) |
| Google TV, Android TV | [Pier for Google TV](https://github.com/dynnx/pier-google-tv) | [Install](https://github.com/dynnx/pier-google-tv#install) |
| Any browser, from your own computer | [Pier Server](https://github.com/dynnx/pier-server) | [Install](https://github.com/dynnx/pier-server#install) |
| Windows | [Pier for Windows](https://github.com/dynnx/pier-windows) | [Releases](https://github.com/dynnx/pier-windows/releases) |
| Linux | [Harbor](https://github.com/HarborCommunity/Harbor), the original | [Releases](https://github.com/HarborCommunity/Harbor/releases) |

Have Pier on a TV too? Your iPhone becomes the [remote for it](#use-it-as-your-tv-remote).

## Install

You need iOS or iPadOS 26 or newer. Pier isn't on the App Store, so pick one of these:

| | You need | Best if |
| --- | --- | --- |
| [**A. AltStore**](#a-altstore) | A Mac or PC, once | You want updates on the phone |
| [**B. Sideloadly**](#b-sideloadly) | A Mac or PC, and a cable | You want it quick |
| [**C. One command**](#c-one-command-on-a-mac) | A Mac with Xcode 27 | You have a Mac with Xcode anyway |

A free Apple account is enough for all three. Apple makes apps signed with a free account stop opening after 7 days. AltStore can renew Pier for you; with the others, install it again and your data stays.

### A. AltStore

1. Set up [AltStore Classic](https://faq.altstore.io) on your iPhone.
2. On the iPhone, open **[Add Pier to AltStore](https://altstore.io/source/raw.githubusercontent.com/dynnx/pier-ios/main/altstore.json)**.
3. Tap **Free** next to Pier.

Using SideStore? Add this source by hand:

```
https://raw.githubusercontent.com/dynnx/pier-ios/main/altstore.json
```

Want betas? They come first and more often. Add this source instead (it has the public versions too):

```
https://raw.githubusercontent.com/dynnx/pier-ios/main/altstore-beta.json
```

With either source, AltStore and SideStore update Pier in the background. Pier also checks GitHub itself: pick **Public** or **Beta** in **Settings > Updates**.

### B. Sideloadly

1. Download **[Pier-iOS.ipa](https://github.com/dynnx/pier-ios/releases/latest/download/Pier-iOS.ipa)**.
2. Install [Sideloadly](https://sideloadly.io) on your computer and connect the iPhone with a cable.
3. Drag the file into Sideloadly, enter your Apple account and press **Start**.
4. On the iPhone, trust yourself in **Settings > General > VPN & Device Management**, and turn on **Settings > Privacy & Security > Developer Mode**.

### C. One command, on a Mac

Sign in to Xcode once (**Xcode > Settings > Accounts**), connect the iPhone, then paste this in Terminal:

```bash
git clone https://github.com/dynnx/pier-ios.git && cd pier-ios && ./install.sh
```

It finds your iPhone, signs Pier with your account, installs it and opens it. To update later, run `git pull && ./install.sh` in the same folder.

## First five minutes

Every step is optional.

1. **Sign in to Stremio** to bring your addons and library, or add addons by link under the puzzle piece.
2. **Add a free [TMDB key](https://www.themoviedb.org/settings/api)** in Settings for more rows and better artwork.
3. **Link a debrid service** (Real-Debrid, AllDebrid, Premiumize, Debrid-Link or TorBox) if your addons return torrents. Without one, Pier plays the torrent itself: slower, and other people in it can see your internet address.

## What's inside

- **Player:** mpv, so nearly every format plays. Picture in picture, skip intro, subtitles and gestures.
- **Discover:** genres, awards, a swipeable queue and Surprise Me.
- **Manga:** MangaDex, your own Suwayomi server, or Seanime manga extensions you add by link.
- **Books:** one library over free sources such as Project Gutenberg and the Internet Archive, plus audiobooks and your own book servers.
- **Live TV:** your M3U or Xtream playlists with a programme guide and multiview, and free channel lists you can choose to add.
- **Sports:** live scores, game and team pages and esports, for the teams and sports you pick, with a widget and Lock Screen scores.
- **Your own layout:** choose what is in the menu (**Customize menu** in Discover) and on Home (**Customize Home**, at the bottom of Home).
- **Offline:** download movies, episodes and manga. Without a connection, Pier shows what's saved. Only direct video files can be downloaded, such as debrid links.
- **Casting** to AirPlay, Chromecast, Roku, DLNA and other Pier apps, from one list.
- **The same on every device:** sign in with GitHub and your profiles, themes, teams and settings follow you. With a passphrase only you know, keys, sign-ins, addons and extensions come along too, encrypted.
- **Together:** watch in sync with friends.
- **Your servers and lists:** Plex, Jellyfin, Emby, Trakt, Simkl, AniList and MyAnimeList.
- **Language learning:** [Subling](https://github.com/dynnx/Subling)'s dual subtitles and word look-up, off until you turn it on.

## Use it as your TV remote

1. Install [Pier for Apple TV](https://github.com/dynnx/pier-apple-tv) or [Pier for Google TV](https://github.com/dynnx/pier-google-tv) and open it.
2. On the iPhone, on the same Wi-Fi, open Pier's **Settings > TV remote** and choose your TV.
3. Type the code the TV shows. You only do this once.

The remote moves around Pier, types in Search and controls what is playing. Pier has to be open on the TV.

For Pier in a browser, turn on **Use an iPhone as the remote** in its Settings, under Remotes. Then choose **Add by address** on the iPhone and type the address shown there.

While Pier plays on an Apple TV, the iPhone shows it on the Lock Screen and in Control Center by itself, with pause, skip and the progress bar, because the Apple TV app reports what it plays to the system. Pier on the phone doesn't need to be open for that.

## If something goes wrong

| What you see | What to do |
| --- | --- |
| "Untrusted Developer" | Settings > General > VPN & Device Management, tap your account, Trust |
| Pier won't open after a week | The free signature ran out. Refresh it in AltStore, or install again |
| "Developer Mode required" | Settings > Privacy & Security > Developer Mode |
| A title has no streams | Add an addon that has it. Pier comes without any sources |
| `install.sh` stops | It says what to fix. The full log is in `build/install.log` |

Still stuck? Ask in [PIER Community on Discord](https://discord.gg/XyCFpTjRcE) or [open an issue](https://github.com/dynnx/pier-ios/issues).

## For developers

Open `Harbor.xcodeproj` in Xcode 27 and choose your team under Signing & Capabilities. Use a bundle identifier of your own there, or let `./install.sh` set both up. The player downloads by itself.

- `project.yml` is the source of the Xcode project. After adding files, run `xcodegen generate`.
- `scripts/make-ipa.sh` builds the unsigned `.ipa` for a release.
- `PlayerHarness` is a small app for testing the player on its own.

## Credits and license

[MIT](LICENSE). The design and many ideas come from [Harbor](https://github.com/HarborCommunity/Harbor) and its contributors. Playback is [mpv](https://mpv.io) and FFmpeg through [MPVKit](https://github.com/mpvkit/MPVKit) (LGPL). See [THIRD_PARTY.md](THIRD_PARTY.md).

Pier hosts no media and comes with no content addons. Use it with media you have the right to watch. It is not affiliated with Stremio.
