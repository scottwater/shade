import Testing
import AppKit
import Combine
@testable import Shade

/// Tests for idle CPU, wakeup, occlusion, focus, order-out, and memory-leak fixes.
@MainActor
@Suite(.serialized)
struct IdlePerformanceTests {

    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    // MARK: - Memory leak fix (GhosttyApp weak registry + terminate cleanup)

    @Test func backend_deallocatesWithoutStrongRetentionInRegistry() {
        weak var weakBackend: GhosttyBackend?
        autoreleasepool {
            let backend = GhosttyBackend()
            weakBackend = backend
            #expect(GhosttyApp.shared.activeBackendCount >= 1)
        }
        #expect(weakBackend == nil)
    }

    @Test func backend_terminate_unregistersAndClearsLayerContents() {
        let countBefore = GhosttyApp.shared.activeBackendCount
        let backend = GhosttyBackend()
        #expect(GhosttyApp.shared.activeBackendCount == countBefore + 1)

        // Simulate a layer holding a surface/image payload
        let surfaceView = backend.focusableView
        surfaceView.wantsLayer = true
        surfaceView.layer?.contents = NSObject()
        #expect(surfaceView.layer?.contents != nil)

        backend.terminate()
        #expect(GhosttyApp.shared.activeBackendCount == countBefore)
        #expect(surfaceView.layer?.contents == nil)
    }

    @Test func backend_managesOwnAppearance() {
        let backend = GhosttyBackend()
        #expect(backend.managesOwnAppearance == true)
        backend.terminate()
    }

    // MARK: - Panel order-out & global click monitor gating

    @Test func windowController_startsOrderedOut_withoutClickMonitor_andSurfacesIdle() {
        let wc = WindowController()
        #expect(wc.state == .hidden)
        #expect(wc.panel.isVisible == false)
        #expect(wc.hasActiveClickMonitor == false)

        let backend = wc.tabManager.activeTab?.paneManager?.focusedBackend as? GhosttyBackend
        #expect(backend != nil)
        #expect(backend?.isSurfaceVisible == false)
        #expect(backend?.isSurfaceFocused == false)
        #expect(backend?.view.isHidden == true)
    }

    @Test func clickMonitor_onlyInstalledWhenVisibleAndUnpinned() async {
        UserDefaults.standard.set(true, forKey: "disableAnimation")
        defer { UserDefaults.standard.removeObject(forKey: "disableAnimation") }

        let wc = WindowController()
        #expect(wc.hasActiveClickMonitor == false)

        wc.show()
        await drainMainQueue()
        #expect(wc.state == .visible)
        #expect(wc.hasActiveClickMonitor == true)

        wc.isPinned = true
        #expect(wc.hasActiveClickMonitor == false)

        wc.isPinned = false
        #expect(wc.hasActiveClickMonitor == true)

        wc.hide()
        #expect(wc.hasActiveClickMonitor == false)
    }

    @Test func hide_stopsSurfacesImmediately_andOrdersPanelOutAfterDelay() async throws {
        UserDefaults.standard.set(true, forKey: "disableAnimation")
        defer { UserDefaults.standard.removeObject(forKey: "disableAnimation") }

        let wc = WindowController()
        wc.show()
        await drainMainQueue()
        #expect(wc.panel.isVisible == true)

        let backend = try #require(wc.tabManager.activeTab?.paneManager?.focusedBackend as? GhosttyBackend)
        #expect(backend.isSurfaceVisible == true)
        #expect(backend.view.isHidden == false)

        wc.hide()
        // Immediately stops rendering/focus while keeping view visible for slide-out
        #expect(backend.isSurfaceVisible == false)
        #expect(backend.isSurfaceFocused == false)

        // After the short disableAnimation delay (50ms), panel orders out and detaches view
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(wc.panel.isVisible == false)
        #expect(backend.view.isHidden == true)
    }

    @Test func rapidHideThenShow_cancelsPendingOrderOut() async throws {
        UserDefaults.standard.set(true, forKey: "disableAnimation")
        defer { UserDefaults.standard.removeObject(forKey: "disableAnimation") }

        let wc = WindowController()
        wc.show()
        await drainMainQueue()
        #expect(wc.state == .visible)

        wc.hide()
        #expect(wc.state == .hidden)

        // Show again before the 50ms order-out timer fires
        wc.show()
        await drainMainQueue()

        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(wc.state == .visible)
        #expect(wc.panel.isVisible == true)
        wc.hide()
    }

    // MARK: - Multi-tab, split-pane, settings, and pinned surface state sync

    @Test func tabSwitch_occludesAndHidesInactiveTabs() async throws {
        UserDefaults.standard.set(true, forKey: "disableAnimation")
        defer { UserDefaults.standard.removeObject(forKey: "disableAnimation") }

        let wc = WindowController()
        wc.tabManager.addTab()
        #expect(wc.tabManager.tabs.count >= 2)
        let tab0 = try #require(wc.tabManager.tabs[0].paneManager?.focusedBackend as? GhosttyBackend)
        let tab1 = try #require(wc.tabManager.tabs[1].paneManager?.focusedBackend as? GhosttyBackend)

        // While hidden, both tabs stay occluded and hidden
        #expect(tab0.isSurfaceVisible == false)
        #expect(tab1.isSurfaceVisible == false)
        #expect(tab0.view.isHidden == true)
        #expect(tab1.view.isHidden == true)

        wc.tabManager.selectTab(at: 0)
        wc.show()
        await drainMainQueue()

        #expect(tab0.isSurfaceVisible == true)
        #expect(tab0.view.isHidden == false)
        #expect(tab1.isSurfaceVisible == false)
        #expect(tab1.isSurfaceFocused == false)
        #expect(tab1.view.isHidden == true)

        wc.tabManager.selectTab(at: 1)
        #expect(tab0.isSurfaceVisible == false)
        #expect(tab0.isSurfaceFocused == false)
        #expect(tab0.view.isHidden == true)
        #expect(tab1.isSurfaceVisible == true)
        #expect(tab1.view.isHidden == false)

        // Opening Settings occludes all terminal tabs
        wc.tabManager.openSettings()
        #expect(tab0.isSurfaceVisible == false)
        #expect(tab1.isSurfaceVisible == false)
        #expect(tab0.view.isHidden == true)
        #expect(tab1.view.isHidden == true)

        wc.hide()
    }

    @Test func splitPane_onlyFocusedPaneIsFocused() async throws {
        UserDefaults.standard.set(true, forKey: "disableAnimation")
        defer { UserDefaults.standard.removeObject(forKey: "disableAnimation") }

        let wc = WindowController()
        wc.show()
        await drainMainQueue()

        let pm = try #require(wc.tabManager.activeTab?.paneManager)
        let firstID = pm.focusedPaneID
        #expect(wc.tabManager.splitActivePane(axis: .horizontal))
        let secondID = pm.focusedPaneID
        #expect(firstID != secondID)

        // Explicitly sync as if panel is key (in headless tests, makeKey may not acquire system key)
        wc.syncSurfaceStates(panelVisible: true, panelKey: true)

        let first = try #require(pm.rootPane.backend(for: firstID) as? GhosttyBackend)
        let second = try #require(pm.rootPane.backend(for: secondID) as? GhosttyBackend)

        #expect(first.isSurfaceVisible == true)
        #expect(first.isSurfaceFocused == false)
        #expect(second.isSurfaceVisible == true)
        #expect(second.isSurfaceFocused == true)

        // Move focus back to first pane
        wc.tabManager.moveFocusInActiveTab(.previous)
        wc.syncSurfaceStates(panelVisible: true, panelKey: true)

        #expect(first.isSurfaceFocused == true)
        #expect(second.isSurfaceFocused == false)

        wc.hide()
    }

    @Test func pinnedPanel_resignKeyUnfocusesSurfacesButKeepsVisible() async throws {
        UserDefaults.standard.set(true, forKey: "disableAnimation")
        defer { UserDefaults.standard.removeObject(forKey: "disableAnimation") }

        let wc = WindowController()
        wc.show()
        await drainMainQueue()
        wc.isPinned = true
        wc.syncSurfaceStates(panelVisible: true, panelKey: true)

        let backend = try #require(wc.tabManager.activeTab?.paneManager?.focusedBackend as? GhosttyBackend)
        #expect(backend.isSurfaceVisible == true)
        #expect(backend.isSurfaceFocused == true)

        wc.panel.resignKey()
        #expect(wc.state == .visible)
        #expect(wc.panel.isVisible == true)
        #expect(backend.isSurfaceVisible == true)
        #expect(backend.isSurfaceFocused == false)

        wc.hide()
    }

    // MARK: - Title & directory deduplication

    @Test func terminalInstance_dedupesIdenticalTitleAndDirectory() {
        let instance = TerminalInstance()
        var titleCount = 0
        var dirCount = 0
        instance.onTitleChange = { _ in titleCount += 1 }
        instance.onDirectoryChange = { _ in dirCount += 1 }

        instance.terminalTitleChanged("vim")
        instance.terminalTitleChanged("vim")
        instance.terminalTitleChanged("vim")
        #expect(titleCount == 1)

        instance.terminalDirectoryChanged("/tmp")
        instance.terminalDirectoryChanged("/tmp")
        #expect(dirCount == 1)
    }

    @Test func tabManager_dedupesIdenticalTitleUpdates() {
        let tm = TabManager()
        let pm = tm.tabs[0].paneManager!
        var changeCount = 0
        let cancellable = tm.objectWillChange.sink { _ in changeCount += 1 }
        defer { cancellable.cancel() }

        pm.onFocusedTitleChange?("zsh") // matches initial title
        #expect(changeCount == 0)

        pm.onFocusedTitleChange?("nvim")
        #expect(changeCount == 1)

        pm.onFocusedTitleChange?("nvim") // duplicate
        #expect(changeCount == 1)
    }
}
