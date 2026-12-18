import AppKit
import GhosttyKit

/// NSView subclass that hosts the Ghostty Metal renderer and forwards input events.
final class GhosttyTerminalView: NSView {
    weak var backend: GhosttyBackend?
    private var trackingArea: NSTrackingArea?
    private var markedTextStorage = NSMutableAttributedString()
    private var keyTextAccumulator: [String]?
    private var lastSurfaceWidthPx: UInt32 = 0
    private var lastSurfaceHeightPx: UInt32 = 0
    private var lastContentScaleX: Double = 0
    private var lastContentScaleY: Double = 0
    private var lastDisplayID: UInt32 = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        // Do NOT set wantsLayer here. Ghostty's Metal renderer makes this view
        // "layer-hosting" by setting view.layer BEFORE view.wantsLayer = true.
        // Setting wantsLayer first would make it "layer-backed" instead,
        // which breaks IOSurface compositing.
    }

    // MARK: - Responder

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result, let backend {
            let shouldFocus: Bool
            if let panel = window as? TerminalPanel {
                shouldFocus = panel.isPresented && panel.isKeyWindow
            } else {
                shouldFocus = window?.isKeyWindow ?? true
            }
            backend.setFocused(shouldFocus)
            if let displayID = window?.screen?.displayID, displayID != 0 {
                updateDisplayID(displayID)
            }
        }
        return result
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result {
            backend?.setFocused(false)
        }
        return result
    }

    // MARK: - Layout & Display

    override func layout() {
        super.layout()
        updateSurfaceSize()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        updateSurfaceSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateSurfaceSize(force: true)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // Always use dark scheme — Shade's terminal is always dark
        // regardless of system appearance.
        guard let surface = backend?.surface else { return }
        ghostty_surface_set_color_scheme(surface, GHOSTTY_COLOR_SCHEME_DARK)
    }

    func updateDisplayID(_ displayID: UInt32) {
        guard displayID != 0, displayID != lastDisplayID, let surface = backend?.surface else { return }
        lastDisplayID = displayID
        ghostty_surface_set_display_id(surface, displayID)
    }

    func updateSurfaceSize(force: Bool = false) {
        guard let surface = backend?.surface else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let backingSize: NSSize
        if window != nil {
            backingSize = convertToBacking(NSRect(origin: .zero, size: bounds.size)).size
        } else {
            backingSize = NSSize(width: bounds.width * scale, height: bounds.height * scale)
        }
        let wpx = UInt32(max(1, floor(backingSize.width)))
        let hpx = UInt32(max(1, floor(backingSize.height)))

        let xScale = bounds.width > 0 ? Double(backingSize.width / bounds.width) : Double(scale)
        let yScale = bounds.height > 0 ? Double(backingSize.height / bounds.height) : Double(scale)

        let scaleChanged = force || xScale != lastContentScaleX || yScale != lastContentScaleY
        let sizeChanged = force || wpx != lastSurfaceWidthPx || hpx != lastSurfaceHeightPx

        guard scaleChanged || sizeChanged else { return }

        if scaleChanged {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.contentsScale = scale
            CATransaction.commit()

            lastContentScaleX = xScale
            lastContentScaleY = yScale
            ghostty_surface_set_content_scale(surface, xScale, yScale)
        }

        if sizeChanged {
            lastSurfaceWidthPx = wpx
            lastSurfaceHeightPx = hpx
            ghostty_surface_set_size(surface, wpx, hpx)
        }
    }


    // MARK: - Tracking areas

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = trackingArea { removeTrackingArea(old) }
        trackingArea = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, .activeAlways],
            owner: self, userInfo: nil
        )
        addTrackingArea(trackingArea!)
    }

    // MARK: - Keyboard events

    override func doCommand(by selector: Selector) {
        // Suppress NSBeep — interpretKeyEvents calls this for non-text keys
        // (e.g. deleteBackward:, moveUp:). Ghostty handles all keys via ghostty_surface_key.
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }

        // Only handle if this view (or a descendant) is the first responder.
        guard let fr = window?.firstResponder as? NSView,
              fr === self || fr.isDescendant(of: self) else { return false }
        guard let surface = backend?.surface else { return false }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // During IME composition, let non-Cmd keys flow to keyDown normally.
        if hasMarkedText(), !flags.contains(.command) {
            return false
        }

        // If Ghostty has a keybinding for this key, handle it.
        let isBinding: Bool = {
            var ke = ghosttyKeyEvent(for: event, surface: surface)
            let text = event.characters ?? ""
            var bindFlags = ghostty_binding_flags_e(0)
            return text.withCString { ptr in
                ke.text = ptr
                return ghostty_surface_key_is_binding(surface, ke, &bindFlags)
            }
        }()

        if isBinding {
            keyDown(with: event)
            return true
        }

        // Cmd+key: route through keyDown so Ghostty handles copy/paste/etc.
        // Without this, AppKit's responder chain eats Cmd+keys.
        if flags.contains(.command) {
            keyDown(with: event)
            return true
        }

        return false
    }

    /// Where keyDown sends a key event.
    enum KeyRoute: Equatable {
        /// Straight to Ghostty, skipping the macOS input system.
        case direct
        /// Through interpretKeyEvents, so macOS can compose dead keys and IME input.
        case textInput
    }

    /// Picks the route for a key event. Upstream Ghostty sends every key through
    /// interpretKeyEvents; this view takes a shortcut only for keys that can never start
    /// or join a composition: control characters, DEL, and function keys (arrows, F-keys,
    /// Home/End). Everything else goes to the input system, including events with empty
    /// `characters`, which is how macOS reports a dead key such as ´ on Spanish, ^ on
    /// French, or Option+E on US. Sending those direct would drop the pending accent.
    /// While a composition is in progress every key goes to the input system, so Backspace,
    /// Escape or Return can cancel or commit it.
    static func keyRoute(for event: NSEvent, hasMarkedText: Bool) -> KeyRoute {
        guard !hasMarkedText, let chars = event.characters, !chars.isEmpty else { return .textInput }
        let isControlOrFunctionKey = chars.unicodeScalars.allSatisfy {
            $0.value < 0x20 || $0.value == 0x7F ||
            ($0.value >= 0xF700 && $0.value <= 0xF8FF)
        }
        return isControlOrFunctionKey ? .direct : .textInput
    }

    override func keyDown(with event: NSEvent) {
        guard let backend, let surface = backend.surface else { return }

        backend.copySelectionIfChanged {
            // Path 1: Control and function keys (backspace, arrows, tab, escape, return, F-keys,
            // Ctrl+letter). Bypass interpretKeyEvents to avoid NSBeep on rapid input.
            if Self.keyRoute(for: event, hasMarkedText: hasMarkedText()) == .direct {
                sendKeyDirect(surface: surface, event: event)
                return
            }

            // Path 2: Everything else, including dead keys, goes to the input system for composition.
            // Ghostty handles option-as-alt, ctrl sequences, etc. via its own config.
            let action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
            keyTextAccumulator = []
            defer { keyTextAccumulator = nil }
            let hadMarkedText = markedTextStorage.length > 0

            let translationMods = ghostty_surface_key_translation_mods(surface, Self.modsFromEvent(event))
            let translationEvent = Self.applyTranslationMods(event, translated: translationMods)

            interpretKeyEvents([translationEvent])
            syncPreedit(clearIfNeeded: hadMarkedText)

            var keyEvent = ghostty_input_key_s()
            keyEvent.action = action
            keyEvent.keycode = UInt32(event.keyCode)
            keyEvent.mods = Self.modsFromEvent(event)
            keyEvent.consumed_mods = Self.consumedMods(translationMods)
            keyEvent.unshifted_codepoint = Self.unshiftedCodepoint(event)
            keyEvent.composing = markedTextStorage.length > 0 || hadMarkedText

            let accumulated = keyTextAccumulator ?? []
            if !accumulated.isEmpty {
                keyEvent.composing = false
                for text in accumulated {
                    if shouldSendText(text) {
                        text.withCString { ptr in
                            keyEvent.text = ptr
                            _ = ghostty_surface_key(surface, keyEvent)
                        }
                    } else {
                        keyEvent.text = nil
                        _ = ghostty_surface_key(surface, keyEvent)
                    }
                }
            } else if let text = textForKeyEvent(translationEvent), shouldSendText(text) {
                text.withCString { ptr in
                    keyEvent.text = ptr
                    _ = ghostty_surface_key(surface, keyEvent)
                }
            } else {
                keyEvent.text = nil
                _ = ghostty_surface_key(surface, keyEvent)
            }
        }
    }

    override func keyUp(with event: NSEvent) {
        guard let surface = backend?.surface else { super.keyUp(with: event); return }
        var keyEvent = ghostty_input_key_s()
        keyEvent.action = GHOSTTY_ACTION_RELEASE
        keyEvent.keycode = UInt32(event.keyCode)
        keyEvent.mods = Self.modsFromEvent(event)
        keyEvent.consumed_mods = GHOSTTY_MODS_NONE
        keyEvent.text = nil
        keyEvent.composing = false
        keyEvent.unshifted_codepoint = Self.unshiftedCodepoint(event)
        _ = ghostty_surface_key(surface, keyEvent)
    }

    override func flagsChanged(with event: NSEvent) {
        guard let surface = backend?.surface else { super.flagsChanged(with: event); return }
        // Releasing Option after Option+E leaves the accent pending; like upstream Ghostty,
        // keep modifier changes out of the terminal while a composition is in progress.
        if hasMarkedText() { return }
        var keyEvent = ghostty_input_key_s()
        keyEvent.action = GHOSTTY_ACTION_PRESS
        keyEvent.keycode = UInt32(event.keyCode)
        keyEvent.mods = Self.modsFromEvent(event)
        keyEvent.consumed_mods = GHOSTTY_MODS_NONE
        keyEvent.text = nil
        keyEvent.composing = false
        keyEvent.unshifted_codepoint = 0
        _ = ghostty_surface_key(surface, keyEvent)
    }

    // MARK: - Mouse events

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        ghostty_surface_mouse_pos(backend?.surface, point.x, bounds.height - point.y, Self.modsFromEvent(event))
        _ = ghostty_surface_mouse_button(backend?.surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, Self.modsFromEvent(event))
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        ghostty_surface_mouse_pos(backend?.surface, point.x, bounds.height - point.y, Self.modsFromEvent(event))
        _ = ghostty_surface_mouse_button(backend?.surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, Self.modsFromEvent(event))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        ghostty_surface_mouse_pos(backend?.surface, point.x, bounds.height - point.y, Self.modsFromEvent(event))
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        ghostty_surface_mouse_pos(backend?.surface, point.x, bounds.height - point.y, Self.modsFromEvent(event))
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let surface = backend?.surface else { super.rightMouseDown(with: event); return }
        // If a TUI app captured the mouse (mc, vim, etc.), forward the click
        if ghostty_surface_mouse_captured(surface) {
            let point = convert(event.locationInWindow, from: nil)
            ghostty_surface_mouse_pos(surface, point.x, bounds.height - point.y, Self.modsFromEvent(event))
            _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT, Self.modsFromEvent(event))
            return
        }
        // Show context menu
        let menu = NSMenu()
        let hasSelection = ghostty_surface_has_selection(surface)

        let copyItem = NSMenuItem(title: "Copy", action: #selector(contextCopy), keyEquivalent: "c")
        copyItem.keyEquivalentModifierMask = .command
        copyItem.isEnabled = hasSelection
        menu.addItem(copyItem)

        let pasteItem = NSMenuItem(title: "Paste", action: #selector(contextPaste), keyEquivalent: "v")
        pasteItem.keyEquivalentModifierMask = .command
        menu.addItem(pasteItem)

        if hasSelection {
            let cutItem = NSMenuItem(title: "Cut", action: #selector(contextCut), keyEquivalent: "x")
            cutItem.keyEquivalentModifierMask = .command
            menu.addItem(cutItem)
        }

        menu.addItem(.separator())

        let splitH = NSMenuItem(title: "Split Horizontal", action: #selector(contextSplitH), keyEquivalent: "d")
        splitH.keyEquivalentModifierMask = .command
        menu.addItem(splitH)

        let splitV = NSMenuItem(title: "Split Vertical", action: #selector(contextSplitV), keyEquivalent: "d")
        splitV.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(splitV)

        menu.addItem(.separator())

        let selectAllItem = NSMenuItem(title: "Select All", action: #selector(contextSelectAll), keyEquivalent: "a")
        selectAllItem.keyEquivalentModifierMask = .command
        menu.addItem(selectAllItem)

        let clearItem = NSMenuItem(title: "Clear", action: #selector(contextClear), keyEquivalent: "k")
        clearItem.keyEquivalentModifierMask = .command
        menu.addItem(clearItem)

        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    override func rightMouseUp(with event: NSEvent) {
        guard let surface = backend?.surface else { super.rightMouseUp(with: event); return }
        if ghostty_surface_mouse_captured(surface) {
            _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT, Self.modsFromEvent(event))
        }
    }

    // MARK: - Context menu actions

    @objc private func contextCopy() {
        guard let surface = backend?.surface else { return }
        "copy:clipboard".withCString { ptr in
            _ = ghostty_surface_binding_action(surface, ptr, UInt(14))
        }
    }

    /// Pastes through Ghostty's paste_from_clipboard action, like ⌘V, so paste protection
    /// and bracketed paste apply. Sending the text directly would skip the unsafe-paste prompt.
    @objc func contextPaste() {
        backend?.performBindingAction("paste_from_clipboard")
    }

    @objc private func contextCut() {
        contextCopy()
        backend?.sendKeyPress(keyCode: 51, text: "\u{7F}")
    }

    @objc private func contextSelectAll() {
        backend?.performBindingAction("select_all")
    }

    @objc private func contextSplitH() {
        NotificationCenter.default.post(name: .shadeSplitRequest, object: nil, userInfo: ["axis": "horizontal"])
    }

    @objc private func contextSplitV() {
        NotificationCenter.default.post(name: .shadeSplitRequest, object: nil, userInfo: ["axis": "vertical"])
    }

    @objc private func contextClear() {
        backend?.send(text: "\u{0C}")
    }

    // MARK: - Clipboard confirmation

    /// Shows a clipboard prompt as a sheet on this pane's window and reports the answer to
    /// the backend. A pane outside any window cannot show one, so its request is denied.
    /// While the quake panel is hidden the prompt waits until the panel is next shown.
    func presentClipboardConfirmation(_ request: ClipboardConfirmationRequest) {
        guard let window else {
            backend?.resolveClipboardRequest(id: request.id, decision: .deny)
            return
        }
        guard Self.isOnScreen(window) else {
            removeClipboardPresentationObserver()
            // The quake panel announces when it is shown; other windows become key when they are.
            let name: Notification.Name = window is TerminalPanel ? .terminalPanelDidPresent : NSWindow.didBecomeKeyNotification
            clipboardPresentationObserver = NotificationCenter.default.addObserver(
                forName: name, object: window, queue: .main
            ) { [weak self] _ in
                self?.removeClipboardPresentationObserver()
                self?.presentClipboardConfirmation(request)
            }
            return
        }

        let alert = Self.clipboardAlert(for: request)
        clipboardAlert = alert
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            if self.clipboardAlert === alert { self.clipboardAlert = nil }
            let decision = Self.clipboardDecision(for: request.kind, response: response)
            self.backend?.resolveClipboardRequest(id: request.id, decision: decision)
        }
    }

    /// Closes the prompt without answering; the backend has already answered it.
    func dismissClipboardConfirmation() {
        removeClipboardPresentationObserver()
        guard let alert = clipboardAlert else { return }
        clipboardAlert = nil
        alert.window.sheetParent?.endSheet(alert.window, returnCode: .abort)
    }

    private(set) var clipboardAlert: NSAlert?
    private var clipboardPresentationObserver: NSObjectProtocol?

    /// Whether a prompt is waiting for this pane's window to be shown.
    var isClipboardConfirmationDeferred: Bool { clipboardPresentationObserver != nil }

    /// The quake panel stays ordered in while hidden, so it reports its own presented state.
    private static func isOnScreen(_ window: NSWindow) -> Bool {
        if let panel = window as? TerminalPanel { return panel.isPresented }
        return window.isVisible
    }

    private func removeClipboardPresentationObserver() {
        if let observer = clipboardPresentationObserver {
            NotificationCenter.default.removeObserver(observer)
            clipboardPresentationObserver = nil
        }
    }

    /// Longest preview shown in a prompt, so a huge payload cannot push the buttons off screen.
    static let clipboardPreviewLimit = 1_000

    static func clipboardAlert(for request: ClipboardConfirmationRequest) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        var preview = String(request.contents.prefix(clipboardPreviewLimit))
        if request.contents.count > clipboardPreviewLimit { preview += "…" }

        switch request.kind {
        case .paste:
            alert.messageText = "Paste potentially unsafe text?"
            alert.informativeText = "This text may run commands as soon as it is pasted.\n\n\(preview)"
            alert.addButton(withTitle: "Paste")
            alert.addButton(withTitle: "Cancel")
        case .osc52Read:
            alert.messageText = "Allow a program to read the clipboard?"
            alert.informativeText = "A program in this terminal asked for the clipboard. It would receive:\n\n\(preview)"
            // Deny is the default so a stray Return does not hand over the clipboard.
            alert.addButton(withTitle: "Deny")
            alert.addButton(withTitle: "Allow")
        case .osc52Write:
            alert.messageText = "Allow a program to set the clipboard?"
            alert.informativeText = "A program in this terminal wants to copy:\n\n\(preview)"
            alert.addButton(withTitle: "Deny")
            alert.addButton(withTitle: "Allow")
        }
        return alert
    }

    /// Maps the button pressed to a decision; anything else, such as an aborted sheet, denies.
    static func clipboardDecision(for kind: ClipboardRequestKind, response: NSApplication.ModalResponse) -> ClipboardDecision {
        let approveButton: NSApplication.ModalResponse = kind == .paste ? .alertFirstButtonReturn : .alertSecondButtonReturn
        return response == approveButton ? .approve : .deny
    }

    override func scrollWheel(with event: NSEvent) {
        guard backend?.surface != nil else { return }
        var x = event.scrollingDeltaX
        var y = event.scrollingDeltaY
        let precise = event.hasPreciseScrollingDeltas
        if precise { x *= 2; y *= 2 }

        var scrollMods: Int32 = precise ? 1 : 0
        let momentum: Int32
        switch event.momentumPhase {
        case .began:     momentum = Int32(GHOSTTY_MOUSE_MOMENTUM_BEGAN.rawValue)
        case .changed:   momentum = Int32(GHOSTTY_MOUSE_MOMENTUM_CHANGED.rawValue)
        case .ended:     momentum = Int32(GHOSTTY_MOUSE_MOMENTUM_ENDED.rawValue)
        case .cancelled: momentum = Int32(GHOSTTY_MOUSE_MOMENTUM_CANCELLED.rawValue)
        default:         momentum = Int32(GHOSTTY_MOUSE_MOMENTUM_NONE.rawValue)
        }
        scrollMods |= momentum << 1

        ghostty_surface_mouse_scroll(backend?.surface, x, y, ghostty_input_scroll_mods_t(scrollMods))
    }

    override func mouseExited(with event: NSEvent) {
        guard NSEvent.pressedMouseButtons == 0 else { return }
        ghostty_surface_mouse_pos(backend?.surface, -1, -1, Self.modsFromEvent(event))
    }

    // MARK: - Key helpers

    /// Send a key event directly to Ghostty, bypassing interpretKeyEvents.
    /// Returns whether Ghostty handled the key (useful for Ctrl path fallthrough).
    @discardableResult
    private func sendKeyDirect(surface: ghostty_surface_t, event: NSEvent) -> Bool {
        var keyEvent = ghostty_input_key_s()
        keyEvent.action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
        keyEvent.keycode = UInt32(event.keyCode)
        keyEvent.mods = Self.modsFromEvent(event)
        keyEvent.consumed_mods = GHOSTTY_MODS_NONE
        keyEvent.composing = false
        keyEvent.unshifted_codepoint = Self.unshiftedCodepoint(event)
        // Use textForKeyEvent to properly handle function keys (nil text)
        // and control characters (unmodified char for Ghostty's KeyEncoder)
        if let text = textForKeyEvent(event), shouldSendText(text) {
            return text.withCString { ptr in
                keyEvent.text = ptr
                return ghostty_surface_key(surface, keyEvent)
            }
        } else {
            keyEvent.text = nil
            return ghostty_surface_key(surface, keyEvent)
        }
    }

    /// Build a ghostty_input_key_s for binding checks (used in performKeyEquivalent).
    private func ghosttyKeyEvent(for event: NSEvent, surface: ghostty_surface_t) -> ghostty_input_key_s {
        var keyEvent = ghostty_input_key_s()
        keyEvent.action = GHOSTTY_ACTION_PRESS
        keyEvent.keycode = UInt32(event.keyCode)
        keyEvent.mods = Self.modsFromEvent(event)
        keyEvent.consumed_mods = Self.consumedMods(
            ghostty_surface_key_translation_mods(surface, Self.modsFromEvent(event))
        )
        keyEvent.text = nil
        keyEvent.composing = false
        keyEvent.unshifted_codepoint = Self.unshiftedCodepoint(event)
        return keyEvent
    }

    /// Whether text should be sent to Ghostty (printable, not control chars).
    func shouldSendText(_ text: String) -> Bool {
        guard let first = text.utf8.first else { return false }
        return first >= 0x20
    }

    /// Extract text from a key event, handling control character encoding.
    /// For control chars, returns the unmodified character so Ghostty's KeyEncoder can apply its own encoding.
    /// Returns nil for function keys (Private Use Area).
    func textForKeyEvent(_ event: NSEvent) -> String? {
        guard let chars = event.characters, !chars.isEmpty else { return nil }
        if chars.count == 1, let scalar = chars.unicodeScalars.first {
            if scalar.value < 0x20 {
                return event.characters(byApplyingModifiers: event.modifierFlags.subtracting(.control))
            }
            // Private Use Area characters (function keys) — don't send as text
            if scalar.value >= 0xF700 && scalar.value <= 0xF8FF {
                return nil
            }
        }
        return chars
    }

    /// Sync preedit (IME composition) state with Ghostty.
    private func syncPreedit(clearIfNeeded: Bool = true) {
        guard let surface = backend?.surface else { return }
        if markedTextStorage.length > 0 {
            markedTextStorage.string.withCString { ptr in
                ghostty_surface_preedit(surface, ptr, UInt(strlen(ptr)))
            }
        } else if clearIfNeeded {
            ghostty_surface_preedit(surface, nil, 0)
        }
    }

    /// Create a translated NSEvent when macos-option-as-alt config modifies modifiers.
    private static func applyTranslationMods(_ event: NSEvent, translated: ghostty_input_mods_e) -> NSEvent {
        var newFlags = event.modifierFlags
        for (flag, ghosttyMod) in [
            (NSEvent.ModifierFlags.shift, GHOSTTY_MODS_SHIFT),
            (.control, GHOSTTY_MODS_CTRL),
            (.option, GHOSTTY_MODS_ALT),
            (.command, GHOSTTY_MODS_SUPER),
        ] {
            if translated.rawValue & ghosttyMod.rawValue != 0 {
                newFlags.insert(flag)
            } else {
                newFlags.remove(flag)
            }
        }
        guard newFlags != event.modifierFlags else { return event }
        return NSEvent.keyEvent(
            with: event.type, location: event.locationInWindow,
            modifierFlags: newFlags, timestamp: event.timestamp,
            windowNumber: event.windowNumber, context: nil,
            characters: event.characters(byApplyingModifiers: newFlags) ?? "",
            charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
            isARepeat: event.isARepeat, keyCode: event.keyCode
        ) ?? event
    }

    // MARK: - Modifier helpers

    static func modsFromEvent(_ event: NSEvent) -> ghostty_input_mods_e {
        var mods: UInt32 = GHOSTTY_MODS_NONE.rawValue
        let flags = event.modifierFlags
        if flags.contains(.shift)   { mods |= GHOSTTY_MODS_SHIFT.rawValue }
        if flags.contains(.control) { mods |= GHOSTTY_MODS_CTRL.rawValue }
        if flags.contains(.option)  { mods |= GHOSTTY_MODS_ALT.rawValue }
        if flags.contains(.command) { mods |= GHOSTTY_MODS_SUPER.rawValue }
        if flags.contains(.capsLock) { mods |= GHOSTTY_MODS_CAPS.rawValue }
        return ghostty_input_mods_e(rawValue: mods)
    }

    /// Consumed mods: only Shift and Option contribute to text translation.
    static func consumedMods(_ mods: ghostty_input_mods_e) -> ghostty_input_mods_e {
        var result: UInt32 = GHOSTTY_MODS_NONE.rawValue
        if mods.rawValue & GHOSTTY_MODS_SHIFT.rawValue != 0 { result |= GHOSTTY_MODS_SHIFT.rawValue }
        if mods.rawValue & GHOSTTY_MODS_ALT.rawValue != 0 { result |= GHOSTTY_MODS_ALT.rawValue }
        return ghostty_input_mods_e(rawValue: result)
    }

    static func unshiftedCodepoint(_ event: NSEvent) -> UInt32 {
        guard let chars = event.characters(byApplyingModifiers: []),
              let scalar = chars.unicodeScalars.first else { return 0 }
        return scalar.value
    }
}

// MARK: - NSTextInputClient

extension GhosttyTerminalView: NSTextInputClient {
    func hasMarkedText() -> Bool {
        markedTextStorage.length > 0
    }

    func markedRange() -> NSRange {
        guard markedTextStorage.length > 0 else {
            return NSRange(location: NSNotFound, length: 0)
        }
        return NSRange(location: 0, length: markedTextStorage.length)
    }

    func selectedRange() -> NSRange {
        NSRange(location: NSNotFound, length: 0)
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let text: String
        if let attrStr = string as? NSAttributedString {
            text = attrStr.string
        } else if let str = string as? String {
            text = str
        } else {
            text = ""
        }
        markedTextStorage.mutableString.setString(text)

        // Sync preedit if not inside a keyDown handler
        if keyTextAccumulator == nil, let surface = backend?.surface {
            if text.isEmpty {
                ghostty_surface_preedit(surface, nil, 0)
            } else {
                text.withCString { ptr in
                    ghostty_surface_preedit(surface, ptr, UInt(strlen(ptr)))
                }
            }
        }
    }

    func unmarkText() {
        if markedTextStorage.length > 0 {
            markedTextStorage.mutableString.setString("")
            if let surface = backend?.surface {
                ghostty_surface_preedit(surface, nil, 0)
            }
        }
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        nil
    }

    func characterIndex(for point: NSPoint) -> Int {
        0
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        let chars: String
        if let attrStr = string as? NSAttributedString {
            chars = attrStr.string
        } else if let str = string as? String {
            chars = str
        } else {
            return
        }
        unmarkText()
        if keyTextAccumulator != nil {
            keyTextAccumulator?.append(chars)
        } else if let surface = backend?.surface {
            // Direct send outside keyDown (e.g. paste via Services menu)
            guard let data = chars.data(using: .utf8), !data.isEmpty else { return }
            data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: CChar.self) else { return }
                ghostty_surface_text(surface, base, UInt(rawBuffer.count))
            }
        }
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let surface = backend?.surface, let window else { return .zero }
        var x: Double = 0, y: Double = 0, w: Double = 10, h: Double = 14
        ghostty_surface_ime_point(surface, &x, &y, &w, &h)
        let viewRect = NSRect(x: x, y: frame.size.height - y, width: w, height: max(h, 14))
        return window.convertToScreen(convert(viewRect, to: nil))
    }
}

// MARK: - NSScreen displayID helper

extension NSScreen {
    var displayID: UInt32 {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}
