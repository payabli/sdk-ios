import UIKit

/// Edits a text field the way the keyboard does. `insertText(_:)` and `deleteBackward()` called from code do not ask
/// the delegate, so an edit made through them never reaches the code that decides it.
@MainActor
enum UIKitTyping {
    /// Replaces the selection, or inserts at the cursor.
    static func type(_ string: String, into textField: UITextField) {
        edit(selection(in: textField), with: string, in: textField)
    }

    /// Deletes the selection, or the character before the cursor.
    static func backspace(in textField: UITextField) {
        var range = selection(in: textField)
        if range.length == 0 {
            guard range.location > 0 else { return }
            range = NSRange(location: range.location - 1, length: 1)
        }
        edit(range, with: "", in: textField)
    }

    /// Deletes the selection, or the character after the cursor. UIKit selects that character before it asks the
    /// delegate; for a backspace it leaves the cursor as it is.
    static func forwardDelete(in textField: UITextField) {
        var range = selection(in: textField)
        if range.length == 0 {
            guard range.location < (textField.text ?? "").utf16.count else { return }
            range = NSRange(location: range.location, length: 1)
            select(range, in: textField)
        }
        edit(range, with: "", in: textField)
    }

    static func select(_ range: NSRange, in textField: UITextField) {
        guard let start = textField.position(from: textField.beginningOfDocument, offset: range.location),
              let end = textField.position(from: start, offset: range.length)
        else { return }
        textField.selectedTextRange = textField.textRange(from: start, to: end)
    }

    static func selection(in textField: UITextField) -> NSRange {
        guard let selected = textField.selectedTextRange else {
            return NSRange(location: textField.text?.utf16.count ?? 0, length: 0)
        }
        return NSRange(
            location: textField.offset(from: textField.beginningOfDocument, to: selected.start),
            length: textField.offset(from: selected.start, to: selected.end)
        )
    }

    private static func edit(_ range: NSRange, with string: String, in textField: UITextField) {
        let accepted = textField.delegate?.textField?(
            textField,
            shouldChangeCharactersIn: range,
            replacementString: string
        ) ?? true
        guard accepted else { return }
        textField.text = ((textField.text ?? "") as NSString).replacingCharacters(in: range, with: string)
        select(NSRange(location: range.location + string.utf16.count, length: 0), in: textField)
        // `sendActions(for:)` goes through the application, and a package test has none.
        for target in textField.allTargets {
            for action in textField.actions(forTarget: target.base, forControlEvent: .editingChanged) ?? [] {
                (target.base as? NSObject)?.perform(Selector(action), with: textField)
            }
        }
    }
}
