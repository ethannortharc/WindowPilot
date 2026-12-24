import ApplicationServices
import Darwin
import Foundation

// MARK: - TabBrowser

/// The browser operations the tab feature needs. ChromeBridge is the real one;
/// tests substitute their own.
public protocol TabBrowser {
    /// Ask the system for permission to control the browser, waiting for the
    /// user's answer the first time.
    func requestPermission() throws
    func tabs() throws -> [BrowserTab]
    /// Make `tab` the one its window shows, and that window the browser's front one.
    func activate(_ tab: BrowserTab) throws
    func close(_ tab: BrowserTab) throws
    /// Open `url` in a window (the front normal one when nil or gone). Returns
    /// the window's ID.
    @discardableResult
    func open(url: String, inWindow windowID: String?) throws -> String
    /// The system window showing the browser window `windowID`.
    func systemWindow(for windowID: String, title: String) throws -> WindowInfo?
}

// MARK: - TabBrowserError

public enum TabBrowserError: Error, Equatable {
    case notRunning
    /// The user has not allowed (or has denied) controlling the browser.
    case notAuthorized
    case timedOut
    /// The tab or window no longer exists.
    case gone
    case isWebApp
    /// The tab shows another page than the one that was asked about.
    case changed
    case notWeb
    case failed(Int)

    init(status: Int) {
        switch status {
        case -1743, -1744: self = .notAuthorized
        case -600, -609: self = .notRunning
        case -1712: self = .timedOut
        case -1728, -1719: self = .gone
        default: self = .failed(status)
        }
    }

    public var message: String {
        switch self {
        case .notRunning: return "Google Chrome isn't running."
        case .notAuthorized:
            return "Allow control of Google Chrome in System Settings → Privacy & Security → Automation."
        case .timedOut: return "Google Chrome didn't answer. Try again."
        case .gone: return "That tab is no longer open."
        case .isWebApp: return "That page is an installed app. Quit it yourself if you want it closed."
        case .changed: return "A page changed in the meantime, so nothing was closed. Look again."
        case .notWeb: return "Only web addresses can be opened."
        case .failed(let status): return "Google Chrome reported an error (\(status))."
        }
    }
}

// MARK: - ChromeBridge

/// Google Chrome over Apple Events.
///
/// Events are addressed to a process ID, not to the application by name: test
/// tools (Playwright and friends) run extra Chrome processes, and "tell
/// application Google Chrome" may reach one of those instead of the user's.
///
/// Whole columns are read at once ("title of every tab of every window"), one
/// event per property. That is ~17ms each regardless of tab count; asking tab
/// by tab would cost that much per tab.
///
/// Calls block (the first one until the user answers the system's permission
/// prompt), so use this off the main thread.
public final class ChromeBridge: TabBrowser {

    private typealias Descriptor = NSAppleEventDescriptor

    /// Set to a Chrome `--user-data-dir` to talk to that instance instead of
    /// the user's. For tests and demos.
    public static let dataDirectoryVariable = "WINDOWPILOT_CHROME_DATA_DIR"

    private let dataDirectory: String?

    public init(dataDirectory: String? = ProcessInfo.processInfo.environment[ChromeBridge.dataDirectoryVariable]) {
        self.dataDirectory = dataDirectory
    }

    // MARK: TabBrowser

    public func requestPermission() throws {
        let target = Descriptor(processIdentifier: try processID())
        let status = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true)
        guard status == noErr else { throw TabBrowserError(status: Int(status)) }
    }

    public func tabs() throws -> [BrowserTab] {
        let pid = try processID()
        // Columns come from separate events; a tab opened or closed in between
        // shows up as columns of different shapes. Read again when that happens.
        for _ in 0..<4 {
            let everyTab = Self.every("CrTb", of: Self.everyWindow)
            let windows = try windows(pid)
            guard !windows.isEmpty else { return [] }
            let active = try strings(Self.property("acTI", of: Self.everyWindow), pid)
            let ids = try table(Self.property("ID  ", of: everyTab), pid)
            let titles = try table(Self.property("pnam", of: everyTab), pid)
            let urls = try table(Self.property("URL ", of: everyTab), pid)
            let idsAgain = try table(Self.property("ID  ", of: everyTab), pid)
            // Windows are listed front to back: switching between two of them
            // would hand one's tabs, and its being incognito, to the other.
            let windowsAgain = try strings(Self.property("ID  ", of: Self.everyWindow), pid)

            guard ids == idsAgain, windowsAgain == windows.map(\.id),
                  ids.count == windows.count, active.count == windows.count,
                  titles.map(\.count) == ids.map(\.count), urls.map(\.count) == ids.map(\.count)
            else { continue }

            return windows.indices.flatMap { w in
                ids[w].indices.map { t in
                    BrowserTab(
                        id: ids[w][t], windowID: windows[w].id, index: t + 1,
                        title: titles[w][t], url: urls[w][t],
                        isActive: Int(active[w]) == t + 1, isPrivate: windows[w].isPrivate,
                        isWebApp: windows[w].isWebApp
                    )
                }
            }
        }
        throw TabBrowserError.timedOut
    }

    public func activate(_ tab: BrowserTab) throws {
        let pid = try processID()
        let window = Self.object("cwin", id: tab.windowID)
        // Its position may have changed since it was listed; its ID has not.
        let ids = try strings(Self.property("ID  ", of: Self.every("CrTb", of: window)), pid)
        guard let position = ids.firstIndex(of: tab.id) else { throw TabBrowserError.gone }
        try set("acTI", of: window, to: Descriptor(int32: Int32(position + 1)), pid)
        if try strings(Self.property("pmnd", of: window), pid).first == "true" {
            try set("pmnd", of: window, to: Descriptor(boolean: false), pid)
        }
        try set("pidx", of: window, to: Descriptor(int32: 1), pid)
    }

    public func close(_ tab: BrowserTab) throws {
        let target = Self.object("CrTb", id: tab.id, of: Self.object("cwin", id: tab.windowID))
        try send("core", "clos", ["----": target], try processID())
    }

    @discardableResult
    public func open(url: String, inWindow windowID: String?) throws -> String {
        let pid = try processID()
        let normal = try windows(pid).filter { !$0.isPrivate && !$0.isWebApp }.map(\.id)

        if let target = windowID.flatMap({ normal.contains($0) ? $0 : nil }) ?? normal.first {
            let properties = Descriptor.record()
            properties.setDescriptor(Descriptor(string: url), forKeyword: Self.code("URL "))
            let end = Descriptor.record()
            end.setDescriptor(Self.object("cwin", id: target), forKeyword: Self.code("kobj"))
            end.setDescriptor(Descriptor(enumCode: Self.code("end ")), forKeyword: Self.code("kpos"))
            guard let place = end.coerce(toDescriptorType: Self.code("insl")) else { throw TabBrowserError.failed(-1700) }
            try send("core", "crel", [
                "kocl": Descriptor(typeCode: Self.code("CrTb")), "insh": place, "prdt": properties,
            ], pid)
            return target
        }

        try send("core", "crel", ["kocl": Descriptor(typeCode: Self.code("cwin"))], pid)
        guard let created = try strings(Self.property("ID  ", of: Self.everyWindow), pid).first else {
            throw TabBrowserError.gone
        }
        let window = Self.object("cwin", id: created)
        try set("URL ", of: Self.property("acTa", of: window), to: Descriptor(string: url), pid)
        return created
    }

    public func systemWindow(for windowID: String, title: String) throws -> WindowInfo? {
        let pid = try processID()
        let reply = try send("core", "getd", ["----": Self.property("pbnd", of: Self.object("cwin", id: windowID))], pid)
        guard let bounds = reply.flatMap(Self.rectangle) else { return nil }
        var owner = pid
        if try windows(pid).first(where: { $0.id == windowID })?.isWebApp == true {
            let url = try strings(Self.property("URL ", of: Self.property("acTa", of: Self.object("cwin", id: windowID))), pid).first
            guard let app = Self.webAppProcess(showing: TabAddress(url ?? "")) else { return nil }
            owner = app
        }
        return Self.match(
            bounds: bounds, title: title, pid: owner,
            onScreen: WindowSnapshot.onScreenWindows(), all: WindowSnapshot.allWindows()
        )
    }

    /// Chrome's window IDs are its own, so the system window is recognized by
    /// where it is. Several windows can share a frame (maximized ones do): then
    /// the title decides, then stacking order, since the window was just
    /// brought to the front.
    static func match(
        bounds: CGRect, title: String, pid: Int32,
        onScreen: [WindowSnapshotEntry], all: [WindowSnapshotEntry]
    ) -> WindowInfo? {
        func candidates(_ entries: [WindowSnapshotEntry]) -> [WindowSnapshotEntry] {
            entries.filter {
                $0.pid == pid && $0.layer == 0
                    && abs($0.bounds.minX - bounds.minX) <= 2 && abs($0.bounds.minY - bounds.minY) <= 2
                    && abs($0.bounds.width - bounds.width) <= 2 && abs($0.bounds.height - bounds.height) <= 2
            }
        }
        let found = candidates(onScreen) + candidates(all)
        let best = found.first { !title.isEmpty && $0.title.hasPrefix(title) } ?? found.first
        return best.map { WindowInfo(id: $0.id, ownerPID: $0.pid, title: $0.title, bounds: $0.bounds) }
    }

    /// Chrome's windows, front to back.
    ///
    /// Chrome does not say which are installed web apps. What gives them away is
    /// that another process draws them, so Chrome's own (stand-in) window has no
    /// name and cannot be closed by its title bar.
    private func windows(_ pid: pid_t) throws -> [(id: String, isPrivate: Bool, isWebApp: Bool)] {
        for _ in 0..<4 {
            let ids = try strings(Self.property("ID  ", of: Self.everyWindow), pid)
            guard !ids.isEmpty else { return [] }
            let modes = try strings(Self.property("mode", of: Self.everyWindow), pid)
            let closeable = try strings(Self.property("hclb", of: Self.everyWindow), pid)
            let names = try strings(Self.property("pnam", of: Self.everyWindow), pid)
            guard try strings(Self.property("ID  ", of: Self.everyWindow), pid) == ids,
                  [modes.count, closeable.count, names.count].allSatisfy({ $0 == ids.count })
            else { continue }
            return ids.indices.map {
                (ids[$0], modes[$0] == "incognito", closeable[$0] == "false" && names[$0].isEmpty)
            }
        }
        throw TabBrowserError.timedOut
    }

    // MARK: Process

    /// The user's Chrome: the main process that was not started on a data
    /// directory of its own and has a window server presence.
    private func processID() throws -> pid_t {
        let chrome = Self.processes(running: "/Google Chrome.app/Contents/MacOS/Google Chrome").first {
            Self.accepts(arguments: Self.arguments(of: $0.pid), dataDirectory: dataDirectory)
        }
        guard let chrome else { throw TabBrowserError.notRunning }
        return chrome.pid
    }

    /// An installed web app draws its window in a small process of its own,
    /// started from a bundle that names the app's address.
    private static func webAppProcess(showing address: TabAddress) -> pid_t? {
        let loader = "/Contents/MacOS/app_mode_loader"
        return processes(running: loader).first { process in
            let plist = URL(fileURLWithPath: String(process.path.dropLast(loader.count)))
                .appendingPathComponent("Contents/Info.plist")
            let start = NSDictionary(contentsOf: plist)?["CrAppModeShortcutURL"] as? String
            return start.map { TabAddress($0).host } == address.host
        }?.pid
    }

    /// Running processes whose executable path ends in `suffix`, oldest first.
    private static func processes(running suffix: String) -> [(pid: pid_t, path: String)] {
        var pids = [pid_t](repeating: 0, count: 8192)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        return pids.prefix(max(0, count)).sorted().compactMap { pid in
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
            guard pid > 0, proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
            let path = String(cString: buffer)
            return path.hasSuffix(suffix) ? (pid, path) : nil
        }
    }

    static func accepts(arguments: [String], dataDirectory: String?) -> Bool {
        let own = arguments.first { $0.hasPrefix("--user-data-dir=") }.map { String($0.dropFirst(16)) }
        if let dataDirectory { return own == dataDirectory }
        return own == nil && !arguments.contains { $0.hasPrefix("--headless") }
    }

    private static func arguments(of pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return [] }
        // Layout: argc, executable path, padding NULs, then argc NUL-terminated strings.
        let argc = buffer.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        var i = 4
        while i < size, buffer[i] != 0 { i += 1 }
        while i < size, buffer[i] == 0 { i += 1 }
        var result: [String] = []
        while i < size, result.count < argc {
            let end = buffer[i..<size].firstIndex(of: 0) ?? size
            result.append(String(decoding: buffer[i..<end], as: UTF8.self))
            i = end + 1
        }
        return result
    }

    // MARK: Apple Events

    @discardableResult
    private func send(
        _ eventClass: String, _ eventID: String, _ parameters: [String: NSAppleEventDescriptor], _ pid: pid_t
    ) throws -> NSAppleEventDescriptor? {
        let event = Descriptor(
            eventClass: Self.code(eventClass), eventID: Self.code(eventID),
            targetDescriptor: Descriptor(processIdentifier: pid),
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
        )
        for (key, value) in parameters { event.setParam(value, forKeyword: Self.code(key)) }
        let reply: Descriptor
        do {
            reply = try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 10)
        } catch {
            throw TabBrowserError(status: (error as NSError).code)
        }
        if let status = reply.paramDescriptor(forKeyword: Self.code("errn"))?.int32Value, status != 0 {
            throw TabBrowserError(status: Int(status))
        }
        return reply.paramDescriptor(forKeyword: Self.code("----"))
    }

    private func set(_ property: String, of object: NSAppleEventDescriptor, to value: NSAppleEventDescriptor, _ pid: pid_t) throws {
        try send("core", "setd", ["----": Self.property(property, of: object), "data": value], pid)
    }

    private func strings(_ specifier: NSAppleEventDescriptor, _ pid: pid_t) throws -> [String] {
        Self.strings(in: try send("core", "getd", ["----": specifier], pid))
    }

    private func table(_ specifier: NSAppleEventDescriptor, _ pid: pid_t) throws -> [[String]] {
        guard let reply = try send("core", "getd", ["----": specifier], pid), reply.numberOfItems > 0 else { return [] }
        return (1...reply.numberOfItems).map { Self.strings(in: reply.atIndex($0)) }
    }

    private static func strings(in descriptor: NSAppleEventDescriptor?) -> [String] {
        guard let descriptor else { return [] }
        func text(_ d: NSAppleEventDescriptor?) -> String {
            guard let d else { return "" }
            switch d.descriptorType {
            case code("true"): return "true"
            case code("fals"): return "false"
            case code("bool"): return d.booleanValue ? "true" : "false"
            default: return d.stringValue ?? ""
            }
        }
        guard descriptor.descriptorType == code("list") else { return [text(descriptor)] }
        guard descriptor.numberOfItems > 0 else { return [] }
        return (1...descriptor.numberOfItems).map { text(descriptor.atIndex($0)) }
    }

    /// QuickDraw rectangle: top, left, bottom, right as 16-bit integers.
    private static func rectangle(_ descriptor: NSAppleEventDescriptor) -> CGRect? {
        guard let data = descriptor.coerce(toDescriptorType: code("qdrt"))?.data, data.count >= 8 else { return nil }
        let v = data.withUnsafeBytes { raw in (0..<4).map { CGFloat(raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) } }
        return CGRect(x: v[1], y: v[0], width: v[3] - v[1], height: v[2] - v[0])
    }

    // MARK: Object specifiers

    private static var everyWindow: NSAppleEventDescriptor { every("cwin", of: Descriptor.null()) }

    private static func property(_ name: String, of object: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        specifier(want: "prop", form: "prop", data: Descriptor(typeCode: code(name)), from: object)
    }

    private static func every(_ type: String, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        var all = code("all ")
        return specifier(
            want: type, form: "indx",
            data: Descriptor(descriptorType: code("abso"), bytes: &all, length: 4)!, from: container
        )
    }

    private static func object(
        _ type: String, id: String, of container: NSAppleEventDescriptor = .null()
    ) -> NSAppleEventDescriptor {
        specifier(want: type, form: "ID  ", data: Descriptor(string: id), from: container)
    }

    private static func specifier(
        want: String, form: String, data: NSAppleEventDescriptor, from: NSAppleEventDescriptor
    ) -> NSAppleEventDescriptor {
        let record = Descriptor.record()
        record.setDescriptor(Descriptor(typeCode: code(want)), forKeyword: code("want"))
        record.setDescriptor(Descriptor(enumCode: code(form)), forKeyword: code("form"))
        record.setDescriptor(data, forKeyword: code("seld"))
        record.setDescriptor(from, forKeyword: code("from"))
        // A record always coerces to an object specifier.
        return record.coerce(toDescriptorType: code("obj "))!
    }

    private static func code(_ s: String) -> FourCharCode {
        s.utf8.reduce(0) { $0 << 8 | FourCharCode($1) }
    }
}
