import AppKit
import HotKey

/// Registers and manages global hotkeys with UserDefaults persistence.
/// - Default Option+Space: toggle the main panel
/// - Default Ctrl+Option+Space: show the carousel
/// - Default Shift+Option+Space: toggle the tab overview (only while that feature is on)
/// - Default Control+Shift+Space: toggle the app overview (once it has been used)
final class HotkeyManager {

    static let defaultPanelCombo = KeyCombo(key: .space, modifiers: [.option])
    static let defaultCarouselCombo = KeyCombo(key: .space, modifiers: [.control, .option])
    static let defaultTabsCombo = KeyCombo(key: .space, modifiers: [.shift, .option])
    static let defaultAppsCombo = KeyCombo(key: .space, modifiers: [.control, .shift])

    private var panelHotKey: HotKey?
    private var carouselHotKey: HotKey?
    private var tabsHotKey: HotKey?
    private var appsHotKey: HotKey?

    private(set) var panelCombo: KeyCombo
    private(set) var carouselCombo: KeyCombo
    private(set) var tabsCombo: KeyCombo
    private(set) var appsCombo: KeyCombo

    /// The tab shortcut is claimed only while the feature is on, so it stays
    /// free for other apps otherwise.
    var isTabsShortcutActive: Bool {
        didSet { if isTabsShortcutActive != oldValue { register() } }
    }

    /// Remembered. Off at first: an update must not take a shortcut away from
    /// another app unasked.
    var isAppsShortcutActive = UserDefaults.standard.bool(forKey: "appsShortcutActive") {
        didSet {
            guard isAppsShortcutActive != oldValue else { return }
            UserDefaults.standard.set(isAppsShortcutActive, forKey: "appsShortcutActive")
            register()
            onShortcutsChanged?()
        }
    }

    /// Turns the app overview's shortcut on when it is opened from the menu,
    /// unless the user has switched it off.
    /// - Returns: what the user should know about it, if anything.
    func offerAppsShortcut() -> String? {
        guard UserDefaults.standard.object(forKey: "appsShortcutActive") == nil else { return nil }
        // The second to register a combination never hears of it.
        let taken = [panelCombo, carouselCombo] + (isTabsShortcutActive ? [tabsCombo] : [])
        guard !taken.contains(appsCombo) else { return "Choose a shortcut for this in Settings" }
        isAppsShortcutActive = true
        return "Next time, press \(appsShortcutDisplay)"
    }

    private let onToggle: () -> Void
    private let onCarousel: () -> Void
    private let onTabs: () -> Void
    private let onApps: () -> Void

    /// Called after any shortcut change so the menu can update its labels.
    var onShortcutsChanged: (() -> Void)?

    init(
        isTabsShortcutActive: Bool,
        onToggle: @escaping () -> Void, onCarousel: @escaping () -> Void,
        onTabs: @escaping () -> Void, onApps: @escaping () -> Void
    ) {
        self.isTabsShortcutActive = isTabsShortcutActive
        self.onToggle = onToggle
        self.onCarousel = onCarousel
        self.onTabs = onTabs
        self.onApps = onApps
        self.panelCombo = Self.load(key: "panelShortcut") ?? Self.defaultPanelCombo
        self.carouselCombo = Self.load(key: "carouselShortcut") ?? Self.defaultCarouselCombo
        self.tabsCombo = Self.load(key: "tabsShortcut") ?? Self.defaultTabsCombo
        self.appsCombo = Self.load(key: "appsShortcut") ?? Self.defaultAppsCombo
        register()
    }

    // MARK: - Display

    var panelShortcutDisplay: String { panelCombo.description }
    var carouselShortcutDisplay: String { carouselCombo.description }
    var tabsShortcutDisplay: String { tabsCombo.description }
    var appsShortcutDisplay: String { appsCombo.description }

    // MARK: - Update

    func updatePanel(_ combo: KeyCombo) {
        panelCombo = combo
        Self.save(combo, key: "panelShortcut")
        register()
        onShortcutsChanged?()
    }

    func updateCarousel(_ combo: KeyCombo) {
        carouselCombo = combo
        Self.save(combo, key: "carouselShortcut")
        register()
        onShortcutsChanged?()
    }

    func updateTabs(_ combo: KeyCombo) {
        tabsCombo = combo
        Self.save(combo, key: "tabsShortcut")
        register()
        onShortcutsChanged?()
    }

    func updateApps(_ combo: KeyCombo) {
        appsCombo = combo
        Self.save(combo, key: "appsShortcut")
        register()
        onShortcutsChanged?()
    }

    func resetDefaults() {
        panelCombo = Self.defaultPanelCombo
        carouselCombo = Self.defaultCarouselCombo
        tabsCombo = Self.defaultTabsCombo
        appsCombo = Self.defaultAppsCombo
        UserDefaults.standard.removeObject(forKey: "panelShortcut")
        UserDefaults.standard.removeObject(forKey: "carouselShortcut")
        UserDefaults.standard.removeObject(forKey: "tabsShortcut")
        UserDefaults.standard.removeObject(forKey: "appsShortcut")
        register()
        onShortcutsChanged?()
    }

    // MARK: - Pause / Resume (used during shortcut recording)

    func pauseAll() {
        panelHotKey?.isPaused = true
        carouselHotKey?.isPaused = true
        tabsHotKey?.isPaused = true
        appsHotKey?.isPaused = true
    }

    func resumeAll() {
        panelHotKey?.isPaused = false
        carouselHotKey?.isPaused = false
        tabsHotKey?.isPaused = false
        appsHotKey?.isPaused = false
    }

    // MARK: - Private

    private func register() {
        panelHotKey = nil
        carouselHotKey = nil
        tabsHotKey = nil
        appsHotKey = nil

        panelHotKey = HotKey(keyCombo: panelCombo)
        panelHotKey?.keyDownHandler = { [weak self] in self?.onToggle() }

        carouselHotKey = HotKey(keyCombo: carouselCombo)
        carouselHotKey?.keyDownHandler = { [weak self] in self?.onCarousel() }

        if isTabsShortcutActive {
            tabsHotKey = HotKey(keyCombo: tabsCombo)
            tabsHotKey?.keyDownHandler = { [weak self] in self?.onTabs() }
        }

        if isAppsShortcutActive {
            appsHotKey = HotKey(keyCombo: appsCombo)
            appsHotKey?.keyDownHandler = { [weak self] in self?.onApps() }
        }
    }

    private static func save(_ combo: KeyCombo, key: String) {
        UserDefaults.standard.set(combo.dictionary, forKey: key)
    }

    private static func load(key: String) -> KeyCombo? {
        guard let dict = UserDefaults.standard.dictionary(forKey: key) else { return nil }
        return KeyCombo(dictionary: dict)
    }
}
