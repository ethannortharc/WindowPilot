import AppKit
import WindowPilotCore
import WindowPilotUI

// MARK: - AppCoordinator

/// Runs the app overview: finds out what is open and where, shows the panel,
/// goes to the window or opens the app the user picks. Main-only, except for
/// the looking around, which happens on its own queue.
final class AppCoordinator {

    /// See TabCoordinator.beginFocus.
    private let beginFocus: () -> (WindowInfo) -> Void
    /// Window IDs, last used first.
    private let recentWindows: () -> [UInt32]
    private let panel = AppOverviewPanel()
    private let queue = DispatchQueue(label: "com.windowpilot.apps", qos: .userInitiated)
    private let enumerator = WindowEnumerator()

    private var installed: [InstalledApp] = []
    private var generation = 0

    init(beginFocus: @escaping () -> (WindowInfo) -> Void, recentWindows: @escaping () -> [UInt32]) {
        self.beginFocus = beginFocus
        self.recentWindows = recentWindows
        panel.onOpen = { [weak self] in self?.open($0) }
    }

    /// Gets the list of apps and their icons ready, so that the first look is
    /// as quick as the later ones.
    func prepare() {
        DispatchQueue.global(qos: .utility).async {
            let installed = Self.scan()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.installed.isEmpty else { return }
                self.installed = installed
            }
            AppIcon.prepare(AppCatalog.dockApps(in: installed).map(\.path) + installed.map(\.path))
        }
    }

    private static func scan() -> [InstalledApp] {
        AppCatalog.scan().filter { $0.bundleIdentifier != Bundle.main.bundleIdentifier }
    }

    // MARK: Showing

    /// - Parameter hint: shown once in place of the window count.
    func toggle(hint: String? = nil) {
        if panel.isVisible { panel.dismiss(); return }
        // What was there last time shows at once; the current state replaces it
        // a tenth of a second later.
        panel.show(on: .underPointer, dimming: TabSettings().dimming, hint: hint)
        reload()
    }

    func dismiss() { panel.dismiss() }

    private func reload() {
        generation += 1
        let generation = generation
        let running = NSWorkspace.shared.runningApplications.map {
            RunningApp(
                pid: $0.processIdentifier, name: $0.localizedName ?? "Unknown", bundleIdentifier: $0.bundleIdentifier,
                path: $0.bundleURL?.path, isRegular: $0.activationPolicy == .regular, isHidden: $0.isHidden
            )
        }
        let displayNames = Dictionary(
            NSScreen.screens.compactMap { screen in screen.uuid.map { ($0, screen.localizedName) } },
            uniquingKeysWith: { first, _ in first }
        )
        // Where the user is now is where a search least likely means to go.
        var recent = recentWindows()
        if !recent.isEmpty { recent.append(recent.removeFirst()) }
        let known = installed

        queue.async { [enumerator] in
            var map = DesktopMap.read()
            let windows = enumerator.enumerateConcurrently(excludingPID: getpid()) { id in
                map.place(id).map { !$0.isCurrent } ?? false
            }
            windows.flatMap(\.windows).forEach { map.place($0.id) }

            func show(_ installed: [InstalledApp]) {
                let closed = AppGrouper.closed(installed, running: running)
                let content = AppOverviewPanel.Content(
                    groups: AppGrouper.groups(
                        windows: windows, running: running, desktops: map, displayNames: displayNames, installed: installed
                    ),
                    favorites: AppCatalog.dockApps(in: installed).compactMap { app in closed.first { $0.path == app.path } },
                    closed: closed, recent: recent
                )
                AppIcon.prepare(content.groups.flatMap(\.entries).compactMap(\.path) + content.favorites.compactMap(\.path))
                DispatchQueue.main.async { [weak self] in
                    guard let self, generation == self.generation else { return }
                    self.installed = installed
                    self.panel.update(content)
                }
            }
            show(known)
            // Slower, and rarely different from last time.
            let current = Self.scan()
            if current != known { show(current) }
            DispatchQueue.global(qos: .utility).async { AppIcon.prepare(current.map(\.path)) }
        }
    }

    // MARK: Going there

    private func open(_ entry: AppEntry) {
        // Taken even when an app is opened: it calls off an earlier pick.
        let focus = beginFocus()
        panel.dismiss()
        if let window = entry.window {
            go(to: window, focus)
        } else if let path = entry.path {
            // For a running app this also asks it for a window, like a click in the Dock.
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init()) { _, error in
                guard let error else { return }
                DispatchQueue.main.async { ToastHUD.show("Couldn't open \(entry.appName): \(error.localizedDescription)", duration: 3) }
            }
        }
    }

    private func go(to window: WindowInfo, _ focus: @escaping (WindowInfo) -> Void) {
        let app = NSRunningApplication(processIdentifier: window.ownerPID)
        if app?.isHidden == true { app?.unhide() }
        // Focusing while the panel is still going away makes it flicker.
        queue.asyncAfter(deadline: .now() + 0.15) {
            DesktopMap.slide(to: window)
            DispatchQueue.main.async { focus(window) }
        }
    }
}

// MARK: - Screens

extension NSScreen {

    static var underPointer: NSScreen {
        let mouse = NSEvent.mouseLocation
        return screens.first { $0.frame.contains(mouse) } ?? main ?? screens[0]
    }

    /// As the desktop list names displays.
    var uuid: String? {
        guard let id = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }
}
