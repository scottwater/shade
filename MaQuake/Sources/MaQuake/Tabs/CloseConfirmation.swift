import AppKit

/// A user-initiated close that would end running work and needs the user's go-ahead.
struct CloseConfirmationRequest: Equatable {
    enum Kind: Equatable {
        case pane
        case tab
        /// `terminalTabs` is the number of open terminal tabs the quit would close.
        case quit(terminalTabs: Int)
    }

    let kind: Kind
    /// Sessions (panes) whose terminal is running something, per `TerminalBackend.needsConfirmQuit`.
    let busySessionCount: Int

    /// Whether quitting needs a prompt: always while something is running, and for any open
    /// terminal tab when the user turned on "Always confirm before quitting".
    static func quit(busySessionCount: Int, terminalTabs: Int, alwaysConfirm: Bool) -> CloseConfirmationRequest? {
        guard busySessionCount > 0 || (alwaysConfirm && terminalTabs > 0) else { return nil }
        return CloseConfirmationRequest(kind: .quit(terminalTabs: terminalTabs), busySessionCount: busySessionCount)
    }

    /// Builds the prompt. The first button closes; "Cancel" answers Escape.
    func makeAlert() -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        let sessions = busySessionCount == 1 ? "a session" : "\(busySessionCount) sessions"

        switch kind {
        case .pane:
            alert.messageText = "Close this pane?"
            alert.informativeText = "A process is still running in this pane. Closing it will end the process."
            alert.addButton(withTitle: "Close")
        case .tab:
            alert.messageText = "Close this tab?"
            alert.informativeText = "A process is still running in \(sessions) in this tab. Closing the tab will end it."
            alert.addButton(withTitle: "Close")
        case .quit(let terminalTabs):
            alert.messageText = "Quit macuake?"
            if busySessionCount > 0 {
                alert.informativeText = "A process is still running in \(sessions). Quitting will end it."
            } else {
                alert.informativeText = "You have \(terminalTabs) open terminal tab\(terminalTabs == 1 ? "" : "s"). All sessions will be closed."
            }
            alert.addButton(withTitle: "Quit")
        }
        alert.buttons[0].hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        return alert
    }
}

/// Close requests from the user interface. They check every affected pane first and ask
/// through `closeConfirmer` before ending running work; idle panes close straight away.
/// Processes that exit on their own and API calls do not come through here.
extension TabManager {
    /// Busy sessions in the tab with this ID (none for settings and help tabs).
    func busySessionIDs(inTab id: String) -> [String] {
        tabs.first(where: { $0.id == id })?.paneManager?.rootPane.busyLeafIDs ?? []
    }

    /// Busy sessions across every tab.
    var busySessionIDs: [String] {
        tabs.flatMap { $0.paneManager?.rootPane.busyLeafIDs ?? [] }
    }

    /// Closes the tab, asking first when any of its panes is busy.
    func requestCloseTab(id: String) {
        let busy = busySessionIDs(inTab: id).count
        guard busy > 0 else {
            closeTab(id: id)
            return
        }
        confirmClose(CloseConfirmationRequest(kind: .tab, busySessionCount: busy)) { [weak self] in
            self?.closeTab(id: id)
        }
    }

    /// Closes one pane of a tab, asking first when it is busy. Closing the last pane closes the tab.
    func requestClosePane(id paneID: String, in paneManager: PaneManager) {
        guard paneManager.rootPane.backend(for: paneID)?.needsConfirmQuit == true else {
            paneManager.closePane(id: paneID)
            return
        }
        confirmClose(CloseConfirmationRequest(kind: .pane, busySessionCount: 1)) {
            // The pane may have exited (and been removed) while the prompt was open.
            guard paneManager.rootPane.leafIDs.contains(paneID) else { return }
            paneManager.closePane(id: paneID)
        }
    }

    /// Closes the focused pane of the active tab, asking first when it is busy.
    func requestCloseActivePane() {
        guard let tab = activeTab, tab.kind == .terminal, let pm = tab.paneManager else { return }
        requestClosePane(id: pm.focusedPaneID, in: pm)
    }

    /// Without a confirmer nothing can ask the user, so busy work is kept.
    private func confirmClose(_ request: CloseConfirmationRequest, then close: @escaping () -> Void) {
        guard let closeConfirmer else { return }
        closeConfirmer(request) { confirmed in
            if confirmed { close() }
        }
    }
}
