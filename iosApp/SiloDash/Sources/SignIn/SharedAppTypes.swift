import Foundation

// Silo Dash compiles the Silo app's LAN discovery (`ServerDiscovery`,
// `DiscoveredServerList`) unchanged. These are Dash's own versions of the
// few app types it names, with the same members and behavior, built on plain
// public reads instead of the app's `HTTPClient` and server registry. None
// of them writes anything.

/// The app's server registry; discovery only needs its URL normalization.
enum ServerRegistry {
    /// Trimmed, without trailing slashes, as the app saves server URLs.
    static func normalize(url: String) -> String {
        var s = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }
}

/// The deployment identity contract (silo-server
/// `docs/architecture/server-identity.md`).
enum ServerIdentity {
    static let identityPath = "/api/v2/system/identity"
    static let brandingPath = "/api/v2/theme/branding"
    /// Probe timeout; a slow candidate address must fail fast.
    static let probeTimeout: TimeInterval = 8

    static func usable(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

enum ServerIdentityProbeResult: Equatable, Sendable {
    case identity(String)
    case unsupportedServer
    case unreachable
}

/// Reads a server's identity and name by explicit URL, without credentials.
struct ServerIdentityResolver: Sendable {
    private struct Branding: Decodable { let serverName: String? }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = ServerIdentity.probeTimeout
        return URLSession(configuration: configuration, delegate: InsecureRedirectRefusingDelegate.shared, delegateQueue: nil)
    }()

    func fetchServerName(serverURL: String, timeout: TimeInterval? = nil) async -> String? {
        guard let branding: Branding = await read(serverURL, ServerIdentity.brandingPath, timeout: timeout) else { return nil }
        return ServerIdentity.usable(branding.serverName)
    }

    func fetchServerIdentity(serverURL: String) async -> String? {
        if case .identity(let id) = await probeIdentity(serverURL: serverURL) { return id }
        return nil
    }

    func probeIdentity(serverURL: String) async -> ServerIdentityProbeResult {
        guard let document: ServerIdentityDocument = await read(serverURL, ServerIdentity.identityPath, timeout: nil),
              let id = ServerIdentity.usable(document.serverId) else { return .unreachable }
        return .identity(id)
    }

    private func read<T: Decodable>(_ serverURL: String, _ path: String, timeout: TimeInterval?) async -> T? {
        guard let url = URL(string: ServerRegistry.normalize(url: serverURL) + path) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: timeout ?? ServerIdentity.probeTimeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await Self.session.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(T.self, from: data)
    }
}

/// `GET /api/v2/theme/branding`: public white-label fields read before sign-in.
struct ServerBrandingDocument: Decodable, Equatable, Sendable {
    var serverName: String?
    var loginSubtitle: String?
    var accentColor: String?
    var wordmarkUrl: String?
    var markUrl: String?
}

/// A server's branding with its asset paths resolved against the saved base.
/// The app's type, without its registry-backed display name.
struct ServerBranding: Equatable, Sendable {
    var serverName: String?
    var loginSubtitle: String?
    var accentColor: String?
    var markURL: URL?
    var wordmarkURL: URL?

    init(document: ServerBrandingDocument, baseURL: String) {
        serverName = ServerIdentity.usable(document.serverName)
        loginSubtitle = ServerIdentity.usable(document.loginSubtitle)
        accentColor = ServerIdentity.usable(document.accentColor)
        markURL = Self.resolve(document.markUrl, base: baseURL)
        wordmarkURL = Self.resolve(document.wordmarkUrl, base: baseURL)
    }

    /// Server asset paths are site-relative; only same-origin http(s) URLs
    /// are accepted so branding can't point the app somewhere else.
    static func resolve(_ value: String?, base: String) -> URL? {
        guard let value, !value.trimmingCharacters(in: .whitespaces).isEmpty,
              let baseURL = URL(string: base.hasSuffix("/") ? base : base + "/") else { return nil }
        let trimmed = value.hasPrefix("/") ? String(value.dropFirst()) : value
        guard let url = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL,
              let assetOrigin = origin(of: url), assetOrigin == origin(of: baseURL) else { return nil }
        return url
    }

    private static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return nil }
        guard let port = url.port ?? ["https": 443, "http": 80][scheme] else { return nil }
        return "\(scheme)://\(host):\(port)"
    }

    /// What the sign-in screens call a server: its branded name, else its host.
    static func displayName(_ branding: ServerBranding?, serverURL: String) -> String {
        branding?.serverName ?? hostLabel(serverURL)
    }

    static func hostLabel(_ serverURL: String) -> String {
        guard let url = URL(string: serverURL), let host = url.host else { return serverURL }
        if let port = url.port { return "\(host):\(port)" }
        return host
    }
}
