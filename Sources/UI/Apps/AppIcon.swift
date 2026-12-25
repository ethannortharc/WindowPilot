import AppKit
import WindowPilotCore

// MARK: - AppIcon

/// App icons, drawn ahead of time. The system hands out an empty frame for an
/// icon it has not made yet and fills it in a second or two later, which is
/// longer than most visits to the overview.
public enum AppIcon {

    private static let points: CGFloat = 40
    private static let lock = NSLock()
    private static var drawn: [String: NSImage] = [:]

    /// Draws the icons of these apps, those already drawn excepted. Takes about
    /// 20ms for each; not for the main thread.
    public static func prepare(_ paths: [String]) {
        for path in paths where lock.withLock({ drawn[path] == nil }) {
            let pixels = Int(points) * 2
            guard let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ) else { continue }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            NSWorkspace.shared.icon(forFile: path).draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
            NSGraphicsContext.restoreGraphicsState()
            let image = NSImage(size: NSSize(width: points, height: points))
            image.addRepresentation(bitmap)
            lock.withLock { drawn[path] = image }
        }
    }

    static func image(for entry: AppEntry) -> NSImage? {
        guard let path = entry.path else {
            return entry.window.flatMap { NSRunningApplication(processIdentifier: $0.ownerPID)?.icon }
                ?? NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
        }
        return lock.withLock { drawn[path] } ?? NSWorkspace.shared.icon(forFile: path)
    }
}
