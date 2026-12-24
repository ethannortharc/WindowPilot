import Foundation

// MARK: - Saved pages

public struct SavedTab: Codable, Equatable {
    public let title: String
    public let url: String
    /// Window it was closed in. Lets a restore return to the same browser
    /// profile while that window is still open.
    public let windowID: String?

    public init(title: String, url: String, windowID: String? = nil) {
        self.title = title
        self.url = url
        self.windowID = windowID
    }

    public init(_ tab: BrowserTab) {
        self.init(title: tab.displayTitle, url: tab.url, windowID: tab.windowID)
    }
}

/// Pages that were closed together and can be opened together.
public struct SavedSet: Codable, Equatable, Identifiable {
    public enum Kind: String, Codable {
        /// Put away on purpose, under a name. Kept until restored or deleted.
        case putAway
        /// Just closed. A bounded history.
        case closed
    }

    public let id: String
    public let kind: Kind
    public let name: String
    public let date: Date
    public var tabs: [SavedTab]

    public init(id: String = UUID().uuidString, kind: Kind, name: String, date: Date = Date(), tabs: [SavedTab]) {
        self.id = id
        self.kind = kind
        self.name = name
        self.date = date
        self.tabs = tabs
    }
}

// MARK: - TabStore

/// What the tab feature remembers, in one JSON file only the user can read.
///
/// The app and the CLI both write here, so every change is a read-modify-write
/// under an advisory file lock. A file that cannot be parsed is moved aside,
/// never overwritten: it may hold the only copy of pages already closed.
public final class TabStore {

    public struct Contents: Codable, Equatable {
        public var grouping = TabGrouping()
        public var sets: [SavedSet] = []

        public init() {}

        public var putAway: [SavedSet] { sets.filter { $0.kind == .putAway } }
        public var closed: [SavedSet] { sets.filter { $0.kind == .closed } }
    }

    public static let closedLimit = 100

    private let fileURL: URL

    public init(fileURL: URL) { self.fileURL = fileURL }

    public static func defaultFileURL() -> URL {
        // A test browser keeps its memory with itself, apart from the user's.
        if let own = ProcessInfo.processInfo.environment[ChromeBridge.dataDirectoryVariable] {
            return URL(fileURLWithPath: own).appendingPathComponent("windowpilot-tabs.json")
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WindowPilot/tabs.json")
    }

    public func load() -> Contents {
        (try? withLock { try read() }) ?? Contents()
    }

    @discardableResult
    public func update(_ change: (inout Contents) -> Void) throws -> Contents {
        try withLock {
            var contents = try read()
            change(&contents)
            var closedSeen = 0
            contents.sets = contents.sets.reversed().filter { set in
                guard set.kind == .closed else { return true }
                closedSeen += 1
                return closedSeen <= Self.closedLimit
            }.reversed()
            let data = try Self.encoder.encode(contents)
            try data.write(to: fileURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            return contents
        }
    }

    // MARK: Private

    private func read() throws -> Contents {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return Contents() }
        let data = try Data(contentsOf: fileURL)
        do {
            return try Self.decoder.decode(Contents.self, from: data)
        } catch {
            let aside = fileURL.deletingPathExtension()
                .appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try FileManager.default.moveItem(at: fileURL, to: aside)
            print("[WP] TabStore: unreadable file moved to \(aside.path)")
            return Contents()
        }
    }

    private func withLock<T>(_ body: () throws -> T) throws -> T {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let lock = open(fileURL.path + ".lock", O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { Darwin.close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw CocoaError(.fileLocking) }
        defer { flock(lock, LOCK_UN) }
        return try body()
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
