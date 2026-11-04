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
- **Auto-updates** — Sparkle integration with EdDSA-signed releases.
- **Multi-display** — follows cursor across screens, notch-aware.

## Install

Download from [Releases](https://github.com/menemy/macuake/releases), or:

```bash
curl -LO https://github.com/menemy/macuake/releases/latest/download/Macuake.dmg
open Macuake.dmg
# Drag to /Applications
```

### Build from source

Requires: macOS 14+, full Xcode with a Swift 6.x toolchain (the command line tools alone are not enough), and [Zig 0.15.x](https://ziglang.org/download/) to build GhosttyKit (`brew install zig@0.15`).

```bash
git clone --recursive https://github.com/menemy/macuake.git
cd macuake
./scripts/build-ghostty.sh     # build GhosttyKit xcframework
./scripts/build-install.sh     # build and sign build/Macuake.app
```

`build-install.sh` changes nothing outside the repo unless you pass `--install`, which installs the app as `/Applications/Macuake_dev.app`. Use `--universal` or `--arch x86_64` to choose architectures. Without a Developer ID identity it signs ad-hoc. Run `./scripts/build-install.sh --help` for details.

For a quick debug build without an app bundle, the pinned MCP swift-sdk needs Swift 5 language mode:

```bash
swift build -Xswiftc -swift-version -Xswiftc 5
```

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
2. macuake creates a random access token in `~/Library/Application Support/macuake/mcp-token`. Only your user account can read the file (mode `0600`). Use **Copy Token** in Settings, or read the file.
3. Clients must send the token on every request as `Authorization: Bearer <token>`. Requests without it get `401 Unauthorized`.

Add to Claude Code:

```bash
claude mcp add --transport http macuake http://127.0.0.1:19876/mcp \
  --header "Authorization: Bearer $(cat ~/Library/Application\ Support/macuake/mcp-token)"
```

**Rotate Token** in Settings replaces the token right away, and clients using the old one are rejected from their next request. Setting MCP server to **Disabled** stops the listener at once. If you are upgrading, an older "Ask on first request" setting now counts as disabled, and clients you had already set up need the token added.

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
- **Sparkle** — auto-updates
- **SPM** project (not Xcode), `swift build` / `swift test`

## License

MIT
