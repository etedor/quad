import Foundation

/// A server's base URL and the URLs under it, as `api/README.md` names them.
public enum ServerURL {
    public static let fallback = URL(string: "https://quadlink.et42.net/")!

    /// `<scheme>://<host>:<port><path>` from a `_quad._tcp` SRV record and its TXT `scheme` and
    /// `path`, leaving out the scheme's default port. A missing scheme reads as https, a missing
    /// path as `/`.
    public static func from(host: String, port: Int, scheme: String?, path: String?) -> URL? {
        var c = URLComponents()
        c.scheme = scheme ?? "https"
        // an SRV target is a fully qualified name with a trailing dot
        c.host = host.hasSuffix(".") ? String(host.dropLast()) : host
        if port != (c.scheme == "http" ? 80 : 443) { c.port = port }
        c.path = directory(path ?? "/")
        return c.url
    }

    /// A typed base URL, or the reason it can't be one.
    public static func parse(_ text: String) -> Result<URL, Invalid> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var c = URLComponents(string: trimmed), let scheme = c.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return .failure(.scheme) }
        guard let host = c.host, !host.isEmpty else { return .failure(.host) }
        c.scheme = scheme
        c.path = directory(c.path)
        c.query = nil
        c.fragment = nil
        guard let url = c.url else { return .failure(.host) }
        return .success(url)
    }

    public enum Invalid: Error, Equatable {
        case scheme, host

        public var message: String {
            switch self {
            case .scheme: "Enter a URL that starts with http:// or https://."
            case .host: "Enter a URL with a host name, for example https://quad.example.net/."
            }
        }
    }

    /// Tile N's stream.
    public static func stream(_ base: URL, tile: Int) -> URL {
        base.appending(path: "streams/ll/\(tile)")
    }

    /// An API route, for example `api/events`.
    public static func api(_ base: URL, _ route: String) -> URL {
        base.appending(path: route)
    }

    // a base path ends in "/", so the routes append under it rather than beside it
    private static func directory(_ path: String) -> String {
        let p = path.hasPrefix("/") ? path : "/" + path
        return p.hasSuffix("/") ? p : p + "/"
    }
}

/// The server this device uses: one base URL, kept in the defaults. Until the user chooses one, it
/// is `ServerURL.fallback`.
@MainActor
@Observable
public final class ServerAddress {
    public private(set) var base: URL
    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        base = defaults.string(forKey: "server").flatMap { try? ServerURL.parse($0).get() } ?? ServerURL.fallback
    }

    public func use(_ url: URL) {
        guard url != base else { return }
        base = url
        defaults.set(url.absoluteString, forKey: "server")
    }
}
