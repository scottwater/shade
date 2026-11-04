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
- **MCP server** — built-in HTTP server (port 19876) with 17 tools. Control from Claude Code, Cursor, or any MCP client.
- **Socket API** — Unix socket at `/tmp/macuake.sock` for scripting.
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

For a quick debug build without an app bundle, the pinned MCP swift-sdk needs Swift 5 language mode:

```bash
swift build -Xswiftc -swift-version -Xswiftc 5
```

### Fork identity and updates

This is a personal fork of [menemy/macuake](https://github.com/menemy/macuake). It uses its own bundle identifier, `com.scottw.macuake`, so it doesn't share an identity with upstream builds (`com.maquake.app`, from upstream's DMG or Homebrew cask). The fork's release workflow publishes no Homebrew cask.

- **Settings start fresh.** The fork keeps its preferences in `~/Library/Preferences/com.scottw.macuake.plist`. Nothing is copied from an upstream install, on purpose: upstream preferences can hold API and MCP permissions you granted to that app, and the fork shouldn't inherit them silently. A fresh fork starts with the MCP server disabled and socket API access unset. Set your hotkey, appearance and access choices again in Settings. To reset the fork's preferences, quit it and run `defaults delete com.scottw.macuake`.
- **No automatic updates.** `MaQuake/Resources/Info.plist` has no `SUFeedURL` or `SUPublicEDKey`, so Sparkle never starts and the fork never offers or installs upstream releases. The Check for Updates menu item and the Updates settings are hidden. Update by pulling and rebuilding.
- **Adding a fork-controlled feed later.** Generate a key pair with Sparkle's `generate_keys`, publish an appcast signed with the private key, then add `SUFeedURL` (the appcast URL) and `SUPublicEDKey` (the public key) to `Info.plist`. The updater and its UI turn on when `SUFeedURL` is present. Never point it at upstream's feed or reuse upstream's key.
- **Running alongside upstream.** The two apps don't stop each other launching, and the fork keeps its MCP token in its own folder, `~/Library/Application Support/com.scottw.macuake/`, so upstream's token and its Homebrew uninstall never touch it. Two things are still shared on purpose, so existing scripts and MCP clients keep working: the socket path `/tmp/macuake.sock` and MCP port 19876. Whichever app starts first keeps each of them. The other app no longer takes the socket over; Settings → API shows that the socket is in use by another macuake, or that the MCP server is enabled but not listening. To use the socket API or MCP with this fork, quit upstream first and relaunch the fork.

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

macuake uses your Ghostty config (`~/.config/ghostty/config`). Open it from Settings or:

```bash
echo '{"action":"state"}' | nc -U /tmp/macuake.sock
```

## MCP Server

The MCP server is **off by default**. An MCP client with access can read terminal output and run commands as you, so turn it on only if you need it.

1. Open Settings → API and set **MCP server** to **Enabled**. The server starts right away and listens only on this Mac's loopback addresses (`127.0.0.1` and `::1`, port 19876).
2. macuake creates a random access token in `~/Library/Application Support/com.scottw.macuake/mcp-token` (the folder is named after the app's bundle identifier). Only your user account can read the file (mode `0600`). Use **Copy Token** in Settings, or read the file. Settings → API shows whether the server is listening and, if not, why.
3. Clients must send the token on every request as `Authorization: Bearer <token>`. Requests without it get `401 Unauthorized`.

Add to Claude Code:

```bash
claude mcp add --transport http macuake http://127.0.0.1:19876/mcp \
  --header "Authorization: Bearer $(cat ~/Library/Application\ Support/com.scottw.macuake/mcp-token)"
```

**Rotate Token** in Settings replaces the token right away, and clients using the old one are rejected from their next request. Setting MCP server to **Disabled** stops the listener at once. If you are upgrading, an older "Ask on first request" setting now counts as disabled, and clients you had already set up need the token added. Earlier fork builds kept the token in `~/Library/Application Support/macuake/mcp-token`, which upstream shares; the fork now creates a new token in its own folder, so copy it into your clients again.

17 tools available: `state`, `list`, `toggle`, `show`, `hide`, `pin`, `unpin`, `new_tab`, `focus`, `close_session`, `execute`, `read`, `paste`, `control_char`, `clear`, `split`, `set_appearance`.

### Pane support

```bash
# List tabs with pane tree
claude> list(include_panes=true)

# Focus a specific pane
claude> focus(pane_id="...")

# Navigate panes
claude> focus(direction="next")

# Close a pane (not the whole tab)
claude> close_session(pane_id="...")
```

## Socket API

See [API.md](API.md) for the full reference.

```bash
# Execute a command
echo '{"action":"execute","command":"ls -la"}' | nc -U /tmp/macuake.sock

# Read terminal output
echo '{"action":"read","lines":50}' | nc -U /tmp/macuake.sock

# Split pane
echo '{"action":"split","direction":"h"}' | nc -U /tmp/macuake.sock
```

## Architecture

```
MaQuake/Sources/MaQuake/
├── API/              # ControlServer (socket API)
├── MCP/              # MCPHTTPServer (MCP over HTTP)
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
