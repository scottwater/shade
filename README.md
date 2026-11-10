# Shade

> **Alpha.** A quick drop-down terminal for macOS, powered by [Ghostty](https://ghostty.org).

One hotkey. Instant terminal. `Option+Space` slides it down from the top of any screen, and the same key puts it away.

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)
![License: MIT](https://img.shields.io/badge/License-MIT-blue)

## What Shade is (and isn't)

Shade is a smaller, more focused fork of [macuake](https://github.com/menemy/macuake) by Maksim Nagaev. macuake did the hard work: the Ghostty integration, the drop-down panel, tabs and split panes. Shade keeps that core and drops everything else.

Shade does one job: give you a terminal the moment you want one, then get out of the way. It has:

- **No MCP server** and no AI agent integration.
- **No socket or scripting API.** Nothing outside the app can drive it.
- **No automatic updates.** It never phones home. You update by downloading a new release, or by pulling and rebuilding.

If you want those features, use [upstream macuake](https://github.com/menemy/macuake).

## Features

- **GPU-accelerated.** GhosttyKit's Metal renderer, with true color, ligatures and GPU text shaping.
- **Hotkey toggle.** `Option+Space` (customizable) from any app. No Dock icon.
- **Tabs and split panes.** Several sessions, split horizontally or vertically.
- **Your Ghostty config.** Fonts, colors, opacity and keybindings come from your existing Ghostty config.
- **Multi-display.** Follows the cursor across screens and knows about the notch.

## Install

Download a build, or build it yourself from source.

The DMG and Homebrew cask on [upstream's releases page](https://github.com/menemy/macuake/releases) install **macuake, not Shade**.

### Download

1. Get `Shade.dmg` from [Shade's releases page](https://github.com/scottwater/shade/releases). It's one universal build for Apple Silicon and Intel Macs on macOS 14 or later.
2. Open the DMG and drag Shade into Applications.
3. **First launch only:** the build isn't signed with an Apple Developer ID, so macOS blocks it the first time. Open Shade, dismiss the warning, then go to System Settings → Privacy & Security and click **Open Anyway**. Or skip the dialog by running:

   ```bash
   xattr -dr com.apple.quarantine /Applications/Shade.app
   ```

To update, download the new DMG and replace the app. Your settings are kept.

**Publishing a release:** push a version tag and GitHub Actions builds the DMG and attaches it to a release.

```bash
git tag v0.4.0
git push origin v0.4.0
```

### Build from source

It takes a few minutes the first time.

#### Requirements

- macOS 14 or later
- Full Xcode with a Swift 6.x toolchain. The command line tools alone aren't enough. If `xcodebuild -version` fails, install Xcode and run `sudo xcode-select -s /Applications/Xcode.app`.
- Optional: [Zig 0.15.x](https://ziglang.org/download/) (`brew install zig@0.15`), only if you build GhosttyKit from source.

#### Quick start

```bash
git clone --recursive https://github.com/scottwater/shade.git
cd shade
./scripts/download-ghosttykit.sh       # fetch and verify the prebuilt GhosttyKit framework
./scripts/build-install.sh --install   # build, sign, and install /Applications/Shade_dev.app
open /Applications/Shade_dev.app
```

Shade lives in the menu bar. Press `Option+Space` to drop it down.

If you cloned without `--recursive`, run `git submodule update --init --recursive vendor/ghostty` first.

#### Building, step by step

**1. GhosttyKit.** Shade links Ghostty's terminal engine as an xcframework in `vendor/ghostty/macos/`. Get it one of two ways:

- **Download it** with `./scripts/download-ghosttykit.sh`. This usually needs no Zig. It downloads `GhosttyKit.xcframework.tar.gz` from the `ghosttykit-<ghostty-commit>` release on upstream's `menemy/macuake` repo (override with `GHOSTTYKIT_REPO=owner/repo`), and if the release is missing it falls back to building from source, which does need Zig.
- **Build it** with `./scripts/build-ghostty.sh` (add `--universal` for both architectures). Nothing prebuilt is trusted. This needs Zig 0.15.x. To build a Ghostty commit other than the pinned one, set `GHOSTTY_ALLOW_UNPINNED=1`.

Both scripts first check that `vendor/ghostty` is an initialized checkout at the commit this repo pins. If it isn't, they stop and tell you what to run.

**2. The app.** Run `./scripts/build-install.sh`:

| Command | Result |
|---------|--------|
| `./scripts/build-install.sh` | Builds `build/Shade.app` for this Mac. Touches nothing outside the repo. |
| `./scripts/build-install.sh --install` | Builds and installs `/Applications/Shade_dev.app`. If a copy is already running, it asks that copy to quit first. |
| `--universal` or `--arch x86_64` | Chooses the architectures. |

Without a Developer ID it signs ad-hoc, so the app runs on the Mac that built it. To sign with a Developer ID and the hardened runtime, set `SIGNING_IDENTITY`. Run `./scripts/build-install.sh --help` for details.

**3. Tests and debug builds.** `swift build` gives a quick debug binary without an app bundle. `swift test`, or `./scripts/run-tests.sh` to run suite by suite, runs the unit tests.

#### How the GhosttyKit download is trusted

The script trusts exactly one thing: [`scripts/ghosttykit.sha256`](scripts/ghosttykit.sha256), a digest committed in this repo for each Ghostty commit. It downloads into a private temp directory, checks the file's SHA-256 against that digest, checks that the archive holds only a well-formed `GhosttyKit.xcframework`, and only then installs it into `vendor/ghostty/macos/`. A mismatch, an unexpected layout or a missing digest installs nothing. A checksum published next to the asset, including the one GitHub shows for release assets, comes from the same place as the asset, so it adds no trust and the script never consults it. A framework that is already installed is left alone and isn't re-verified.

When the submodule moves to a new Ghostty commit, pin its digest:

```bash
./scripts/download-ghosttykit.sh --print-digest              # download and print the line to add
./scripts/download-ghosttykit.sh --print-digest FILE.tar.gz  # or hash a tarball you already have
```

Before you commit the printed line, check it against a source you trust, such as a digest the release's maintainer gives you out of band. The build isn't byte-for-byte reproducible, so a tarball you build yourself won't match. If you'd rather trust only your own build, use `build-ghostty.sh`, or publish your own release and pin its digest with `GHOSTTYKIT_REPO`. The digest pinned today, for Ghostty `332b2ae`, was recorded from upstream's release asset and wasn't independently verified.

Also refresh the Ghostty resources Shade bundles, which must come from the same commit (see [`vendor/ghostty-resources`](vendor/ghostty-resources/README.md)). `build-install.sh` refuses to build when they don't match, and CI checks them:

```bash
./scripts/update-ghostty-resources.sh
```

### App identity and settings

Shade's bundle identifier is `com.scottw.shade`, so it never shares an identity, preferences or permissions with upstream macuake (`com.maquake.app`). Both can run side by side. Shade claims no socket or port.

- **Preferences** live in `~/Library/Preferences/com.scottw.shade.plist`. Nothing is copied from a macuake install, on purpose. Those preferences can hold permissions you granted to that app, and Shade shouldn't inherit them silently. To reset Shade's preferences, quit it and run `defaults delete com.scottw.shade`.
- **Updates are off.** `Shade/Resources/Info.plist` has no `SUFeedURL` or `SUPublicEDKey`, so Sparkle never starts, and the Check for Updates menu item and Updates settings stay hidden. To add a Shade-owned feed later, generate a key pair with Sparkle's `generate_keys`, publish an appcast signed with the private key, then add `SUFeedURL` and `SUPublicEDKey` to `Info.plist`. Never point it at upstream's feed or reuse upstream's key.

## Usage

Shade lives in the menu bar, with no Dock icon. Press `Option+Space` to toggle it.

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

Shade uses your Ghostty config (`~/.config/ghostty/config`). Open or reload it from Settings → Terminal Appearance.

You don't need Ghostty installed. Shade bundles the shell integration, `xterm-ghostty` terminfo and themes from the Ghostty version it's built on, and uses them even when Ghostty.app is present, because a different Ghostty's shell integration can call commands this one doesn't have. Shells also get a `ghostty` command that runs CLI actions such as `ghostty +list-themes`.

Shade turns on Ghostty's `ssh-env` shell integration feature by default, so `ssh` connects with `TERM=xterm-256color` and remote hosts without Ghostty's terminfo still work. A `shell-integration-features` line in your config replaces that default.

## Architecture

```
Shade/Sources/Shade/
├── Panes/            # PaneManager, PaneNode tree
├── Settings/         # SettingsView, HelpView
├── Tabs/             # TabManager, TabBarView
├── Terminal/         # GhosttyApp, GhosttyBackend, GhosttyTerminalView
├── Updates/          # SparkleUpdater (off unless Info.plist names a feed)
└── Window/           # WindowController, TerminalPanel, ScreenDetector
```

- **GhosttyKit**: vendored xcframework, the GPU Metal terminal engine
- **KeyboardShortcuts**: global hotkey (sindresorhus)
- **Sparkle**: update framework, off unless `Info.plist` names a feed
- **SwiftPM** project (no Xcode project needed): `swift build` / `swift test`

## Acknowledgements

Shade is forked from **[macuake](https://github.com/menemy/macuake)** by [Maksim Nagaev](https://github.com/menemy). The drop-down panel, the Ghostty integration, tabs, split panes and most of the code here started there. Shade trims it down to just the terminal. If Shade is useful to you, go star the original.

Shade also builds on:

- [Ghostty](https://ghostty.org) by Mitchell Hashimoto and contributors, the terminal engine
- [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) by Sindre Sorhus, the global hotkey
- [Sparkle](https://sparkle-project.org), the update framework
- [zsh-shift-select](https://github.com/jirutka/zsh-shift-select) by Jakub Jirutka, the basis of the zsh shift-select integration

## License

MIT, the same as macuake.
