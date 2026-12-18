import Testing
import AppKit
import GhosttyKit
@testable import Shade

@MainActor
@Suite(.serialized)
struct CopyOnSelectTests {

    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suiteName = "com.scottw.shade.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (defaults, suiteName)
    }

    // MARK: - Settings & config generation

    @Test func isCopyOnSelectEnabled_defaultsToTrueWhenUnset() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(defaults.object(forKey: GhosttyApp.copyOnSelectKey) == nil)
        #expect(GhosttyApp.isCopyOnSelectEnabled(in: defaults) == GhosttyApp.copyOnSelectDefault)
        #expect(GhosttyApp.isCopyOnSelectEnabled(in: defaults) == true)
    }

    @Test func isCopyOnSelectEnabled_respectsExplicitFalse() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(false, forKey: GhosttyApp.copyOnSelectKey)
        #expect(GhosttyApp.isCopyOnSelectEnabled(in: defaults) == false)
    }

    @Test func isCopyOnSelectEnabled_respectsExplicitTrue() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(true, forKey: GhosttyApp.copyOnSelectKey)
        #expect(GhosttyApp.isCopyOnSelectEnabled(in: defaults) == true)
    }

    @Test func configOverrides_whenOn_setsClipboard() {
        let snippet = GhosttyApp.configOverrides(copyOnSelect: true)
        #expect(snippet.contains("copy-on-select = clipboard"))
    }

    @Test func configOverrides_whenOff_setsFalse() {
        let snippet = GhosttyApp.configOverrides(copyOnSelect: false)
        #expect(snippet.contains("copy-on-select = false"))
    }

    // MARK: - Live Ghostty integration (requires SHADE_TEST_GHOSTTY=1)

    /// Pumps the main run loop until `condition()` is true or `timeout` elapses.
    @discardableResult
    private func waitUntil(timeout: TimeInterval = 2.0, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
            GhosttyApp.shared.tick()
        }
        return condition()
    }

    /// Briefly pumps the run loop so any pending asynchronous Ghostty callbacks can run.
    private func settleRunLoop(seconds: TimeInterval = 0.1) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
            GhosttyApp.shared.tick()
        }
    }

    /// Reads the visible viewport text from a Ghostty surface.
    private func readViewportText(surface: ghostty_surface_t) -> String {
        let sel = ghostty_selection_s(
            top_left: ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
            bottom_right: ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0),
            rectangle: false
        )
        var text = ghostty_text_s()
        guard ghostty_surface_read_text(surface, sel, &text) else { return "" }
        defer { ghostty_surface_free_text(surface, &text) }
        guard let ptr = text.text, text.text_len > 0 else { return "" }
        let buf = UnsafeRawBufferPointer(start: ptr, count: Int(text.text_len))
        return String(decoding: buf, as: UTF8.self)
    }

    /// Reads the `copy-on-select` enum tag name from a finalized Ghostty config.
    private func copyOnSelectConfigValue(_ config: ghostty_config_t) -> String? {
        var ptr: UnsafePointer<CChar>? = nil
        let key = "copy-on-select"
        let ok = key.withCString { keyPtr in
            ghostty_config_get(config, &ptr, keyPtr, UInt(key.utf8.count))
        }
        guard ok, let ptr else { return nil }
        return String(cString: ptr)
    }

    /// Creates a real Ghostty surface with known text printed at row 0 and a private pasteboard.
    private func makeSurfaceWithText(_ line: String) throws -> (GhosttyBackend, NSPasteboard) {
        GhosttyApp.shared.initialize()
        let backend = GhosttyBackend()
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("shade.copyonselect.\(UUID().uuidString)"))
        backend.pasteboard = pasteboard
        backend.setVisible(true)
        backend.setFocused(true)
        backend.startProcess(
            executable: "/bin/sh -c 'printf \"\\033[2J\\033[H\(line)\"; sleep 30'",
            execName: "sh",
            currentDirectory: "/tmp"
        )
        let surface = try #require(backend.surface, "Ghostty surface unavailable")
        let size = ghostty_surface_size(surface)
        #expect(size.columns > 0)
        // Poll until the printed line appears in the terminal viewport.
        let appeared = waitUntil(timeout: 3.0) {
            self.readViewportText(surface: surface).contains(line)
        }
        #expect(appeared, "Expected \(line) to appear in terminal viewport")
        return (backend, pasteboard)
    }

    /// Backing scale factor matching GhosttyBackend.startProcess.
    private var backingScale: Double {
        Double(NSScreen.main?.backingScaleFactor ?? 2.0)
    }

    /// Drags across the first line of the terminal surface from column `startCol` to `endCol`.
    private func dragSelectRow0(surface: ghostty_surface_t, startCol: Double, endCol: Double) {
        let size = ghostty_surface_size(surface)
        let scale = backingScale
        let cellW = max(Double(size.cell_width_px) / scale, 8.0)
        let cellH = max(Double(size.cell_height_px) / scale, 14.0)
        // Account for Shade's 10pt horizontal / 6pt vertical padding.
        let y = 6.0 + cellH * 0.5
        let x1 = 10.0 + cellW * startCol
        let x2 = 10.0 + cellW * endCol

        ghostty_surface_mouse_pos(surface, x1, y, GHOSTTY_MODS_NONE)
        _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, GHOSTTY_MODS_NONE)
        ghostty_surface_mouse_pos(surface, x2, y, GHOSTTY_MODS_NONE)
        _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, GHOSTTY_MODS_NONE)
        GhosttyApp.shared.tick()
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SHADE_TEST_GHOSTTY"] != nil))
    func buildConfig_shadeOverridesBeatUserGhosttyConfig() throws {
        GhosttyApp.shared.initialize()

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("shade-config-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let userOffFile = dir.appendingPathComponent("user-off.conf")
        try "copy-on-select = false\n".write(to: userOffFile, atomically: true, encoding: .utf8)

        let userOnFile = dir.appendingPathComponent("user-on.conf")
        try "copy-on-select = clipboard\n".write(to: userOnFile, atomically: true, encoding: .utf8)

        // Shade ON beats user's `copy-on-select = false`.
        let overrideOn = try #require(GhosttyApp.shared.buildConfig(copyOnSelect: true) { cfg in
            ghostty_config_load_file(cfg, userOffFile.path)
        })
        defer { ghostty_config_free(overrideOn) }
        #expect(copyOnSelectConfigValue(overrideOn) == "clipboard")

        // Shade OFF beats user's `copy-on-select = clipboard`.
        let overrideOff = try #require(GhosttyApp.shared.buildConfig(copyOnSelect: false) { cfg in
            ghostty_config_load_file(cfg, userOnFile.path)
        })
        defer { ghostty_config_free(overrideOff) }
        #expect(copyOnSelectConfigValue(overrideOff) == "false")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SHADE_TEST_GHOSTTY"] != nil))
    func liveSurface_mouseSelection_respectsSettingAndLiveToggle() throws {
        let saved = UserDefaults.standard.object(forKey: GhosttyApp.copyOnSelectKey)
        defer {
            if let saved {
                UserDefaults.standard.set(saved, forKey: GhosttyApp.copyOnSelectKey)
            } else {
                UserDefaults.standard.removeObject(forKey: GhosttyApp.copyOnSelectKey)
            }
            GhosttyApp.shared.reloadConfig()
        }

        // Start with copyOnSelect enabled.
        UserDefaults.standard.set(true, forKey: GhosttyApp.copyOnSelectKey)
        GhosttyApp.shared.initialize()
        GhosttyApp.shared.reloadConfig()

        let (backend, pasteboard) = try makeSurfaceWithText("HELLO_SHADE_WORLD")
        defer {
            backend.terminate()
            pasteboard.releaseGlobally()
        }
        let surface = try #require(backend.surface)

        // 1. Enabled: dragging across text automatically copies it to the pasteboard.
        pasteboard.clearContents()
        pasteboard.setString("SENTINEL", forType: .string)
        dragSelectRow0(surface: surface, startCol: 0, endCol: 20)
        let copied = waitUntil {
            (pasteboard.string(forType: .string) ?? "").contains("HELLO_SHADE_WORLD")
        }
        #expect(copied)

        // 2. Disable live and reload config: dragging must leave the pasteboard untouched.
        UserDefaults.standard.set(false, forKey: GhosttyApp.copyOnSelectKey)
        GhosttyApp.shared.reloadConfig()
        pasteboard.clearContents()
        pasteboard.setString("SENTINEL_OFF", forType: .string)
        dragSelectRow0(surface: surface, startCol: 0, endCol: 20)
        settleRunLoop()
        #expect(pasteboard.string(forType: .string) == "SENTINEL_OFF")
        // Selection itself should still work even though auto-copy is off.
        #expect(ghostty_surface_has_selection(surface))

        // Explicit copy (Cmd+C / context menu Copy) must still work when auto-copy is off.
        #expect(backend.performBindingAction("copy_to_clipboard"))
        let explicitlyCopied = waitUntil {
            (pasteboard.string(forType: .string) ?? "").contains("HELLO_SHADE_WORLD")
        }
        #expect(explicitlyCopied)

        // 3. Re-enable live and reload config: dragging copies again.
        UserDefaults.standard.set(true, forKey: GhosttyApp.copyOnSelectKey)
        GhosttyApp.shared.reloadConfig()
        pasteboard.clearContents()
        pasteboard.setString("SENTINEL_ON_AGAIN", forType: .string)
        dragSelectRow0(surface: surface, startCol: 0, endCol: 20)
        let copiedAgain = waitUntil {
            (pasteboard.string(forType: .string) ?? "").contains("HELLO_SHADE_WORLD")
        }
        #expect(copiedAgain)

        // 4. Clicking without dragging clears the selection and must not wipe the clipboard.
        let size = ghostty_surface_size(surface)
        let cellH = max(Double(size.cell_height_px) / backingScale, 14.0)
        let clickY = 6.0 + cellH * 3.5
        ghostty_surface_mouse_pos(surface, 10.0, clickY, GHOSTTY_MODS_NONE)
        _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, GHOSTTY_MODS_NONE)
        _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, GHOSTTY_MODS_NONE)
        settleRunLoop()
        #expect((pasteboard.string(forType: .string) ?? "").contains("HELLO_SHADE_WORLD"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SHADE_TEST_GHOSTTY"] != nil))
    func liveSurface_keyboardSelection_respectsSetting() throws {
        let saved = UserDefaults.standard.object(forKey: GhosttyApp.copyOnSelectKey)
        defer {
            if let saved {
                UserDefaults.standard.set(saved, forKey: GhosttyApp.copyOnSelectKey)
            } else {
                UserDefaults.standard.removeObject(forKey: GhosttyApp.copyOnSelectKey)
            }
            GhosttyApp.shared.reloadConfig()
        }

        // Enabled via default (unset key): select_all and adjust_selection copy highlighted text.
        UserDefaults.standard.removeObject(forKey: GhosttyApp.copyOnSelectKey)
        GhosttyApp.shared.initialize()
        GhosttyApp.shared.reloadConfig()

        let (backend, pasteboard) = try makeSurfaceWithText("SELECT_ALL_TOKEN")
        defer {
            backend.terminate()
            pasteboard.releaseGlobally()
        }
        let surface = try #require(backend.surface)

        // select_all copies when enabled.
        pasteboard.clearContents()
        pasteboard.setString("BEFORE_SELECT_ALL", forType: .string)
        #expect(backend.performBindingAction("select_all"))
        let copiedAll = waitUntil {
            (pasteboard.string(forType: .string) ?? "").contains("SELECT_ALL_TOKEN")
        }
        #expect(copiedAll)

        // adjust_selection updates the selection and copies the updated highlight.
        pasteboard.clearContents()
        pasteboard.setString("BEFORE_PREFIX", forType: .string)
        dragSelectRow0(surface: surface, startCol: 0, endCol: 8)
        let copiedPrefix = waitUntil {
            (pasteboard.string(forType: .string) ?? "") != "BEFORE_PREFIX"
        }
        #expect(copiedPrefix)
        let beforeAdjust = pasteboard.string(forType: .string) ?? ""
        #expect(backend.performBindingAction("adjust_selection:right"))
        #expect(backend.performBindingAction("adjust_selection:right"))
        #expect(backend.performBindingAction("adjust_selection:right"))
        #expect(backend.performBindingAction("adjust_selection:right"))
        let adjusted = waitUntil {
            (pasteboard.string(forType: .string) ?? "").count > beforeAdjust.count
        }
        let afterAdjust = pasteboard.string(forType: .string) ?? ""
        #expect(adjusted, "before=\(beforeAdjust.debugDescription) after=\(afterAdjust.debugDescription)")

        // Off: select_all and adjust_selection leave the pasteboard untouched.
        UserDefaults.standard.set(false, forKey: GhosttyApp.copyOnSelectKey)
        GhosttyApp.shared.reloadConfig()
        pasteboard.clearContents()
        pasteboard.setString("KEEP_ME", forType: .string)
        #expect(backend.performBindingAction("select_all"))
        #expect(backend.performBindingAction("adjust_selection:left"))
        settleRunLoop()
        #expect(pasteboard.string(forType: .string) == "KEEP_ME")
    }
}
