import Foundation
import Network
import AppKit
import MCP
import os.log

private let log = OSLog(subsystem: "com.macuake", category: "MCPHTTPServer")

/// Embeds an MCP HTTP server inside the running GUI app.
/// Listens on 127.0.0.1:PORT and [::1]:PORT only, bridges HTTP to the MCP SDK's
/// StatelessHTTPServerTransport, and requires the bearer token from `MCPAuthToken`
/// on every request. Tool calls are routed directly to ControlServer.handleRequest (no socket hop).
@MainActor
final class MCPHTTPServer {
    private let port: UInt16
    private var listeners: [NWEndpoint.Host: NWListener] = [:]
    private var mcpServer: Server?
    fileprivate var transport: StatelessHTTPServerTransport?
    private weak var controlServer: ControlServer?
    private let tokenStore: MCPAuthToken
    private var isRunning = false
    private var wakeObserver: Any?
    private static let maxRestartAttempts = 5
    private var restartBudget = MCPListenerRestartBudget(maxAttempts: MCPHTTPServer.maxRestartAttempts)
    private let statusBoard: ServerStatusBoard

    /// Where each loopback listener stands. A host is listed once its listener is ready, or
    /// with the reason it was given up on; a host still starting or retrying is absent.
    private enum HostState { case ready, gaveUp(String) }
    private var hostStates: [NWEndpoint.Host: HostState] = [:]

    /// Whether the server accepts connections, and why not when it does not. Mirrored to
    /// the status board so Settings can show it.
    private(set) var status: ServerStatus = .stopped {
        didSet { statusBoard.mcp = status }
    }

    /// Whether any loopback listener exists (ready or still starting).
    var hasListeners: Bool { !listeners.isEmpty }

    /// Seconds a connection may go without receiving a byte before it gets 408 and is closed.
    private let readTimeout: TimeInterval

    nonisolated static let defaultPort: UInt16 = 19876
    nonisolated static let defaultReadTimeout: TimeInterval = 15

    init(controlServer: ControlServer, port: UInt16 = MCPHTTPServer.defaultPort, tokenStore: MCPAuthToken? = nil,
         readTimeout: TimeInterval = MCPHTTPServer.defaultReadTimeout, statusBoard: ServerStatusBoard? = nil) {
        self.controlServer = controlServer
        self.port = port
        self.tokenStore = tokenStore ?? .shared
        self.readTimeout = readTimeout
        self.statusBoard = statusBoard ?? .shared
    }

    /// Starts listening. Throws, leaving `status` failed and no listener open, when the token
    /// cannot be created. Listener failures arrive later and are reported through `status`.
    func start() throws {
        // Create the token before accepting connections so the file exists for clients.
        do {
            _ = try tokenStore.current()
        } catch {
            os_log(.error, log: log, "Not starting: could not create the MCP token: %{public}@", String(describing: error))
            status = .failed("could not create the MCP token (\(error))")
            throw error
        }
        isRunning = true
        hostStates = [:]
        status = .starting

        // Default validators keep the SDK's Host/Origin (DNS-rebinding) checks.
        let transport = StatelessHTTPServerTransport()
        self.transport = transport

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let server = Server(
            name: "macuake",
            version: version,
            capabilities: .init(tools: .init(listChanged: false))
        )
        self.mcpServer = server

        Task {
            await server.withMethodHandler(ListTools.self) { _ in
                ListTools.Result(tools: Self.allTools)
            }

            await server.withMethodHandler(CallTool.self) { [weak self] params in
                guard let self else {
                    return CallTool.Result(content: [.text("{\"ok\":false,\"error\":\"server gone\"}")], isError: true)
                }
                return try await MainActor.run {
                    try self.handleToolCall(params)
                }
            }

            do {
                try await server.start(transport: transport)
            } catch {
                os_log(.error, log: log, "Failed to start the MCP server: %{public}@", String(describing: error))
            }
        }

        startListeners()

        // Restart listeners after system wake from sleep
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            os_log(.info, log: log, "System wake: restarting listeners")
            MainActor.assumeIsolated { self?.restartAllListeners() }
        }
    }

    func stop() {
        isRunning = false
        hostStates = [:]
        status = .stopped
        if let obs = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            wakeObserver = nil
        }
        cancelListeners()
        Task {
            await transport?.disconnect()
        }
    }

    private func cancelListeners() {
        for listener in listeners.values { listener.cancel() }
        listeners = [:]
    }

    /// Restarts every loopback listener with a fresh budget (used after system wake).
    private func restartAllListeners() {
        guard isRunning else { return }
        cancelListeners()
        restartBudget.resetAll()
        hostStates = [:]
        updateStatus()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.startListeners()
        }
    }

    /// Retries one host's listener after it failed. The other host's listener is left
    /// running, and each host gives up independently after `maxRestartAttempts`.
    private func restartListener(on host: NWEndpoint.Host, after error: NWError) {
        guard isRunning else { return }
        listeners.removeValue(forKey: host)?.cancel()
        hostStates[host] = nil
        guard restartBudget.consumeRestart(for: host) else {
            os_log(.error, log: log, "Listener on %{public}@ failed %d times; giving up on it: %{public}@",
                   "\(host)", Self.maxRestartAttempts + 1, String(describing: error))
            giveUp(on: host, reason: "\(host) port \(port): \(error) (gave up after \(Self.maxRestartAttempts) restarts)")
            return
        }
        updateStatus()
        // Delay to let the port release
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.startListener(on: host)
        }
    }

    // MARK: - HTTP listener (Network.framework)

    /// Loopback addresses the listener binds to. Binding explicitly (rather than to the
    /// wildcard address) keeps the port unreachable from other hosts.
    nonisolated static let loopbackHosts: [NWEndpoint.Host] = [.ipv4(.loopback), .ipv6(.loopback)]

    private func startListeners() {
        for host in Self.loopbackHosts { startListener(on: host) }
    }

    private func giveUp(on host: NWEndpoint.Host, reason: String) {
        hostStates[host] = .gaveUp(reason)
        updateStatus()
    }

    /// Listening while any loopback listener is ready; failed once every one was given up on.
    private func updateStatus() {
        guard isRunning else { return }
        let ready = Self.loopbackHosts.filter { if case .ready = hostStates[$0] { return true }; return false }
        if !ready.isEmpty {
            status = .listening("\(ready.map { "\($0)" }.joined(separator: " and ")) port \(port)")
            return
        }
        let reasons = Self.loopbackHosts.compactMap { host -> String? in
            if case .gaveUp(let reason) = hostStates[host] { return reason }
            return nil
        }
        status = reasons.count == Self.loopbackHosts.count ? .failed(reasons.joined(separator: "; ")) : .starting
    }

    private func startListener(on host: NWEndpoint.Host) {
        guard isRunning, listeners[host] == nil, let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = .hostPort(host: host, port: nwPort)
        let listener: NWListener
        do {
            listener = try NWListener(using: params)
        } catch {
            os_log(.error, log: log, "Could not create the listener on %{public}@: %{public}@",
                   "\(host)", String(describing: error))
            giveUp(on: host, reason: "\(host) port \(port): could not create the listener (\(error))")
            return
        }
        configure(listener, host: host)
        listeners[host] = listener
        listener.start(queue: .main)
    }

    private func configure(_ listener: NWListener, host: NWEndpoint.Host) {
        let capturedPort = port
        let readTimeout = readTimeout
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            switch state {
            case .ready:
                os_log(.info, log: log, "Listening on %{public}@ port %d, path /mcp", "\(host)", Int(capturedPort))
                DispatchQueue.main.async {
                    guard let self, let listener, self.listeners[host] === listener else { return }
                    self.restartBudget.markReady(host)
                    self.hostStates[host] = .ready
                    self.updateStatus()
                }
            case .failed(let error):
                os_log(.error, log: log, "Listener on %{public}@ failed: %{public}@", "\(host)", String(describing: error))
                DispatchQueue.main.async {
                    // Ignore failures from a listener that has already been replaced.
                    guard let self, let listener, self.listeners[host] === listener else { return }
                    self.restartListener(on: host, after: error)
                }
            default:
                break
            }
        }

        listener.newConnectionHandler = { [weak self] connection in
            // Only loopback peers. `connection.endpoint` is the remote endpoint of an
            // inbound connection; anything else (or a non-address endpoint) is refused.
            guard MCPLoopback.isLoopback(connection.endpoint) else {
                print("MCPHTTPServer: rejected non-loopback connection from \(connection.endpoint)")
                connection.cancel()
                return
            }
            MCPHTTPConnection(connection, server: self, readTimeout: readTimeout).start()
        }
    }

    // MARK: - Authentication

    /// Gate run on every HTTP request before it reaches the MCP transport.
    /// Returns an error response unless MCP is enabled, the server is running, and the
    /// request carries `Authorization: Bearer <current token>`. Never logs the header.
    func authorizationFailure(headers: [String: String]) -> HTTPResponse? {
        guard isRunning, MCPAccess.isEnabled() else {
            return .error(statusCode: 403, .invalidRequest("MCP access is disabled in macuake settings"))
        }
        guard let expected = try? tokenStore.current() else {
            return .error(statusCode: 500, .internalError("MCP token unavailable"))
        }
        let header = headers.first(where: { $0.key.lowercased() == "authorization" })?.value
        guard MCPAuthToken.isAuthorized(authorizationHeader: header, expected: expected) else {
            return .error(statusCode: 401, .invalidRequest("Missing or invalid MCP bearer token"))
        }
        return nil
    }

    // MARK: - HTTP request handling (nonisolated static to avoid actor isolation in NW callbacks)

    /// Header values that carry credentials are replaced before any logging.
    nonisolated static func redactedHeaderValue(key: String, value: String) -> String {
        switch key.lowercased() {
        case "authorization", "proxy-authorization", "cookie": return "<redacted>"
        default: return value
        }
    }

    // MARK: - HTTP response writer (nonisolated)

    nonisolated static func statusLine(for statusCode: Int) -> String {
        let reason: String
        switch statusCode {
        case 200: reason = "OK"
        case 202: reason = "Accepted"
        case 400: reason = "Bad Request"
        case 401: reason = "Unauthorized"
        case 403: reason = "Forbidden"
        case 404: reason = "Not Found"
        case 405: reason = "Method Not Allowed"
        case 408: reason = "Request Timeout"
        case 413: reason = "Payload Too Large"
        case 431: reason = "Request Header Fields Too Large"
        case 500: reason = "Internal Server Error"
        default:  reason = "Error"
        }
        return "HTTP/1.1 \(statusCode) \(reason)"
    }

    nonisolated static func sendHTTPResponse(_ response: HTTPResponse, on connection: NWConnection) {
        let bodyData = response.bodyData
        var responseHeaders = response.headers
        responseHeaders["Connection"] = "close"
        responseHeaders["Content-Length"] = "\(bodyData?.count ?? 0)"

        var headerString = statusLine(for: response.statusCode) + "\r\n"
        for (key, value) in responseHeaders {
            headerString += "\(key): \(value)\r\n"
        }
        headerString += "\r\n"

        var responseData = Data(headerString.utf8)
        if let bodyData {
            responseData.append(bodyData)
        }

        connection.send(content: responseData, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - Tool definitions

    nonisolated static let allTools: [Tool] = [
        Tool(name: "state", description: "Get terminal state (visible, pinned, tab count, active session)",
             inputSchema: .object(["type": .string("object"), "properties": .object([:])]) ),
        Tool(name: "list", description: "List tabs and sessions (panes). Each session has an 8-char session_id.",
             inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "include_panes": .object(["type": .string("boolean"), "description": .string("Include pane tree structure (default: false)")])
                ])
             ])),
        Tool(name: "toggle", description: "Toggle terminal visibility (show/hide)",
             inputSchema: .object(["type": .string("object"), "properties": .object([:])]) ),
        Tool(name: "show", description: "Show the terminal",
             inputSchema: .object(["type": .string("object"), "properties": .object([:])]) ),
        Tool(name: "hide", description: "Hide the terminal",
             inputSchema: .object(["type": .string("object"), "properties": .object([:])]) ),
        Tool(name: "pin", description: "Pin the terminal (stay visible when focus is lost)",
             inputSchema: .object(["type": .string("object"), "properties": .object([:])]) ),
        Tool(name: "unpin", description: "Unpin the terminal (auto-hide on focus loss)",
             inputSchema: .object(["type": .string("object"), "properties": .object([:])]) ),
        Tool(name: "new_tab", description: "Create a new terminal tab. Returns session_id of the new session.",
             inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "directory": .object(["type": .string("string"), "description": .string("Working directory for the new tab")]),
                    "name": .object(["type": .string("string"), "description": .string("Tab title (overrides auto-detected title)")])
                ])
             ])),
        Tool(name: "focus", description: "Focus a session (auto-switches tab), a tab (by tab_id/index), or navigate panes (direction: next/prev)",
             inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "session_id": .object(["type": .string("string"), "description": .string("Session (pane) ID — auto-switches to its tab")]),
                    "tab_id": .object(["type": .string("string"), "description": .string("Tab container ID")]),
                    "index": .object(["type": .string("integer"), "description": .string("Tab index (0-based)")]),
                    "direction": .object(["type": .string("string"), "description": .string("Pane navigation: next or prev")])
                ])
             ])),
        Tool(name: "close_session", description: "Close a session (pane) or a tab. If last pane, tab closes too. Refuses with a \"session busy\" error and busy_session_ids when a session is busy, unless force is true. A session counts as busy when Ghostty cannot tell its shell is idle at a prompt, which needs Ghostty shell integration; without it every live shell counts as busy.",
             inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "session_id": .object(["type": .string("string"), "description": .string("Session (pane) ID to close")]),
                    "tab_id": .object(["type": .string("string"), "description": .string("Tab ID to close (all panes)")]),
                    "force": .object(["type": .string("boolean"), "description": .string("Close even a busy session, ending whatever runs in it. Defaults to false.")])
                ])
             ])),
        Tool(name: "execute", description: "Execute a shell command in a session. Sends text and presses Enter.",
             inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "command": .object(["type": .string("string"), "description": .string("Shell command to execute")]),
                    "session_id": .object(["type": .string("string"), "description": .string("Target session (default: focused)")])
                ]),
                "required": .array([.string("command")])
             ])),
        Tool(name: "read", description: "Read terminal output from a session (last N lines)",
             inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "session_id": .object(["type": .string("string"), "description": .string("Target session (default: focused)")]),
                    "lines": .object(["type": .string("integer"), "description": .string("Number of lines to read (default: 20)")])
                ])
             ])),
        Tool(name: "paste", description: "Paste text into a session (no Enter key appended)",
             inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "text": .object(["type": .string("string"), "description": .string("Text to paste")]),
                    "session_id": .object(["type": .string("string"), "description": .string("Target session (default: focused)")])
                ]),
                "required": .array([.string("text")])
             ])),
        Tool(name: "control_char", description: "Send a control character to a session (ctrl+c, ctrl+d, enter, esc, tab, etc.)",
             inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "key": .object(["type": .string("string"), "description": .string("Key: c, d, z, a, e, k, l, u, w, enter, esc, tab")]),
                    "session_id": .object(["type": .string("string"), "description": .string("Target session (default: focused)")])
                ]),
                "required": .array([.string("key")])
             ])),
        Tool(name: "clear", description: "Clear a session screen (sends Ctrl+L)",
             inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "session_id": .object(["type": .string("string"), "description": .string("Target session (default: focused)")])
                ])
             ])),
        Tool(name: "split", description: "Split a session horizontally or vertically. Returns new session_id.",
             inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "direction": .object(["type": .string("string"), "description": .string("Split direction: h (horizontal) or v (vertical)")]),
                    "session_id": .object(["type": .string("string"), "description": .string("Session to split (default: focused)")]),
                    "ratio": .object(["type": .string("number"), "description": .string("Split ratio 0.1-0.9 for first pane (default: 0.5)")])
                ]),
                "required": .array([.string("direction")])
             ])),
        Tool(name: "resize_split", description: "Resize a split pane. Set absolute ratio, delta, or equalize all splits.",
             inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "ratio": .object(["type": .string("number"), "description": .string("Absolute ratio 0.1-0.9 for parent split")]),
                    "delta": .object(["type": .string("number"), "description": .string("Resize by delta percentage points (e.g. 10 = grow 10%)")]),
                    "equalize": .object(["type": .string("boolean"), "description": .string("Set all splits to equal ratio")]),
                    "session_id": .object(["type": .string("string"), "description": .string("Target session (default: focused)")])
                ])
             ])),
        Tool(name: "set_appearance", description: "Set tab title (by tab_id, session_id, or active tab)",
             inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "title": .object(["type": .string("string"), "description": .string("New tab title (empty to reset)")]),
                    "tab_id": .object(["type": .string("string"), "description": .string("Tab ID")]),
                    "session_id": .object(["type": .string("string"), "description": .string("Session ID (resolves to its tab)")])
                ]),
                "required": .array([.string("title")])
             ])),
    ]

    // MARK: - Access control

    /// Defense in depth: requests are already authenticated in `authorizationFailure`,
    /// but a tool call that races a disable is still refused here.
    @MainActor
    private func checkAccess() throws {
        guard isRunning, MCPAccess.isEnabled() else {
            throw MCPError.internalError("MCP access disabled")
        }
    }

    // MARK: - Tool call handler (direct, no socket)

    private func handleToolCall(_ params: CallTool.Parameters) throws -> CallTool.Result {
        try checkAccess()

        guard let controlServer else {
            throw MCPError.internalError("ControlServer not available")
        }

        let actionMap: [String: String] = [
            "state": "state", "list": "list", "toggle": "toggle",
            "show": "show", "hide": "hide", "pin": "pin", "unpin": "unpin",
            "new_tab": "new-tab", "focus": "focus", "close_session": "close-session",
            "execute": "execute", "read": "read", "paste": "paste",
            "control_char": "control-char", "clear": "clear", "split": "split",
            "resize_split": "resize-split", "set_appearance": "set-appearance",
        ]

        guard let action = actionMap[params.name] else {
            throw MCPError.invalidParams("Unknown tool: \(params.name)")
        }

        // Map MCP argument names (snake_case) to ControlServer JSON keys.
        let keyMap: [String: String] = [
            "include_panes": "include-panes",
            "session_id": "session_id",
            "tab_id": "tab_id",
            "close_session": "close-session",
        ]

        var request: [String: Any] = ["action": action]
        if let args = params.arguments {
            for (key, value) in args {
                let apiKey = keyMap[key] ?? key
                switch value {
                case .string(let s): request[apiKey] = s
                case .int(let i):    request[apiKey] = i
                case .double(let d): request[apiKey] = d
                case .bool(let b):   request[apiKey] = b
                default: break
                }
            }
        }

        guard let jsonData = try? JSONSerialization.data(withJSONObject: request),
              let jsonString = String(data: jsonData, encoding: .utf8) else {
            throw MCPError.internalError("Failed to serialize request")
        }

        let response = controlServer.handleRequest(jsonString)
        return CallTool.Result(content: [.text(response)])
    }
}

/// Restart budget for the loopback listeners, tracked separately per host so a host
/// that keeps failing (e.g. another process holds [::1]:PORT) neither restarts nor
/// refills the budget of the healthy one.
struct MCPListenerRestartBudget {
    let maxAttempts: Int
    private var attempts: [NWEndpoint.Host: Int] = [:]

    init(maxAttempts: Int) {
        self.maxAttempts = maxAttempts
    }

    func attempts(for host: NWEndpoint.Host) -> Int {
        attempts[host, default: 0]
    }

    /// Counts a restart for `host`. Returns false once that host has used its budget.
    mutating func consumeRestart(for host: NWEndpoint.Host) -> Bool {
        let used = attempts[host, default: 0]
        guard used < maxAttempts else { return false }
        attempts[host] = used + 1
        return true
    }

    /// The host's listener became ready, so its own budget is refilled.
    mutating func markReady(_ host: NWEndpoint.Host) {
        attempts[host] = 0
    }

    mutating func resetAll() {
        attempts = [:]
    }
}

/// Reads one request from an accepted connection, then answers it and closes.
///
/// Bytes are buffered by `MCPHTTPRequestReader`. Once the header section is complete
/// the auth gate runs; a refused request is answered without reading its body. Only a
/// complete, authorized request reaches the MCP transport. Every received byte restarts
/// an inactivity deadline, so an incomplete request cannot hold the connection open.
///
/// All mutable state is confined to `queue`, which is also the connection's queue.
private final class MCPHTTPConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "macuake.mcp.connection")
    private weak var server: MCPHTTPServer?
    private let readTimeout: TimeInterval
    private var reader = MCPHTTPRequestReader()
    private var deadline: DispatchWorkItem?
    private var finished = false

    init(_ connection: NWConnection, server: MCPHTTPServer?, readTimeout: TimeInterval) {
        self.connection = connection
        self.server = server
        self.readTimeout = readTimeout
    }

    func start() {
        queue.async { [self] in
            armDeadline()
            connection.start(queue: queue)
            receiveNext()
        }
    }

    private func receiveNext() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, isComplete, error in
            guard !finished else { return }
            if let data, !data.isEmpty {
                armDeadline()
                let step = reader.receive(data)
                if step == .needMoreData, isComplete {
                    process(reader.receiveEOF())
                } else {
                    process(step)
                }
            } else if isComplete {
                process(reader.receiveEOF())
            } else if error != nil {
                close()
            } else {
                receiveNext()
            }
        }
    }

    private func process(_ step: MCPHTTPRequestReader.Step) {
        switch step {
        case .needMoreData:
            receiveNext()
        case .closed:
            close()
        case .reject(let rejection):
            print("MCPHTTPServer: rejected request (\(rejection.statusCode)): \(rejection.message)")
            respond(.error(statusCode: rejection.statusCode, .invalidRequest(rejection.message)))
        case .head(let head):
            guard head.path == "/mcp" else {
                respond(.error(statusCode: 404, .invalidRequest("Not Found")))
                return
            }
            authorize(head)
        case .message(let head, let body):
            dispatch(head, body: body)
        }
    }

    /// Runs the auth gate on the headers alone, before any body byte is read.
    private func authorize(_ head: MCPHTTPRequestHead) {
        let server = self.server
        Task { @MainActor in
            guard let server, server.transport != nil else {
                self.queue.async { self.close() }
                return
            }
            let denied = server.authorizationFailure(headers: head.headers)
            self.queue.async {
                guard !self.finished else { return }
                if let denied {
                    self.respond(denied)
                } else {
                    // Body bytes may have arrived together with the headers.
                    self.process(self.reader.receive(Data()))
                }
            }
        }
    }

    private func dispatch(_ head: MCPHTTPRequestHead, body: Data) {
        cancelDeadline() // the request is complete; tool calls may take longer than the read limit
        // Payloads are never logged: request and response bodies can carry the
        // token (or terminal output that contains it). Only sizes are printed.
        #if DEBUG
        print("MCPHTTPServer: \(head.method) \(head.path) (\(body.count) body bytes)")
        for (key, value) in head.headers {
            print("MCPHTTPServer:   \(key): \(MCPHTTPServer.redactedHeaderValue(key: key, value: value))")
        }
        #endif
        let request = HTTPRequest(method: head.method, headers: head.headers, body: body.isEmpty ? nil : body)
        let server = self.server
        Task { @MainActor in
            guard let server, let transport = server.transport else {
                self.queue.async { self.close() }
                return
            }
            // Checked again now that the body is in: a token rotated, or MCP disabled,
            // while the body was uploading must not be honored.
            if let denied = server.authorizationFailure(headers: head.headers) {
                self.queue.async { self.respond(denied) }
                return
            }
            let response = await transport.handleRequest(request)
            #if DEBUG
            print("MCPHTTPServer: response \(response.statusCode) (\(response.bodyData?.count ?? 0) body bytes)")
            #endif
            self.queue.async { self.respond(response) }
        }
    }

    private func respond(_ response: HTTPResponse) {
        guard !finished else { return }
        finished = true
        cancelDeadline()
        MCPHTTPServer.sendHTTPResponse(response, on: connection)
    }

    private func close() {
        guard !finished else { return }
        finished = true
        cancelDeadline()
        connection.cancel()
    }

    private func armDeadline() {
        deadline?.cancel()
        let item = DispatchWorkItem { [self] in
            respond(.error(statusCode: 408, .invalidRequest("Timed out waiting for the request")))
        }
        deadline = item
        queue.asyncAfter(deadline: .now() + readTimeout, execute: item)
    }

    private func cancelDeadline() {
        deadline?.cancel()
        deadline = nil
    }
}
