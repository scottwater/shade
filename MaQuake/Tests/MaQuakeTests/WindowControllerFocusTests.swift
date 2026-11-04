import Testing
import AppKit
@testable import Macuake

/// Focus loss (switching apps) hides an unpinned panel, except while a sheet waits on the user.
@MainActor
@Suite(.serialized)
struct WindowControllerFocusLossTests {

    /// Lets blocks already queued on the main queue run.
    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    /// Shows the panel and waits past the debounce that ignores focus changes right after show().
    private func shownController() async throws -> WindowController {
        UserDefaults.standard.set(true, forKey: "disableAnimation")
        let wc = WindowController()
        wc.show()
        await drainMainQueue()
        try await Task.sleep(nanoseconds: 350_000_000)
        #expect(wc.state == .visible)
        return wc
    }

    /// Announces that some other app became active, the way NSWorkspace does.
    private func simulateSwitchToAnotherApp() async throws {
        let other = try #require(NSWorkspace.shared.runningApplications.first {
            $0.bundleIdentifier != nil && $0.bundleIdentifier != Bundle.main.bundleIdentifier
        })
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.didActivateApplicationNotification,
            object: NSWorkspace.shared,
            userInfo: [NSWorkspace.applicationUserInfoKey: other]
        )
        // The observer hops to the main actor in a Task.
        await drainMainQueue()
        await Task.yield()
        await drainMainQueue()
    }

    @Test func appSwitch_withoutSheet_hides() async throws {
        defer { UserDefaults.standard.removeObject(forKey: "disableAnimation") }
        let wc = try await shownController()
        try await simulateSwitchToAnotherApp()
        #expect(wc.state == .hidden)
    }

    @Test func appSwitch_withSheetAttached_staysVisible() async throws {
        defer { UserDefaults.standard.removeObject(forKey: "disableAnimation") }
        let wc = try await shownController()
        let alert = NSAlert()
        alert.messageText = "Pending prompt"
        alert.beginSheetModal(for: wc.panel) { _ in }
        try #require(wc.panel.attachedSheet != nil)

        try await simulateSwitchToAnotherApp()
        #expect(wc.state == .visible)
        #expect(wc.panel.attachedSheet === alert.window)

        wc.panel.endSheet(alert.window, returnCode: .abort)
        wc.hide()
    }
}
