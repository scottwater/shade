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
/// `~/Library/Application Support/<bundle id>/mcp-token` (`com.scottw.macuake` for this
/// fork) with owner-only (0600) permissions inside an owner-only (0700) directory.
/// Never log `current()`.
@MainActor
final class MCPAuthToken {
    static let shared = MCPAuthToken(directory: MCPAuthToken.defaultDirectory)

    /// Named after the bundle identifier rather than "macuake", so upstream's app (and its
    /// Homebrew uninstall, which deletes `Application Support/macuake`) never touches it.
    nonisolated static var defaultDirectory: URL {
        defaultDirectory(bundleIdentifier: Bundle.main.bundleIdentifier ?? MacuakeApp.forkBundleIdentifier)
    }

    nonisolated static func defaultDirectory(bundleIdentifier: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent(bundleIdentifier, isDirectory: true)
    }

    let directory: URL
    var fileURL: URL { directory.appendingPathComponent("mcp-token") }
    /// A stored token file larger than this is treated as invalid.
    nonisolated static let maxTokenFileSize = 4096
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

    /// Reads the stored token. Returns nil (so a new token is generated) when the file is
    /// missing or empty, when it or its directory could have been written by someone
    /// else, or when the file is readable by others (a token that may have leaked).
    /// The checks run on the same descriptor the token is read from, so the file can't
    /// be swapped between the check and the read.
    private func readStoredToken() throws -> String? {
        guard Self.isTrustedDirectory(directory.path) else { return nil }

        // O_NONBLOCK so a FIFO planted at this path can't block open(); fstat below
        // then rejects anything that isn't a regular file.
        let fd = open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var info = stat()
        guard fstat(fd, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == getuid(),
              (info.st_mode & 0o077) == 0 else { return nil }

        // Read at most maxTokenFileSize + 1 bytes; a larger file is rejected, not truncated.
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 256)
        while data.count <= Self.maxTokenFileSize {
            let want = min(chunk.count, Self.maxTokenFileSize + 1 - data.count)
            let n = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, want) }
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { break }
            data.append(contentsOf: chunk[0..<n])
        }
        guard data.count <= Self.maxTokenFileSize else { return nil }
        let token = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }

    /// The support directory must be a real directory owned by this user that nobody
    /// else can write to; otherwise its contents can't be trusted.
    nonisolated static func isTrustedDirectory(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFDIR
            && info.st_uid == getuid()
            && (info.st_mode & 0o022) == 0
    }

    private func write(_ token: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        guard chmod(directory.path, 0o700) == 0 else { throw MCPAuthError.writeFailed(errno) }
        guard Self.isTrustedDirectory(directory.path) else { throw MCPAuthError.untrustedDirectory }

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
    case untrustedDirectory

    var description: String {
        switch self {
        case .untrustedDirectory: return "MCP token directory is not owned by this user or is writable by others"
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
