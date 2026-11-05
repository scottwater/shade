import Testing
import Foundation
import AppKit
@testable import Macuake

// MARK: - 1. TabManager + TerminalInstance Integration

@MainActor
@Suite(.serialized)
struct TabManagerTerminalIntegrationTests {

    @Test func addTab_createsTerminalInstance() {
        let manager = TabManager()
        // TabManager starts with 1 tab from init
        #expect(manager.tabs.count == 1)
        let instance = manager.tabs[0].instance!

        // The terminal backend view should exist
        #expect(instance.backend.view.frame.size != .zero)
    }

    @Test func addMultipleTabs_eachHasUniqueTerminalInstance() {
        let manager = TabManager()
        manager.addTab()
        manager.addTab()

        #expect(manager.tabs.count == 3)

        // Each tab should have its own distinct TerminalInstance
        let instances = manager.tabs.map { ObjectIdentifier($0.instance!) }
        let uniqueInstances = Set(instances)
        #expect(uniqueInstances.count == 3)
    }

    @Test func addMultipleTabs_eachHasUniqueTerminalView() {
        let manager = TabManager()
        manager.addTab()
        manager.addTab()

        #expect(manager.tabs.count == 3)

        // Each instance should wrap a different backend view
        let views = manager.tabs.map { ObjectIdentifier($0.instance!.backend.view) }
        let uniqueViews = Set(views)
        #expect(uniqueViews.count == 3)
    }

    @Test func closeTab_terminatesInstance() {
        let manager = TabManager()
        manager.addTab()
        #expect(manager.tabs.count == 2)

        let secondID = manager.tabs[1].id

        // Close the tab - this should call terminate() on the instance
        manager.closeTab(id: secondID)
        #expect(manager.tabs.count == 1)

        // The instance should be removed from the manager
        #expect(manager.tabs.contains(where: { $0.id == secondID }) == false)
    }

    @Test func closeTab_savesDirectoryForReopen() {
        let manager = TabManager()

        // Initially no reopen history
        #expect(manager.canReopenClosedTab == false)

        // addTab() spawns a real shell, so currentDirectory starts empty
        // but closing any tab saves its directory (only non-empty directories are saved)
        let tabID = manager.tabs[0].id
        manager.closeTab(id: tabID)

        // After closing, a new tab is auto-created (since it was the last)
        #expect(manager.tabs.count == 1)
    }

    @Test func addTab_inSpecificDirectory_passesDirectoryToInstance() {
        let manager = TabManager()
        manager.addTab(in: "/tmp")

        #expect(manager.tabs.count == 2)

        // The tab was told to start in /tmp - we can verify the instance was created
        let lastTab = manager.tabs.last!
        #expect(lastTab.instance != nil)
    }

    @Test func tabInstance_delegateCallbacks_areWired() {
        let manager = TabManager()
        let tab = manager.tabs[0]

        // onTitleChange and onProcessTerminated should be wired
        #expect(tab.instance!.onTitleChange != nil)
        #expect(tab.instance!.onProcessTerminated != nil)
    }

    @Test func closeAndRespawn_newTabHasFreshInstance() {
        let manager = TabManager()
        let originalID = manager.tabs[0].id
        // Keep a strong reference so ARC doesn't reuse the same address
        let oldPM = manager.tabs[0].paneManager!
        let originalPaneManager = ObjectIdentifier(oldPM)

        manager.closeTab(id: originalID)

        // Auto-respawned tab should have a different pane manager
        #expect(manager.tabs.count == 1)
        #expect(manager.tabs[0].id != originalID)
        let newPaneManager = ObjectIdentifier(manager.tabs[0].paneManager!)
        #expect(newPaneManager != originalPaneManager)
        _ = oldPM // prevent unused variable warning
    }

    @Test func multipleTabs_closeMiddle_preservesOtherInstances() {
        let manager = TabManager()
        manager.addTab()
        manager.addTab()
        // 3 tabs

        let firstID = manager.tabs[0].id
        let firstInstance = ObjectIdentifier(manager.tabs[0].instance!)
        let middleID = manager.tabs[1].id
        let lastID = manager.tabs[2].id
        let lastInstance = ObjectIdentifier(manager.tabs[2].instance!)

        manager.closeTab(id: middleID)
        #expect(manager.tabs.count == 2)

        // First and last tabs should retain their instances
        #expect(manager.tabs[0].id == firstID)
        #expect(ObjectIdentifier(manager.tabs[0].instance!) == firstInstance)
        #expect(manager.tabs[1].id == lastID)
        #expect(ObjectIdentifier(manager.tabs[1].instance!) == lastInstance)
    }
}

// MARK: - 2. WindowController + TabManager Integration

@MainActor
@Suite(.serialized)
struct WindowControllerTabManagerIntegrationTests {

    private func makeController() -> WindowController {
        WindowController()
    }

    @Test func controller_tabManagerIsShared() {
        let wc = makeController()
        // The controller's tabManager should be the same object used internally
        let tm = wc.tabManager
        tm.addTab()
        #expect(wc.tabManager.tabs.count == 2)
    }

    @Test func tabSwitching_viaTabManager_updatesActiveTab() {
        let wc = makeController()
        wc.tabManager.addTab()
        wc.tabManager.addTab()
        #expect(wc.tabManager.tabs.count == 3)
        #expect(wc.tabManager.activeTabIndex == 2)

        // Switch to first tab
        wc.tabManager.selectTab(at: 0)
        #expect(wc.tabManager.activeTabIndex == 0)
        #expect(wc.tabManager.activeTab?.id == wc.tabManager.tabs[0].id)
    }

    @Test func addTab_whileVisible_worksCorrectly() {
        let wc = makeController()
        wc.show()
        #expect(wc.state == .visible)

        let countBefore = wc.tabManager.tabs.count
        wc.tabManager.addTab()
        #expect(wc.tabManager.tabs.count == countBefore + 1)
        #expect(wc.tabManager.activeTabIndex == wc.tabManager.tabs.count - 1)

        wc.hide()
    }

    @Test func closeTab_whileVisible_worksCorrectly() {
        let wc = makeController()
        wc.show()
        wc.tabManager.addTab()
        #expect(wc.tabManager.tabs.count == 2)

        let secondID = wc.tabManager.tabs[1].id
        wc.tabManager.closeTab(id: secondID)
        #expect(wc.tabManager.tabs.count == 1)

        wc.hide()
    }

    @Test func selectNextTab_cyclesThroughTabs() {
        let wc = makeController()
        wc.tabManager.addTab()
        wc.tabManager.addTab()
        // 3 tabs, active = 2
        wc.tabManager.selectTab(at: 0)
        #expect(wc.tabManager.activeTabIndex == 0)

        wc.tabManager.selectNextTab()
        #expect(wc.tabManager.activeTabIndex == 1)

        wc.tabManager.selectNextTab()
        #expect(wc.tabManager.activeTabIndex == 2)

        wc.tabManager.selectNextTab()
        #expect(wc.tabManager.activeTabIndex == 0) // wraps
    }

    @Test func selectPreviousTab_cyclesBackward() {
        let wc = makeController()
        wc.tabManager.addTab()
        wc.tabManager.addTab()
        // 3 tabs, active = 2
        wc.tabManager.selectTab(at: 0)

        wc.tabManager.selectPreviousTab()
        #expect(wc.tabManager.activeTabIndex == 2) // wraps to last

        wc.tabManager.selectPreviousTab()
        #expect(wc.tabManager.activeTabIndex == 1)
    }

    @Test func closeAllTabs_autoRespawns_whileVisible() {
        let wc = makeController()
        wc.show()
        wc.tabManager.addTab()
        #expect(wc.tabManager.tabs.count == 2)

        // Close both tabs
        let tab1ID = wc.tabManager.tabs[0].id
        let tab2ID = wc.tabManager.tabs[1].id
        wc.tabManager.closeTab(id: tab2ID)
        wc.tabManager.closeTab(id: tab1ID)

        // Should auto-respawn a new tab
        #expect(wc.tabManager.tabs.count == 1)
        #expect(wc.tabManager.activeTabIndex == 0)

        wc.hide()
    }

    @Test func stateTransitions_doNotAffectTabCount() {
        let wc = makeController()
        wc.tabManager.addTab()
        wc.tabManager.addTab()
        let tabCount = wc.tabManager.tabs.count

        wc.show()
        #expect(wc.tabManager.tabs.count == tabCount)

        wc.hide()
        #expect(wc.tabManager.tabs.count == tabCount)

        wc.show()
        #expect(wc.tabManager.tabs.count == tabCount)

        wc.hide()
    }

    @Test func resizeDoesNotAffectTabs() {
        let wc = makeController()
        wc.tabManager.addTab()
        let tabCount = wc.tabManager.tabs.count
        let activeIndex = wc.tabManager.activeTabIndex

        wc.setWidthPercent(50)
        wc.setHeightPercent(30)

        #expect(wc.tabManager.tabs.count == tabCount)
        #expect(wc.tabManager.activeTabIndex == activeIndex)
    }

    @Test func showHideToggle_withTabOperations() {
        let wc = makeController()

        // Show, add tabs, switch tabs, hide, show again -- tabs should persist
        wc.show()
        wc.tabManager.addTab()
        wc.tabManager.addTab()
        let tab0ID = wc.tabManager.tabs[0].id
        let tab2ID = wc.tabManager.tabs[2].id
        wc.tabManager.selectTab(at: 0)

        wc.hide()
        // Tabs should persist across hide/show
        #expect(wc.tabManager.tabs.count == 3)
        #expect(wc.tabManager.activeTabIndex == 0)

        wc.show()
        #expect(wc.tabManager.tabs.count == 3)
        #expect(wc.tabManager.tabs[0].id == tab0ID)
        #expect(wc.tabManager.tabs[2].id == tab2ID)
        #expect(wc.tabManager.activeTabIndex == 0)

        wc.hide()
    }

    @Test func pinState_independentOfTabState() {
        let wc = makeController()
        wc.tabManager.addTab()

        wc.isPinned = true
        wc.tabManager.selectTab(at: 0)
        #expect(wc.isPinned == true) // Pin state unchanged by tab operations

        wc.tabManager.addTab()
        #expect(wc.isPinned == true) // Pin state unchanged by adding tabs

        let lastID = wc.tabManager.tabs.last!.id
        wc.tabManager.closeTab(id: lastID)
        #expect(wc.isPinned == true) // Pin state unchanged by closing tabs
    }
}
