import Foundation

/// A server connection Silo Dash holds itself, for devices where Silo Dash
/// can't read the Silo app's sign-in: a Silo build from another team (such
/// as the App Store app beside a personal build) keeps its keychain apart.
///
/// Either a session from signing in with a username and password, whose
/// tokens Silo Dash refreshes and saves itself, or an API key, which Silo
/// accepts anywhere it accepts a session token and which never expires.
///
/// Stored as one JSON item in Silo Dash's keychain group under a Dash-only
/// account name. The Silo app never reads it.
struct DashConnection: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case session
        case apiKey
    }

    /// Stable local ID, so the account selection survives relaunches.
    let localAccountId: String
    let origin: String
    var kind: Kind
    /// The session's access token, or the API key.
    var accessToken: String
    /// The session's refresh token. Nil for an API key.
    var refreshToken: String?
    var username: String?

    /// Not a registry ID; it only has to be a valid one (no "." or "/").
    static let serverIdPrefix = "dash-"

    init(localAccountId: String = UUID().uuidString, origin: String, kind: Kind,
         accessToken: String, refreshToken: String?, username: String?) {
        self.localAccountId = localAccountId
        self.origin = origin
        self.kind = kind
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.username = username
    }

    private enum CodingKeys: String, CodingKey {
        case localAccountId, origin, kind, accessToken, refreshToken, username
        /// Builds that only knew API keys stored the key here.
        case apiKey
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        localAccountId = try container.decode(String.self, forKey: .localAccountId)
        origin = try container.decode(String.self, forKey: .origin)
        username = try container.decodeIfPresent(String.self, forKey: .username)
        if let kind = try container.decodeIfPresent(Kind.self, forKey: .kind) {
            self.kind = kind
            accessToken = try container.decode(String.self, forKey: .accessToken)
            refreshToken = try container.decodeIfPresent(String.self, forKey: .refreshToken)
        } else {
            kind = .apiKey
            accessToken = try container.decode(String.self, forKey: .apiKey)
            refreshToken = nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(localAccountId, forKey: .localAccountId)
        try container.encode(origin, forKey: .origin)
        try container.encode(kind, forKey: .kind)
        try container.encode(accessToken, forKey: .accessToken)
        try container.encodeIfPresent(refreshToken, forKey: .refreshToken)
        try container.encodeIfPresent(username, forKey: .username)
    }

    /// The connection as an `Account`, so the rest of Silo Dash treats it
    /// like an account borrowed from Silo.
    var account: Account {
        Account(
            localAccountId: localAccountId,
            serverId: Self.serverIdPrefix + localAccountId,
            origin: origin,
            username: username,
            accessToken: accessToken,
            refreshToken: refreshToken,
            epoch: UUID(uuidString: localAccountId)
        )
    }

    static func isOwned(_ account: Account) -> Bool {
        account.serverId.hasPrefix(serverIdPrefix)
    }
}

/// Reads and writes Silo Dash's own connection.
struct DashConnectionStore: Sendable {
    /// Unchanged from the API-key-only builds, so a saved key still loads.
    static let keychainAccount = SharedStorage.keychainAccountPrefix + "dash.apiKeyConnection.v1"

    func load() -> DashConnection? {
        guard let raw = SharedKeychain().get(Self.keychainAccount), let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(DashConnection.self, from: data)
    }

    @discardableResult
    func save(_ connection: DashConnection) -> Bool {
        guard let data = try? JSONEncoder().encode(connection),
              let raw = String(data: data, encoding: .utf8) else { return false }
        return SharedKeychain().set(raw, for: Self.keychainAccount)
    }

    /// Saves refreshed session tokens, unless the connection was signed out
    /// or replaced while the refresh was in flight.
    func saveRefreshedTokens(localAccountId: String, accessToken: String, refreshToken: String) {
        guard var connection = load(), connection.localAccountId == localAccountId,
              connection.kind == .session else { return }
        connection.accessToken = accessToken
        connection.refreshToken = refreshToken
        save(connection)
    }

    func delete() {
        SharedKeychain().delete(Self.keychainAccount)
    }
}

/// `GET /api/v2/account/me`, enough to name the account and check its role.
struct CurrentAccount: Decodable, Sendable {
    let id: String
    let username: String
    let role: String
}

/// `POST /api/v2/auth/login`.
struct LoginTokens: Decodable, Sendable {
    let accessToken: String
    let refreshToken: String
    let user: CurrentAccount
}

enum ServerAddress {
    /// `silo.example.com` → `https://silo.example.com`; keeps an explicit
    /// scheme, port, and path; drops a trailing slash. Nil when it isn't an
    /// http(s) URL with a host.
    static func normalize(_ input: String) -> String? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        guard let components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty else { return nil }
        return text
    }
}

/// A random ID for this installation, sent as `X-Silo-Device-Id` so the
/// server lists Silo Dash's sessions as one device.
enum DashDeviceID {
    private static let key = "dash.deviceId"

    static var current: String {
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }
}
