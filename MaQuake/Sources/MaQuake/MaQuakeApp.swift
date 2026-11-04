import SwiftUI
import AppKit
import KeyboardShortcuts

@main
struct MacuakeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    /// This fork's bundle identifier. It differs from upstream's so the two keep separate
    /// preferences and don't stop each other launching. Must match Info.plist.
    static let forkBundleIdentifier = "com.scottw.macuake"

    /// The running bundle's identifier; a bare `swift run` binary has none, so it falls
    /// back to the fork's.
    static var bundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? forkBundleIdentifier
    }

    static func main() {
        // Prevent multiple instances
        let runningApps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
        if runningApps.count > 1 {
            // Another instance is already running — activate it and exit
            runningApps.first(where: { $0 != .current })?.activate()
            exit(0)
        }
        MacuakeApp.startApp()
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
    private var controlServer: ControlServer?
    private var mcpHTTPServer: MCPHTTPServer?
    private var mcpStartFailed = false
    private var mcpDefaultsObserver: Any?
    private var debugWindow: DebugTerminalWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        GhosttyApp.shared.initialize()

        // Launch debug terminal window if --debug-window flag is passed
        if CommandLine.arguments.contains("--debug-window") {
            NSApp.setActivationPolicy(.regular)
            let dw = DebugTerminalWindow()
            let script = "/Users/maksimnagaev/Projects/macuake/scripts/tui-test.sh"
            dw.open(command: script)
            debugWindow = dw

            // Screenshot after TUI renders
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                dw.dumpLayerTree()
                let path = "/tmp/macuake-debug-screenshot.png"
                dw.screenshot(to: path)
                let alpha = dw.measureAlpha(fromScreenshot: path)
                print("DEBUG: Screenshot saved to \(path)")
                print("DEBUG: Center alpha = \(alpha) (1.0 = fully opaque)")
            }
            return
        }
        setupStatusItem()
        setupHotkey()
        let cs = ControlServer(windowController: windowController)
        controlServer = cs
        syncMCPServer()
        mcpDefaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncMCPServer() }
        }
        _ = SparkleUpdater.shared // Starts update checks, only when Info.plist names a feed
    }

    /// Starts the MCP server when the user has opted in and stops it as soon as they opt out.
    /// A start that fails leaves no server and a failed status in Settings. It is not retried
    /// on every defaults change (this runs on all of them); switching MCP off and on retries.
    private func syncMCPServer() {
        let enabled = MCPAccess.isEnabled()
        if enabled, mcpHTTPServer == nil, !mcpStartFailed, let cs = controlServer {
            let mcp = MCPHTTPServer(controlServer: cs)
            do {
                try mcp.start()
                mcpHTTPServer = mcp
            } catch {
                mcpStartFailed = true // the server logged the error and published the status
            }
        } else if !enabled {
            mcpStartFailed = false
            mcpHTTPServer?.stop()
            mcpHTTPServer = nil
            ServerStatusBoard.shared.mcp = .stopped
        }
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        if let button = statusItem.button {
            button.image = NSImage(
                systemSymbolName: "terminal",
                accessibilityDescription: "macuake"
            )
        }

        let menu = NSMenu()

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let versionItem = NSMenuItem(title: "macuake v\(version) (\(build))", action: nil, keyEquivalent: "")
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

        let quitItem = NSMenuItem(title: "Quit macuake", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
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
