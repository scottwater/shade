import AppKit

final class TerminalPanel: NSPanel {
    /// Whether the panel is on screen for the user. WindowController keeps this in step
    /// with its state, posting `.terminalPanelDidPresent` when shown so deferred prompts open.
    var isPresented = false {
        didSet {
            guard isPresented, !oldValue else { return }
            NotificationCenter.default.post(name: .terminalPanelDidPresent, object: self)
        }
    }

    override init(
        contentRect: NSRect,
        styleMask style: NSWindow.StyleMask,
        backing backingStoreType: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: flag
        )
        configure()
    }

    private func configure() {
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 8)
        backgroundColor = NSColor.white.withAlphaComponent(0.001)
        isOpaque = false
        hasShadow = false
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovable = false
        isMovableByWindowBackground = false
        animationBehavior = .none
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [
            .fullScreenAuxiliary,
            .stationary,
            .canJoinAllSpaces,
            .ignoresCycle,
        ]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func noResponder(for eventSelector: Selector) {
        // Suppress NSBeep — the terminal handles all key events via Ghostty
    }

    override func sendEvent(_ event: NSEvent) {
        // Ensure first click inside panel is delivered immediately
        if event.type == .leftMouseDown {
            makeKey()
        }
        super.sendEvent(event)
    }

    override func becomeKey() {
        super.becomeKey()
        NotificationCenter.default.post(name: .panelDidBecomeKey, object: self)
    }

    // Resign key when clicking outside
    override func resignKey() {
        super.resignKey()
        // Notify the window controller that focus was lost
        NotificationCenter.default.post(name: .panelDidResignKey, object: self)
    }
}

extension Notification.Name {
    static let panelDidBecomeKey = Notification.Name("shade.panelDidBecomeKey")
    static let panelDidResignKey = Notification.Name("shade.panelDidResignKey")
    static let shadeSplitRequest = Notification.Name("shade.splitRequest")
    static let terminalPanelDidPresent = Notification.Name("shade.terminalPanelDidPresent")
}
