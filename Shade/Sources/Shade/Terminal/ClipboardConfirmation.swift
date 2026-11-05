import Foundation

/// A clipboard operation Ghostty wants the user to approve.
enum ClipboardRequestKind: Equatable {
    /// A paste that `clipboard-paste-protection` flagged as unsafe.
    case paste
    /// A program asked to read the clipboard (OSC 52) with `clipboard-read = ask`.
    case osc52Read
    /// A program asked to set the clipboard (OSC 52) with `clipboard-write = ask`.
    case osc52Write
}

enum ClipboardDecision: Equatable {
    case approve
    case deny
}

struct ClipboardConfirmationRequest: Equatable {
    let id: UInt64
    let kind: ClipboardRequestKind
    /// The text captured when the request arrived. Approval sends exactly this text,
    /// so a clipboard change while the prompt is open cannot alter what gets sent.
    let contents: String
}

/// Holds the one clipboard request a pane is waiting on and answers it exactly once.
///
/// Main thread only, like the rest of the Ghostty integration.
final class ClipboardConfirmationQueue {
    private(set) var pending: ClipboardConfirmationRequest?
    private var completion: ((ClipboardDecision) -> Void)?
    private var nextID: UInt64 = 1

    /// Opens a request. If one is already open, the new one is denied at once and nil is
    /// returned, which matches Ghostty's own macOS app and stops a program from stacking prompts.
    @discardableResult
    func submit(
        kind: ClipboardRequestKind,
        contents: String,
        completion: @escaping (ClipboardDecision) -> Void
    ) -> ClipboardConfirmationRequest? {
        guard pending == nil else {
            completion(.deny)
            return nil
        }
        let request = ClipboardConfirmationRequest(id: nextID, kind: kind, contents: contents)
        nextID += 1
        pending = request
        self.completion = completion
        return request
    }

    /// Answers the open request if `id` still names it. Returns false for a stale id.
    @discardableResult
    func resolve(id: UInt64, decision: ClipboardDecision) -> Bool {
        guard let pending, pending.id == id else { return false }
        return resolvePending(decision)
    }

    /// Answers whatever request is open. Returns false if none is.
    @discardableResult
    func resolvePending(_ decision: ClipboardDecision) -> Bool {
        guard pending != nil, let completion else { return false }
        // Clear first so a completion that triggers another request sees an empty queue.
        self.pending = nil
        self.completion = nil
        completion(decision)
        return true
    }
}
