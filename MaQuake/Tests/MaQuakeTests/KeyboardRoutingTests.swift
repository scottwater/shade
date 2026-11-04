import Testing
import AppKit
@testable import Macuake

/// Comprehensive keyboard routing tests.
/// Verifies the 2-path architecture decided by `GhosttyTerminalView.keyRoute(for:hasMarkedText:)`:
///   Path 1: control and function keys → sendKeyDirect (no interpretKeyEvents)
///   Path 2: everything else, including dead keys → interpretKeyEvents → Ghostty
///
/// The test view routes with the production function so the two cannot drift apart.
@MainActor
@Suite(.serialized)
struct KeyboardRoutingTests {

    // MARK: - Test view

    final class RoutingTestView: NSView, NSTextInputClient {
        var paths: [String] = []
        var doCommands: [String] = []
        var insertedText: [String] = []
        private var marked = NSMutableAttributedString()
        private var accumulator: [String]?

        override var acceptsFirstResponder: Bool { true }

        override func doCommand(by selector: Selector) {
            doCommands.append(NSStringFromSelector(selector))
        }

        override func keyDown(with event: NSEvent) {
            if GhosttyTerminalView.keyRoute(for: event, hasMarkedText: hasMarkedText()) == .direct {
                paths.append("direct:\(event.keyCode)")
                return
            }
            paths.append("ime:\(event.keyCode)")
            accumulator = []
            defer { accumulator = nil }
            interpretKeyEvents([event])
        }

        func hasMarkedText() -> Bool { marked.length > 0 }
        func markedRange() -> NSRange { marked.length > 0 ? NSRange(location: 0, length: marked.length) : NSRange(location: NSNotFound, length: 0) }
        func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
        func setMarkedText(_ s: Any, selectedRange: NSRange, replacementRange: NSRange) {
            if let s = s as? String { marked.mutableString.setString(s) }
            else if let a = s as? NSAttributedString { marked.mutableString.setString(a.string) }
        }
        func unmarkText() { marked.mutableString.setString("") }
        func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
        func attributedSubstring(forProposedRange r: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
        func characterIndex(for p: NSPoint) -> Int { 0 }
        func firstRect(forCharacterRange r: NSRange, actualRange: NSRangePointer?) -> NSRect { .zero }
        func insertText(_ s: Any, replacementRange: NSRange) {
            let t: String
            if let s = s as? String { t = s } else if let a = s as? NSAttributedString { t = a.string } else { return }
            unmarkText()
            accumulator?.append(t)
            insertedText.append(t)
        }
    }

    // MARK: - Helpers

    private func key(_ keyCode: UInt16, _ chars: String, mods: NSEvent.ModifierFlags = [], repeat_: Bool = false) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods,
                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                         characters: chars, charactersIgnoringModifiers: chars,
                         isARepeat: repeat_, keyCode: keyCode)!
    }

    /// A dead-key press as macOS delivers it: no `characters`, because the accent is held
    /// by the input system until the next key arrives.
    private func deadKey(_ keyCode: UInt16, ignoring: String = "", mods: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods,
                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                         characters: "", charactersIgnoringModifiers: ignoring,
                         isARepeat: false, keyCode: keyCode)!
    }

    private func route(_ event: NSEvent, _ view: GhosttyTerminalView) -> GhosttyTerminalView.KeyRoute {
        GhosttyTerminalView.keyRoute(for: event, hasMarkedText: view.hasMarkedText())
    }

    private static let noRange = NSRange(location: NSNotFound, length: 0)

    /// What the macOS input system does with a dead key: it marks the pending accent.
    private func markAccent(_ accent: String, on view: GhosttyTerminalView) {
        view.setMarkedText(accent, selectedRange: NSRange(location: (accent as NSString).length, length: 0),
                           replacementRange: Self.noRange)
    }

    /// What the input system does with the key after a dead key: it commits the composed text.
    private func commit(_ text: String, on view: GhosttyTerminalView) {
        view.insertText(text, replacementRange: Self.noRange)
    }

    /// Runs a dead-key sequence on a real GhosttyTerminalView (no Ghostty surface attached),
    /// checking each key's route against the view's input-client state.
    private func expectComposition(
        deadKey dead: NSEvent, accent: String, then next: NSEvent, composes composed: String
    ) {
        let view = GhosttyTerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        #expect(route(dead, view) == .textInput, "Dead key must reach interpretKeyEvents")

        markAccent(accent, on: view)
        #expect(view.hasMarkedText())
        #expect(view.markedRange() == NSRange(location: 0, length: (accent as NSString).length))

        #expect(route(next, view) == .textInput, "The key after a dead key completes the composition")
        commit(composed, on: view)
        #expect(!view.hasMarkedText())
        #expect(view.markedRange().location == NSNotFound)

        // Composition over: control keys take the direct path again.
        #expect(route(key(51, "\u{7F}"), view) == .direct)
    }

    private func setup() -> (NSWindow, RoutingTestView) {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        let v = RoutingTestView(frame: w.contentRect(forFrameRect: w.frame))
        w.contentView = v; w.makeKeyAndOrderFront(nil); w.makeFirstResponder(v)
        return (w, v)
    }

    // MARK: - Path 1: Non-printable → direct

    @Test func allControlChars_takeDirect() {
        let (_, v) = setup()
        // 0x00-0x1F are control chars
        for code: UInt16 in [0, 1, 2, 3, 4, 13, 27, 31] {
            let char = Character(Unicode.Scalar(UInt32(code))!)
            v.keyDown(with: key(code, String(char)))
        }
        #expect(v.paths.allSatisfy { $0.hasPrefix("direct:") })
        #expect(v.doCommands.isEmpty, "No interpretKeyEvents for control chars")
    }

    @Test func del_0x7F_takesDirect() {
        let (_, v) = setup()
        v.keyDown(with: key(51, "\u{7F}"))
        #expect(v.paths == ["direct:51"])
    }

    @Test func allArrowKeys_takeDirect() {
        let (_, v) = setup()
        v.keyDown(with: key(123, "\u{F702}")) // Left
        v.keyDown(with: key(124, "\u{F703}")) // Right
        v.keyDown(with: key(125, "\u{F701}")) // Down
        v.keyDown(with: key(126, "\u{F700}")) // Up
        #expect(v.paths == ["direct:123", "direct:124", "direct:125", "direct:126"])
    }

    @Test func arrowsWithModifiers_takeDirect() {
        let (_, v) = setup()
        v.keyDown(with: key(123, "\u{F702}", mods: .shift))           // Shift+Left
        v.keyDown(with: key(124, "\u{F703}", mods: .option))          // Option+Right
        v.keyDown(with: key(125, "\u{F701}", mods: [.shift, .option])) // Shift+Option+Down
        v.keyDown(with: key(126, "\u{F700}", mods: .control))         // Ctrl+Up
        #expect(v.paths.count == 4)
        #expect(v.paths.allSatisfy { $0.hasPrefix("direct:") })
    }

    @Test func functionKeys_F1toF12_takeDirect() {
        let (_, v) = setup()
        // F1=0xF704, F2=0xF705, ..., F12=0xF70F
        for (i, charVal) in (0xF704...0xF70F).enumerated() {
            let keyCode: UInt16 = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111][i]
            v.keyDown(with: key(keyCode, String(Unicode.Scalar(charVal)!)))
        }
        #expect(v.paths.count == 12)
        #expect(v.paths.allSatisfy { $0.hasPrefix("direct:") })
    }

    @Test func homeEndPageUpDown_takeDirect() {
        let (_, v) = setup()
        v.keyDown(with: key(115, "\u{F729}")) // Home
        v.keyDown(with: key(119, "\u{F72B}")) // End
        v.keyDown(with: key(116, "\u{F72C}")) // PageUp
        v.keyDown(with: key(121, "\u{F72D}")) // PageDown
        #expect(v.paths.count == 4)
        #expect(v.paths.allSatisfy { $0.hasPrefix("direct:") })
    }

    @Test func tab_escape_return_takeDirect() {
        let (_, v) = setup()
        v.keyDown(with: key(48, "\t"))     // Tab
        v.keyDown(with: key(53, "\u{1B}")) // Escape
        v.keyDown(with: key(36, "\r"))     // Return
        #expect(v.paths == ["direct:48", "direct:53", "direct:36"])
    }

    // MARK: - Dead keys → IME

    @Test func emptyChars_takesIME() {
        // Empty characters is how macOS reports a dead key; going direct would drop the accent.
        let (_, v) = setup()
        v.keyDown(with: deadKey(39))
        #expect(v.paths == ["ime:39"])
        #expect(v.doCommands.isEmpty, "Dead key must not reach doCommand")
    }

    @Test func deadKeys_takeIME() {
        let (_, v) = setup()
        v.keyDown(with: deadKey(14, ignoring: "e", mods: .option))  // US Option+E (´)
        v.keyDown(with: deadKey(45, ignoring: "n", mods: .option))  // US Option+N (~)
        v.keyDown(with: deadKey(39))                                // Spanish ´
        v.keyDown(with: deadKey(33))                                // French ^
        v.keyDown(with: deadKey(33, mods: .shift))                  // French ¨
        #expect(v.paths == ["ime:14", "ime:45", "ime:39", "ime:33", "ime:33"])
    }

    @Test func usOptionE_thenE_composesAcute() {
        expectComposition(deadKey: deadKey(14, ignoring: "e", mods: .option), accent: "´",
                          then: key(14, "e"), composes: "é")
    }

    @Test func usOptionE_thenSpace_insertsBareAccent() {
        expectComposition(deadKey: deadKey(14, ignoring: "e", mods: .option), accent: "´",
                          then: key(49, " "), composes: "´")
    }

    @Test func usOptionN_thenSpace_insertsTilde() {
        // Upstream issue #2: `~` on a French Mac is Option+N, Space.
        expectComposition(deadKey: deadKey(45, ignoring: "n", mods: .option), accent: "˜",
                          then: key(49, " "), composes: "~")
    }

    @Test func spanishAcute_thenA_composes() {
        expectComposition(deadKey: deadKey(39), accent: "´", then: key(0, "a"), composes: "á")
    }

    @Test func spanishAcute_thenSpace_insertsBareAccent() {
        expectComposition(deadKey: deadKey(39), accent: "´", then: key(49, " "), composes: "´")
    }

    @Test func frenchCircumflex_thenE_composes() {
        expectComposition(deadKey: deadKey(33), accent: "^", then: key(14, "e"), composes: "ê")
    }

    @Test func frenchDiaeresis_thenU_composes() {
        expectComposition(deadKey: deadKey(33, mods: .shift), accent: "¨",
                          then: key(32, "u"), composes: "ü")
    }

    @Test func pendingAccent_routesControlKeysToIME() {
        // While an accent is pending, Backspace/Escape/Return/arrows/Ctrl+C must reach the
        // input system so it can cancel or commit the composition first.
        let view = GhosttyTerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        markAccent("´", on: view)
        for event in [key(51, "\u{7F}"), key(53, "\u{1B}"), key(36, "\r"), key(48, "\t"),
                      key(123, "\u{F702}"), key(8, "\u{03}", mods: .control)] {
            #expect(route(event, view) == .textInput, "keyCode \(event.keyCode) while composing")
        }

        view.unmarkText()
        #expect(!view.hasMarkedText())
        #expect(route(key(53, "\u{1B}"), view) == .direct)
    }

    @Test func pendingAccent_inTestView_routesBackspaceToIME() {
        let (_, v) = setup()
        v.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: Self.noRange)
        v.keyDown(with: key(51, "\u{7F}"))
        #expect(v.paths == ["ime:51"])
    }

    // MARK: - Path 2: Printable → IME

    @Test func letters_takeIME() {
        let (_, v) = setup()
        v.keyDown(with: key(0, "a"))
        v.keyDown(with: key(11, "b"))
        v.keyDown(with: key(8, "c"))
        #expect(v.paths == ["ime:0", "ime:11", "ime:8"])
        #expect(v.insertedText == ["a", "b", "c"])
    }

    @Test func numbers_takeIME() {
        let (_, v) = setup()
        for (i, char) in "0123456789".enumerated() {
            v.keyDown(with: key(UInt16(29 + i), String(char)))
        }
        #expect(v.paths.count == 10)
        #expect(v.paths.allSatisfy { $0.hasPrefix("ime:") })
    }

    @Test func symbols_takeIME() {
        let (_, v) = setup()
        v.keyDown(with: key(24, "="))
        v.keyDown(with: key(27, "-"))
        v.keyDown(with: key(33, "["))
        v.keyDown(with: key(30, "]"))
        #expect(v.paths.count == 4)
        #expect(v.paths.allSatisfy { $0.hasPrefix("ime:") })
    }

    @Test func space_takesIME() {
        let (_, v) = setup()
        v.keyDown(with: key(49, " "))
        #expect(v.paths == ["ime:49"])
        #expect(v.insertedText == [" "])
    }

    @Test func unicode_takeIME() {
        let (_, v) = setup()
        v.keyDown(with: key(0, "ñ"))
        v.keyDown(with: key(0, "ü"))
        v.keyDown(with: key(0, "日"))
        #expect(v.paths.count == 3)
        #expect(v.paths.allSatisfy { $0.hasPrefix("ime:") })
    }

    // MARK: - Modifier combos routing

    @Test func ctrlC_takesDirect() {
        // Ctrl+C = character 0x03 (< 0x20) → direct
        let (_, v) = setup()
        v.keyDown(with: key(8, "\u{03}", mods: .control))
        #expect(v.paths == ["direct:8"])
    }

    @Test func ctrlZ_takesDirect() {
        let (_, v) = setup()
        v.keyDown(with: key(6, "\u{1A}", mods: .control))
        #expect(v.paths == ["direct:6"])
    }

    @Test func ctrlD_takesDirect() {
        let (_, v) = setup()
        v.keyDown(with: key(2, "\u{04}", mods: .control))
        #expect(v.paths == ["direct:2"])
    }

    @Test func cmdC_takesIME() {
        // Cmd+C has printable char "c" → IME path
        // (In real app, performKeyEquivalent intercepts before keyDown)
        let (_, v) = setup()
        v.keyDown(with: key(8, "c", mods: .command))
        #expect(v.paths == ["ime:8"])
    }

    @Test func optionA_takesIME() {
        // Option+A = "å" on US keyboard → printable → IME
        let (_, v) = setup()
        v.keyDown(with: key(0, "å", mods: .option))
        #expect(v.paths == ["ime:0"])
    }

    @Test func shiftA_takesIME() {
        // Shift+A = "A" → printable → IME
        let (_, v) = setup()
        v.keyDown(with: key(0, "A", mods: .shift))
        #expect(v.paths == ["ime:0"])
    }

    // MARK: - Rapid input

    @Test func rapidLetters_allIME() {
        let (_, v) = setup()
        for _ in 0..<50 {
            v.keyDown(with: key(0, "x"))
        }
        #expect(v.paths.count == 50)
        #expect(v.paths.allSatisfy { $0 == "ime:0" })
        #expect(v.insertedText.count == 50)
    }

    @Test func rapidBackspace_allDirect_noBeep() {
        let (_, v) = setup()
        for i in 0..<50 {
            v.keyDown(with: key(51, "\u{7F}", repeat_: i > 0))
        }
        #expect(v.paths.count == 50)
        #expect(v.paths.allSatisfy { $0 == "direct:51" })
        #expect(v.doCommands.isEmpty, "No doCommand = no NSBeep possible")
    }

    @Test func rapidArrows_allDirect_noBeep() {
        let (_, v) = setup()
        for _ in 0..<30 {
            v.keyDown(with: key(124, "\u{F703}", repeat_: true))
        }
        #expect(v.paths.count == 30)
        #expect(v.paths.allSatisfy { $0 == "direct:124" })
        #expect(v.doCommands.isEmpty)
    }

    // MARK: - Mixed sequences

    @Test func typeAndDelete() {
        let (_, v) = setup()
        v.keyDown(with: key(4, "h"))           // h
        v.keyDown(with: key(14, "e"))           // e
        v.keyDown(with: key(37, "l"))           // l
        v.keyDown(with: key(37, "l"))           // l
        v.keyDown(with: key(31, "o"))           // o
        v.keyDown(with: key(51, "\u{7F}"))      // backspace
        v.keyDown(with: key(51, "\u{7F}"))      // backspace
        v.keyDown(with: key(36, "\r"))          // return

        #expect(v.paths == ["ime:4", "ime:14", "ime:37", "ime:37", "ime:31", "direct:51", "direct:51", "direct:36"])
        #expect(v.insertedText == ["h", "e", "l", "l", "o"])
    }

    @Test func ctrlC_then_type_then_arrows() {
        let (_, v) = setup()
        v.keyDown(with: key(8, "\u{03}", mods: .control))  // Ctrl+C
        v.keyDown(with: key(37, "l"))                        // l
        v.keyDown(with: key(1, "s"))                         // s
        v.keyDown(with: key(123, "\u{F702}"))                // Left arrow
        v.keyDown(with: key(36, "\r"))                       // Return

        #expect(v.paths == ["direct:8", "ime:37", "ime:1", "direct:123", "direct:36"])
    }

    // MARK: - doCommand suppression

    @Test func doCommand_neverCalledForDirectPath() {
        let (_, v) = setup()
        // All these go direct — doCommand should never fire
        v.keyDown(with: key(51, "\u{7F}"))       // backspace
        v.keyDown(with: key(123, "\u{F702}"))     // left
        v.keyDown(with: key(117, "\u{F728}"))     // fwd delete
        v.keyDown(with: key(48, "\t"))            // tab
        v.keyDown(with: key(53, "\u{1B}"))        // esc
        v.keyDown(with: key(36, "\r"))            // return
        v.keyDown(with: key(8, "\u{03}", mods: .control)) // ctrl+c

        #expect(v.doCommands.isEmpty, "Direct path should never trigger doCommand")
    }
}
