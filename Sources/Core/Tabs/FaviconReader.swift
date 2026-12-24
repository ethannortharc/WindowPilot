import Foundation
import SQLite3

// MARK: - FaviconReader

/// Site icons from Chrome's own local icon cache. Nothing is downloaded: asking
/// a site (or an icon service) for its icon would tell it which pages are open.
///
/// The database belongs to a running browser, so it is opened read-only and
/// `immutable` (no locks taken). A read that races a write can fail or miss an
/// icon; the caller then shows a letter instead.
public final class FaviconReader {

    private let dataDirectory: URL

    public init(dataDirectory: URL = FaviconReader.defaultDataDirectory()) {
        self.dataDirectory = dataDirectory
    }

    /// One per Chrome profile.
    private var databases: [URL] {
        let profiles = (try? FileManager.default.contentsOfDirectory(
            at: dataDirectory, includingPropertiesForKeys: nil
        )) ?? []
        return profiles
            .filter { $0.lastPathComponent == "Default" || $0.lastPathComponent.hasPrefix("Profile ") }
            .map { $0.appendingPathComponent("Favicons") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    public static func defaultDataDirectory() -> URL {
        if let own = ProcessInfo.processInfo.environment[ChromeBridge.dataDirectoryVariable] {
            return URL(fileURLWithPath: own)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Google/Chrome")
    }

    /// PNG data by page address, for the pages that have an icon: the page's
    /// own, or that of any other page on the same host.
    public func icons(for urls: [String]) -> [String: Data] {
        var found: [String: Data] = [:]
        var byHost: [String: Data] = [:]
        for database in databases {
            var handle: OpaquePointer?
            let path = database.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? database.path
            guard sqlite3_open_v2("file:\(path)?immutable=1", &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK
            else { sqlite3_close(handle); continue }
            defer { sqlite3_close(handle) }

            for url in urls where found[url] == nil {
                if let icon = icon(handle, "m.page_url = ?1", [url]) { found[url] = icon; continue }
                guard let origin = Self.origin(of: url), byHost[origin] == nil else { continue }
                // Every address under an origin sorts between "origin/" and "origin0".
                byHost[origin] = icon(handle, "m.page_url >= ?1 AND m.page_url < ?2", [origin + "/", origin + "0"])
            }
        }
        for url in urls where found[url] == nil {
            if let origin = Self.origin(of: url), let icon = byHost[origin] { found[url] = icon }
        }
        return found
    }

    private static func origin(of url: String) -> String? {
        guard let parts = URLComponents(string: url), let scheme = parts.scheme, let host = parts.host else { return nil }
        return "\(scheme)://\(host)" + (parts.port.map { ":\($0)" } ?? "")
    }

    private func icon(_ database: OpaquePointer?, _ condition: String, _ values: [String]) -> Data? {
        let sql = """
            SELECT b.image_data FROM icon_mapping m JOIN favicon_bitmaps b ON b.icon_id = m.icon_id
            WHERE \(condition) AND length(b.image_data) > 0 ORDER BY b.width DESC LIMIT 1
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, value) in values.enumerated() {
            sqlite3_bind_text(statement, Int32(i + 1), value, -1, transient)
        }
        guard sqlite3_step(statement) == SQLITE_ROW, let bytes = sqlite3_column_blob(statement, 0) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
    }
}
