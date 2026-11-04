import Foundation

/// What one of the app's local servers is doing right now, so Settings can say when an
/// enabled server is not actually reachable.
enum ServerStatus: Equatable {
    case stopped
    case starting
    /// Accepting connections; the associated text says where (addresses, port or path).
    case listening(String)
    /// Not accepting connections; the associated text says why.
    case failed(String)
}

/// Live status of the socket API and the MCP server, published for the Settings tab.
@MainActor
final class ServerStatusBoard: ObservableObject {
    static let shared = ServerStatusBoard()

    @Published var mcp: ServerStatus = .stopped
    @Published var controlSocket: ServerStatus = .stopped
}

/// The status line Settings shows under a server's Enabled/Disabled picker.
enum ServerStatusText {
    /// nil when there is nothing to add to the picker (the server is off).
    static func line(enabled: Bool, status: ServerStatus) -> String? {
        guard enabled else { return nil }
        switch status {
        case .stopped, .starting: return "Starting…"
        case .listening(let place): return "Listening on \(place)."
        case .failed(let reason): return "Enabled but not listening: \(reason)"
        }
    }

    static func isFailure(_ status: ServerStatus) -> Bool {
        if case .failed = status { return true }
        return false
    }
}
