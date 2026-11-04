import Foundation

/// Why a request was refused before it reached authentication or the MCP transport.
struct MCPHTTPRejection: Error, Equatable, Sendable {
    let statusCode: Int
    let message: String
}

/// The request line and headers of a request whose header section is complete.
struct MCPHTTPRequestHead: Equatable, Sendable {
    let method: String
    /// Request target as sent, including any query string.
    let target: String
    /// Header fields keyed by the first spelling seen. Repeated fields are combined
    /// with ", " (RFC 9110 §5.3), so a doubled Authorization header never authorizes.
    let headers: [String: String]
    /// Declared body length; 0 when no Content-Length was sent.
    let contentLength: Int

    var path: String {
        target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
            .first.map(String.init) ?? target
    }
}

/// Buffers one HTTP/1.1 request from arbitrary byte fragments, independent of any socket.
///
/// Feed bytes with `receive(_:)` and end of stream with `receiveEOF()`. Nothing is parsed
/// until the CRLFCRLF header delimiter has arrived, and the body is delivered only once all
/// Content-Length bytes are present, as raw bytes (so multi-byte UTF-8 split across reads
/// is never decoded early). After `.head` the caller may authenticate, then calls
/// `receive(Data())` to collect body bytes that arrived with the headers.
///
/// Only Content-Length framing is supported: any Transfer-Encoding is refused.
struct MCPHTTPRequestReader {
    enum Step: Equatable, Sendable {
        /// Waiting for more bytes.
        case needMoreData
        /// The header section is complete and valid; the body has not been read yet.
        case head(MCPHTTPRequestHead)
        /// The whole request has arrived. Terminal.
        case message(MCPHTTPRequestHead, body: Data)
        /// The request is malformed, too large, or ended early. Terminal.
        case reject(MCPHTTPRejection)
        /// The peer closed the connection before sending any byte. Terminal.
        case closed
    }

    /// Cap on the header section alone (excluding CRLFCRLF).
    static let defaultMaxHeaderBytes = 65_536
    /// Cap on the whole request: header section, delimiter and body.
    static let defaultMaxRequestBytes = 1_048_576

    let maxHeaderBytes: Int
    let maxRequestBytes: Int

    private enum Phase {
        case head
        case body(MCPHTTPRequestHead)
        case finished(Step)
    }

    private var phase: Phase = .head
    private var buffer: [UInt8] = []
    /// How far `buffer` has been searched for the header delimiter.
    private var scanned = 0

    init(maxHeaderBytes: Int = MCPHTTPRequestReader.defaultMaxHeaderBytes,
         maxRequestBytes: Int = MCPHTTPRequestReader.defaultMaxRequestBytes) {
        self.maxHeaderBytes = maxHeaderBytes
        self.maxRequestBytes = maxRequestBytes
    }

    mutating func receive(_ data: Data) -> Step {
        switch phase {
        case .finished(let step):
            return step
        case .head:
            buffer.append(contentsOf: data)
            guard let end = headerDelimiterIndex() else {
                // Leave room for a delimiter still in flight, so the verdict on a header
                // section of exactly maxHeaderBytes does not depend on where reads split.
                return buffer.count > maxHeaderBytes + 4 ? finish(.reject(Self.headersTooLarge)) : .needMoreData
            }
            guard end <= maxHeaderBytes else { return finish(.reject(Self.headersTooLarge)) }
            let headBytes = Array(buffer[..<end])
            buffer.removeFirst(end + 4)
            switch Self.parseHead(headBytes, maxRequestBytes: maxRequestBytes) {
            case .failure(let rejection):
                return finish(.reject(rejection))
            case .success(let head):
                phase = .body(head)
                return .head(head)
            }
        case .body(let head):
            buffer.append(contentsOf: data)
            return completeBody(head) ?? .needMoreData
        }
    }

    /// The peer finished sending. A request that is still incomplete is rejected.
    mutating func receiveEOF() -> Step {
        switch phase {
        case .finished(let step):
            return step
        case .head:
            if buffer.isEmpty { return finish(.closed) }
            return finish(.reject(.init(statusCode: 400, message: "Connection closed before the request headers were complete")))
        case .body(let head):
            return completeBody(head)
                ?? finish(.reject(.init(statusCode: 400, message: "Connection closed before the request body was complete")))
        }
    }

    // MARK: - Internals

    private static let headersTooLarge = MCPHTTPRejection(statusCode: 431, message: "Request headers are too large")

    private mutating func finish(_ step: Step) -> Step {
        phase = .finished(step)
        buffer = []
        return step
    }

    private mutating func completeBody(_ head: MCPHTTPRequestHead) -> Step? {
        guard buffer.count >= head.contentLength else { return nil }
        // Bytes past Content-Length are ignored: every response closes the connection.
        return finish(.message(head, body: Data(buffer[..<head.contentLength])))
    }

    /// Index of the first CR of CRLFCRLF, searching only bytes not already scanned.
    private mutating func headerDelimiterIndex() -> Int? {
        let delimiter: [UInt8] = [13, 10, 13, 10]
        guard buffer.count >= delimiter.count else { return nil }
        var i = max(0, scanned - (delimiter.count - 1))
        while i + delimiter.count <= buffer.count {
            if buffer[i] == 13, buffer[i + 1] == 10, buffer[i + 2] == 13, buffer[i + 3] == 10 {
                return i
            }
            i += 1
        }
        scanned = buffer.count
        return nil
    }

    private static func badRequest(_ message: String) -> MCPHTTPRejection {
        .init(statusCode: 400, message: message)
    }

    private static func parseHead(_ bytes: [UInt8], maxRequestBytes: Int) -> Result<MCPHTTPRequestHead, MCPHTTPRejection> {
        guard let text = String(bytes: bytes, encoding: .utf8) else {
            return .failure(badRequest("Request headers are not valid UTF-8"))
        }
        let lines = text.components(separatedBy: "\r\n")
        // Bare CR or LF inside a line would let header boundaries be read two ways.
        guard !lines.contains(where: { $0.contains("\r") || $0.contains("\n") }) else {
            return .failure(badRequest("Malformed line break in request headers"))
        }

        let requestLine = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard requestLine.count == 3, !requestLine[0].isEmpty, !requestLine[1].isEmpty,
              requestLine[2].hasPrefix("HTTP/1.") else {
            return .failure(badRequest("Malformed request line"))
        }

        var headers: [String: String] = [:]
        var spellings: [String: String] = [:] // lowercased name → first spelling
        var contentLengths: [String] = []
        var hasTransferEncoding = false

        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex,
                  !line[..<colon].contains(where: { $0.isWhitespace }) else {
                return .failure(badRequest("Malformed header line"))
            }
            let name = String(line[..<colon])
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            let lower = name.lowercased()
            if lower == "content-length" { contentLengths.append(value) }
            if lower == "transfer-encoding" { hasTransferEncoding = true }
            if let existing = spellings[lower] {
                headers[existing] = headers[existing, default: ""] + ", " + value
            } else {
                spellings[lower] = name
                headers[name] = value
            }
        }

        if hasTransferEncoding {
            return .failure(badRequest("Transfer-Encoding is not supported; send the body with Content-Length"))
        }

        var contentLength = 0
        if !contentLengths.isEmpty {
            var values = Set<Int>()
            for raw in contentLengths {
                guard !raw.isEmpty, raw.utf8.allSatisfy({ (0x30...0x39).contains($0) }) else {
                    return .failure(badRequest("Invalid Content-Length"))
                }
                // All digits but not an Int: far beyond any limit.
                // The whole request (head, CRLFCRLF, body) must fit in maxRequestBytes.
                guard let value = Int(raw), value <= maxRequestBytes - bytes.count - 4 else {
                    return .failure(.init(statusCode: 413, message: "Request exceeds the \(maxRequestBytes)-byte limit"))
                }
                values.insert(value)
            }
            guard values.count == 1, let value = values.first else {
                return .failure(badRequest("Conflicting Content-Length headers"))
            }
            contentLength = value
        }

        return .success(MCPHTTPRequestHead(
            method: String(requestLine[0]),
            target: String(requestLine[1]),
            headers: headers,
            contentLength: contentLength
        ))
    }
}
