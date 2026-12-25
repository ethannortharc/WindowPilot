import AppKit
import HotKey
import WindowPilotCore
import WindowPilotUI

/// Settings: global keyboard shortcuts, the overviews and the browser-tab feature.
final class PreferencesWindow: NSPanel, NSTextFieldDelegate {

    /// The tab feature was switched on or off.
    var onTabSettingsChanged: (() -> Void)?

    private let hotkeyManager: HotkeyManager
    private let tabSettings = TabSettings()

    private let panelRecorder = ShortcutRecorderButton()
    private let carouselRecorder = ShortcutRecorderButton()
    private let appsRecorder = ShortcutRecorderButton()
    private let appsCheckbox = NSButton(checkboxWithTitle: "On", target: nil, action: nil)
    private let tabsRecorder = ShortcutRecorderButton()
    private let tabsCheckbox = NSButton(checkboxWithTitle: "Show Google Chrome tabs", target: nil, action: nil)
    private let aiCheckbox = NSButton(checkboxWithTitle: "Let AI sort tabs and answer requests (sends titles and addresses)", target: nil, action: nil)
    private lazy var aiRows = AISettingsRows(settings: tabSettings)
    private var grid: NSGridView!
    private let hiddenSitesField = NSTextField()
    private let hiddenSitesNote = NSTextField(labelWithString: "")
    private let dimmingSlider = NSSlider(value: 0.25, minValue: 0, maxValue: 0.8, target: nil, action: nil)

    init(hotkeyManager: HotkeyManager) {
        self.hotkeyManager = hotkeyManager
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 360),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )

        title = "WindowPilot Settings"
        isReleasedWhenClosed = false
        level = .floating
        setupUI()
    }

    func showWindow() {
        refresh()
        aiRows.refresh()
        layoutRows()
        hiddenSitesField.stringValue = tabSettings.hiddenSites.joined(separator: ", ")
        showUnreadableSites([])
        center()
        makeKeyAndOrderFront(nil)
        NSRunningApplication.current.activate(options: .activateIgnoringOtherApps)
    }

    private func refresh() {
        panelRecorder.keyCombo = hotkeyManager.panelCombo
        carouselRecorder.keyCombo = hotkeyManager.carouselCombo
        appsRecorder.keyCombo = hotkeyManager.appsCombo
        appsRecorder.isEnabled = hotkeyManager.isAppsShortcutActive
        appsCheckbox.state = hotkeyManager.isAppsShortcutActive ? .on : .off
        tabsRecorder.keyCombo = hotkeyManager.tabsCombo
        tabsCheckbox.state = tabSettings.isEnabled ? .on : .off
        aiCheckbox.state = tabSettings.isAIEnabled ? .on : .off
        dimmingSlider.doubleValue = tabSettings.dimming
        for control in [tabsRecorder, aiCheckbox] as [NSControl] { control.isEnabled = tabSettings.isEnabled }
        dimmingSlider.isEnabled = tabSettings.isEnabled || hotkeyManager.isAppsShortcutActive
        hiddenSitesField.isEnabled = tabSettings.isEnabled
        aiRows.isEnabled = tabSettings.isEnabled
    }

    /// Shows the rows the chosen AI service needs, keeping the window's top in place.
    private func layoutRows() {
        for (i, isHidden) in aiRows.isHidden.enumerated() { grid.row(at: Self.firstAIRow + i).isHidden = isHidden }
        guard let size = contentView?.fittingSize else { return }
        let top = NSPoint(x: frame.minX, y: frame.maxY)
        setContentSize(size)
        setFrameTopLeftPoint(top)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        performEditShortcut(event) || super.performKeyEquivalent(with: event)
    }

    // MARK: - UI Setup

    private static let firstAIRow = 8

    private func setupUI() {
        connect(panelRecorder) { [hotkeyManager] in hotkeyManager.updatePanel($0) }
        connect(carouselRecorder) { [hotkeyManager] in hotkeyManager.updateCarousel($0) }
        connect(appsRecorder) { [hotkeyManager] in hotkeyManager.updateApps($0) }
        connect(tabsRecorder) { [hotkeyManager] in hotkeyManager.updateTabs($0) }

        appsCheckbox.target = self
        appsCheckbox.action = #selector(appsSettingChanged)
        hiddenSitesField.delegate = self
        for control in [tabsCheckbox, aiCheckbox, dimmingSlider] as [NSControl] {
            control.target = self
            control.action = #selector(tabSettingChanged)
        }
        hiddenSitesField.placeholderString = "example.com, work.example.org"
        hiddenSitesField.widthAnchor.constraint(equalToConstant: 270).isActive = true
        dimmingSlider.widthAnchor.constraint(equalToConstant: 270).isActive = true

        let separator = NSBox()
        separator.boxType = .separator

        grid = NSGridView(views: [
            [label("Window Navigator:"), panelRecorder],
            [label("Window Carousel:"), carouselRecorder],
            [label("App Overview:"), NSStackView(views: [appsRecorder, appsCheckbox])],
            [label("Darken Desktop:"), dimmingSlider],
            [separator],
            [label("Browser Tabs:"), tabsCheckbox],
            [label("Tab Overview:"), tabsRecorder],
            [NSGridCell.emptyContentView, aiCheckbox],
        ] + aiRows.views + [
            [label("Hide From AI:"), hiddenSitesField],
            [NSGridCell.emptyContentView, hiddenSitesNote],
        ])
        aiRows.onLayoutChanged = { [weak self] in self?.layoutRows() }
        grid.rowSpacing = 12
        grid.columnSpacing = 12
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        // A combo box reports its baseline a little too high.
        for (i, row) in aiRows.views.enumerated() where row[1] is NSComboBox {
            grid.row(at: Self.firstAIRow + i).rowAlignment = .none
            grid.row(at: Self.firstAIRow + i).yPlacement = .center
        }
        grid.mergeCells(inHorizontalRange: NSRange(location: 0, length: 2), verticalRange: NSRange(location: 4, length: 1))
        grid.cell(atColumnIndex: 0, rowIndex: 4).xPlacement = .fill
        grid.row(at: grid.numberOfRows - 1).topPadding = -6

        hiddenSitesNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hiddenSitesNote.lineBreakMode = .byTruncatingTail
        hiddenSitesNote.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        showUnreadableSites([])

        let resetButton = NSButton(title: "Reset Shortcuts", target: self, action: #selector(resetDefaults))
        let doneButton = NSButton(title: "Done", target: self, action: #selector(doneAction))
        doneButton.keyEquivalent = "\r"
        let buttons = NSStackView(views: [resetButton, NSView(), doneButton])

        let stack = NSStackView(views: [grid, buttons])
        stack.orientation = .vertical
        stack.spacing = 20
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48).isActive = true
        contentView = stack
        setContentSize(stack.fittingSize)
    }

    private func label(_ text: String) -> NSTextField { NSTextField(labelWithString: text) }

    private func connect(_ recorder: ShortcutRecorderButton, update: @escaping (KeyCombo) -> Void) {
        recorder.widthAnchor.constraint(equalToConstant: 160).isActive = true
        recorder.onRecordingStarted = { [hotkeyManager] in hotkeyManager.pauseAll() }
        recorder.onRecorded = { [hotkeyManager] combo in
            update(combo)
            hotkeyManager.resumeAll()
        }
        recorder.onRecordingCancelled = { [hotkeyManager] in hotkeyManager.resumeAll() }
    }

    @objc private func appsSettingChanged() {
        hotkeyManager.isAppsShortcutActive = appsCheckbox.state == .on
        refresh()
    }

    @objc private func tabSettingChanged() {
        tabSettings.isEnabled = tabsCheckbox.state == .on
        tabSettings.isAIEnabled = aiCheckbox.state == .on
        tabSettings.dimming = dimmingSlider.doubleValue
        refresh()
        onTabSettingsChanged?()
    }

    // Saved with every keystroke: however the window goes away, a site typed
    // here is hidden.
    func controlTextDidChange(_ notification: Notification) { saveHiddenSites() }

    private func saveHiddenSites() {
        let entered = TabSettings.parseSites(hiddenSitesField.stringValue)
        tabSettings.hiddenSites = entered.sites
        showUnreadableSites(entered.unreadable)
    }

    private func showUnreadableSites(_ entries: [String]) {
        if entries.isEmpty {
            hiddenSitesNote.stringValue = "Known mail and banking sites and incognito tabs are already hidden."
            hiddenSitesNote.textColor = .secondaryLabelColor
        } else {
            hiddenSitesNote.stringValue = "Not a site, so not hidden: \(entries.joined(separator: ", "))"
            hiddenSitesNote.textColor = .systemOrange
        }
    }

    @objc private func resetDefaults() {
        hotkeyManager.resetDefaults()
        refresh()
    }

    @objc private func doneAction() { close() }

    override func close() {
        aiRows.stop()
        super.close()
    }
}

// MARK: - ShortcutRecorderButton

/// A button that captures the next key-down event as a shortcut.
/// Click to start recording, press a modifier+key combo to set, Escape to cancel.
private class ShortcutRecorderButton: NSButton {

    var keyCombo: KeyCombo? {
        didSet { updateDisplay() }
    }
    var onRecordingStarted: (() -> Void)?
    var onRecorded: ((KeyCombo) -> Void)?
    var onRecordingCancelled: (() -> Void)?

    private var isRecording = false
    private var eventMonitor: Any?

    init() {
        super.init(frame: .zero)
        bezelStyle = .rounded
        setButtonType(.momentaryPushIn)
        target = self
        action = #selector(toggleRecording)
        updateDisplay()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { stopRecording() }

    // MARK: - Display

    private func updateDisplay() {
        title = isRecording ? "Type shortcut…" : (keyCombo?.description ?? "None")
    }

    // MARK: - Recording

    @objc private func toggleRecording() {
        if isRecording {
            stopRecording()
            updateDisplay()
            onRecordingCancelled?()
        } else {
            startRecording()
        }
    }

    private func startRecording() {
        isRecording = true
        updateDisplay()
        onRecordingStarted?()

        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKey(event)
            return nil // consume the event
        }
    }

    private func handleKey(_ event: NSEvent) {
        stopRecording()

        // Escape cancels
        if event.keyCode == 53 {
            updateDisplay()
            onRecordingCancelled?()
            return
        }

        // Require at least one real modifier (ignore caps lock, numpad, fn)
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        guard !mods.isEmpty else {
            updateDisplay()
            onRecordingCancelled?()
            return
        }

        let combo = KeyCombo(carbonKeyCode: UInt32(event.keyCode), carbonModifiers: mods.carbonFlags)
        keyCombo = combo
        onRecorded?(combo)
    }

    private func stopRecording() {
        isRecording = false
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
    }
}
