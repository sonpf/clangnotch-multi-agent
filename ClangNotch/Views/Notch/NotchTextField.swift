import AppKit
import SwiftUI

/// A window that takes the keyboard only while asked to. `NotchPanel` never becomes key on its
/// own, so a click on the notch doesn't take the keys from the terminal the user is typing in.
protocol KeyboardHoldingPanel: AnyObject {
    var acceptsKeyboard: Bool { get set }
    /// Become the key window (the panel stays non-activating).
    func takeKeys()
    /// End any typing and stop being the key window.
    func giveBackKeys()
}

/// Who holds a panel's keyboard. One hold per panel: clicking or tabbing from one notch field to
/// another hands the hold over, so the first field finishing never takes the keys from the second
/// (2026-11-17 review). Only the holder's end (Return, Esc, 보내기, the field going away) gives the
/// keys back. The app that was in front gets them back only if it still is: no other app is ever
/// brought forward.
@MainActor final class NotchKeyboard {
    static let shared = NotchKeyboard()

    /// Stand-ins for tests; the app uses the real ones.
    var frontmost: () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication }
    var activate: (NSRunningApplication) -> Void = { $0.activate(options: []) }

    private struct Hold {
        weak var owner: AnyObject?
        weak var panel: KeyboardHoldingPanel?
        let returnTo: NSRunningApplication?
    }
    private var holds: [ObjectIdentifier: Hold] = [:]

    /// `owner` starts typing in `panel`: takes the keys, or takes over the hold already there.
    func claim(_ owner: AnyObject, in panel: KeyboardHoldingPanel) {
        let key = ObjectIdentifier(panel)
        if var hold = holds[key], hold.panel != nil {
            hold.owner = owner
            holds[key] = hold
            return
        }
        let app = frontmost()
        holds[key] = Hold(owner: owner, panel: panel, returnTo: app == NSRunningApplication.current ? nil : app)
        panel.acceptsKeyboard = true
        panel.takeKeys()
    }

    /// Takes over only a hold that's already there (a field reached by Tab), never starts one.
    func handOver(to owner: AnyObject, in panel: KeyboardHoldingPanel) {
        let key = ObjectIdentifier(panel)
        guard var hold = holds[key], hold.panel != nil else { return }
        hold.owner = owner
        holds[key] = hold
    }

    func owns(_ owner: AnyObject) -> Bool { holds.values.contains { $0.owner === owner } }

    /// `owner` is done: gives the keys back only if it still holds them.
    func release(_ owner: AnyObject) {
        for (key, hold) in holds where hold.owner === owner { end(key) }
    }

    /// 보내기: whoever holds the keys gives them back.
    func releaseAll() {
        for key in Array(holds.keys) { end(key) }
    }

    private func end(_ key: ObjectIdentifier) {
        guard let hold = holds.removeValue(forKey: key) else { return }
        if let panel = hold.panel {
            panel.acceptsKeyboard = false
            panel.giveBackKeys()
        }
        if let app = hold.returnTo, frontmost() == app { activate(app) }
    }
}

/// The typed answer to a Codex question that has no options (2026-11-17: a mixed form showed no
/// buttons at all). Clicking into it lets the non-activating notch panel take the keys without
/// bringing ClangNotch forward (`NotchKeyboard`).
struct NotchTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    var fontSize: CGFloat = 11

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.placeholderString = placeholder
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: fontSize)
        field.textColor = .labelColor
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = context.coordinator
        field.stringValue = text
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.text = $text
        field.updateBoundText(text)
    }

    static func dismantleNSView(_ field: Field, coordinator: Coordinator) {
        NotchKeyboard.shared.release(field)
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    /// 보내기 pressed: typing ends and the keys go back.
    static func endTyping() {
        NotchKeyboard.shared.releaseAll()
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
        }

        func controlTextDidEndEditing(_ note: Notification) {
            guard let field = note.object as? Field else { return }
            // Moving to another field ends this one first; that field has taken the hold by the
            // next turn of the run loop, and then this release finds nothing to give back.
            DispatchQueue.main.async { MainActor.assumeIsolated { NotchKeyboard.shared.release(field) } }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            // IME Return/Esc belongs to composition, not keyboard ownership.
            guard !textView.hasMarkedText() else { return false }
            // Return or Esc: done typing; the answer still goes with 보내기.
            guard selector == #selector(NSResponder.insertNewline(_:))
                    || selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
            MainActor.assumeIsolated { NotchKeyboard.shared.release(control) }
            return true
        }
    }

    final class Field: NSTextField {
        func updateBoundText(_ text: String) {
            // SwiftUI can refresh with the last committed value while the field editor is
            // composing Hangul. Writing stringValue then cancels the marked text.
            guard (currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
            if stringValue != text { stringValue = text }
        }

        override func mouseDown(with event: NSEvent) {
            if let panel = window as? KeyboardHoldingPanel { NotchKeyboard.shared.claim(self, in: panel) }
            window?.makeFirstResponder(self)
            super.mouseDown(with: event)
        }

        override func becomeFirstResponder() -> Bool {
            let became = super.becomeFirstResponder()
            if became, let panel = window as? KeyboardHoldingPanel { NotchKeyboard.shared.handOver(to: self, in: panel) }
            return became
        }
    }
}
