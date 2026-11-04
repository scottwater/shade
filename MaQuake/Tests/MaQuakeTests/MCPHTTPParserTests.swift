import Testing
import Foundation
@testable import Macuake

/// What a connection would do with a request delivered in the given fragments: the head
/// seen by the auth gate (if any) and the terminal step.
private struct Outcome: Equatable {
    var head: MCPHTTPRequestHead?
    var final: MCPHTTPRequestReader.Step
}

/// Drives the reader the way `MCPHTTPConnection` does: after `.head` (where auth runs)
/// it re-polls with no new bytes, and `eof` ends the stream after the last fragment.
private func drive(_ fragments: [Data], eof: Bool = false,
                   reader: MCPHTTPRequestReader = MCPHTTPRequestReader()) -> Outcome {
    var reader = reader
    var outcome = Outcome(head: nil, final: .needMoreData)
    func settle(_ step: MCPHTTPRequestReader.Step) -> Bool {
        var step = step
        if case .head(let head) = step {
            outcome.head = head
            step = reader.receive(Data())
        }
        outcome.final = step
        return step != .needMoreData
    }
    for fragment in fragments where settle(reader.receive(fragment)) {
        return outcome
    }
    if eof { _ = settle(reader.receiveEOF()) }
    return outcome
}

private func request(body: String, extraHeaders: [String] = [], contentLength: String? = nil) -> Data {
    let bodyData = Data(body.utf8)
    var lines = [
        "POST /mcp?x=1 HTTP/1.1",
        "Host: 127.0.0.1:19876",
        "Content-Type: application/json",
        "Authorization: Bearer abc",
    ]
    lines.append("Content-Length: \(contentLength ?? String(bodyData.count))")
    lines += extraHeaders
    return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8) + bodyData
}

private func rejection(_ outcome: Outcome) -> MCPHTTPRejection? {
    if case .reject(let r) = outcome.final { return r }
    return nil
}

@Suite struct MCPHTTPRequestReaderTests {
    // Contains multi-byte UTF-8 so some split points fall inside a character.
    let body = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"paste","arguments":{"text":"héllo → 🦆"}}}"#

    @Test func singleWriteYieldsHeadAndBody() throws {
        let outcome = drive([request(body: body)])
        let head = try #require(outcome.head)
        #expect(head.method == "POST")
        #expect(head.target == "/mcp?x=1")
        #expect(head.path == "/mcp")
        #expect(head.headers["Authorization"] == "Bearer abc")
        #expect(head.contentLength == Data(body.utf8).count)
        #expect(outcome.final == .message(head, body: Data(body.utf8)))
    }

    @Test func everyTwoWaySplitMatchesSingleWrite() {
        let raw = request(body: body)
        let expected = drive([raw])
        for split in 0...raw.count {
            let outcome = drive([raw.prefix(split), raw.suffix(from: split)])
            #expect(outcome == expected, "split at byte \(split)")
        }
    }

    @Test func byteAtATimeMatchesSingleWrite() {
        let raw = request(body: body)
        let fragments = raw.map { Data([$0]) }
        #expect(drive(fragments) == drive([raw]))
    }

    @Test func headerOnlyFirstPacketWaitsForBody() throws {
        let raw = request(body: body)
        let headerEnd = try #require(raw.range(of: Data("\r\n\r\n".utf8))).upperBound
        var reader = MCPHTTPRequestReader()
        guard case .head(let head) = reader.receive(raw.prefix(headerEnd)) else {
            Issue.record("expected .head")
            return
        }
        #expect(reader.receive(Data()) == .needMoreData)
        #expect(reader.receive(raw.suffix(from: headerEnd)) == .message(head, body: Data(body.utf8)))
    }

    @Test func requestLineFragmentIsNotParsedEarly() {
        var reader = MCPHTTPRequestReader()
        #expect(reader.receive(Data("POST /mcp HTTP/1.1\r\nHost: x\r\n".utf8)) == .needMoreData)
    }

    @Test func fragmentedUTF8BodyIsKeptAsRawBytes() {
        let duck = Array("🦆".utf8) // 4 bytes
        var reader = MCPHTTPRequestReader()
        let headBytes = Data("POST /mcp HTTP/1.1\r\nContent-Length: 4\r\n\r\n".utf8)
        guard case .head(let head) = reader.receive(headBytes + Data(duck[0..<1])) else {
            Issue.record("expected .head")
            return
        }
        #expect(reader.receive(Data()) == .needMoreData)
        #expect(reader.receive(Data(duck[1..<3])) == .needMoreData)
        #expect(reader.receive(Data(duck[3...])) == .message(head, body: Data(duck)))
    }

    @Test func missingContentLengthMeansEmptyBody() throws {
        let outcome = drive([Data("GET /mcp HTTP/1.1\r\nHost: x\r\n\r\n".utf8)])
        let head = try #require(outcome.head)
        #expect(head.contentLength == 0)
        #expect(outcome.final == .message(head, body: Data()))
    }

    @Test func bytesPastContentLengthAreIgnored() throws {
        let outcome = drive([request(body: "{}") + Data("GET / HTTP/1.1\r\n\r\n".utf8)])
        let head = try #require(outcome.head)
        #expect(outcome.final == .message(head, body: Data("{}".utf8)))
    }

    @Test func repeatedHeadersAreCombined() throws {
        let outcome = drive([request(body: "{}", extraHeaders: ["authorization: Bearer other"])])
        let head = try #require(outcome.head)
        #expect(head.headers["Authorization"] == "Bearer abc, Bearer other")
        #expect(head.headers["authorization"] == nil)
    }

    // MARK: Content-Length validation

    @Test(arguments: ["-1", "abc", "1.5", "+5", "0x10", "", "5, 5", " "])
    func invalidContentLengthIsRejected(_ value: String) {
        let r = rejection(drive([request(body: "", contentLength: value)]))
        #expect(r?.statusCode == 400)
    }

    @Test func conflictingContentLengthsAreRejected() {
        let r = rejection(drive([request(body: "{}", extraHeaders: ["Content-Length: 3"])]))
        #expect(r == MCPHTTPRejection(statusCode: 400, message: "Conflicting Content-Length headers"))
    }

    @Test func identicalDuplicateContentLengthsAreAccepted() throws {
        let outcome = drive([request(body: "{}", extraHeaders: ["content-length: 2"])])
        let head = try #require(outcome.head)
        #expect(outcome.final == .message(head, body: Data("{}".utf8)))
    }

    @Test func oversizedContentLengthIsRejectedBeforeTheBody() {
        let limit = MCPHTTPRequestReader.defaultMaxRequestBytes
        // Head size (with CRLFCRLF) for a 7-digit Content-Length; both values below are 7 digits.
        let headSize = request(body: "", contentLength: "1000000").count
        let largestBody = limit - headSize
        #expect(rejection(drive([request(body: "", contentLength: String(largestBody + 1))]))?.statusCode == 413)
        #expect(rejection(drive([request(body: "", contentLength: "99999999999999999999999")]))?.statusCode == 413)
        // When head + body is exactly the limit, the reader waits for the body rather than rejecting.
        #expect(drive([request(body: "", contentLength: String(largestBody))]).final == .needMoreData)
    }

    @Test func requestCapCoversHeadersAndBodyTogether() {
        let limit = MCPHTTPRequestReader.defaultMaxRequestBytes
        // Each part is within its own bound (headers < 64 KB, body < 1 MB), but the sum is not.
        let raw = request(body: "", extraHeaders: ["X-Pad: " + String(repeating: "a", count: 2_000)],
                          contentLength: String(limit - 1_000))
        let outcome = drive([raw])
        #expect(outcome.head == nil)
        #expect(rejection(outcome) == MCPHTTPRejection(statusCode: 413, message: "Request exceeds the \(limit)-byte limit"))
    }

    @Test func oversizedHeaderSectionIsRejected() {
        var reader = MCPHTTPRequestReader(maxHeaderBytes: 64)
        let step = reader.receive(Data(("POST /mcp HTTP/1.1\r\nX-Pad: " + String(repeating: "a", count: 100)).utf8))
        #expect(step == .reject(.init(statusCode: 431, message: "Request headers are too large")))
    }

    /// A GET whose header section (excluding CRLFCRLF) is exactly `size` bytes.
    private func head(ofSize size: Int) -> Data {
        let prefix = "GET /mcp HTTP/1.1\r\nX-Pad: "
        return Data((prefix + String(repeating: "a", count: size - prefix.utf8.count) + "\r\n\r\n").utf8)
    }

    @Test func headerSectionAtLimitPassesAtEverySplitPoint() {
        let limit = 64
        let raw = head(ofSize: limit)
        for split in 0...raw.count {
            let outcome = drive([raw.prefix(split), raw.suffix(from: split)],
                                reader: MCPHTTPRequestReader(maxHeaderBytes: limit))
            #expect(outcome.head != nil && rejection(outcome) == nil, "split at byte \(split)")
        }
    }

    @Test func headerSectionOverLimitFailsAtEverySplitPoint() {
        let limit = 64
        let raw = head(ofSize: limit + 1)
        for split in 0...raw.count {
            let outcome = drive([raw.prefix(split), raw.suffix(from: split)],
                                reader: MCPHTTPRequestReader(maxHeaderBytes: limit))
            #expect(rejection(outcome)?.statusCode == 431, "split at byte \(split)")
        }
    }

    @Test func defaultHeaderLimitWaitsForADelimiterSplitAcrossReads() {
        // The case from review: 65,536 header bytes plus the first CR of the delimiter.
        let raw = head(ofSize: MCPHTTPRequestReader.defaultMaxHeaderBytes)
        var reader = MCPHTTPRequestReader()
        #expect(reader.receive(raw.prefix(raw.count - 3)) == .needMoreData)
        guard case .head = reader.receive(raw.suffix(from: raw.count - 3)) else {
            Issue.record("expected .head")
            return
        }
    }

    // MARK: Framing and malformed input

    @Test(arguments: ["chunked", "gzip, chunked", "identity"])
    func transferEncodingIsRejected(_ value: String) {
        let raw = Data("POST /mcp HTTP/1.1\r\nTransfer-Encoding: \(value)\r\n\r\n2\r\n{}\r\n0\r\n\r\n".utf8)
        let outcome = drive([raw])
        #expect(outcome.head == nil)
        #expect(rejection(outcome)?.statusCode == 400)
    }

    @Test(arguments: [
        "GARBAGE\r\n\r\n",
        "POST /mcp\r\n\r\n",
        "POST  /mcp HTTP/1.1\r\n\r\n",
        "POST /mcp HTTP/2\r\n\r\n",
        "POST /mcp HTTP/1.1\r\nNoColon\r\n\r\n",
        "POST /mcp HTTP/1.1\r\n: empty-name\r\n\r\n",
        "POST /mcp HTTP/1.1\r\nBad Name: x\r\n\r\n",
        "POST /mcp HTTP/1.1\r\nHost: x\r\n folded\r\n\r\n",
        "POST /mcp HTTP/1.1\r\nHost: x\nInjected: y\r\n\r\n",
    ])
    func malformedHeadIsRejected(_ raw: String) {
        let outcome = drive([Data(raw.utf8)])
        #expect(outcome.head == nil)
        #expect(rejection(outcome)?.statusCode == 400)
    }

    @Test func invalidUTF8InHeadersIsRejected() {
        let raw = Data("POST /mcp HTTP/1.1\r\nX: ".utf8) + Data([0xFF, 0xFE]) + Data("\r\n\r\n".utf8)
        #expect(rejection(drive([raw]))?.statusCode == 400)
    }

    // MARK: Early EOF

    @Test func eofBeforeAnyByteJustCloses() {
        #expect(drive([], eof: true).final == .closed)
    }

    @Test func eofDuringHeadersIsRejected() {
        let r = rejection(drive([Data("POST /mcp HTTP/1.1\r\nHost:".utf8)], eof: true))
        #expect(r?.statusCode == 400)
    }

    @Test func eofDuringBodyIsRejected() {
        let raw = request(body: body)
        let outcome = drive([raw.prefix(raw.count - 1)], eof: true)
        #expect(outcome.head != nil)
        #expect(rejection(outcome) == MCPHTTPRejection(statusCode: 400, message: "Connection closed before the request body was complete"))
    }

    @Test func eofAfterCompleteBodyStillDelivers() throws {
        var reader = MCPHTTPRequestReader()
        guard case .head(let head) = reader.receive(request(body: "{}")) else {
            Issue.record("expected .head")
            return
        }
        // The stream ended before the caller polled for the body.
        #expect(reader.receiveEOF() == .message(head, body: Data("{}".utf8)))
    }

    @Test func terminalStepIsSticky() {
        var reader = MCPHTTPRequestReader()
        let rejected = reader.receive(Data("BAD\r\n\r\n".utf8))
        #expect(reader.receive(Data("more".utf8)) == rejected)
        #expect(reader.receiveEOF() == rejected)
    }
}
