import AppKit
import WindowPilotCore

// MARK: - AISettingsRows

/// The part of the settings window where the user chooses who does the
/// thinking. Everything is saved as it is typed.
final class AISettingsRows: NSObject, NSComboBoxDelegate {

    /// Rows came or went.
    var onLayoutChanged: (() -> Void)?

    private let settings: TabSettings
    private let servicePopup = NSPopUpButton()
    private let addressBox = NSComboBox()
    private let keyField = NSSecureTextField()
    private let modelBox = NSComboBox()
    private let checkButton = NSButton(title: "Check", target: nil, action: nil)
    private let checkNote = NSTextField(wrappingLabelWithString: "")

    /// Asked for the list of models; stays until the list would be another.
    private var lister: APIClient?
    /// Trying the current choice.
    private var checker: AIClient?

    init(settings: TabSettings) {
        self.settings = settings
        super.init()
        servicePopup.addItems(withTitles: AIService.allCases.map(\.name))
        servicePopup.target = self
        servicePopup.action = #selector(serviceChanged)
        checkButton.target = self
        checkButton.action = #selector(check)
        for field in [addressBox, keyField, modelBox] {
            field.delegate = self
            field.widthAnchor.constraint(equalToConstant: 270).isActive = true
        }
        modelBox.placeholderString = "Choose or type a model"
        modelBox.completes = true
        checkNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        checkNote.isSelectable = false
        checkNote.maximumNumberOfLines = 2
        checkNote.widthAnchor.constraint(equalToConstant: 340).isActive = true
        checkNote.preferredMaxLayoutWidth = 340
    }

    /// Label and control, row by row.
    lazy var views: [[NSView]] = [
        ("AI Service:", servicePopup), ("Address:", addressBox), ("API Key:", keyField), ("Model:", modelBox),
        ("", NSStackView(views: [checkButton, checkNote])),
    ].map { title, control in [NSTextField(labelWithString: title), control] }

    /// Which of `views` the current service has no use for.
    var isHidden: [Bool] {
        let isCommand = settings.aiService == .claudeCode
        return [false, isCommand, isCommand, false, false]
    }

    func refresh() {
        let service = settings.aiService
        servicePopup.selectItem(at: AIService.allCases.firstIndex(of: service) ?? 0)
        addressBox.removeAllItems()
        addressBox.addItems(withObjectValues: service.knownAddresses)
        addressBox.stringValue = settings.aiAddress
        modelBox.stringValue = settings.aiModel
        showKey()
        forgetModels()
        changed()
    }

    /// Before AI is on, too: whose it is should be settled first.
    var isEnabled = true {
        didSet {
            for control in [servicePopup, addressBox, keyField, modelBox, checkButton] as [NSControl] { control.isEnabled = isEnabled }
        }
    }

    /// The window is closing.
    func stop() {
        forgetModels()
        changed()
    }

    private var address: APIAddress? { try? APIAddress(addressBox.stringValue, for: settings.aiService) }

    private func showKey() {
        guard settings.aiService != .claudeCode else { return }
        keyField.stringValue = address.map { APIKeys.read($0.origin) } ?? ""
        keyField.placeholderString = address?.isLocal == true ? "Usually not needed on your own network" : "Kept in your Keychain"
    }

    private func showModels(_ names: [String]) {
        modelBox.removeAllItems()
        modelBox.addItems(withObjectValues: names)
        modelBox.numberOfVisibleItems = min(12, max(1, names.count))
    }

    private func note(_ text: String, _ color: NSColor = .secondaryLabelColor) {
        checkNote.stringValue = text
        checkNote.textColor = color
        checkNote.toolTip = text
        onLayoutChanged?()
    }

    private func changed() {
        checker?.cancel()
        checker = nil
        note("Asks about three made-up pages.")
    }

    // MARK: Changes

    @objc private func serviceChanged() {
        settings.aiService = AIService.allCases[servicePopup.indexOfSelectedItem]
        refresh()
        onLayoutChanged?()
        loadModels()
    }

    func controlTextDidChange(_ notification: Notification) { save(notification.object as? NSTextField) }

    func comboBoxSelectionDidChange(_ notification: Notification) {
        // The text follows only after this call.
        guard let box = notification.object as? NSComboBox, let chosen = box.objectValueOfSelectedItem as? String else { return }
        box.stringValue = chosen
        save(box)
        if box === addressBox { loadModels() }
    }

    private func save(_ field: NSTextField?) {
        switch field {
        case addressBox:
            settings.aiAddress = addressBox.stringValue
            // Each address has its own key, so none ends up at the wrong one.
            showKey()
            forgetModels()
        case keyField:
            guard let address else { note("Enter the address first.", .systemOrange); return }
            let key = keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            forgetModels()
            changed()
            if !APIKeys.save(key, for: address.origin) { note("The Keychain did not take the key.", .systemOrange) }
            return
        case modelBox:
            settings.aiModel = modelBox.stringValue
        default: return
        }
        changed()
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, field === addressBox || field === keyField else { return }
        loadModels()
    }

    func comboBoxWillPopUp(_ notification: Notification) {
        if notification.object as? NSComboBox === modelBox { loadModels() }
    }

    private func forgetModels() {
        lister?.cancel()
        lister = nil
        showModels(settings.aiService.knownModels)
    }

    /// Fills the list of models. Says nothing if it cannot: any model can be
    /// typed, and Check tells what is wrong.
    private func loadModels() {
        guard lister == nil, settings.aiService != .claudeCode, let client = (try? settings.aiClient()) as? APIClient else { return }
        lister = client
        DispatchQueue.global(qos: .userInitiated).async {
            let names = (try? client.models()) ?? []
            DispatchQueue.main.async { [weak self] in
                guard let self, self.lister === client else { return }
                if names.isEmpty { self.lister = nil } else { self.showModels(names) }
            }
        }
    }

    // MARK: Check

    @objc private func check() {
        changed()
        let client: AIClient
        do { client = try settings.aiClient() } catch { return show(error) }
        checker = client
        note("Asking…")
        let start = Date()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try TabPrompt.check(client) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.checker === client else { return }
                self.checker = nil
                switch result {
                case .success(true): self.note(String(format: "Works. Answered in %.1f s.", Date().timeIntervalSince(start)), .systemGreen)
                case .success(false): self.note("It answered, but not as asked. Try another model.", .systemOrange)
                case .failure(let error): self.show(error)
                }
            }
        }
    }

    private func show(_ error: Error) { note((error as? AIFailure)?.message ?? error.localizedDescription, .systemOrange) }
}
