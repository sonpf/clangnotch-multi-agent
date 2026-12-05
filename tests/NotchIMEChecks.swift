import AppKit
import SwiftUI
@main struct NotchIMEChecks {
 @MainActor static func main() {
  _ = NSApplication.shared
  let window = NSWindow(contentRect:NSRect(x:0,y:0,width:300,height:80),styleMask:[.borderless],backing:.buffered,defer:true)
  let field = NotchTextField.Field(frame:NSRect(x:0,y:0,width:280,height:24))
  var bound = ""
  let coord = NotchTextField.Coordinator(text:Binding(get:{bound},set:{bound=$0}))
  field.delegate=coord; window.contentView!.addSubview(field)
  precondition(window.makeFirstResponder(field))
  let editor=field.currentEditor() as! NSTextView
  for part in ["ㅎ", "하", "한"] {
   editor.setMarkedText(part,selectedRange:NSRange(location:part.utf16.count,length:0),replacementRange:NSRange(location:NSNotFound,length:0))
   field.updateBoundText("")
   precondition(editor.hasMarkedText() && editor.string == part, "binding refresh must preserve composition")
   for selector in [#selector(NSResponder.insertNewline(_:)),#selector(NSResponder.cancelOperation(_:))] {
    precondition(!coord.control(field,textView:editor,doCommandBy:selector),"IME owns Return and Esc")
    precondition(editor.hasMarkedText())
   }
  }
  editor.unmarkText()
  coord.controlTextDidChange(Notification(name:NSControl.textDidChangeNotification,object:field))
  precondition(bound == "한")
  field.updateBoundText("abc123")
  precondition(field.stringValue == "abc123")
  coord.controlTextDidChange(Notification(name:NSControl.textDidChangeNotification,object:field))
  precondition(bound == "abc123")
  field.updateBoundText("")
  precondition(field.stringValue.isEmpty)
  print("PASS: marked Hangul survives stale binding refresh; IME Return/Esc preserved; committed Hangul, Latin and reset sync")
 }
}
