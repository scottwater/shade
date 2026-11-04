# maquake Control API

Unix domain socket server at `/tmp/macuake.sock`. Send JSON, receive JSON.

If another running macuake (such as an upstream build) already serves that path, this app leaves it alone and does not listen; Settings → API says the socket is in use by another macuake.

## Protocol

Connect to the socket, send a single JSON object with an `"action"` field, read the response. Each response has `"ok": true/false`. On error: `"error": "message"`.

```bash
echo '{"action":"state"}' | nc -U /tmp/macuake.sock
```

## Actions

### Window Control

| Action | Description | Params | Response |
|--------|-------------|--------|----------|
| `toggle` | Toggle show/hide | — | `{"ok":true}` |
| `show` | Show terminal | — | `{"ok":true}` |
| `hide` | Hide terminal | — | `{"ok":true}` |
| `pin` | Pin (stay visible) | — | `{"ok":true}` |
| `unpin` | Unpin (auto-hide) | — | `{"ok":true}` |

### State

#### `state`

Returns current window state.

```json
{"action":"state"}
```

Response:

```json
{
  "ok": true,
  "visible": true,
  "pinned": false,
  "tab_count": 2,
  "active_tab_index": 0,
  "active_session_id": "UUID",
  "width_percent": 75,
  "height_percent": 50
}
```

#### `list`

Returns all tabs.

```json
{"action":"list"}
```

Response:

```json
{
  "ok": true,
  "count": 2,
  "tabs": [
    {
      "session_id": "UUID",
      "index": 0,
      "title": "zsh",
      "active": true,
      "cwd": "/Users/user"
    }
  ]
}
```

### Tab Management

#### `new-tab`

Create a new terminal tab. Optionally specify starting directory.

```json
{"action":"new-tab"}
{"action":"new-tab", "directory":"/tmp"}
```

Response: `{"ok":true, "session_id":"UUID"}`

#### `focus`

Switch to a tab by session ID or index.

```json
{"action":"focus", "session_id":"UUID"}
{"action":"focus", "index": 1}
```

#### `close-session`

Close a session (pane) by `session_id`, or a whole tab by `tab_id`. With neither, closes the focused pane of the active tab. Closing a tab's last pane closes the tab.

```json
{"action":"close-session"}
{"action":"close-session", "session_id":"UUID"}
{"action":"close-session", "tab_id":"TAB_ID"}
{"action":"close-session", "session_id":"UUID", "force":true}
```

The API never prompts. Closing a busy session is refused unless you pass `"force": true`; for a tab, every pane is checked. Nothing is closed when the request is refused (the error text is fixed; it is not specific to what the session is doing):

```json
{"ok":false, "error":"session busy: a process is still running; pass \"force\": true to close anyway", "busy_session_ids":["UUID"]}
```

A session counts as busy when Ghostty cannot tell its shell is idle at a prompt. This is Ghostty's `confirm-close-surface` check. Telling an idle prompt apart needs Ghostty's shell integration; without it, every live shell counts as busy, even one sitting at its prompt. macuake loads shell integration when it finds Ghostty's resources: `GHOSTTY_RESOURCES_DIR`, `/Applications/Ghostty.app`, or a Homebrew install of Ghostty (`/opt/homebrew/share/ghostty` or `/usr/local/share/ghostty`); `shell-integration = detect` in your Ghostty config (the default) then sets it up for shells Ghostty supports. Set `confirm-close-surface = false` in your Ghostty config to treat every session as idle, or `always` to treat every session as busy.

The app applies the same check to closes made from the UI (⌘W, a tab's close button, middle-click, Close Pane) and to quitting: it asks before closing a busy session. Settings → "Always confirm before quitting" (off by default) also asks before quitting when every shell is idle.

### Terminal I/O

All I/O actions target the active tab by default. Pass `"session_id"` to target a specific tab.

#### `execute`

Send a command (appends `\n`).

```json
{"action":"execute", "command":"ls -la"}
{"action":"execute", "command":"ls", "session_id":"UUID"}
```

#### `paste`

Send raw text (no newline appended). Useful for multi-line content.

```json
{"action":"paste", "text":"hello world"}
```

#### `read`

Read terminal screen content. Returns last N lines (default 20).

```json
{"action":"read"}
{"action":"read", "lines": 50}
{"action":"read", "session_id":"UUID"}
```

Response:

```json
{
  "ok": true,
  "session_id": "UUID",
  "lines": ["$ ls", "file1  file2"],
  "rows": 24,
  "cols": 80
}
```

#### `control-char`

Send a control character or special key.

```json
{"action":"control-char", "key":"c"}
```

Supported keys: `c` (Ctrl+C), `d` (Ctrl+D), `z` (Ctrl+Z), `a`, `e`, `k`, `l`, `u`, `w`, `enter`, `esc`, `tab`.

## Errors

```json
{"ok":false, "error":"session not found"}
{"ok":false, "error":"session busy: ...", "busy_session_ids":["UUID"]}
{"ok":false, "error":"not a terminal tab"}
{"ok":false, "error":"missing command"}
{"ok":false, "error":"unknown action: foo"}
```

## MCP over HTTP

The same actions are available as MCP tools at `http://127.0.0.1:19876/mcp` (snake_case names such as `close_session`, `control_char`). The MCP server is off by default; enable it in Settings → API.

Every HTTP request must carry `Authorization: Bearer <token>`. The token lives in `~/Library/Application Support/<bundle id>/mcp-token` (`com.scottw.macuake` for this fork), a file only your user can read (mode `0600`). Settings → API can copy or rotate it, and shows whether the server is listening.

| Status | Meaning |
|--------|---------|
| `401` | Token missing or wrong (including a token that has since been rotated) |
| `403` | MCP is disabled in Settings |
| `421` | `Host` header is not a loopback name (DNS-rebinding protection) |

The listener binds to `127.0.0.1` and `::1` only and refuses connections from any other address.
