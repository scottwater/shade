import Testing
import AppKit
@testable import Macuake

/// Tests for TabManager's tab lifecycle: add, close, select, navigate, reopen.
@MainActor
@Suite(.serialized)
struct TabManagerTests {

    // MARK: - Initialization

    @Test func initialState_hasSingleTab() {
        let manager = TabManager()
        #expect(manager.tabs.count == 1)
        #expect(manager.activeTabIndex == 0)
        #expect(manager.activeTab != nil)
    }

    @Test func initialTab_hasDefaultTitle() {
        let manager = TabManager()
        #expect(manager.tabs[0].title == "zsh")
    }

    // MARK: - addTab

    @Test func addTab_increasesTabCount() {
        let manager = TabManager()
        let countBefore = manager.tabs.count
        manager.addTab()
        #expect(manager.tabs.count == countBefore + 1)
    }

    @Test func addTab_activatesNewTab() {
        let manager = TabManager()
        manager.addTab()
        #expect(manager.activeTabIndex == 1)
        manager.addTab()
        #expect(manager.activeTabIndex == 2)
    }

    @Test func addTab_multipleTimes_allTabsHaveUniqueIDs() {
        let manager = TabManager()
        manager.addTab()
        manager.addTab()
        let ids = manager.tabs.map(\.id)
        let uniqueIDs = Set(ids)
        #expect(uniqueIDs.count == ids.count)
    }

    // MARK: - closeTab

    @Test func closeTab_removesTab() {
        let manager = TabManager()
        manager.addTab()
        #expect(manager.tabs.count == 2)
        let secondTabID = manager.tabs[1].id
        manager.closeTab(id: secondTabID)
        #expect(manager.tabs.count == 1)
    }

    @Test func closeTab_lastTab_addsNewTab() {
        let manager = TabManager()
        #expect(manager.tabs.count == 1)
        let onlyTabID = manager.tabs[0].id
        manager.closeTab(id: onlyTabID)
        // Closing the last tab should re-add one automatically
        #expect(manager.tabs.count == 1)
        // The new tab should have a different ID
        #expect(manager.tabs[0].id != onlyTabID)
    }

    @Test func closeTab_adjustsActiveIndex_whenClosingLastPosition() {
        let manager = TabManager()
        manager.addTab()
        manager.addTab()
        // 3 tabs, active is #2 (last)
        #expect(manager.activeTabIndex == 2)
        let lastTabID = manager.tabs[2].id
        manager.closeTab(id: lastTabID)
        // Active index should clamp to new last position
        #expect(manager.activeTabIndex <= manager.tabs.count - 1)
    }

    @Test func closeTab_withInvalidID_doesNothing() {
        let manager = TabManager()
        let countBefore = manager.tabs.count
        manager.closeTab(id: "NONEXIST")
        #expect(manager.tabs.count == countBefore)
    }

    @Test func closeTab_middleTab_preservesOtherTabs() {
        let manager = TabManager()
        manager.addTab()
        manager.addTab()
        // 3 tabs: [0, 1, 2]
        let firstID = manager.tabs[0].id
        let middleID = manager.tabs[1].id
        let lastID = manager.tabs[2].id
        manager.closeTab(id: middleID)
        #expect(manager.tabs.count == 2)
        #expect(manager.tabs[0].id == firstID)
        #expect(manager.tabs[1].id == lastID)
    }

    // MARK: - closeTab: active tab transitions

    /// A manager holding `count` terminal tabs with the tab at `active` selected.
    private func manager(tabs count: Int, active: Int) -> TabManager {
        let manager = TabManager()
        for _ in 1..<count { manager.addTab() }
        manager.selectTab(at: active)
        return manager
    }

    @Test func closeTab_beforeActive_keepsActiveTab() {
        let manager = manager(tabs: 4, active: 2)
        let activeID = manager.tabs[2].id
        manager.closeTab(id: manager.tabs[0].id)
        #expect(manager.activeTabIndex == 1)
        #expect(manager.activeTab?.id == activeID)
    }

    @Test func closeTab_afterActive_keepsActiveTab() {
        let manager = manager(tabs: 4, active: 1)
        let activeID = manager.tabs[1].id
        manager.closeTab(id: manager.tabs[3].id)
        #expect(manager.activeTabIndex == 1)
        #expect(manager.activeTab?.id == activeID)
    }

    @Test func closeTab_activeMiddle_selectsRightNeighbor() {
        let manager = manager(tabs: 4, active: 1)
        let rightID = manager.tabs[2].id
        manager.closeTab(id: manager.tabs[1].id)
        #expect(manager.activeTabIndex == 1)
        #expect(manager.activeTab?.id == rightID)
    }

    @Test func closeTab_activeFirst_selectsRightNeighbor() {
        let manager = manager(tabs: 3, active: 0)
        let rightID = manager.tabs[1].id
        manager.closeTab(id: manager.tabs[0].id)
        #expect(manager.activeTabIndex == 0)
        #expect(manager.activeTab?.id == rightID)
    }

    @Test func closeTab_activeLast_selectsLeftNeighbor() {
        let manager = manager(tabs: 3, active: 2)
        let leftID = manager.tabs[1].id
        manager.closeTab(id: manager.tabs[2].id)
        #expect(manager.activeTabIndex == 1)
        #expect(manager.activeTab?.id == leftID)
    }

    @Test func closeTab_onlyTab_selectsReplacementTerminal() {
        let manager = TabManager()
        manager.closeTab(id: manager.tabs[0].id)
        #expect(manager.tabs.count == 1)
        #expect(manager.activeTabIndex == 0)
        #expect(manager.activeTab?.kind == .terminal)
    }

    @Test func closeTab_activeSettingsTab_selectsLeftTerminal() {
        let manager = manager(tabs: 2, active: 0)
        manager.openSettings()
        #expect(manager.activeTab?.kind == .settings)
        let leftID = manager.tabs[1].id
        manager.openSettings() // toggles the active settings tab closed
        #expect(!manager.tabs.contains { $0.kind == .settings })
        #expect(manager.activeTab?.id == leftID)
    }

    @Test func closeTab_beforeActiveHelpTab_keepsHelpActive() {
        let manager = manager(tabs: 2, active: 0)
        manager.openHelp()
        let helpID = manager.activeTab?.id
        manager.closeTab(id: manager.tabs[0].id)
        #expect(manager.activeTabIndex == 1)
        #expect(manager.activeTab?.id == helpID)
    }

    @Test func closeTab_activeTabBeforeHelpTab_selectsHelpTab() {
        let manager = manager(tabs: 2, active: 0)
        manager.openHelp()
        manager.selectTab(at: 1)
        let helpID = manager.tabs[2].id
        manager.closeTab(id: manager.tabs[1].id)
        #expect(manager.activeTab?.id == helpID)
    }

    // MARK: - closeTab: keyboard focus

    /// Hosts each tab's focused terminal in one window, as PanelContentView keeps every tab mounted.
    private func hostTerminals(of manager: TabManager) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let contentView = NSView(frame: window.contentRect(forFrameRect: window.frame))
        for tab in manager.tabs {
            if let view = tab.paneManager?.focusedBackend?.focusableView {
                contentView.addSubview(view)
            }
        }
        window.contentView = contentView
        return window
    }

    /// Waits until work already queued on the main queue (the deferred focus) has run.
    /// A nested run loop can't do this: the test itself is running as a main-queue job.
    private func settleMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @Test func closeTab_activeTab_focusesNewActiveTerminal() async throws {
        let manager = manager(tabs: 3, active: 1)
        let window = hostTerminals(of: manager)
        let closing = try #require(manager.tabs[1].paneManager?.focusedBackend?.focusableView)
        let next = try #require(manager.tabs[2].paneManager?.focusedBackend?.focusableView)
        await settleMainQueue()
        #expect(window.makeFirstResponder(closing))

        manager.closeTab(id: manager.tabs[1].id)
        closing.removeFromSuperview() // SwiftUI unmounts the closed tab
        await settleMainQueue()

        #expect(window.firstResponder === next)
    }

    @Test func closeTab_activeTabInSplitTab_focusesFocusedPaneOfNewActiveTab() async throws {
        let manager = manager(tabs: 2, active: 0)
        let splitPM = try #require(manager.tabs[1].paneManager)
        #expect(splitPM.splitFocusedPane(axis: .horizontal))
        let window = hostTerminals(of: manager)
        let closing = try #require(manager.tabs[0].paneManager?.focusedBackend?.focusableView)
        let focusedPane = try #require(splitPM.focusedBackend?.focusableView)
        await settleMainQueue()
        #expect(window.makeFirstResponder(closing))

        manager.closeTab(id: manager.tabs[0].id)
        closing.removeFromSuperview()
        await settleMainQueue()

        #expect(window.firstResponder === focusedPane)
    }

    @Test func closeTab_inactiveTab_leavesFocusOnActiveTerminal() async throws {
        let manager = manager(tabs: 3, active: 0)
        let window = hostTerminals(of: manager)
        let active = try #require(manager.tabs[0].paneManager?.focusedBackend?.focusableView)
        let closing = try #require(manager.tabs[2].paneManager?.focusedBackend?.focusableView)
        await settleMainQueue()
        #expect(window.makeFirstResponder(active))

        manager.closeTab(id: manager.tabs[2].id)
        closing.removeFromSuperview()
        await settleMainQueue()

        #expect(window.firstResponder === active)
    }

    // MARK: - selectTab

    @Test func selectTab_validIndex_changesActiveTab() {
        let manager = TabManager()
        manager.addTab()
        manager.addTab()
        manager.selectTab(at: 0)
        #expect(manager.activeTabIndex == 0)
        manager.selectTab(at: 2)
        #expect(manager.activeTabIndex == 2)
    }

    @Test func selectTab_negativeIndex_doesNothing() {
        let manager = TabManager()
        manager.addTab()
        manager.selectTab(at: 1)
        manager.selectTab(at: -1)
        #expect(manager.activeTabIndex == 1)
    }

    @Test func selectTab_outOfBoundsIndex_doesNothing() {
        let manager = TabManager()
        manager.addTab()
        manager.selectTab(at: 0)
        manager.selectTab(at: 99)
        #expect(manager.activeTabIndex == 0)
    }

    // MARK: - selectNextTab

    @Test func selectNextTab_wrapsAround() {
        let manager = TabManager()
        manager.addTab()
        manager.addTab()
        // 3 tabs, active is #2 (last)
        #expect(manager.activeTabIndex == 2)
        manager.selectNextTab()
        #expect(manager.activeTabIndex == 0)
    }

    @Test func selectNextTab_advancesForward() {
        let manager = TabManager()
        manager.addTab()
        manager.addTab()
        manager.selectTab(at: 0)
        manager.selectNextTab()
        #expect(manager.activeTabIndex == 1)
        manager.selectNextTab()
        #expect(manager.activeTabIndex == 2)
    }

    @Test func selectNextTab_singleTab_doesNothing() {
        let manager = TabManager()
        #expect(manager.tabs.count == 1)
        manager.selectNextTab()
        #expect(manager.activeTabIndex == 0)
    }

    // MARK: - selectPreviousTab

    @Test func selectPreviousTab_wrapsAround() {
        let manager = TabManager()
        manager.addTab()
        manager.addTab()
        manager.selectTab(at: 0)
        manager.selectPreviousTab()
        #expect(manager.activeTabIndex == 2)
    }

    @Test func selectPreviousTab_goesBackward() {
        let manager = TabManager()
        manager.addTab()
        manager.addTab()
        // Active is #2
        manager.selectPreviousTab()
        #expect(manager.activeTabIndex == 1)
        manager.selectPreviousTab()
        #expect(manager.activeTabIndex == 0)
    }

    @Test func selectPreviousTab_singleTab_doesNothing() {
        let manager = TabManager()
        #expect(manager.tabs.count == 1)
        manager.selectPreviousTab()
        #expect(manager.activeTabIndex == 0)
    }

    // MARK: - reopenClosedTab

    @Test func reopenClosedTab_noHistory_doesNothing() {
        let manager = TabManager()
        let countBefore = manager.tabs.count
        manager.reopenClosedTab()
        // reopenClosedTab only adds a tab if there's a saved directory
        // Since no tab was closed with a non-empty directory, count stays the same
        #expect(manager.tabs.count == countBefore)
    }

    @Test func canReopenClosedTab_initiallyFalse() {
        let manager = TabManager()
        #expect(manager.canReopenClosedTab == false)
    }

    // MARK: - activeTab

    @Test func activeTab_returnsCorrectTab() {
        let manager = TabManager()
        manager.addTab()
        manager.selectTab(at: 0)
        let expectedID = manager.tabs[0].id
        #expect(manager.activeTab?.id == expectedID)

        manager.selectTab(at: 1)
        let expectedID2 = manager.tabs[1].id
        #expect(manager.activeTab?.id == expectedID2)
    }

    // MARK: - Theme

    @Test func defaultTheme_isSet() {
        let manager = TabManager()
        let theme = manager.theme
        #expect(theme.fontSize == 13)
        #expect(theme.fontName == "SF Mono")
        // backgroundOpacity comes from @AppStorage, may vary in test environment
        #expect(theme.backgroundOpacity >= 0.3 && theme.backgroundOpacity <= 1.0)
    }

    // MARK: - hoveredTabIndex

    @Test func hoveredTabIndex_initiallyNil() {
        let manager = TabManager()
        #expect(manager.hoveredTabIndex == nil)
    }

    @Test func hoveredTabIndex_canBeSet() {
        let manager = TabManager()
        manager.hoveredTabIndex = 0
        #expect(manager.hoveredTabIndex == 0)
        manager.hoveredTabIndex = nil
        #expect(manager.hoveredTabIndex == nil)
    }

    // MARK: - Title updates after reorder or close

    /// Simulates the terminal reporting a new title for the tab with `id`.
    private func reportTitle(_ title: String, forTabID id: String, in manager: TabManager) {
        let tab = manager.tabs.first { $0.id == id }!
        tab.paneManager!.onFocusedTitleChange!(title)
    }

    private func title(ofTabID id: String, in manager: TabManager) -> String? {
        manager.tabs.first { $0.id == id }?.title
    }

    @Test func titleChange_afterMoveLeft_updatesMovedTab() {
        let manager = TabManager()
        manager.addTab()
        manager.addTab()
        let movedID = manager.tabs[2].id
        let shiftedID = manager.tabs[0].id

        manager.moveTab(from: 2, to: 0)
        reportTitle("vim", forTabID: movedID, in: manager)
        reportTitle("htop", forTabID: shiftedID, in: manager)

        #expect(manager.tabs[0].id == movedID)
        #expect(title(ofTabID: movedID, in: manager) == "vim")
        #expect(title(ofTabID: shiftedID, in: manager) == "htop")
    }

    @Test func titleChange_afterMoveRight_updatesMovedTab() {
        let manager = TabManager()
        manager.addTab()
        manager.addTab()
        let movedID = manager.tabs[0].id
        let shiftedID = manager.tabs[2].id

        manager.moveTab(from: 0, to: 2)
        reportTitle("vim", forTabID: movedID, in: manager)
        reportTitle("htop", forTabID: shiftedID, in: manager)

        #expect(manager.tabs[2].id == movedID)
        #expect(title(ofTabID: movedID, in: manager) == "vim")
        #expect(title(ofTabID: shiftedID, in: manager) == "htop")
    }

    @Test func titleChange_afterClosingEarlierTab_updatesLaterTab() {
        let manager = TabManager()
        manager.addTab()
        manager.addTab()
        let laterID = manager.tabs[2].id

        manager.closeTab(id: manager.tabs[0].id)
        reportTitle("vim", forTabID: laterID, in: manager)

        #expect(title(ofTabID: laterID, in: manager) == "vim")
        #expect(manager.tabs.allSatisfy { $0.id == laterID || $0.title == "zsh" })
    }

    @Test func titleChange_lateCallbackForClosedTab_isIgnored() {
        let manager = TabManager()
        manager.addTab()
        let closed = manager.tabs[0]
        let callback = closed.paneManager!.onFocusedTitleChange!

        manager.closeTab(id: closed.id)
        callback("stale")

        #expect(manager.tabs.count == 1)
        #expect(manager.tabs.allSatisfy { $0.title == "zsh" })
    }

    @Test func titleChange_customTitleRemainsDisplayed() {
        let manager = TabManager()
        manager.addTab()
        let id = manager.tabs[1].id
        manager.renameTab(id: id, name: "Logs")

        manager.moveTab(from: 1, to: 0)
        reportTitle("tail", forTabID: id, in: manager)

        let tab = manager.tabs.first { $0.id == id }!
        #expect(tab.title == "tail")
        #expect(tab.displayTitle == "Logs")
    }
}
