import Testing
import AppKit
@testable import Macuake

/// A backend whose busy state the test sets, standing in for a Ghostty surface.
final class BusyStubBackend: TerminalBackend {
    var busy: Bool
    private(set) var terminated = false
    weak var delegate: TerminalBackendDelegate?
    let view = NSView()

    init(busy: Bool) { self.busy = busy }

    var needsConfirmQuit: Bool { busy && !terminated }
    func terminate() { terminated = true }
    func startProcess(executable: String, execName: String, currentDirectory: String?) {}
    func applyFont(_ font: NSFont) {}
    func applyColors(foreground: NSColor, background: NSColor, cursor: NSColor, selection: NSColor, ansiColors: [NSColor]) {}
    func showFindBar() {}
    func findNext() {}
    func findPrevious() {}
    func send(text: String) {}
    func readBuffer(lineCount: Int) -> TerminalBufferSnapshot { TerminalBufferSnapshot(lines: [], rows: 0, cols: 0) }
}

/// Swaps the backend of one leaf, keeping the tree's shape and IDs.
func replacingBackend(_ node: PaneNode, paneID: String, with backend: TerminalBackend) -> PaneNode {
    switch node {
    case .leaf(let id, _) where id == paneID:
        return .leaf(id: id, backend: backend)
    case .leaf:
        return node
    case .split(let id, let axis, let first, let second, let ratio):
        return .split(id: id, axis: axis,
                      first: replacingBackend(first, paneID: paneID, with: backend),
                      second: replacingBackend(second, paneID: paneID, with: backend),
                      ratio: ratio)
    }
}

@MainActor
func installStub(busy: Bool, in pm: PaneManager, paneID: String) -> BusyStubBackend {
    let stub = BusyStubBackend(busy: busy)
    pm.rootPane = replacingBackend(pm.rootPane, paneID: paneID, with: stub)
    return stub
}

/// Records prompts and answers them with a fixed decision.
@MainActor
private final class RecordingConfirmer {
    var answer: Bool
    private(set) var requests: [CloseConfirmationRequest] = []
    init(answer: Bool) { self.answer = answer }

    func attach(to manager: TabManager) {
        manager.closeConfirmer = { [self] request, completion in
            requests.append(request)
            completion(answer)
        }
    }
}

@MainActor
@Suite(.serialized)
struct CloseConfirmationTabManagerTests {

    @Test func idleTab_closesWithoutAsking() {
        let manager = TabManager()
        manager.addTab()
        let confirmer = RecordingConfirmer(answer: false)
        confirmer.attach(to: manager)
        let tabID = manager.tabs[1].id

        manager.requestCloseTab(id: tabID)

        #expect(confirmer.requests.isEmpty)
        #expect(!manager.tabs.contains { $0.id == tabID })
    }

    @Test func busyTab_cancelKeepsTabAndProcess() {
        let manager = TabManager()
        manager.addTab()
        let pm = manager.tabs[1].paneManager!
        let stub = installStub(busy: true, in: pm, paneID: pm.focusedPaneID)
        let confirmer = RecordingConfirmer(answer: false)
        confirmer.attach(to: manager)
        let tabID = manager.tabs[1].id

        manager.requestCloseTab(id: tabID)

        #expect(confirmer.requests == [CloseConfirmationRequest(kind: .tab, busySessionCount: 1)])
        #expect(manager.tabs.contains { $0.id == tabID })
        #expect(!stub.terminated)
    }

    @Test func busyTab_confirmClosesAndTerminates() {
        let manager = TabManager()
        manager.addTab()
        let pm = manager.tabs[1].paneManager!
        let stub = installStub(busy: true, in: pm, paneID: pm.focusedPaneID)
        RecordingConfirmer(answer: true).attach(to: manager)
        let tabID = manager.tabs[1].id

        manager.requestCloseTab(id: tabID)

        #expect(!manager.tabs.contains { $0.id == tabID })
        #expect(stub.terminated)
    }

    @Test func splitTab_checksEveryPane() {
        let manager = TabManager()
        let pm = manager.tabs[0].paneManager!
        let firstPane = pm.focusedPaneID
        #expect(pm.splitFocusedPane(axis: .horizontal))
        // The busy pane is not the focused one.
        _ = installStub(busy: true, in: pm, paneID: firstPane)
        _ = installStub(busy: false, in: pm, paneID: pm.focusedPaneID)
        let confirmer = RecordingConfirmer(answer: false)
        confirmer.attach(to: manager)

        #expect(manager.busySessionIDs(inTab: manager.tabs[0].id) == [firstPane])
        manager.requestCloseTab(id: manager.tabs[0].id)

        #expect(confirmer.requests.count == 1)
        #expect(pm.rootPane.leafCount == 2)
    }

    @Test func busyPane_cancelKeepsPane() {
        let manager = TabManager()
        let pm = manager.tabs[0].paneManager!
        #expect(pm.splitFocusedPane(axis: .horizontal))
        let busyPane = pm.focusedPaneID
        let stub = installStub(busy: true, in: pm, paneID: busyPane)
        let confirmer = RecordingConfirmer(answer: false)
        confirmer.attach(to: manager)

        manager.requestCloseActivePane()

        #expect(confirmer.requests == [CloseConfirmationRequest(kind: .pane, busySessionCount: 1)])
        #expect(pm.rootPane.leafIDs.contains(busyPane))
        #expect(!stub.terminated)
    }

    @Test func busyPane_confirmClosesOnlyThatPane() {
        let manager = TabManager()
        let pm = manager.tabs[0].paneManager!
        #expect(pm.splitFocusedPane(axis: .horizontal))
        let busyPane = pm.focusedPaneID
        _ = installStub(busy: true, in: pm, paneID: busyPane)
        RecordingConfirmer(answer: true).attach(to: manager)

        manager.requestClosePane(id: busyPane, in: pm)

        #expect(!pm.rootPane.leafIDs.contains(busyPane))
        #expect(pm.rootPane.leafCount == 1)
    }

    @Test func idlePane_closesWithoutAsking() {
        let manager = TabManager()
        let pm = manager.tabs[0].paneManager!
        #expect(pm.splitFocusedPane(axis: .horizontal))
        let confirmer = RecordingConfirmer(answer: false)
        confirmer.attach(to: manager)

        manager.requestCloseActivePane()

        #expect(confirmer.requests.isEmpty)
        #expect(pm.rootPane.leafCount == 1)
    }

    @Test func busyTab_withoutConfirmer_staysOpen() {
        let manager = TabManager()
        let pm = manager.tabs[0].paneManager!
        _ = installStub(busy: true, in: pm, paneID: pm.focusedPaneID)
        let tabID = manager.tabs[0].id

        manager.requestCloseTab(id: tabID)

        #expect(manager.tabs.contains { $0.id == tabID })
    }

    @Test func paneGoneBeforeAnswer_isNotClosedTwice() {
        let manager = TabManager()
        let pm = manager.tabs[0].paneManager!
        #expect(pm.splitFocusedPane(axis: .horizontal))
        let busyPane = pm.focusedPaneID
        _ = installStub(busy: true, in: pm, paneID: busyPane)
        var pending: ((Bool) -> Void)?
        manager.closeConfirmer = { _, completion in pending = completion }

        manager.requestClosePane(id: busyPane, in: pm)
        pm.closePane(id: busyPane) // the process exited while the prompt was open
        let remaining = pm.rootPane.leafIDs
        pending?(true)

        #expect(pm.rootPane.leafIDs == remaining)
        #expect(manager.tabs.count == 1)
    }
}

@MainActor
struct CloseConfirmationRequestTests {

    @Test func quit_idleAndNotAlwaysConfirm_doesNotAsk() {
        #expect(CloseConfirmationRequest.quit(busySessionCount: 0, terminalTabs: 3, alwaysConfirm: false) == nil)
    }

    @Test func quit_busy_alwaysAsks() {
        let request = CloseConfirmationRequest.quit(busySessionCount: 2, terminalTabs: 3, alwaysConfirm: false)
        #expect(request == CloseConfirmationRequest(kind: .quit(terminalTabs: 3), busySessionCount: 2))
    }

    @Test func quit_alwaysConfirm_asksWhenIdle() {
        #expect(CloseConfirmationRequest.quit(busySessionCount: 0, terminalTabs: 1, alwaysConfirm: true) != nil)
        #expect(CloseConfirmationRequest.quit(busySessionCount: 0, terminalTabs: 0, alwaysConfirm: true) == nil)
    }

    @Test func alerts_closeFirstAndCancelSecond() {
        let kinds: [CloseConfirmationRequest.Kind] = [.pane, .tab, .quit(terminalTabs: 2)]
        for kind in kinds {
            let alert = CloseConfirmationRequest(kind: kind, busySessionCount: 2).makeAlert()
            #expect(alert.buttons.count == 2)
            #expect(alert.buttons[0].hasDestructiveAction)
            #expect(alert.buttons[1].title == "Cancel")
        }
        let quit = CloseConfirmationRequest(kind: .quit(terminalTabs: 2), busySessionCount: 2).makeAlert()
        #expect(quit.informativeText.contains("2 sessions"))
    }
}

@MainActor
@Suite(.serialized)
struct CloseConfirmationPresenterTests {

    @Test func hiddenPanel_defersPromptUntilShown() {
        let wc = WindowController()
        wc.panel.isPresented = false
        var answers: [Bool] = []

        wc.presentCloseConfirmation(CloseConfirmationRequest(kind: .pane, busySessionCount: 1)) { answers.append($0) }

        #expect(wc.isCloseConfirmationDeferred)
        #expect(wc.closeAlert == nil)
        wc.cancelCloseConfirmation()
        #expect(answers == [false])
        #expect(!wc.isCloseConfirmationDeferred)
    }

    @Test func hide_cancelsSheetOnce() {
        let wc = WindowController()
        wc.panel.isPresented = true
        wc.state = .visible
        var answers: [Bool] = []
        let request = CloseConfirmationRequest.quit(busySessionCount: 1, terminalTabs: 1, alwaysConfirm: false)!

        wc.presentCloseConfirmation(request) { answers.append($0) }
        #expect(wc.closeAlert != nil)
        wc.hide()

        #expect(answers == [false])
        #expect(wc.closeAlert == nil)
        #expect(wc.panel.attachedSheet == nil)
        wc.cancelCloseConfirmation() // nothing left to answer
        #expect(answers == [false])
    }

    @Test func newRequest_cancelsPendingOne() {
        let wc = WindowController()
        wc.panel.isPresented = false
        var first: [Bool] = []
        var second: [Bool] = []

        wc.presentCloseConfirmation(CloseConfirmationRequest(kind: .pane, busySessionCount: 1)) { first.append($0) }
        wc.presentCloseConfirmation(CloseConfirmationRequest(kind: .tab, busySessionCount: 1)) { second.append($0) }

        #expect(first == [false])
        #expect(second.isEmpty)
        wc.cancelCloseConfirmation()
        #expect(second == [false])
    }
}
