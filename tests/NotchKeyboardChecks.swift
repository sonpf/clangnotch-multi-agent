import AppKit
import SwiftUI

/// The notch's keyboard hold (2026-11-17). Real `NotchTextField.Field`s and their coordinator in a
/// window that is never put on screen; the panel's key calls and the return to another app are
/// counted, never made, so no window takes the keys and no app comes forward.
final class FakePanel: NSWindow, KeyboardHoldingPanel {
    var acceptsKeyboard = false
    var took = 0, gave = 0
    func takeKeys() { took += 1 }
    func giveBackKeys() { gave += 1; makeFirstResponder(nil) }
}

@main
struct NotchKeyboardChecks {
    @MainActor static func main() {
        _ = NSApplication.shared
        let keyboard = NotchKeyboard.shared
        let other = NSWorkspace.shared.runningApplications.first { $0 != .current && $0.bundleIdentifier != nil }!
        var front: NSRunningApplication? = other
        var activated: [NSRunningApplication] = []
        keyboard.frontmost = { front }
        keyboard.activate = { activated.append($0) }
        func spin() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }

        let panel = FakePanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 100), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        let coordinators = [NotchTextField.Coordinator(text: .constant("")), NotchTextField.Coordinator(text: .constant(""))]
        let fields = (0..<2).map { index -> NotchTextField.Field in
            let field = NotchTextField.Field(frame: NSRect(x: 0, y: CGFloat(index) * 40, width: 300, height: 22))
            field.delegate = coordinators[index]
            panel.contentView!.addSubview(field)
            return field
        }
        let (first, second) = (fields[0], fields[1])
        // A click, as `Field.mouseDown` does it without a real mouse event.
        func click(_ field: NotchTextField.Field) {
            keyboard.claim(field, in: panel)
            precondition(panel.makeFirstResponder(field))
        }
        func editor(_ field: NotchTextField.Field) -> NSTextView { field.currentEditor() as! NSTextView }

        // 1. Nothing is held before a click.
        precondition(!panel.acceptsKeyboard && panel.took == 0)

        // 2. Click the first field, then the second: one take, the hold moves, the first one ending gives nothing back.
        click(first)
        precondition(panel.acceptsKeyboard && panel.took == 1 && keyboard.owns(first))
        click(second)
        spin()
        precondition(panel.acceptsKeyboard, "switching to the second field keeps the keyboard")
        precondition(panel.took == 1 && panel.gave == 0 && keyboard.owns(second) && !keyboard.owns(first))

        // 3. Tab back to the first field: the hold follows, still nothing given back.
        precondition(panel.makeFirstResponder(first))
        spin()
        precondition(panel.acceptsKeyboard && panel.gave == 0 && keyboard.owns(first), "Tab hands the hold over")

        // 4. Return in the holder: keys back once, and to the app still in front.
        _ = coordinators[0].control(first, textView: editor(first), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        spin()
        precondition(!panel.acceptsKeyboard && panel.gave == 1 && activated == [other], "Return gives the keys back")

        // 5. Esc, after the user moved to another app meanwhile: keys back, that other app not forced forward.
        click(second)
        front = NSRunningApplication.current
        _ = coordinators[1].control(second, textView: editor(second), doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        spin()
        precondition(!panel.acceptsKeyboard && panel.gave == 2 && activated == [other], "Esc: no app brought forward")

        // 6. 보내기 with a field still editing.
        front = other
        click(first)
        NotchTextField.endTyping()
        spin()
        precondition(!panel.acceptsKeyboard && panel.gave == 3 && activated == [other, other], "Send gives the keys back")

        // 7. A field going away gives back only its own hold.
        click(first)
        click(second)
        spin()
        NotchKeyboard.shared.release(first)          // the first field's view is taken down
        precondition(panel.acceptsKeyboard && keyboard.owns(second), "a non-holder going away keeps the hold")
        NotchKeyboard.shared.release(second)         // the holder's view is taken down
        precondition(!panel.acceptsKeyboard && panel.gave == 4)

        // 8. Tab into a field with nothing held starts no hold; ClangNotch in front gets no return.
        precondition(panel.makeFirstResponder(second))
        spin()
        precondition(!panel.acceptsKeyboard && panel.took == 4)
        front = NSRunningApplication.current
        activated = []
        click(first)
        NotchTextField.endTyping()
        precondition(!panel.acceptsKeyboard && activated.isEmpty)

        print("PASS: notch keyboard hold: none before a click, handed over between fields by click and Tab, Return/Esc/Send/field removal give it back once, only to the app still in front")
    }
}
