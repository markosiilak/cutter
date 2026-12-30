// Ripple-deletes silence in the open timeline using Final Cut's own editing
// commands, so effects and transforms stay as they are. Every jump is checked
// against Copy Timecode before anything is deleted.
import AppKit
import ApplicationServices
import Carbon.HIToolbox

struct Editor {
    let app: NSRunningApplication

    private let digitKeys = [kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4,
                             kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]

    func pause(_ milliseconds: UInt64) async throws {
        try await Task.sleep(nanoseconds: milliseconds * 1_000_000)
    }

    /// Stops as soon as the user presses Esc or leaves Final Cut.
    func checkStillSafe() throws {
        if CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_Escape)) {
            throw CutterError("Katkestatud (Esc).")
        }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier {
            throw CutterError("Katkestatud: Final Cut pole enam esiplaanil.")
        }
    }

    func press(_ key: Int, _ flags: CGEventFlags = []) async throws {
        try checkStillSafe()
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: down)
            event?.flags = flags
            event?.post(tap: .cgSessionEventTap)
        }
        try await pause(40)
    }

    func menu(_ path: [String]) throws {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(element, name as CFString, &value)
            return value
        }
        func children(_ element: AXUIElement) -> [AXUIElement] {
            attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        guard let bar = attribute(root, kAXMenuBarAttribute) else { throw CutterError("Final Cuti menüüd ei leidnud.") }
        var element = bar as! AXUIElement
        for (depth, title) in path.enumerated() {
            // Below the menu bar every item holds one menu with the real items.
            let items = depth == 0 ? children(element) : children(element).flatMap(children)
            guard let next = items.first(where: { attribute($0, kAXTitleAttribute) as? String == title }) else {
                throw CutterError("Menüükäsku ei leidnud: \(path.joined(separator: " > ")). Final Cut peab olema inglise keeles.")
            }
            element = next
        }
        guard AXUIElementPerformAction(element, kAXPressAction as CFString) == .success else {
            throw CutterError("Menüükäsk ei õnnestunud: \(path.joined(separator: " > "))")
        }
    }

    /// Timecode under the playhead.
    func playhead() async throws -> String {
        let pasteboard = NSPasteboard.general
        let before = pasteboard.changeCount
        try menu(["Edit", "Copy Timecode"])
        for _ in 0..<40 where pasteboard.changeCount == before { try await pause(25) }
        guard pasteboard.changeCount != before, let text = pasteboard.string(forType: .string) else {
            throw CutterError("Ajakoodi ei õnnestunud lugeda.")
        }
        return text
    }

    private func jump(to frame: Int, _ timecode: Timecode) async throws {
        try await press(kVK_ANSI_P, .maskControl)
        for digit in timecode.digits(frame) { try await press(digitKeys[digit.wholeNumberValue!]) }
        try await press(kVK_Return)
        try await pause(60)
        guard timecode.frames(try await playhead()) == frame else {
            throw CutterError("Mänguposti ei õnnestunud õigesse kohta viia. Midagi selles kohas ei kustutatud.")
        }
    }

    /// Deletes the ranges last to first, so earlier positions do not move.
    /// `inclusive`: whether O also takes the frame under the playhead.
    func delete(_ ranges: [Range<Int>], _ timecode: Timecode, inclusive: Bool,
                progress: (Int) -> Void) async throws {
        for (index, range) in ranges.reversed().enumerated() {
            progress(ranges.count - index)
            try await jump(to: range.lowerBound, timecode)
            try await press(kVK_ANSI_I)
            try await jump(to: inclusive ? range.upperBound - 1 : range.upperBound, timecode)
            try await press(kVK_ANSI_O)
            try await press(kVK_Delete)
            try await pause(80)
        }
    }
}
