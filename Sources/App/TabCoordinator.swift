import AppKit
import WindowPilotCore
import WindowPilotUI

// MARK: - TabCoordinator

/// Runs the tab overview: reads the browser, shows the panel, carries out what
/// the user (or a model's checked plan) asks for.
///
/// Browser and model calls block, so they run on their own queues and report
/// back on main. All state here is main-only.
final class TabCoordinator {

    /// Called at the moment the user picks a page. The returned closure takes
    /// the window to focus once the browser has switched to it; a newer pick
    /// in between makes it a no-op (see AppDelegate.beginFocusRequest).
    private let beginFocus: () -> (WindowInfo) -> Void
    private let settings = TabSettings()
    private let service = TabService()
    private let icons = FaviconReader()
    private let panel = TabOverviewPanel()
    private let browserQueue = DispatchQueue(label: "com.windowpilot.tabs", qos: .userInitiated)

    private var snapshot = TabService.Snapshot(tabs: [], contents: .init())
    private var loadGeneration = 0
    /// Waiting for the newest reload; an overtaken one hands its share on.
    private var afterReload: [() -> Void] = []
    private var iconsByURL: [String: NSImage] = [:]

    private var question: AIClient?
    /// What was said since the overview opened, so "no, the other one" works.
    private var conversation: [String] = []
    private var isSorting = false
    /// Typed before AI was switched on; asked once it is.
    private var pendingRequest: String?
    private var lastQuietSort = Date.distantPast

    var onEnabledChanged: (() -> Void)?
    var onOpenSettings: (() -> Void)?

    init(beginFocus: @escaping () -> (WindowInfo) -> Void) {
        self.beginFocus = beginFocus
        wirePanel()
    }

    // MARK: Showing

    func toggle() {
        if panel.isVisible { panel.dismiss(); return }
        guard settings.isEnabled else { offerTabs(); return }

        conversation = []
        // What was there last time shows at once; the current state replaces it
        // a tenth of a second later.
        panel.show(on: .underPointer, dimming: settings.dimming, isAIEnabled: settings.isAIEnabled)
        if snapshot.tabs.isEmpty { panel.setStatus(.message("Reading tabs…")) }
        // Now or never: it must not go out by itself some other day.
        let request = pendingRequest
        pendingRequest = nil
        reload { [weak self] in
            guard let self else { return }
            self.panel.setStatus(.idle)
            if let request {
                self.ask(request)
            } else {
                self.sortIfStale()
            }
        }
    }

    func dismiss() { panel.dismiss() }

    private func reload(then completion: (() -> Void)? = nil) {
        loadGeneration += 1
        let generation = loadGeneration
        if let completion { afterReload.append(completion) }
        browserQueue.async { [service, icons] in
            let result = Result { try service.snapshot() }
            DispatchQueue.main.async { [weak self] in
                guard let self, generation == self.loadGeneration else { return }
                let completions = self.afterReload
                self.afterReload = []
                switch result {
                case .success(let snapshot):
                    self.apply(snapshot)
                    completions.forEach { $0() }
                case .failure(let error):
                    self.apply(TabService.Snapshot(tabs: [], contents: self.service.store.load()))
                    self.report(error)
                }
            }
            guard let tabs = try? result.get().tabs else { return }
            let images = icons.icons(for: tabs.filter { !$0.isPrivate }.map(\.url)).compactMapValues(NSImage.init(data:))
            DispatchQueue.main.async { [weak self] in
                guard let self, generation == self.loadGeneration else { return }
                self.iconsByURL = images
                self.showIcons()
            }
        }
    }

    private func apply(_ snapshot: TabService.Snapshot) {
        self.snapshot = snapshot
        panel.update(.init(
            groups: snapshot.groups, putAway: snapshot.contents.putAway, closed: snapshot.contents.closed
        ))
        showIcons()
    }

    private func showIcons() {
        var byTab: [String: NSImage] = [:]
        for tab in snapshot.tabs { byTab[tab.id] = iconsByURL[tab.url] }
        panel.setIcons(byTab)
    }

    private func report(_ error: Error) {
        let message = (error as? TabBrowserError)?.message
            ?? (error as? AIFailure)?.message
            ?? (error is TabPrompt.AnswerError ? "The AI's answer made no sense. Try again." : error.localizedDescription)
        if case .notSetUp = error as? AIFailure, panel.isVisible {
            panel.setStatus(.confirm(message, action: "Open Settings") { [weak self] in
                self?.panel.dismiss()
                self?.onOpenSettings?()
            })
            return
        }
        if error as? TabBrowserError == .notAuthorized {
            if panel.isVisible {
                panel.setStatus(.confirm(message, action: "Open Settings") { [weak self] in
                    self?.panel.dismiss()
                    Self.openAutomationSettings()
                })
            } else if Self.askUser("WindowPilot Can't Reach Google Chrome", message, accept: "Open Settings") {
                Self.openAutomationSettings()
            }
        } else if panel.isVisible {
            panel.setStatus(.message(message))
        } else {
            ToastHUD.show(message, duration: 3)
        }
    }

    // MARK: Actions

    private func wirePanel() {
        panel.onOpenTab = { [weak self] tab in self?.go { try $0.show(tab) } }
        panel.onCloseTab = { [weak self] tab in
            self?.change { try $0.close([tab], as: .closed, name: tab.displayTitle) }
        }
        panel.onPutAway = { [weak self] group in
            self?.confirm(.putAway(name: group.name, tabs: group.tabs.filter { !$0.isPrivate }))
        }
        panel.onRestore = { [weak self] set in self?.go { try $0.restore(setID: set.id) } }
        panel.onAsk = { [weak self] request in self?.ask(request) }
        panel.onSort = { [weak self] in self?.sort(isQuiet: false) }
        panel.onCancelWork = { [weak self] in
            self?.question?.cancel()
            self?.panel.setStatus(.idle)
        }
        panel.onDismissed = { [weak self] in
            guard let self else { return }
            // A sort is worth finishing for next time; an unanswered request is not.
            if !self.isSorting { self.question?.cancel() }
        }
    }

    /// Leave the overview for a page.
    private func go(_ action: @escaping (TabService) throws -> WindowInfo?) {
        let focus = beginFocus()
        panel.dismiss()
        browserQueue.async { [service] in
            let result = Result { try action(service) }
            DispatchQueue.main.async { [weak self] in
                switch result {
                case .success(let window?): focus(window)
                // The browser switched, but its window could not be told apart.
                case .success(nil): Self.activateBrowser()
                case .failure(let error): self?.report(error)
                }
            }
        }
    }

    /// Change something and stay in the overview. `next` runs once that has
    /// worked and the overview shows it.
    private func change(
        _ message: String? = nil, then next: (() -> Void)? = nil, _ action: @escaping (TabService) throws -> Void
    ) {
        browserQueue.async { [service] in
            let result = Result { try action(service) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.reload {
                    switch result {
                    case .success:
                        self.panel.setStatus(message.map { .message($0) } ?? .idle)
                        next?()
                    case .failure(let error): self.report(error)
                    }
                }
            }
        }
    }

    private static func activateBrowser() {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome")
            .min { $0.processIdentifier < $1.processIdentifier }?
            .activate(options: .activateIgnoringOtherApps)
    }

    // MARK: Plans

    private func carryOut(_ plan: TabPlan) {
        // Arranging comes first and leaving last, whatever order they came in.
        let groups = plan.steps.flatMap { step -> [TabGroup] in
            if case .group(let groups) = step { return groups } else { return [] }
        }
        let rest = plan.steps.filter { if case .group = $0 { return false } else { return true } }

        guard !groups.isEmpty else { carryOut(rest, message: plan.message); return }
        browserQueue.async { [service] in
            let result = Result { try service.remember(groups.map { ($0.name, $0.tabs) }) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if case .failure(let error) = result { self.report(error); return }
                self.reload { self.carryOut(rest, message: plan.message) }
            }
        }
    }

    private func carryOut(_ steps: [TabPlan.Step], message: String) {
        guard panel.isVisible else { return }
        if let question = steps.first(where: \.needsConfirmation) {
            confirm(question, then: steps.filter { $0 != question })
            return
        }
        for step in steps {
            switch step {
            case .switchTo(let tab): go { try $0.show(tab) }; return
            case .open(let url, _): go { try $0.open(url).window }; return
            case .restore(let set): go { try $0.restore(setID: set.id) }; return
            case .show(let tabs): panel.mark(tabs)
            case .group, .putAway, .close: break
            }
        }
        panel.setStatus(message.isEmpty ? .idle : .message(message))
    }

    private func confirm(_ step: TabPlan.Step, then rest: [TabPlan.Step] = []) {
        func pages(_ count: Int) -> String { count == 1 ? "1 page" : "\(count) pages" }
        func proceed(_ done: String, _ action: @escaping (TabService) throws -> Void) -> () -> Void {
            { [weak self] in
                self?.panel.mark([])
                self?.panel.setStatus(.working("Closing…"))
                let next = rest.isEmpty ? nil : { [weak self] () -> Void in self?.carryOut(rest, message: done) }
                self?.change(done, then: next, action)
            }
        }
        switch step {
        case .putAway(let name, let tabs) where !tabs.isEmpty:
            panel.mark(tabs)
            panel.setStatus(.confirm(
                "Save \(pages(tabs.count)) as “\(name)” and close \(tabs.count == 1 ? "it" : "them")?", action: "Put Away",
                onConfirm: proceed("Put away “\(name)”. Reopen it from the bar below.") {
                    try $0.close(tabs, as: .putAway, name: name)
                }
            ))
        case .close(let tabs) where !tabs.isEmpty:
            panel.mark(tabs)
            panel.setStatus(.confirm(
                "Close \(pages(tabs.count))?", action: "Close",
                onConfirm: proceed("Closed \(pages(tabs.count)).") {
                    try $0.close(tabs, as: .closed, name: tabs.count == 1 ? tabs[0].displayTitle : "Closed together")
                }
            ))
        case .open(let url, _):
            panel.setStatus(.confirm("Open \(TabAddress(url).spelledOut)?", action: "Open") { [weak self] in
                self?.go { try $0.open(url).window }
            })
        default:
            break
        }
    }

    // MARK: Asking the AI

    private func ask(_ request: String) {
        guard settings.isAIEnabled else { offerAI(request: request); return }
        let prompt = TabPrompt.ask(request, snapshot: snapshot, settings: settings, earlier: conversation)
        run(prompt, status: "Asking AI…", isSort: false) { [weak self] plan in
            guard let self, self.panel.isVisible else { return }
            self.conversation += ["They said: \(request)", "You answered: \(plan.message)"]
            self.carryOut(plan)
        }
    }

    /// - Parameter isQuiet: keep what is on screen and use the result next time.
    private func sort(isQuiet: Bool) {
        guard settings.isAIEnabled else {
            if !isQuiet { offerAI(request: nil) }
            return
        }
        let prompt = TabPrompt.sort(snapshot: snapshot, settings: settings)
        guard !prompt.isEmpty else {
            if !isQuiet { panel.setStatus(.message("Nothing here that the AI may see.")) }
            return
        }
        let status = isQuiet ? nil : "Sorting \(snapshot.tabs.count - prompt.hiddenCount) tabs…"
        run(prompt, status: status, isSort: true) { [weak self] plan in
            guard let self else { return }
            let groups = plan.steps.flatMap { step -> [TabGroup] in
                if case .group(let groups) = step { return groups } else { return [] }
            }
            guard !groups.isEmpty else { if !isQuiet { self.report(TabPrompt.AnswerError.unreadable) }; return }
            self.browserQueue.async { [service = self.service] in
                let result = Result { try service.remember(groups.map { ($0.name, $0.tabs) }, replacing: true) }
                DispatchQueue.main.async {
                    if case .failure(let error) = result { self.report(error); return }
                    if !isQuiet { self.reload { self.panel.setStatus(.idle) } }
                }
            }
        }
    }

    /// The first time, sort in view of the user. Later, once a few pages have
    /// no place in the arrangement, refresh it quietly: boxes must not move
    /// while someone is reaching for one.
    private func sortIfStale() {
        guard settings.isAIEnabled, question == nil else { return }
        let visible = snapshot.tabs.filter(settings.modelMaySee)
        if snapshot.contents.grouping.isEmpty {
            if visible.count >= 4 { sort(isQuiet: false) }
        } else if TabGrouper.unplaced(visible, in: snapshot.contents.grouping).count >= 4,
                  Date().timeIntervalSince(lastQuietSort) > 600 {
            lastQuietSort = Date()
            sort(isQuiet: true)
        }
    }

    private func run(
        _ prompt: TabPrompt, status: String?, isSort: Bool, then handle: @escaping (TabPlan) -> Void
    ) {
        question?.cancel()
        isSorting = isSort
        let client: AIClient
        do { client = try settings.aiClient() } catch {
            question = nil
            isSorting = false
            if status != nil { report(error) }
            return
        }
        question = client
        if let status { panel.setStatus(.working(status)) }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                try prompt.plan(from: client.ask(prompt.text, systemPrompt: TabPrompt.systemPrompt))
            }
            DispatchQueue.main.async { [weak self] in
                // A newer question has replaced this one.
                guard let self, self.question === client else { return }
                self.question = nil
                self.isSorting = false
                switch result {
                case .success(let plan): handle(plan)
                case .failure(AIFailure.cancelled): break
                case .failure(let error): if status != nil { self.report(error) }
                }
            }
        }
    }

    // MARK: Turning it on

    private func offerTabs() {
        guard Self.askUser(
            "Show Your Browser Tabs?",
            """
            The tab overview lists the pages open in Google Chrome, grouped, over your desktop. \
            macOS will ask whether WindowPilot may control Google Chrome; it needs that to read, \
            switch and close tabs.

            Titles, addresses and icons are read on this Mac and stay here.
            """,
            accept: "Turn On"
        ) else { return }
        // Settle the system's question before the overview covers the screen.
        browserQueue.async { [service] in
            let result = Result { try service.browser.requestPermission() }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if case .failure(let error) = result { self.report(error); return }
                self.settings.isEnabled = true
                self.onEnabledChanged?()
                self.toggle()
            }
        }
    }

    private func offerAI(request: String?) {
        if settings.aiService == .claudeCode, ClaudeCommand.locate() == nil {
            report(AIFailure.notSetUp("Choose an AI in Settings to sort tabs and answer requests."))
            return
        }
        panel.dismiss()
        let destination = settings.aiDestination
        let answer = Self.ask(
            "Let AI Help With Tabs?",
            """
            AI can sort your tabs into groups and act on requests in your own words. \
            \(settings.aiService == .claudeCode
                ? "It uses Claude Code on this Mac, with your account."
                : "It uses \(destination), as chosen in Settings.") \
            Settings also has other services.

            Page titles and addresses (without anything after “?”) are sent to \(destination). Incognito \
            tabs and the mail and banking sites WindowPilot knows are not. It cannot know them all: list \
            any other private site in Settings first. The AI only suggests, and nothing is closed \
            until you confirm.
            """,
            buttons: ["Turn On", "Not Now", "Open Settings"]
        )
        switch answer {
        case .alertFirstButtonReturn:
            settings.isAIEnabled = true
            pendingRequest = request
            toggle()
        case .alertThirdButtonReturn: onOpenSettings?()
        default: break
        }
    }

    private static func openAutomationSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
    }

    private static func askUser(_ title: String, _ text: String, accept: String) -> Bool {
        ask(title, text, buttons: [accept, "Not Now"]) == .alertFirstButtonReturn
    }

    private static func ask(_ title: String, _ text: String, buttons: [String]) -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        buttons.forEach { alert.addButton(withTitle: $0) }
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal()
    }
}
