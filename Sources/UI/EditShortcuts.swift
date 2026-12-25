import AppKit

extension NSWindow {

    /// ⌘C, ⌘V and the like. The app has no Edit menu, which is what normally
    /// provides these.
    /// - Returns: whether `event` was one of them.
    public func performEditShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        guard flags == .command else { return false }
        let action: Selector
        switch event.charactersIgnoringModifiers {
        case "a": action = #selector(NSResponder.selectAll(_:))
        case "c": action = #selector(NSText.copy(_:))
        case "v": action = #selector(NSText.paste(_:))
        case "x": action = #selector(NSText.cut(_:))
        case "z": action = Selector(("undo:"))
        default: return false
        }
        return NSApp.sendAction(action, to: nil, from: self)
    }
}
