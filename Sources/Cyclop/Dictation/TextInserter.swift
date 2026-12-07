import AppKit

/// Puts text into the focused field of whatever app is in front.
///
/// Through the pasteboard and a synthetic ⌘V: typing the characters one by one
/// would need the same Accessibility permission and would be slower and less
/// reliable with non-Latin text. The previous pasteboard contents are restored
/// afterwards — a dictation should not cost the user what they had copied.
enum TextInserter {
    static func insert(_ text: String, restoreAfter delay: TimeInterval = 0.6) {
        guard !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        let saved = pasteboard.string(forType: .string)

        pasteboard.clearContents()
        // Marks both writes below as Cyclop's own, the same convention
        // ShelfStore.copy uses, so ClipboardStore's history poll (which runs
        // twice a second) skips them. Without it a single dictation shows up
        // as two extra history entries — the recognised text, then the old
        // clipboard content again with a fresh timestamp, masquerading as a
        // new copy the user never made.
        pasteboard.setData(Data(), forType: .cyclopInternal)
        pasteboard.setString(text, forType: .string)
        let changeCountAfterInsert = pasteboard.changeCount

        postPaste()

        // Long enough for the target app to have read the pasteboard.
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard let saved else { return }
            // If the change count moved since we set it, the user copied
            // something of their own in the meantime (e.g. pressed ⌘C right
            // after the paste). Restoring unconditionally would silently
            // overwrite that copy with whatever predates the dictation, even
            // though the history list already shows their new item — so skip
            // the restore rather than fight a copy that came after ours.
            guard pasteboard.changeCount == changeCountAfterInsert else { return }
            pasteboard.clearContents()
            pasteboard.setData(Data(), forType: .cyclopInternal)
            pasteboard.setString(saved, forType: .string)
        }
    }

    /// Swaps text this app just pasted for another version of it: deletes it
    /// key by key, then pastes the new one.
    ///
    /// Backspace rather than a selection or ⌘Z: it behaves the same in a
    /// terminal, where there is no selection to make and undo does nothing —
    /// and a terminal is where most dictation goes. It assumes the cursor is
    /// still where the paste left it; the caller checks what it can (the same
    /// app is in front, nothing was dictated since).
    static func replace(last count: Int, with text: String) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for _ in 0..<count {
            // 51 is Delete. Flags cleared by hand: the gesture that asked for
            // this is a Command tap, and ⌘⌫ deletes the whole line.
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: 51, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 51, keyDown: false) else { return }
            down.flags = []
            up.flags = []
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
        // The paste queues behind the deletions, but the pasteboard is put
        // back on a timer, not when the target app gets to the paste. A
        // terminal redrawing after every keystroke can take a while over a
        // long take, so the paste waits for the deletions and the restore
        // waits longer than usual.
        let settle = 0.1 + 0.004 * Double(count)
        DispatchQueue.main.asyncAfter(deadline: .now() + settle) {
            insert(text, restoreAfter: 1.5)
        }
    }

    private static func postPaste() {
        let source = CGEventSource(stateID: .combinedSessionState)
        // 9 is the "v" key.
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false) else { return }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}
