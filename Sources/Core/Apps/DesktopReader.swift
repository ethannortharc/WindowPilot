import ApplicationServices
import Foundation

@_silgen_name("_AXUIElementCreateWithRemoteToken")
private func _AXUIElementCreateWithRemoteToken(_ token: CFData) -> Unmanaged<AXUIElement>?

// MARK: - Desktop

/// One Space: a desktop, or the Space a full-screen window has to itself.
public struct Desktop: Equatable {
    public let id: UInt64
    /// As Mission Control counts them, across all displays. Nil for full screen.
    public let number: Int?
    /// UUID of its display, or "Main" when displays share their Spaces.
    public let display: String
    /// Whether its display shows it right now.
    public let isCurrent: Bool

    public init(id: UInt64, number: Int?, display: String, isCurrent: Bool) {
        self.id = id
        self.number = number
        self.display = display
        self.isCurrent = isCurrent
    }
}

// MARK: - DesktopMap

/// Which window is on which desktop.
public struct DesktopMap: Equatable {
    public var desktops: [Desktop]
    /// Desktop ID by window ID. Windows the system places nowhere are missing.
    public var windows: [UInt32: UInt64]

    public init(desktops: [Desktop] = [], windows: [UInt32: UInt64] = [:]) {
        self.desktops = desktops
        self.windows = windows
    }

    /// The desktops, with no windows on them yet. Empty when the private calls
    /// behind it stop working; windows are then shown without their desktops.
    public static func read() -> DesktopMap {
        let displays = CGSCopyManagedDisplaySpaces(CGSMainConnectionID()) as? [[String: Any]] ?? []
        return DesktopMap(desktops: desktops(from: displays))
    }

    /// Looks up where a window is and remembers it.
    @discardableResult
    public mutating func place(_ window: UInt32) -> Desktop? {
        let spaces = CGSCopySpacesForWindows(CGSMainConnectionID(), 0x7, [window as NSNumber] as CFArray)
        windows[window] = Self.home(of: spaces as? [UInt64] ?? [], in: desktops)
        return desktop(of: window)
    }

    public func desktop(of window: UInt32) -> Desktop? {
        windows[window].flatMap { id in desktops.first { $0.id == id } }
    }

    /// Lets macOS slide to the desktop a window is on, as a click in the Dock
    /// does. What is in full screen stays in full screen, which `WindowFocuser`
    /// cannot promise. Returns once there, or when it is clear that macOS will
    /// not go.
    ///
    /// Blocks: not for the main thread.
    ///
    /// - Parameter isWanted: asked before each step, so that a window picked
    ///   in the meantime does not lose the focus to this one.
    public static func slide(to window: WindowInfo, while isWanted: () -> Bool) {
        func isThere() -> Bool {
            var map = read()
            return map.place(window.id)?.isCurrent ?? true
        }
        guard isWanted(), !isThere() else { return }
        // Without this, macOS stays where it is when the app also has a window
        // on a desktop that is showing.
        let element = remoteWindow(window.id, of: window.ownerPID)
        guard isWanted() else { return }
        if let element { AXUIElementPerformAction(element, kAXRaiseAction as CFString) }
        let app = AXUIElementCreateApplication(window.ownerPID)
        AXUIElementSetMessagingTimeout(app, 0.5)
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, true as CFTypeRef)
        // Also when no longer wanted: macOS cannot be stopped halfway, and until
        // it arrives the next one could not tell where it is.
        let deadline = Date().addingTimeInterval(0.8)
        while !isThere(), Date() < deadline { usleep(20_000) }
    }

    /// A window on a desktop that is not showing. Apps leave those out of their
    /// window list, but answer for them when asked by element number. Numbers
    /// are handed out in order, so windows tend to have low ones.
    static func remoteWindow(_ id: UInt32, of pid: pid_t) -> AXUIElement? {
        // Process, zero, "coco", element number.
        var token = withUnsafeBytes(of: pid) { Data($0) } + Data(count: 4)
        token += withUnsafeBytes(of: Int32(0x636f_636f)) { Data($0) }
        let deadline = Date().addingTimeInterval(0.25)
        for number in UInt64(0)..<5_000 where Date() < deadline {
            let full = token + withUnsafeBytes(of: number) { Data($0) }
            guard let element = _AXUIElementCreateWithRemoteToken(full as CFData)?.takeRetainedValue() else { continue }
            AXUIElementSetMessagingTimeout(element, 0.1)
            var found: CGWindowID = 0
            guard WindowEnumerator._AXUIElementGetWindow(element, &found) == .success, found == id else { continue }
            // What is inside a window answers with the window's ID, too.
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
            if role as? String == kAXWindowRole { return element }
        }
        return nil
    }

    /// A window can be on every desktop at once: then it is on the visible one.
    static func home(of spaces: [UInt64], in desktops: [Desktop]) -> UInt64? {
        desktops.first { $0.isCurrent && spaces.contains($0.id) }?.id ?? spaces.first
    }

    static func desktops(from displays: [[String: Any]]) -> [Desktop] {
        var number = 0
        return displays.flatMap { display -> [Desktop] in
            let current = (display["Current Space"] as? [String: Any])?["id64"] as? UInt64
            return (display["Spaces"] as? [[String: Any]] ?? []).compactMap { space in
                guard let id = space["id64"] as? UInt64 else { return nil }
                let isFullScreen = space["type"] as? Int == 4
                if !isFullScreen { number += 1 }
                return Desktop(
                    id: id, number: isFullScreen ? nil : number,
                    display: display["Display Identifier"] as? String ?? "Main", isCurrent: id == current
                )
            }
        }
    }
}
