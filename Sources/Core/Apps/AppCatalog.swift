import Foundation

// MARK: - InstalledApp

public struct InstalledApp: Equatable {
    public let path: String
    public let name: String
    public let bundleIdentifier: String?
    let names: [AppName]

    init(path: String, name: String, bundleIdentifier: String?, otherNames: [String] = []) {
        self.path = path
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        var seen = Set<String>()
        names = ([name] + otherNames).filter { seen.insert($0).inserted }.map(AppName.init)
    }
}

// MARK: - AppCatalog

/// The apps on this Mac, from the folders where people keep them. Spotlight
/// would also list every helper and old copy it has ever seen.
public enum AppCatalog {

    public static let folders = [
        "/Applications", "/System/Applications", NSHomeDirectory() + "/Applications",
    ]

    /// - Parameter languages: besides the name on screen, an app can be found by
    ///   its name in each of these.
    public static func scan(
        folders: [String] = folders, languages: [String] = Locale.preferredLanguages
    ) -> [InstalledApp] {
        folders.flatMap { bundles(in: $0, depth: 3) }.map { path in
            let info = NSDictionary(contentsOfFile: path + "/Contents/Info.plist") as? [String: Any] ?? [:]
            let file = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            var name = FileManager.default.displayName(atPath: path)
            if name.hasSuffix(".app") { name.removeLast(4) }
            return InstalledApp(
                path: path, name: name, bundleIdentifier: info["CFBundleIdentifier"] as? String,
                otherNames: [file] + localizedNames(path, languages: languages)
            )
        }
    }

    /// Apps the user keeps in the Dock, in its order.
    public static func dockApps(in installed: [InstalledApp]) -> [InstalledApp] {
        let tiles = CFPreferencesCopyAppValue("persistent-apps" as CFString, "com.apple.dock" as CFString)
        return dockApps(tiles: tiles as? [[String: Any]] ?? [], in: installed)
    }

    static func dockApps(tiles: [[String: Any]], in installed: [InstalledApp]) -> [InstalledApp] {
        tiles.compactMap { tile in
            guard let data = tile["tile-data"] as? [String: Any] else { return nil }
            let address = (data["file-data"] as? [String: Any])?["_CFURLString"] as? String
            let path = address.flatMap(URL.init(string:))?.path
            let id = data["bundle-identifier"] as? String
            return installed.first { $0.path == path } ?? installed.first { $0.bundleIdentifier != nil && $0.bundleIdentifier == id }
        }
    }

    private static func bundles(in folder: String, depth: Int) -> [String] {
        guard depth > 0, let items = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return [] }
        return items.sorted().flatMap { item -> [String] in
            let path = folder + "/" + item
            if item.hasSuffix(".app") { return [path] }
            var isFolder: ObjCBool = false
            guard !item.hasPrefix("."), (item as NSString).pathExtension.isEmpty || item.hasSuffix(".localized"),
                  FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else { return [] }
            return bundles(in: path, depth: depth - 1)
        }
    }

    private static func localizedNames(_ path: String, languages: [String]) -> [String] {
        let resources = path + "/Contents/Resources/"
        // One file with every language (system apps), or one per language.
        let table = NSDictionary(contentsOfFile: resources + "InfoPlist.loctable") as? [String: Any]
        let available = table.map { Array($0.keys) }
            ?? ((try? FileManager.default.contentsOfDirectory(atPath: resources)) ?? [])
                .filter { $0.hasSuffix(".lproj") }.map { String($0.dropLast(6)) }
        guard !available.isEmpty else { return [] }
        return languages.flatMap { language -> [String] in
            guard let match = Bundle.preferredLocalizations(from: available, forPreferences: [language]).first else { return [] }
            let strings = table?[match] as? [String: Any]
                ?? NSDictionary(contentsOfFile: resources + match + ".lproj/InfoPlist.strings") as? [String: Any]
            return ["CFBundleDisplayName", "CFBundleName"].compactMap { strings?[$0] as? String }
        }
    }
}
