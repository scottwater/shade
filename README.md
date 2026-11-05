# macuake

> **Alpha** — Quake-style drop-down terminal for macOS, powered by [Ghostty](https://ghostty.org).

One hotkey. Instant terminal. `Option+Space` slides it down from the top of any screen.

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)
![Swift 5.9](https://img.shields.io/badge/Swift-5.9-orange?logo=swift)
![License: MIT](https://img.shields.io/badge/License-MIT-blue)

## Features

- **GPU-accelerated** — GhosttyKit Metal renderer. True color, ligatures, GPU text shaping.
- **Hotkey toggle** — `Option+Space` (customizable) from any app. No Dock icon.
- **Tabs & split panes** — multiple sessions with horizontal/vertical splits.
- **Ghostty themes** — use any Ghostty config for fonts, colors, opacity, keybindings.
- **Auto-updates** — Sparkle integration with EdDSA-signed releases. Off in this fork; see [Fork identity and updates](#fork-identity-and-updates).
- **Multi-display** — follows cursor across screens, notch-aware.

## Install

This fork has no prebuilt downloads or Homebrew cask, so install it by [building from source](#build-from-source).

The DMG on [upstream's releases page](https://github.com/menemy/macuake/releases) and upstream's Homebrew cask install **upstream macuake, not this fork**. That app has upstream's bundle identity and turns on Sparkle updates from upstream's feed. See [Fork identity and updates](#fork-identity-and-updates).

### Build from source

Requires: macOS 14+, full Xcode with a Swift 6.x toolchain (the command line tools alone are not enough), and [Zig 0.15.x](https://ziglang.org/download/) to build GhosttyKit (`brew install zig@0.15`).

```bash
git clone --recursive https://github.com/scottwater/macuake.git
cd macuake
./scripts/build-ghostty.sh     # build GhosttyKit xcframework (or download it, see below)
./scripts/build-install.sh     # build and sign build/Macuake.app
```

#### GhosttyKit: build it or download it

Both scripts first check that `vendor/ghostty` is an initialized checkout at the commit this repo pins. If it isn't, they stop and tell you to run `git submodule update --init --recursive vendor/ghostty`.

- **Build from source** (`./scripts/build-ghostty.sh`, add `--universal` for both architectures). Nothing prebuilt is trusted. Needs Zig 0.15.x. To build a different Ghostty commit while bumping the submodule, set `GHOSTTY_ALLOW_UNPINNED=1`.
- **Download a prebuilt framework** (`./scripts/download-ghosttykit.sh`). Downloads `GhosttyKit.xcframework.tar.gz` from the `ghosttykit-<ghostty-commit>` release on `menemy/macuake` (override with `GHOSTTYKIT_REPO=owner/repo`). This fork publishes no such releases, so it uses upstream's by default. If the release is missing, the script builds from source instead.

How the download is trusted: the only thing the script trusts is [`scripts/ghosttykit.sha256`](scripts/ghosttykit.sha256), a digest committed in this repo for each Ghostty commit. The script downloads into a private temp directory, checks the file's SHA-256 against that digest, checks that the archive holds only a well-formed `GhosttyKit.xcframework`, and only then installs it into `vendor/ghostty/macos/`. A mismatch, an unexpected layout or a missing digest installs nothing. A checksum published next to the asset, including the one GitHub shows for release assets, comes from the same place as the asset, so it adds no trust and the script never consults it. A framework that is already installed is left alone and not re-verified.

When the submodule moves to a new Ghostty commit, pin its digest:

```bash
./scripts/download-ghosttykit.sh --print-digest            # download and print the line to add
./scripts/download-ghosttykit.sh --print-digest FILE.tar.gz  # or hash a tarball you already have
```

Before you commit the printed line, check it against a source you trust, such as a digest the release's maintainer gives you out of band. The build isn't byte-for-byte reproducible, so a tarball you build yourself won't match. If you would rather trust only your own build, use `build-ghostty.sh`, or publish your own release and pin its digest with `GHOSTTYKIT_REPO`. The digest pinned today, for Ghostty `332b2ae`, was recorded from upstream's release asset and was not independently verified.

#### Building the app

`build-install.sh` changes nothing outside the repo unless you pass `--install`, which installs the app as `/Applications/Macuake_dev.app`. Use `--universal` or `--arch x86_64` to choose architectures. Without a Developer ID identity it signs ad-hoc. Run `./scripts/build-install.sh --help` for details.

For a quick debug build without an app bundle, run `swift build`.

### Fork identity and updates

This is a personal fork of [menemy/macuake](https://github.com/menemy/macuake). It uses its own bundle identifier, `com.scottw.macuake`, so it doesn't share an identity with upstream builds (`com.maquake.app`, from upstream's DMG or Homebrew cask). The fork's release workflow publishes no Homebrew cask.

- **Settings start fresh.** The fork keeps its preferences in `~/Library/Preferences/com.scottw.macuake.plist`. Nothing is copied from an upstream install, on purpose: upstream preferences can hold permissions you granted to that app, and the fork shouldn't inherit them silently. Set your hotkey and appearance choices again in Settings. To reset the fork's preferences, quit it and run `defaults delete com.scottw.macuake`.
- **No automatic updates.** `MaQuake/Resources/Info.plist` has no `SUFeedURL` or `SUPublicEDKey`, so Sparkle never starts and the fork never offers or installs upstream releases. The Check for Updates menu item and the Updates settings are hidden. Update by pulling and rebuilding.
- **Adding a fork-controlled feed later.** Generate a key pair with Sparkle's `generate_keys`, publish an appcast signed with the private key, then add `SUFeedURL` (the appcast URL) and `SUPublicEDKey` (the public key) to `Info.plist`. The updater and its UI turn on when `SUFeedURL` is present. Never point it at upstream's feed or reuse upstream's key.
- **Running alongside upstream.** The two apps don't stop each other launching, and the fork claims no shared socket or port, so it never competes with upstream for one.

## Usage

Launch macuake — it lives in the menu bar (no Dock icon). Press `Option+Space` to toggle.

| Shortcut | Action |
|----------|--------|
| `Option+Space` | Toggle terminal |
| `Cmd+T` | New tab |
| `Cmd+W` | Close tab |
| `Cmd+D` | Split horizontal |
| `Cmd+Shift+D` | Split vertical |
| `Cmd+]` / `Cmd+[` | Next / previous pane |
| `Cmd+1`..`9` | Switch to tab N |
| `Cmd+,` | Settings |

### Ghostty config

macuake uses your Ghostty config (`~/.config/ghostty/config`). Open or reload it from Settings → Terminal Appearance.

## Architecture

```
MaQuake/Sources/MaQuake/
├── Panes/            # PaneManager, PaneNode tree
├── Settings/         # SettingsView, HelpView
├── Tabs/             # TabManager, TabBarView
├── Terminal/         # GhosttyApp, GhosttyBackend, GhosttyTerminalView
├── Updates/          # SparkleUpdater
└── Window/           # WindowController, TerminalPanel, ScreenDetector
```

- **GhosttyKit** — vendored xcframework, GPU Metal terminal engine
- **KeyboardShortcuts** — global hotkey (sindresorhus)
- **Sparkle** — auto-updates (off unless `Info.plist` names a feed)
- **SPM** project (not Xcode), `swift build` / `swift test`

## License

MIT
