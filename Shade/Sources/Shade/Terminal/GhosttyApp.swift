import AppKit
import GhosttyKit
import os
import os.log

private let log = OSLog(subsystem: "com.scottw.shade", category: "GhosttyApp")

/// Singleton managing the ghostty_app_t lifecycle. One per process, shared across all surfaces/tabs.
/// All methods must be called on the main thread.
final class GhosttyApp: @unchecked Sendable {
    static let shared = GhosttyApp()

    private(set) var app: ghostty_app_t?
    private(set) var config: ghostty_config_t?
    private var initialized = false
    /// Prevents wakeup_cb from flooding the main dispatch queue.
    /// Accessed from Ghostty's background IO/renderer threads and the main thread.
    private let tickPending = OSAllocatedUnfairLock(initialState: false)

    private init() {}

    // MARK: - Initialization

    /// Set to true to skip Ghostty initialization (e.g. in unit tests).
    static var disableForTesting = false

    /// Detect if running inside a test host (xctest or swiftpm-testing-helper).
    private static var isTestEnvironment: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        || ProcessInfo.processInfo.processName.contains("xctest")
        || ProcessInfo.processInfo.processName.contains("swiftpm-testing-helper")
    }

    func initialize() {
        guard !initialized else { return }
        initialized = true

        if Self.disableForTesting || (Self.isTestEnvironment && getenv("SHADE_TEST_GHOSTTY") == nil) {
            os_log(.info, log: log, "Skipping GhosttyApp init (test environment, set SHADE_TEST_GHOSTTY=1 to override)")
            return
        }

        // Unset NO_COLOR so TUI apps render properly
        if getenv("NO_COLOR") != nil { unsetenv("NO_COLOR") }

        if let path = Self.resourcesDirectory(
            bundleResources: Bundle.main.resourceURL,
            inherited: ProcessInfo.processInfo.environment["GHOSTTY_RESOURCES_DIR"],
            fileExists: { FileManager.default.fileExists(atPath: $0) }
        ) {
            setenv("GHOSTTY_RESOURCES_DIR", path, 1)
            os_log(.info, log: log, "Set GHOSTTY_RESOURCES_DIR=%{public}s", path)
        }

        let result = ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv)
        guard result == GHOSTTY_SUCCESS else {
            os_log(.error, log: log, "ghostty_init failed with code %d", result)
            return
        }

        guard let primaryConfig = buildConfig() else {
            os_log(.error, log: log, "ghostty_config_new returned nil")
            return
        }

        let diagnosticCount = ghostty_config_diagnostics_count(primaryConfig)
        if diagnosticCount > 0 {
            for i in 0..<diagnosticCount {
                let diag = ghostty_config_get_diagnostic(primaryConfig, i)
                if let msg = diag.message {
                    os_log(.info, log: log, "ghostty config diagnostic: %{public}s", String(cString: msg))
                }
            }
        }

        var runtimeConfig = ghostty_runtime_config_s()
        runtimeConfig.userdata = Unmanaged.passUnretained(self).toOpaque()
        runtimeConfig.supports_selection_clipboard = false

        runtimeConfig.wakeup_cb = { _ in
            let app = GhosttyApp.shared
            // Coalesce: only enqueue one tick at a time
            let shouldDispatch = app.tickPending.withLock { pending -> Bool in
                guard !pending else { return false }
                pending = true
                return true
            }
            guard shouldDispatch else { return }
            DispatchQueue.main.async {
                app.tickPending.withLock { $0 = false }
                app.tick()
            }
        }

        runtimeConfig.action_cb = { _, target, action in
            return GhosttyApp.shared.handleAction(target: target, action: action)
        }

        // Clipboard callbacks receive the requesting surface's userdata, so each reply
        // goes back to the pane that asked, whatever pane has focus.
        runtimeConfig.read_clipboard_cb = { userdata, location, state in
            GhosttyApp.readClipboard(userdata: userdata, location: location, state: state)
        }

        runtimeConfig.confirm_read_clipboard_cb = { userdata, contents, state, request in
            GhosttyApp.confirmReadClipboard(userdata: userdata, contents: contents, state: state, request: request)
        }

        runtimeConfig.write_clipboard_cb = { userdata, location, content, count, confirm in
            GhosttyApp.writeClipboard(userdata: userdata, location: location, content: content, count: count, confirm: confirm)
        }

        runtimeConfig.close_surface_cb = { userdata, _ in
            // Surface close is handled via the action callback (SHOW_CHILD_EXITED)
        }

        if let created = ghostty_app_new(&runtimeConfig, primaryConfig) {
            self.app = created
            self.config = primaryConfig
            os_log(.info, log: log, "GhosttyApp initialized successfully")
        } else {
            os_log(.error, log: log, "ghostty_app_new failed, retrying with default config")
            // Retry with minimal config
            ghostty_config_free(primaryConfig)
            guard let fallbackConfig = ghostty_config_new() else { return }
            let tempOverride = loadShadeOverrides(into: fallbackConfig)
            ghostty_config_finalize(fallbackConfig)
            if let tempOverride { try? FileManager.default.removeItem(at: tempOverride) }
            if let created = ghostty_app_new(&runtimeConfig, fallbackConfig) {
                self.app = created
                self.config = fallbackConfig
            } else {
                ghostty_config_free(fallbackConfig)
                os_log(.error, log: log, "ghostty_app_new failed even with default config")
            }
        }

        // Track app-level focus
        if let app, let nsApp = NSApp {
            ghostty_app_set_focus(app, nsApp.isActive)
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            if let app = self?.app { ghostty_app_set_focus(app, true) }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            if let app = self?.app { ghostty_app_set_focus(app, false) }
        }
    }

    /// Where libghostty should find its resources (shell integration, themes), or nil to
    /// leave GHOSTTY_RESOURCES_DIR as it is.
    ///
    /// The app bundle carries resources from the same Ghostty commit as the linked
    /// libghostty (see scripts/build-install.sh), and they win over an inherited value:
    /// another Ghostty's shell integration can call CLI actions this libghostty lacks
    /// (Ghostty 1.4's zsh `ssh` wrapper runs `ghostty +ssh`). A bare `swift run` binary
    /// has no bundled resources, so it falls back to an installed Ghostty.
    static func resourcesDirectory(
        bundleResources: URL?,
        inherited: String?,
        fileExists: (String) -> Bool
    ) -> String? {
        if let bundled = bundleResources?.appendingPathComponent("ghostty").path,
           fileExists(bundled + "/shell-integration") {
            return bundled
        }
        if let inherited, !inherited.isEmpty { return nil }
        let installed = [
            "/Applications/Ghostty.app/Contents/Resources/ghostty",
            "/opt/homebrew/share/ghostty",
            "/usr/local/share/ghostty",
        ]
        return installed.first { fileExists($0 + "/themes") }
    }

    // MARK: - Tick

    func tick() {
        guard let app else { return }
        ghostty_app_tick(app)
    }

    // MARK: - Clipboard

    private struct WeakBackend {
        weak var value: GhosttyBackend?
    }

    /// Registry of active backends for config reload (weak references so closed tabs/panes can deallocate).
    private let backendsLock = NSLock()
    private var _activeBackends: [ObjectIdentifier: WeakBackend] = [:]

    func registerBackend(_ backend: GhosttyBackend) {
        backendsLock.lock()
        _activeBackends[ObjectIdentifier(backend)] = WeakBackend(value: backend)
        backendsLock.unlock()
    }

    func unregisterBackend(_ backend: GhosttyBackend) {
        backendsLock.lock()
        _activeBackends.removeValue(forKey: ObjectIdentifier(backend))
        backendsLock.unlock()
    }

    var activeBackendCount: Int {
        backendsLock.lock()
        _activeBackends = _activeBackends.filter { $0.value.value != nil }
        let count = _activeBackends.count
        backendsLock.unlock()
        return count
    }

    private var activeBackends: [GhosttyBackend] {
        backendsLock.lock()
        _activeBackends = _activeBackends.filter { $0.value.value != nil }
        let live = _activeBackends.values.compactMap(\.value)
        backendsLock.unlock()
        return live
    }

    /// The backend that owns a surface's userdata (see GhosttyBackend.startProcess).
    private static func backend(from userdata: UnsafeMutableRawPointer?) -> GhosttyBackend? {
        guard let userdata else { return nil }
        return Unmanaged<GhosttyBackend>.fromOpaque(userdata).takeUnretainedValue()
    }

    static func readClipboard(
        userdata: UnsafeMutableRawPointer?,
        location: ghostty_clipboard_e,
        state: UnsafeMutableRawPointer?
    ) -> Bool {
        guard let backend = backend(from: userdata) else { return false }
        return backend.readClipboard(location: location, state: state)
    }

    static func confirmReadClipboard(
        userdata: UnsafeMutableRawPointer?,
        contents: UnsafePointer<CChar>?,
        state: UnsafeMutableRawPointer?,
        request: ghostty_clipboard_request_e
    ) {
        guard let backend = backend(from: userdata) else { return }
        // `contents` lives only for this call; the copy is what the user approves.
        let text = contents.map { String(cString: $0) } ?? ""
        let kind: ClipboardRequestKind = request == GHOSTTY_CLIPBOARD_REQUEST_OSC_52_READ ? .osc52Read : .paste
        backend.confirmClipboardRequest(contents: text, state: state, kind: kind)
    }

    static func writeClipboard(
        userdata: UnsafeMutableRawPointer?,
        location: ghostty_clipboard_e,
        content: UnsafePointer<ghostty_clipboard_content_s>?,
        count: Int,
        confirm: Bool
    ) {
        guard let backend = backend(from: userdata),
              let text = clipboardText(content: content, count: count) else { return }
        backend.writeClipboard(location: location, text: text, confirm: confirm)
    }

    /// Picks the text/plain item, else any text/* item, else the first item.
    static func clipboardText(content: UnsafePointer<ghostty_clipboard_content_s>?, count: Int) -> String? {
        guard let content, count > 0 else { return nil }
        let items = (0..<count).map { content[$0] }
        func mime(_ item: ghostty_clipboard_content_s) -> String? { item.mime.map { String(cString: $0) } }
        let chosen = items.first { mime($0) == "text/plain" && $0.data != nil }
            ?? items.first { mime($0)?.hasPrefix("text/") == true && $0.data != nil }
            ?? items[0]
        return chosen.data.map { String(cString: $0) }
    }

    // MARK: - Action routing

    private func handleAction(target: ghostty_target_s, action: ghostty_action_s) -> Bool {
        // Surface-level actions
        if target.tag == GHOSTTY_TARGET_SURFACE {
            let surfaceHandle = target.target.surface
            guard let surfaceHandle else { return false }
            let userdata = ghostty_surface_userdata(surfaceHandle)
            guard let userdata else { return false }
            let backend = Unmanaged<GhosttyBackend>.fromOpaque(userdata).takeUnretainedValue()
            return backend.handleAction(action)
        }

        // App-level actions
        switch action.tag {
        case GHOSTTY_ACTION_RELOAD_CONFIG:
            reloadConfig()
            return true
        case GHOSTTY_ACTION_RING_BELL:
            return true // Suppress terminal bell
        default:
            return false
        }
    }

    /// Settings Shade layers under the user's Ghostty config. Ghostty's own 2pt padding
    /// puts text against the panel's edges and rounded corners. The user's config loads
    /// afterwards, so any of these keys set there wins.
    ///
    /// Shells get TERM=xterm-ghostty from the bundled terminfo, which most remote hosts
    /// don't have. Adding ssh-env to Ghostty's default features makes the `ssh` wrapper
    /// connect with xterm-256color instead. A shell-integration-features line in the
    /// user's config replaces this whole value, not just the flags it names.
    static let configDefaults = """
        window-padding-x = 10
        window-padding-y = 6
        window-padding-balance = true
        shell-integration-features = ssh-env

        """

    /// UserDefaults key for automatically copying highlighted terminal text to the clipboard.
    static let copyOnSelectKey = "copyOnSelect"

    /// Default value for `copyOnSelect` when unset in UserDefaults.
    static let copyOnSelectDefault = true

    /// Whether highlighted terminal text is automatically copied to the system clipboard.
    static func isCopyOnSelectEnabled(in defaults: UserDefaults = .standard) -> Bool {
        guard let value = defaults.object(forKey: copyOnSelectKey) as? Bool else {
            return copyOnSelectDefault
        }
        return value
    }

    /// Settings Shade layers above the user's Ghostty config so toggles in Shade's
    /// Settings UI take effect regardless of what `~/.config/ghostty/config` specifies.
    static func configOverrides(copyOnSelect: Bool) -> String {
        let value = copyOnSelect ? "clipboard" : "false"
        return "copy-on-select = \(value)\n"
    }

    /// Ghostty only loads config from files, so write a config snippet to a per-process temp file first.
    @discardableResult
    private static func loadConfigSnippet(_ contents: String, tag: String, into config: ghostty_config_t) -> URL? {
        let pid = ProcessInfo.processInfo.processIdentifier
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("shade-\(pid)-ghostty-\(tag).conf")
        do {
            try contents.write(to: url, atomically: true, encoding: .utf8)
            ghostty_config_load_file(config, url.path)
            return url
        } catch {
            os_log(.error, log: log, "Could not write shade-ghostty-%{public}s.conf: %{public}s",
                   tag, error.localizedDescription)
            return nil
        }
    }

    @discardableResult
    private func loadShadeDefaults(into config: ghostty_config_t) -> URL? {
        Self.loadConfigSnippet(Self.configDefaults, tag: "defaults", into: config)
    }

    @discardableResult
    private func loadShadeOverrides(into config: ghostty_config_t, copyOnSelect: Bool? = nil) -> URL? {
        Self.loadConfigSnippet(
            Self.configOverrides(copyOnSelect: copyOnSelect ?? Self.isCopyOnSelectEnabled()),
            tag: "overrides",
            into: config
        )
    }

    /// Builds a finalized Ghostty config layering Shade defaults < user config < Shade overrides.
    /// Exposed internally so tests can substitute a hermetic user config file loader.
    func buildConfig(
        copyOnSelect: Bool? = nil,
        loadUserFiles: (ghostty_config_t) -> Void = { ghostty_config_load_default_files($0) }
    ) -> ghostty_config_t? {
        guard let config = ghostty_config_new() else { return nil }
        let tempDefaults = loadShadeDefaults(into: config)
        loadUserFiles(config)
        // Must stay after all user config loading (including any future
        // ghostty_config_load_recursive_files call) so Shade's Settings toggles always win.
        let tempOverrides = loadShadeOverrides(into: config, copyOnSelect: copyOnSelect)
        ghostty_config_finalize(config)
        if let tempDefaults { try? FileManager.default.removeItem(at: tempDefaults) }
        if let tempOverrides { try? FileManager.default.removeItem(at: tempOverrides) }
        return config
    }

    func reloadConfig() {
        guard let app, let oldConfig = config else { return }
        guard let newConfig = buildConfig() else {
            os_log(.error, log: log, "reloadConfig: ghostty_config_new failed")
            return
        }

        let diagCount = ghostty_config_diagnostics_count(newConfig)
        if diagCount > 0 {
            for i in 0..<diagCount {
                let diag = ghostty_config_get_diagnostic(newConfig, i)
                if let msg = diag.message {
                    os_log(.error, log: log, "config diagnostic: %{public}s", String(cString: msg))
                }
            }
        }

        ghostty_app_update_config(app, newConfig)

        // Update each surface with its own config clone and refresh
        let backends = activeBackends
        for backend in backends {
            guard let surface = backend.surface else { continue }
            if let cloned = ghostty_config_clone(newConfig) {
                ghostty_surface_update_config(surface, cloned)
                ghostty_config_free(cloned)
            }
            if backend.isSurfaceVisible {
                ghostty_surface_refresh(surface)
            }
        }

        ghostty_config_free(oldConfig)
        config = newConfig
        os_log(.info, log: log, "Config reloaded (diagnostics: %d, surfaces: %d)", diagCount, backends.count)
    }

    // MARK: - Config management

    /// Path to the Ghostty config file.
    var configPath: String {
        guard app != nil else {
            return NSString(string: "~/.config/ghostty/config").expandingTildeInPath
        }
        let s = ghostty_config_open_path()
        defer { ghostty_string_free(s) }
        guard let ptr = s.ptr, s.len > 0 else {
            return NSString(string: "~/.config/ghostty/config").expandingTildeInPath
        }
        return String(cString: ptr)
    }

    /// Open the Ghostty config file in the default editor.
    func openConfig() {
        let path = configPath
        // Ensure file exists
        let fm = FileManager.default
        let dir = (path as NSString).deletingLastPathComponent
        if !fm.fileExists(atPath: dir) {
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }
        if !fm.fileExists(atPath: path) {
            try? "# Ghostty config — see https://ghostty.org/docs/config\n".write(toFile: path, atomically: true, encoding: .utf8)
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    // MARK: - Cleanup

    func shutdown() {
        if let app {
            ghostty_app_free(app)
            self.app = nil
        }
        if let config {
            ghostty_config_free(config)
            self.config = nil
        }
    }
}
