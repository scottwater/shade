import Testing
import Foundation
@testable import Macuake

/// The control API's close-session contract: busy sessions close only with "force": true.
@MainActor
@Suite(.serialized)
struct CloseConfirmationControlServerTests {

    private func makeServer() -> (ControlServer, WindowController) {
        let wc = WindowController()
        let server = ControlServer(windowController: wc, socketPath: "/dev/null", startImmediately: false)
        ControlServer.accessState = "enabled"
        return (server, wc)
    }

    private func request(_ server: ControlServer, _ dict: [String: Any]) -> [String: Any] {
        let data = try! JSONSerialization.data(withJSONObject: dict)
        let response = server.handleRequest(String(data: data, encoding: .utf8)!)
        return (try? JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any]) ?? [:]
    }

    @Test func busySession_isRefusedWithoutForce() {
        let (server, wc) = makeServer()
        let pm = wc.tabManager.tabs[0].paneManager!
        #expect(pm.splitFocusedPane(axis: .horizontal))
        let sid = pm.focusedPaneID
        let stub = installStub(busy: true, in: pm, paneID: sid)

        let parsed = request(server, ["action": "close-session", "session_id": sid])

        #expect(parsed["ok"] as? Bool == false)
        #expect((parsed["error"] as? String)?.contains("force") == true)
        #expect(parsed["busy_session_ids"] as? [String] == [sid])
        #expect(pm.rootPane.leafIDs.contains(sid))
        #expect(!stub.terminated)
    }

    @Test func busySession_closesWithForce() {
        let (server, wc) = makeServer()
        let pm = wc.tabManager.tabs[0].paneManager!
        #expect(pm.splitFocusedPane(axis: .horizontal))
        let sid = pm.focusedPaneID
        _ = installStub(busy: true, in: pm, paneID: sid)

        let parsed = request(server, ["action": "close-session", "session_id": sid, "force": true])

        #expect(parsed["ok"] as? Bool == true)
        #expect(!pm.rootPane.leafIDs.contains(sid))
    }

    @Test func busyFocusedPane_isRefusedWithoutForce() {
        let (server, wc) = makeServer()
        let pm = wc.tabManager.tabs[0].paneManager!
        let sid = pm.focusedPaneID
        _ = installStub(busy: true, in: pm, paneID: sid)

        let parsed = request(server, ["action": "close-session"])

        #expect(parsed["ok"] as? Bool == false)
        #expect(pm.rootPane.leafIDs.contains(sid))
    }

    @Test func tabWithOneBusyPane_isRefusedWithoutForce() {
        let (server, wc) = makeServer()
        wc.tabManager.addTab()
        let tab = wc.tabManager.tabs[1]
        let pm = tab.paneManager!
        let busyPane = pm.focusedPaneID
        #expect(pm.splitFocusedPane(axis: .vertical))
        _ = installStub(busy: true, in: pm, paneID: busyPane)

        let refused = request(server, ["action": "close-session", "tab_id": tab.id])
        #expect(refused["ok"] as? Bool == false)
        #expect(refused["busy_session_ids"] as? [String] == [busyPane])
        #expect(wc.tabManager.tabs.contains { $0.id == tab.id })

        let forced = request(server, ["action": "close-session", "tab_id": tab.id, "force": true])
        #expect(forced["ok"] as? Bool == true)
        #expect(!wc.tabManager.tabs.contains { $0.id == tab.id })
    }

    @Test func idleSession_closesWithoutForce() {
        let (server, wc) = makeServer()
        let pm = wc.tabManager.tabs[0].paneManager!
        #expect(pm.splitFocusedPane(axis: .horizontal))
        let sid = pm.focusedPaneID

        let parsed = request(server, ["action": "close-session", "session_id": sid])

        #expect(parsed["ok"] as? Bool == true)
        #expect(!pm.rootPane.leafIDs.contains(sid))
    }
}
