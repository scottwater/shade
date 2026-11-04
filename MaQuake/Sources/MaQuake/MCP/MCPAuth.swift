import Foundation
import Network
import Security

/// The user's MCP opt-in. MCP is off unless the user explicitly enabled it.
/// Older builds stored "ask"; that value (and anything unknown) now means off.
enum MCPAccess {
    static let defaultsKey = "mcpAccess"
    static let enabledValue = "enabled"
    static let disabledValue = "disabled"

    static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.string(forKey: defaultsKey) == enabledValue
    }
}

/// Bearer token that MCP clients must send on every HTTP request.
///
/// The token is 32 bytes from the system CSPRNG, base64url-encoded, and stored in
/// `~/Library/Application Support/macuake/mcp-token` with owner-only (0600)
/// permissions inside an owner-only (0700) directory. Never log `current()`.
@MainActor
final class MCPAuthToken {
    static let shared = MCPAuthToken(directory: MCPAuthToken.defaultDirectory)

    nonisolated static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("macuake", isDirectory: true)
    }

    let directory: URL
    var fileURL: URL { directory.appendingPathComponent("mcp-token") }
    private var cached: String?

    init(directory: URL) {
        self.directory = directory
    }

    /// The current token, loading it from disk or creating it on first use.
    func current() throws -> String {
        if let cached { return cached }
        if let stored = try readStoredToken() {
            cached = stored
            return stored
        }
        return try rotate()
    }

    /// Replace the token. Clients holding the old token are rejected from the next request.
    @discardableResult
    func rotate() throws -> String {
        let token = try Self.generateToken()
        try write(token)
        cached = token
        return token
    }

    // MARK: - Generation and comparison

    nonisolated static func generateToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { throw MCPAuthError.randomGenerationFailed(status) }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// True when `authorizationHeader` is `Bearer <expected>`. Compares in constant time
    /// with respect to the token contents.
    nonisolated static func isAuthorized(authorizationHeader: String?, expected: String) -> Bool {
        guard !expected.isEmpty, let header = authorizationHeader else { return false }
        let trimmed = header.trimmingCharacters(in: .whitespaces)
        let scheme = "bearer "
        guard trimmed.count > scheme.count, trimmed.lowercased().hasPrefix(scheme) else { return false }
        let presented = trimmed.dropFirst(scheme.count).trimmingCharacters(in: .whitespaces)
        return constantTimeEquals(Array(presented.utf8), Array(expected.utf8))
    }

    private nonisolated static func constantTimeEquals(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count { diff |= a[i] ^ b[i] }
        return diff == 0
    }

    // MARK: - Storage

    /// Reads the stored token. Returns nil when the file is missing, empty, not owned by
    /// this user, or readable by others (a token that may have leaked is replaced).
    private func readStoredToken() throws -> String? {
        let path = fileURL.path
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        guard (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == getuid(),
              (info.st_mode & 0o077) == 0 else { return nil }
        let data = try Data(contentsOf: fileURL)
        let token = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }

    private func write(_ token: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        _ = chmod(directory.path, 0o700)

        // Write a fresh 0600 file beside the target, then rename it into place so the
        // token never exists on disk with wider permissions.
        let tmpPath = directory.appendingPathComponent(".mcp-token.\(UUID().uuidString)").path
        let fd = open(tmpPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw MCPAuthError.writeFailed(errno) }
        var ok = fchmod(fd, 0o600) == 0
        let bytes = Array((token + "\n").utf8)
        if ok {
            ok = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) } == bytes.count
        }
        if ok { ok = fsync(fd) == 0 }
        let writeErrno = errno
        close(fd)
        guard ok, rename(tmpPath, fileURL.path) == 0 else {
            let code = ok ? errno : writeErrno
            unlink(tmpPath)
            throw MCPAuthError.writeFailed(code)
        }
    }
}

enum MCPAuthError: Error, CustomStringConvertible {
    case randomGenerationFailed(OSStatus)
    case writeFailed(Int32)

    var description: String {
        switch self {
        case .randomGenerationFailed(let status): return "SecRandomCopyBytes failed (\(status))"
        case .writeFailed(let code): return "writing MCP token failed: \(String(cString: strerror(code)))"
        }
    }
}

/// Peer checks for the MCP TCP listener.
enum MCPLoopback {
    /// True only for a host/port endpoint whose host is a loopback address
    /// (127.0.0.0/8, ::1, or an IPv4-mapped 127.x address). Names and other
    /// endpoint kinds are rejected.
    nonisolated static func isLoopback(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let addr):
            return addr.rawValue.first == 127
        case .ipv6(let addr):
            if addr == .loopback { return true }
            if let mapped = addr.asIPv4 { return mapped.rawValue.first == 127 }
            return false
        default:
            return false
        }
    }
}
