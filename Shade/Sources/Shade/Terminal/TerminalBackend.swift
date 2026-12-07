import AppKit

// MARK: - Protocol

protocol TerminalBackend: AnyObject {
    /// The NSView to embed in the UI.
    var view: NSView { get }

    /// The view that should receive keyboard focus. Defaults to `view`.
    /// Override when the embeddable view is a container (e.g. Ghostty's opaque wrapper).
    var focusableView: NSView { get }

    // Process lifecycle
    func startProcess(executable: String, execName: String, currentDirectory: String?)
    func terminate()

    /// Whether closing this terminal would end work the user may want to keep, such as a
    /// running command or an editor. Closing an idle shell does not need confirmation.
    var needsConfirmQuit: Bool { get }

    /// Answers an open clipboard prompt as denied and takes its sheet down. Does nothing
    /// when no prompt is open, so the request is completed exactly once.
    func denyPendingClipboardRequest()

    // Styling
    /// True when the backend manages its own fonts/colors (e.g. Ghostty config),
    /// so SwiftUI does not need to compute or push `TerminalTheme` changes.
    var managesOwnAppearance: Bool { get }
    func applyFont(_ font: NSFont)
    func applyColors(
        foreground: NSColor, background: NSColor,
        cursor: NSColor, selection: NSColor,
        ansiColors: [NSColor]
    )

    // Visibility & focus (for GPU/display-link/cursor suspension when hidden or unfocused)
    func setVisible(_ visible: Bool)
    func setFocused(_ focused: Bool)
    func setViewHidden(_ hidden: Bool)

    // Search
    func showFindBar()
    func findNext()
    func findPrevious()

    // I/O
    func send(text: String)

    // Split
    func createSplitBackend() -> TerminalBackend?

    // Delegate
    var delegate: TerminalBackendDelegate? { get set }
}

extension TerminalBackend {
    func createSplitBackend() -> TerminalBackend? { nil }
    var needsConfirmQuit: Bool { false }
    func denyPendingClipboardRequest() {}
    var managesOwnAppearance: Bool { false }
    func setVisible(_ visible: Bool) {}
    func setFocused(_ focused: Bool) {}
    func setViewHidden(_ hidden: Bool) {}
}

protocol TerminalBackendDelegate: AnyObject {
    func terminalSizeChanged(cols: Int, rows: Int)
    func terminalTitleChanged(_ title: String)
    func terminalDirectoryChanged(_ directory: String)
    func terminalProcessTerminated(exitCode: Int32?)
    // Split pane actions (Ghostty native)
    func terminalRequestedSplit(direction: UInt32)
    func terminalRequestedGotoSplit(direction: UInt32)
    func terminalRequestedResizeSplit(direction: UInt32, amount: UInt16)
    func terminalRequestedEqualizeSplits()
    func terminalRequestedToggleSplitZoom()
}

extension TerminalBackendDelegate {
    // Default no-op implementations for split actions
    func terminalRequestedSplit(direction: UInt32) {}
    func terminalRequestedGotoSplit(direction: UInt32) {}
    func terminalRequestedResizeSplit(direction: UInt32, amount: UInt16) {}
    func terminalRequestedEqualizeSplits() {}
    func terminalRequestedToggleSplitZoom() {}
}

extension TerminalBackend {
    var focusableView: NSView { view }
}

// MARK: - Backend type

enum BackendType: String, CaseIterable {
    case ghostty = "libghostty"

    static var current: BackendType { .ghostty }

    var isAvailable: Bool { true }

    func createBackend() -> TerminalBackend {
        return GhosttyBackend()
    }
}
