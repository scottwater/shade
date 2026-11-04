# QUAK-12: Touch ID and screenshot interference while Macuake runs

Upstream report: <https://github.com/menemy/macuake/issues/12> (opened 2026-06-22, macOS Tahoe 26.5.1 25F80). Two later commenters confirm it. One of them (leonca-st, 2026-09-03) blames "a fullscreen overlay on top of every window … [that] continues after Macuake is collapsed".

## Finding

**The screenshot symptom is reproduced, and its cause is confirmed at the window level.** Macuake keeps one borderless panel the size of the whole screen. The panel is ordered in at all times, including while the terminal is hidden, and it sits at the floating level (CG layer 3), above every normal app window. Wherever the cursor is, the window-capture picker (Cmd+Shift+4, then Space) finds this panel first. Capturing it gives a screen-sized PNG that is almost fully transparent, and viewers show that as solid white. The Dock and the menu bar sit above layer 3, so the picker still finds them. That matches the report exactly.

**The Touch ID / password symptom is not reproduced.** I didn't trigger a real authorization prompt (out of scope). The most likely explanation is the same overlay: the App Store's authorization sheet is a layer-0 window, and Macuake's transparent panel from another process covers it. macOS protects authorization UI against windows that cover it (clickjacking defence) and may refuse input there. This is a hypothesis, not evidence. I ruled out one other candidate: Macuake doesn't hold secure keyboard input.

**One cause or two:** probably one, the always-on full-screen overlay. Only the screenshot half is proven. The manual check below can confirm or rule out the Touch ID half.

## Environment

| | |
|---|---|
| macOS | 27.0.1 (26A434), newer than the reporter's 26.5.1 |
| Hardware | MacBook Air Mac17,4, Apple M5, 32 GB |
| Display | built-in only, 1710×1107 pt (3420×2214 px), Dock auto-hidden |
| Build | `scripts/build-install.sh` (build only) at `2473068`, bundle id `com.scottw.macuake`, launched directly from `build/Macuake.app/Contents/MacOS/Macuake` |
| Other Macuake instances | none running (checked with `ps` before launch) |

## Steps and results

The helper tools are throwaway Swift programs. `winprobe <pid>` and `allwin` print `CGWindowListCopyWindowInfo(.optionOnScreenOnly)` rows: z-order, layer, alpha, sharing state and bounds. `pixstats` prints the mean RGBA of a PNG and its share of transparent and near-white pixels. The panel was shown, pinned and hidden through the control socket (`/tmp/macuake.sock`, actions `show`, `pin`, `unpin`, `hide`, `state`).

1. **Baseline, before launch:** `screencapture -x` of the full screen. Mean RGB 32/34/46, 0% transparent, normal desktop.
2. **After launch, terminal hidden (`visible:false`):** the window list shows Macuake owning one on-screen window. It is 1710×1107 at (0,0), layer 3, alpha 1, sharing state 1 (read-only, so capture is allowed). In z-order it sits under the menu bar (layer 24) and over every app window (layer 0: T3 Code, Slack, Chrome, Ghostty, Finder…).
   - Full-screen `screencapture -x`: matches the baseline (mean 32/34/46, 0% transparent). A whole-screen or region capture is **not** affected, because the panel's 0.001-alpha white background drops out when composited.
   - `screencapture -x -l <panel id>` (what the window picker captures when it lands on the panel): a 3420×2214 image, **100% transparent**, one colour. This is the "white screenshot".
3. **Shown and pinned (`visible:true, pinned:true`):** same window, same bounds, same layer 3. The window list doesn't change between shown and hidden.
   - Full-screen capture: normal content plus the terminal.
   - Panel capture: a screen-sized image, 62% transparent, with only the terminal rectangle drawn. On a white background everything outside the terminal shows as white.
4. **Hidden again** (`unpin`, `hide`): the window is still on screen at layer 3, full screen.
5. **Secure input:** `ioreg -l | grep kCGSSessionSecureInputPID` found no holder while the app ran. `MaQuake/Sources` never calls `EnableSecureEventInput`.
6. Quit: `kill -TERM` on the launched PID only. Afterwards no Macuake window was on screen.

What I didn't test: the interactive picker itself (Cmd+Shift+3/4 can't be driven without input automation), the reporter's macOS 26.5.1, multiple displays, and any Touch ID or password prompt.

## Source-level hypotheses

- `MaQuake/Sources/MaQuake/Window/WindowController.swift:124-133`: `repositionPanel()` sizes the panel to the **full screen frame**, not the terminal's rectangle. The terminal is drawn inside it by SwiftUI.
- `WindowController.swift:82-85`: the panel is `orderFrontRegardless()`-ed once in `init` and stays ordered in ("Panel is always visible at top of screen").
- `WindowController.swift:434-458`: `hide()` only animates the SwiftUI state and sets `ignoresMouseEvents = true` (line 448). It never orders the window out, which `TerminalPanel.swift:4-6` documents on purpose. `ignoresMouseEvents` lets clicks through, but it doesn't remove the window from the window list. That list is what the screenshot picker reads, and what any obscured-window check would see.
- `MaQuake/Sources/MaQuake/Window/TerminalPanel.swift:30` asks for level `statusWindow + 8` (33). **Line 39 then sets `isFloatingPanel = true`, which resets the level to `.floating` (3)**, so line 30 has no effect. The measured layer is 3. Line 30 isn't what makes the overlay harmful (layer 3 is already above all app windows), but it's misleading. And if the order of the two lines ever flipped, the panel would also cover the Dock and the menu bar.
- `TerminalPanel.swift:31-32`: `backgroundColor = white @ 0.001`, `isOpaque = false`. This is why the captured panel is "white" rather than black: the stored colour is white with almost zero alpha.
- `TerminalPanel.swift:42-47`: `.canJoinAllSpaces` and `.stationary` put the overlay on every Space and keep it there through Exposé. That's why it shows up whichever Space the App Store is on.
- No `sharingType` is set (the default is read-only), and `kCGScreenSaverWindowLevel`, assistive-tech levels and CGEvent taps aren't used. `MaQuake/Sources` has no event tap. The only global hook is `NSEvent.addGlobalMonitorForEvents` for mouse-down (`WindowController.swift:327`), which is passive.

### Comparison with other quake-mode terminals

From memory, not checked against source here (the `vendor/ghostty` submodule sources aren't checked out): Ghostty's quick terminal and iTerm2's hotkey window size the window to the terminal itself and order it out once the hide animation finishes. Macuake's design (one screen-sized window, always ordered in, content animated inside it) is the outlier.

## Recommended fix (not implemented)

No one-line change fixes this, so I changed no code:

- Setting `sharingType = .none` would hide the panel from the picker, but it would also stop users from screenshotting their terminal at all. That trades one bug for another. Rejected.
- Fixing the level at line 30 would raise the panel above the Dock and menu bar. That's the wrong direction.

The fix that matches the evidence has two parts:

1. **Order the panel out when hidden.** In `hide()`'s completion (`WindowController.swift:452-457`, where `state == .hidden` is re-checked), call `panel.orderOut(nil)`. Also remove the `orderFrontRegardless()` in `init`, so a hidden panel starts ordered out. `show()` already calls `makeKeyAndOrderFront` (line 411). Things to verify by hand: the slide-in animation of a newly ordered-in window, Ghostty surface redraw after occlusion, `isVisible` users (`TerminalPanel.swift:4-6` assumes it stays true), the close-confirmation deferral, and the API `state`. This part alone should fix the hidden case, which is the reporter's main complaint ("closing Macuake resolves it").
2. **Size the panel to the terminal's rectangle** instead of the full screen. This fixes the shown and pinned cases, where the picker and any obscured-window check would still meet a full-screen window. It touches the SwiftUI layout and the slide animation (`cachedWidth`, `terminalSize`, the tab-bar hit test at `WindowController.swift:356-367`), so it's a separate, larger change.

Also remove `TerminalPanel.swift:30` or move it after line 39 on purpose, so the code says which level it actually uses.

## Manual checks for the user

Use the reporter's macOS version if possible. Do each step with Macuake (a) not running, (b) running with the terminal hidden, (c) shown, (d) shown and pinned (Cmd+Shift+P), with a different app frontmost.

1. **Window screenshot:** Cmd+Shift+4, then Space, and hover over a Finder window. Check which window gets highlighted. With Macuake running, I expect the whole screen to highlight. Click, then open the PNG: I expect it to be white or transparent in (b) and white with only the terminal in (c) and (d). In (a) you should get the Finder window.
2. **Full screenshot:** Cmd+Shift+3. I expect it to be correct in every state.
3. **Region screenshot:** Cmd+Shift+4 and drag. I expect it to be correct in every state.
4. **Authorization:** in the App Store, start installing a free app you'd install anyway, and approve with Touch ID, then try a password. Note in which states (a-d) the sheet refuses input or the Touch ID prompt doesn't appear. Also try a non-App-Store prompt, such as unlocking a System Settings pane. That shows whether this is App Store-specific or general authorization UI. If (b) fails and (a) works, repeat (b) on a build with fix 1. If it then works, the two symptoms are one bug. If it still fails, the overlay isn't the cause of the Touch ID failure.
5. To see the overlay directly, run the window-list probe from this investigation, or any tool that lists `CGWindowListCopyWindowInfo` rows. Look for a Macuake window the size of the screen at layer 3 while the terminal is hidden.
