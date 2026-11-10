import SwiftUI
import AppKit
import KeyboardShortcuts
import GhosttyKit

@main
struct ShadeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    /// This fork's bundle identifier. It differs from upstream's so the two keep separate
    /// preferences and don't stop each other launching. Must match Info.plist.
    static let forkBundleIdentifier = "com.scottw.shade"

    /// The running bundle's identifier; a bare `swift run` binary has none, so it falls
    /// back to the fork's.
    static var bundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? forkBundleIdentifier
    }

    static func main() {
        runGhosttyCLIIfInvokedAsGhostty()

        // Prevent multiple instances
        let runningApps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
        if runningApps.count > 1 {
            // Another instance is already running — activate it and exit
            runningApps.first(where: { $0 != .current })?.activate()
            exit(0)
        }
        ShadeApp.startApp()
    }

    /// Run a Ghostty CLI action (`ghostty +ssh-cache ...`) and exit, when this binary was
    /// started through the bundle's Contents/MacOS/ghostty link. libghostty sets
    /// GHOSTTY_BIN_DIR to Contents/MacOS, and Ghostty's shell integration runs
    /// "$GHOSTTY_BIN_DIR/ghostty" for these actions, as it would inside Ghostty.app,
    /// whose binary is named ghostty.
    private static func runGhosttyCLIIfInvokedAsGhostty() {
        let args = CommandLine.arguments
        guard let invokedAs = args.first,
              (invokedAs as NSString).lastPathComponent == "ghostty" else { return }

        guard ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == GHOSTTY_SUCCESS else {
            let action = args.dropFirst().first ?? ""
            FileHandle.standardError.write(Data("ghostty: Shade's Ghostty can't run '\(action)'. Try ghostty +help.\n".utf8))
            exit(1)
        }
        // Exits with the action's status when the arguments name one.
        ghostty_cli_try_action()

        FileHandle.standardError.write(Data("""
            This is Shade's built-in Ghostty, used by shell integration. It only runs CLI \
            actions, such as ghostty +list-themes or ghostty +show-config. See ghostty +help.

            """.utf8))
        exit(1)
    }

    /// Launch the standard SwiftUI app lifecycle.
    private static func startApp() {
        _startApp()
    }

    /// Trampoline into the SwiftUI lifecycle.
    @MainActor
    private static func _startApp() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    var body: some Scene {
        Settings { EmptyView() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let windowController = WindowController()
    private var statusItem: NSStatusItem!
    private var debugWindow: DebugTerminalWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        GhosttyApp.shared.initialize()

        // Launch debug terminal window if --debug-window flag is passed
        if CommandLine.arguments.contains("--debug-window") {
            NSApp.setActivationPolicy(.regular)
            let dw = DebugTerminalWindow()
            // Debug-only: resolves to scripts/tui-test.sh in the checkout this was built from.
            let script = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()  // Shade
                .deletingLastPathComponent()  // Sources
                .deletingLastPathComponent()  // Shade
                .deletingLastPathComponent()  // repository root
                .appendingPathComponent("scripts/tui-test.sh").path
            dw.open(command: script)
            debugWindow = dw

            // Screenshot after TUI renders
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                dw.dumpLayerTree()
                let path = "/tmp/shade-debug-screenshot.png"
                dw.screenshot(to: path)
                let alpha = dw.measureAlpha(fromScreenshot: path)
                print("DEBUG: Screenshot saved to \(path)")
                print("DEBUG: Center alpha = \(alpha) (1.0 = fully opaque)")
            }
            return
        }
        setupStatusItem()
        setupHotkey()
        _ = SparkleUpdater.shared // Starts update checks, only when Info.plist names a feed
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        if let button = statusItem.button {
            button.image = NSImage(
                systemSymbolName: "terminal",
                accessibilityDescription: "Shade"
            )
        }

        let menu = NSMenu()

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let versionItem = NSMenuItem(title: "Shade v\(version) (\(build))", action: nil, keyEquivalent: "")
        versionItem.isEnabled = false
        menu.addItem(versionItem)
        menu.addItem(.separator())

        let toggleItem = NSMenuItem(title: "Toggle Terminal", action: #selector(toggleTerminal), keyEquivalent: "")
        toggleItem.target = self
        toggleItem.setShortcut(for: .toggleTerminal)
        menu.addItem(toggleItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettingsMenu), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        if SparkleUpdater.shared != nil {
            let updateItem = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
            updateItem.target = self
            menu.addItem(updateItem)
        }

        let helpItem = NSMenuItem(title: "Help", action: #selector(openHelpMenu), keyEquivalent: "/")
        helpItem.keyEquivalentModifierMask = .command
        helpItem.target = self
        menu.addItem(helpItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit Shade", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    private func setupHotkey() {
        KeyboardShortcuts.onKeyDown(for: .toggleTerminal) { [weak self] in
            self?.windowController.toggle()
        }
    }

    @objc private func toggleTerminal() {
        windowController.toggle()
    }

    @objc private func openSettingsMenu() {
        windowController.openSettings()
    }

    @objc private func openHelpMenu() {
        windowController.openHelp()
    }

    @objc private func checkForUpdates() {
        SparkleUpdater.shared?.checkForUpdates()
    }

    func applicationWillTerminate(_ notification: Notification) {
        windowController.tabManager.saveTabState()
    }

    // MARK: - Quit confirmation

    /// Quitting always asks while any pane is running something. The "confirmOnQuit" setting
    /// (off by default) also asks when every shell is idle. The prompt is a sheet on the panel,
    /// which is shown first if it is hidden, and the answer arrives later.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let tabManager = windowController.tabManager
        guard let request = CloseConfirmationRequest.quit(
            busySessionCount: tabManager.busySessionIDs.count,
            terminalTabs: tabManager.tabs.filter { $0.kind == .terminal }.count,
            alwaysConfirm: UserDefaults.standard.bool(forKey: "confirmOnQuit")
        ) else { return .terminateNow }

        windowController.presentCloseConfirmation(request) { confirmed in
            sender.reply(toApplicationShouldTerminate: confirmed)
        }
        windowController.show()
        return .terminateLater
    }
}
