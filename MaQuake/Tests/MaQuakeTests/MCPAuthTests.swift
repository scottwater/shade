import Testing
import Foundation
import Network
@testable import Macuake

// MARK: - Helpers

private func makeTempDirectory() -> URL {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("macuake-mcp-tests-\(UUID().uuidString)", isDirectory: true)
    return dir.appendingPathComponent("support", isDirectory: true)
}

private func mode(of path: String) -> mode_t {
    var info = stat()
    _ = lstat(path, &info)
    return info.st_mode & 0o777
}

// MARK: - Token store

@MainActor
@Suite struct MCPAuthTokenTests {

    @Test func generatedTokensAreLongURLSafeAndUnique() throws {
        let a = try MCPAuthToken.generateToken()
        let b = try MCPAuthToken.generateToken()
        #expect(a.count == 43) // 32 bytes, base64url without padding
        #expect(a != b)
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        #expect(a.unicodeScalars.allSatisfy { allowed.contains($0) })
    }

    @Test func currentCreatesOwnerOnlyFileAndDirectory() throws {
        let store = MCPAuthToken(directory: makeTempDirectory())
        let token = try store.current()
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path))
        #expect(mode(of: store.fileURL.path) == 0o600)
        #expect(mode(of: store.directory.path) == 0o700)
        let onDisk = try String(contentsOf: store.fileURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(onDisk == token)
    }

    @Test func tokenPersistsAcrossStoreInstances() throws {
        let dir = makeTempDirectory()
        let first = try MCPAuthToken(directory: dir).current()
        let second = try MCPAuthToken(directory: dir).current()
        #expect(first == second)
    }

    @Test func rotateReplacesTokenOnDiskAndInMemory() throws {
        let store = MCPAuthToken(directory: makeTempDirectory())
        let old = try store.current()
        let new = try store.rotate()
        #expect(old != new)
        #expect(try store.current() == new)
        #expect(try MCPAuthToken(directory: store.directory).current() == new)
        #expect(mode(of: store.fileURL.path) == 0o600)
    }

    @Test func tokenInWritableByOthersDirectoryIsReplaced() throws {
        let dir = makeTempDirectory()
        let old = try MCPAuthToken(directory: dir).current()
        chmod(dir.path, 0o777)
        #expect(!MCPAuthToken.isTrustedDirectory(dir.path))
        let replaced = try MCPAuthToken(directory: dir).current()
        #expect(replaced != old)
        #expect(mode(of: dir.path) == 0o700)
        #expect(MCPAuthToken.isTrustedDirectory(dir.path))
    }

    @Test func symlinkedTokenFileIsNotTrusted() throws {
        let dir = makeTempDirectory()
        let store = MCPAuthToken(directory: dir)
        _ = try store.current()
        // Point mcp-token at another 0600 file holding a planted token.
        let planted = dir.deletingLastPathComponent().appendingPathComponent("planted")
        try "planted-token\n".write(to: planted, atomically: false, encoding: .utf8)
        chmod(planted.path, 0o600)
        unlink(store.fileURL.path)
        symlink(planted.path, store.fileURL.path)
        let token = try MCPAuthToken(directory: dir).current()
        #expect(token != "planted-token")
        var info = stat()
        lstat(store.fileURL.path, &info)
        #expect((info.st_mode & S_IFMT) == S_IFREG)
    }

    @Test func fifoAtTokenPathIsReplacedWithoutBlocking() throws {
        let dir = makeTempDirectory()
        let store = MCPAuthToken(directory: dir)
        _ = try store.current()
        unlink(store.fileURL.path)
        #expect(mkfifo(store.fileURL.path, 0o600) == 0)
        let token = try MCPAuthToken(directory: dir).current() // must not block
        #expect(!token.isEmpty)
        var info = stat()
        lstat(store.fileURL.path, &info)
        #expect((info.st_mode & S_IFMT) == S_IFREG)
    }

    private func writeOwnerOnly(_ contents: String, to url: URL) throws {
        unlink(url.path)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        #expect(fd >= 0)
        let bytes = Array(contents.utf8)
        _ = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        close(fd)
    }

    @Test func oversizedTokenFileIsReplacedNotTruncated() throws {
        let dir = makeTempDirectory()
        let store = MCPAuthToken(directory: dir)
        _ = try store.current()
        let oversized = String(repeating: "a", count: MCPAuthToken.maxTokenFileSize + 1)
        try writeOwnerOnly(oversized, to: store.fileURL)
        let token = try MCPAuthToken(directory: dir).current()
        #expect(token.count == 43)
        #expect(!oversized.hasPrefix(token))
    }

    @Test func tokenFileAtSizeLimitIsAccepted() throws {
        let dir = makeTempDirectory()
        let store = MCPAuthToken(directory: dir)
        _ = try store.current()
        let atLimit = String(repeating: "b", count: MCPAuthToken.maxTokenFileSize)
        try writeOwnerOnly(atLimit, to: store.fileURL)
        #expect(try MCPAuthToken(directory: dir).current() == atLimit)
    }

    @Test func symlinkedDirectoryIsNotTrusted() throws {
        let real = makeTempDirectory()
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let link = real.deletingLastPathComponent().appendingPathComponent("link")
        symlink(real.path, link.path)
        #expect(MCPAuthToken.isTrustedDirectory(real.path))
        #expect(!MCPAuthToken.isTrustedDirectory(link.path))
        #expect(throws: MCPAuthError.self) { try MCPAuthToken(directory: link).current() }
    }

    @Test func tokenFileReadableByOthersIsReplaced() throws {
        let dir = makeTempDirectory()
        let old = try MCPAuthToken(directory: dir).current()
        let path = dir.appendingPathComponent("mcp-token").path
        chmod(path, 0o644)
        let replaced = try MCPAuthToken(directory: dir).current()
        #expect(replaced != old)
        #expect(mode(of: path) == 0o600)
    }
}

// MARK: - Header check, loopback check, redaction, opt-in

@Suite struct MCPAuthCheckTests {
    let token = "abcDEF123-_xyz"

    @Test func acceptsMatchingBearerToken() {
        #expect(MCPAuthToken.isAuthorized(authorizationHeader: "Bearer \(token)", expected: token))
        #expect(MCPAuthToken.isAuthorized(authorizationHeader: "bearer \(token)", expected: token))
    }

    @Test func rejectsMissingWrongOrMalformedHeaders() {
        #expect(!MCPAuthToken.isAuthorized(authorizationHeader: nil, expected: token))
        #expect(!MCPAuthToken.isAuthorized(authorizationHeader: "", expected: token))
        #expect(!MCPAuthToken.isAuthorized(authorizationHeader: "Bearer ", expected: token))
        #expect(!MCPAuthToken.isAuthorized(authorizationHeader: "Bearer wrong", expected: token))
        #expect(!MCPAuthToken.isAuthorized(authorizationHeader: "Bearer \(token)x", expected: token))
        #expect(!MCPAuthToken.isAuthorized(authorizationHeader: "Basic \(token)", expected: token))
        #expect(!MCPAuthToken.isAuthorized(authorizationHeader: token, expected: token))
        #expect(!MCPAuthToken.isAuthorized(authorizationHeader: "Bearer ", expected: ""))
    }

    @Test func loopbackEndpointsAreAccepted() {
        let port = NWEndpoint.Port(rawValue: 1234)!
        #expect(MCPLoopback.isLoopback(.hostPort(host: .ipv4(.loopback), port: port)))
        #expect(MCPLoopback.isLoopback(.hostPort(host: "127.0.0.2", port: port)))
        #expect(MCPLoopback.isLoopback(.hostPort(host: .ipv6(.loopback), port: port)))
        #expect(MCPLoopback.isLoopback(.hostPort(host: "::ffff:127.0.0.1", port: port)))
    }

    @Test func nonLoopbackEndpointsAreRejected() {
        let port = NWEndpoint.Port(rawValue: 1234)!
        #expect(!MCPLoopback.isLoopback(.hostPort(host: "192.168.1.10", port: port)))
        #expect(!MCPLoopback.isLoopback(.hostPort(host: "10.0.0.1", port: port)))
        #expect(!MCPLoopback.isLoopback(.hostPort(host: "fe80::1", port: port)))
        #expect(!MCPLoopback.isLoopback(.hostPort(host: "::ffff:192.168.1.10", port: port)))
        #expect(!MCPLoopback.isLoopback(.hostPort(host: .name("localhost", nil), port: port)))
        #expect(!MCPLoopback.isLoopback(.unix(path: "/tmp/x.sock")))
    }

    @Test func credentialHeadersAreRedactedForLogging() {
        #expect(MCPHTTPServer.redactedHeaderValue(key: "Authorization", value: "Bearer secret") == "<redacted>")
        #expect(MCPHTTPServer.redactedHeaderValue(key: "authorization", value: "Bearer secret") == "<redacted>")
        #expect(MCPHTTPServer.redactedHeaderValue(key: "Content-Type", value: "application/json") == "application/json")
    }

    @Test func statusLinesCoverReaderRejections() {
        #expect(MCPHTTPServer.statusLine(for: 408) == "HTTP/1.1 408 Request Timeout")
        #expect(MCPHTTPServer.statusLine(for: 413) == "HTTP/1.1 413 Payload Too Large")
        #expect(MCPHTTPServer.statusLine(for: 431) == "HTTP/1.1 431 Request Header Fields Too Large")
    }

    @Test func restartBudgetIsTrackedPerHost() {
        let v4 = NWEndpoint.Host.ipv4(.loopback)
        let v6 = NWEndpoint.Host.ipv6(.loopback)
        var budget = MCPListenerRestartBudget(maxAttempts: 3)

        // IPv6 keeps failing while IPv4 keeps becoming ready.
        for _ in 0..<3 {
            let allowed = budget.consumeRestart(for: v6)
            #expect(allowed)
            budget.markReady(v4)
        }
        let v6Exhausted = !budget.consumeRestart(for: v6) // gives up on IPv6 only
        #expect(v6Exhausted)
        #expect(budget.attempts(for: v6) == 3)
        #expect(budget.attempts(for: v4) == 0)
        let v4Allowed = budget.consumeRestart(for: v4) // IPv4 still has its own budget
        #expect(v4Allowed)

        budget.markReady(v6)
        let v6Refilled = budget.consumeRestart(for: v6)
        #expect(v6Refilled)
        budget.resetAll()
        #expect(budget.attempts(for: v6) == 0 && budget.attempts(for: v4) == 0)
    }

    @Test func mcpIsDisabledByDefaultAndForLegacyAsk() {
        let suite = "macuake-mcp-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(!MCPAccess.isEnabled(defaults))
        defaults.set("ask", forKey: MCPAccess.defaultsKey)
        #expect(!MCPAccess.isEnabled(defaults))
        defaults.set("disabled", forKey: MCPAccess.defaultsKey)
        #expect(!MCPAccess.isEnabled(defaults))
        defaults.set("enabled", forKey: MCPAccess.defaultsKey)
        #expect(MCPAccess.isEnabled(defaults))
    }
}

// MARK: - Live listener

/// Sends a raw HTTP request (so Host and other headers can be spoofed) and returns the
/// status code, or nil when the connection fails or is closed without a response.
private func rawHTTPStatus(host: NWEndpoint.Host, port: UInt16, request: String) async -> Int? {
    await rawHTTPStatus(host: host, port: port, chunks: [Data(request.utf8)])
}

/// Sends `chunks` as separate writes, `gap` apart, while already reading the response,
/// so a server that answers before the whole request is sent is observed.
private func rawHTTPStatus(host: NWEndpoint.Host, port: UInt16, chunks: [Data], gap: TimeInterval = 0.1) async -> Int? {
    let connection = NWConnection(host: host, port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
    let queue = DispatchQueue(label: "mcp-test-client")
    let response: Data? = await withCheckedContinuation { continuation in
        var finished = false
        func finish(_ data: Data?) {
            guard !finished else { return }
            finished = true
            connection.cancel()
            continuation.resume(returning: data)
        }
        var buffer = Data()
        func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                if let data { buffer.append(data) }
                if isComplete || error != nil { finish(buffer.isEmpty ? nil : buffer) } else { receive() }
            }
        }
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                receive()
                for (i, chunk) in chunks.enumerated() {
                    queue.asyncAfter(deadline: .now() + gap * Double(i)) {
                        connection.send(content: chunk, completion: .contentProcessed { _ in })
                    }
                }
            case .failed, .cancelled:
                finish(buffer.isEmpty ? nil : buffer)
            case .waiting:
                finish(nil) // e.g. connection refused
            default:
                break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 5) { finish(buffer.isEmpty ? nil : buffer) }
    }
    guard let response, let text = String(data: response, encoding: .utf8),
          let statusLine = text.components(separatedBy: "\r\n").first else { return nil }
    let parts = statusLine.split(separator: " ")
    return parts.count >= 2 ? Int(parts[1]) : nil
}

private func initializeRequest(port: UInt16, hostHeader: String? = nil, authorization: String?) -> String {
    let body = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}"#
    var lines = [
        "POST /mcp HTTP/1.1",
        "Host: \(hostHeader ?? "127.0.0.1:\(port)")",
        "Content-Type: application/json",
        "Accept: application/json, text/event-stream",
        "Content-Length: \(body.utf8.count)",
    ]
    if let authorization { lines.append("Authorization: \(authorization)") }
    return lines.joined(separator: "\r\n") + "\r\n\r\n" + body
}

/// First non-loopback IPv4 address of this Mac, if any.
private func lanIPv4Address() -> String? {
    var ifaddr: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
    defer { freeifaddrs(ifaddr) }
    for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
        guard let addr = ptr.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count),
                          nil, 0, NI_NUMERICHOST) == 0 else { continue }
        let ip = String(cString: host)
        if !ip.hasPrefix("127.") { return ip }
    }
    return nil
}

@MainActor
@Suite(.serialized)
struct MCPHTTPServerAuthTests {

    private func withServer(readTimeout: TimeInterval = MCPHTTPServer.defaultReadTimeout,
                            _ body: (MCPHTTPServer, MCPAuthToken, UInt16) async throws -> Void) async throws {
        let previous = UserDefaults.standard.string(forKey: MCPAccess.defaultsKey)
        UserDefaults.standard.set(MCPAccess.enabledValue, forKey: MCPAccess.defaultsKey)
        defer { UserDefaults.standard.set(previous, forKey: MCPAccess.defaultsKey) }

        let port = UInt16.random(in: 20000...29999)
        let store = MCPAuthToken(directory: makeTempDirectory())
        let control = ControlServer(windowController: WindowController(), socketPath: "/dev/null", startImmediately: false)
        let board = ServerStatusBoard()
        let server = MCPHTTPServer(controlServer: control, port: port, tokenStore: store, readTimeout: readTimeout,
                                   statusBoard: board)
        try server.start()
        defer { server.stop() }
        try await Task.sleep(for: .milliseconds(300)) // let the listeners become ready
        #expect(server.status == .listening("127.0.0.1 and ::1 port \(port)"))
        #expect(board.mcp == server.status)
        try await body(server, store, port)
    }

    @Test func failingTokenStoreReportsFailureAndOpensNoListener() async throws {
        // The token directory's parent is a regular file, so the directory cannot be created.
        let dir = makeTempDirectory()
        let blocker = dir.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: blocker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: blocker)
        defer { try? FileManager.default.removeItem(at: blocker) }

        let board = ServerStatusBoard()
        let control = ControlServer(windowController: WindowController(), socketPath: "/dev/null", startImmediately: false)
        let server = MCPHTTPServer(controlServer: control, port: UInt16.random(in: 20000...29999),
                                   tokenStore: MCPAuthToken(directory: dir), statusBoard: board)
        #expect(throws: (any Error).self) { try server.start() }
        guard case .failed(let reason) = server.status else {
            Issue.record("expected a failed status, got \(server.status)")
            return
        }
        #expect(reason.contains("MCP token"))
        #expect(board.mcp == server.status)
        #expect(!server.hasListeners)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!server.hasListeners)
    }

    @Test func stopReportsStopped() async throws {
        try await withServer { server, _, _ in
            server.stop()
            #expect(server.status == .stopped)
            #expect(!server.hasListeners)
        }
    }

    @Test func requestsWithoutValidTokenAreRejected() async throws {
        try await withServer { _, _, port in
            #expect(await rawHTTPStatus(host: "127.0.0.1", port: port, request: initializeRequest(port: port, authorization: nil)) == 401)
            #expect(await rawHTTPStatus(host: "127.0.0.1", port: port, request: initializeRequest(port: port, authorization: "Bearer nope")) == 401)
        }
    }

    @Test func authorizedClientWorksOverIPv4AndIPv6() async throws {
        try await withServer { _, store, port in
            let auth = "Bearer \(try store.current())"
            #expect(await rawHTTPStatus(host: "127.0.0.1", port: port, request: initializeRequest(port: port, authorization: auth)) == 200)
            #expect(await rawHTTPStatus(host: "::1", port: port, request: initializeRequest(port: port, hostHeader: "[::1]:\(port)", authorization: auth)) == 200)
        }
    }

    @Test func rotationInvalidatesOldToken() async throws {
        try await withServer { _, store, port in
            let old = try store.current()
            let new = try store.rotate()
            #expect(await rawHTTPStatus(host: "127.0.0.1", port: port, request: initializeRequest(port: port, authorization: "Bearer \(old)")) == 401)
            #expect(await rawHTTPStatus(host: "127.0.0.1", port: port, request: initializeRequest(port: port, authorization: "Bearer \(new)")) == 200)
        }
    }

    @Test func disablingRefusesRequestsImmediately() async throws {
        try await withServer { _, store, port in
            let auth = "Bearer \(try store.current())"
            UserDefaults.standard.set(MCPAccess.disabledValue, forKey: MCPAccess.defaultsKey)
            #expect(await rawHTTPStatus(host: "127.0.0.1", port: port, request: initializeRequest(port: port, authorization: auth)) == 403)
        }
    }

    @Test func stoppedServerAcceptsNoConnections() async throws {
        try await withServer { server, store, port in
            let auth = "Bearer \(try store.current())"
            server.stop()
            try await Task.sleep(for: .milliseconds(200))
            #expect(await rawHTTPStatus(host: "127.0.0.1", port: port, request: initializeRequest(port: port, authorization: auth)) == nil)
        }
    }

    @Test func spoofedHostHeaderIsRejectedEvenWithToken() async throws {
        try await withServer { _, store, port in
            let auth = "Bearer \(try store.current())"
            let status = await rawHTTPStatus(host: "127.0.0.1", port: port,
                                             request: initializeRequest(port: port, hostHeader: "evil.example:\(port)", authorization: auth))
            #expect(status != nil && status != 200)
        }
    }

    @Test func lanAddressIsNotReachable() async throws {
        guard let lan = lanIPv4Address() else { return } // no network interface on this machine
        try await withServer { _, store, port in
            let auth = "Bearer \(try store.current())"
            let status = await rawHTTPStatus(host: NWEndpoint.Host(lan), port: port,
                                             request: initializeRequest(port: port, hostHeader: "127.0.0.1:\(port)", authorization: auth))
            #expect(status == nil)
        }
    }

    // MARK: Request buffering

    /// Splits a request string into its header section and body.
    private func headerAndBody(_ request: String) -> (Data, Data) {
        let data = Data(request.utf8)
        let end = data.range(of: Data("\r\n\r\n".utf8))!.upperBound
        return (Data(data.prefix(end)), Data(data.suffix(from: end))) // rebased to index 0
    }

    @Test func headersAndBodySentSeparatelyAreHandled() async throws {
        try await withServer { _, store, port in
            let (head, body) = headerAndBody(initializeRequest(port: port, authorization: "Bearer \(try store.current())"))
            let split = body.count / 2
            let status = await rawHTTPStatus(host: "127.0.0.1", port: port,
                                             chunks: [head, body.prefix(split), body.suffix(from: split)])
            #expect(status == 200)
        }
    }

    @Test func unauthorizedRequestIsRefusedBeforeItsBodyIsSent() async throws {
        try await withServer { _, _, port in
            let (head, _) = headerAndBody(initializeRequest(port: port, authorization: "Bearer nope"))
            // The body never arrives; only an auth decision made on the headers can answer.
            #expect(await rawHTTPStatus(host: "127.0.0.1", port: port, chunks: [head]) == 401)
        }
    }

    @Test func tokenRotatedDuringUploadIsRejected() async throws {
        try await withServer { _, store, port in
            let (head, body) = headerAndBody(initializeRequest(port: port, authorization: "Bearer \(try store.current())"))
            // Headers pass the early check; the token rotates before the body is sent.
            async let status = rawHTTPStatus(host: "127.0.0.1", port: port, chunks: [head, body], gap: 0.6)
            try await Task.sleep(for: .milliseconds(300))
            _ = try store.rotate()
            #expect(await status == 401)
        }
    }

    @Test func chunkedRequestIsRejected() async throws {
        try await withServer { _, store, port in
            let request = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer \(try store.current())\r\n"
                + "Transfer-Encoding: chunked\r\n\r\n2\r\n{}\r\n0\r\n\r\n"
            #expect(await rawHTTPStatus(host: "127.0.0.1", port: port, request: request) == 400)
        }
    }

    @Test func oversizedContentLengthIsRejected() async throws {
        try await withServer { _, store, port in
            let request = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer \(try store.current())\r\n"
                + "Content-Length: \(MCPHTTPRequestReader.defaultMaxRequestBytes)\r\n\r\n"
            #expect(await rawHTTPStatus(host: "127.0.0.1", port: port, request: request) == 413)
        }
    }

    @Test func incompleteRequestTimesOut() async throws {
        try await withServer(readTimeout: 0.3) { _, store, port in
            let (head, body) = headerAndBody(initializeRequest(port: port, authorization: "Bearer \(try store.current())"))
            let started = Date()
            // Authorized headers and half the body, then silence.
            let status = await rawHTTPStatus(host: "127.0.0.1", port: port, chunks: [head + body.prefix(body.count / 2)])
            #expect(status == 408)
            #expect(Date().timeIntervalSince(started) < 3)
        }
    }
}
