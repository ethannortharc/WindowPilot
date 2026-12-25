import Foundation

// MARK: - APIAddress

/// Where an API is, read from an address as people paste it: with or without
/// scheme, version or the name of an endpoint.
public struct APIAddress: Equatable {

    /// Endpoint names are appended to this.
    public let base: URL

    public init(_ text: String, for service: AIService) throws {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") {
            let host = URLComponents(string: "//" + text)?.host ?? ""
            text = (Self.isLocal(host) ? "http://" : "https://") + text
        }
        guard var parts = URLComponents(string: text), let host = parts.host, !host.isEmpty else {
            throw AIFailure.notSetUp("The AI's address isn't a web address.")
        }
        parts.scheme = parts.scheme?.lowercased()
        guard
            parts.scheme == "http" || parts.scheme == "https", parts.user == nil, parts.password == nil
        else { throw AIFailure.notSetUp("The AI's address isn't a web address.") }
        // The key and the titles would be readable to everyone on the way.
        guard parts.scheme == "https" || Self.isLocal(host) else {
            throw AIFailure.notSetUp("The AI's address must start with https://, unless it is on your own network.")
        }

        var path = parts.path
        func drop(_ suffix: String) { if path.hasSuffix(suffix) { path.removeLast(suffix.count) } }
        while path.hasSuffix("/") { path.removeLast() }
        ["/chat/completions", "/messages", "/models"].forEach(drop)
        switch service {
        case .openAICompatible: if path.isEmpty { path = "/v1" }
        case .claudeAPI, .claudeCode: drop("/v1"); path += "/v1"
        }
        parts.path = path
        parts.query = nil
        parts.fragment = nil
        guard let url = parts.url else { throw AIFailure.notSetUp("The AI's address isn't a web address.") }
        base = url
    }

    /// `text` without the parts of an address that can hold a secret and are
    /// never used here. What had a name or password in it stays unusable.
    public static func withoutSecrets(_ text: String) -> String {
        String(text.prefix { $0 != "?" && $0 != "#" })
            .replacingOccurrences(of: "^(\\s*[A-Za-z]+://)?[^/]*@", with: "$1@", options: .regularExpression)
    }

    public var isLocal: Bool { Self.isLocal(base.host ?? "") }

    /// Scheme, host and port. A key belongs to one of these and is never sent
    /// to another.
    public var origin: String {
        let host = (base.host ?? "").lowercased()
        // An IPv6 address without its brackets runs into the port.
        let isBare = host.contains(":") && !host.hasPrefix("[")
        return "\(base.scheme ?? "")://" + (isBare ? "[\(host)]" : host) + (base.port.map { ":\($0)" } ?? "")
    }

    /// This Mac or the user's own network. macOS keeps a list of its own, with
    /// the same result: NSAppTransportSecurity in scripts/assemble.sh.
    static func isLocal(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "::1" || host.hasSuffix(".local") { return true }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        if labels.count == 1 {
            // Not 134744072 or 0x08080808, which are other ways to write 8.8.8.8.
            return host.allSatisfy(\.isASCII) && !host.contains(":") && !host.hasPrefix("0x") && host.contains(where: \.isLetter)
        }
        let numbers = labels.compactMap { UInt8($0) }
        guard labels.count == 4, numbers.count == 4 else { return false }
        switch (numbers[0], numbers[1]) {
        case (127, _), (10, _), (192, 168), (169, 254), (172, 16...31): return true
        case (100, 64...127): return true  // Tailscale and the like
        default: return false
        }
    }
}
