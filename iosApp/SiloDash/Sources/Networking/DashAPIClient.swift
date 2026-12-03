import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Authenticated requests to one Silo server as one account.
///
/// The account is either one the Silo app saved in the shared keychain
/// (`AccountStore`), which Silo Dash borrows and never writes back, or Silo
/// Dash's own `DashConnection`. When the access token expires, the client
/// refreshes it. For a borrowed account the new tokens stay in memory: the
/// server's refresh tokens are not single-use, so the Silo app's copy stays
/// valid (see `TopShelfHTTPClient`). For Silo Dash's own session,
/// `onTokensRefreshed` saves them.
actor DashAPIClient {
    enum APIError: LocalizedError, Equatable {
        case invalidURL
        /// The server rejected the account's credentials, even after a refresh.
        case signedOut
        /// The account is signed in but isn't a server admin.
        case notAdmin
        case unavailable
        case status(Int, String?)
        case transport(String)
        case decoding(String)
        /// A refused sign-in: the status, the problem's identifier (the last
        /// segment of its `type`), and its text. The login screen words it.
        /// Only a real problem document becomes this; a bare status from a
        /// proxy in front of the server is `.status`.
        case problem(Int, String?, String?)
        /// The app and server can't work together until one is updated:
        /// a v1-only server (`app == false`) or a server that no longer takes
        /// this app version (`app == true`). The app's `UpdateRequirement`.
        case updateRequired(app: Bool)

        var errorDescription: String? {
            switch self {
            case let .updateRequired(app):
                return AppLanguage.string(app ? LocalizedStringResource.updateAppRequired : .updateServerRequired)
            case let .problem(status, _, detail):
                return detail ?? "The server refused this sign-in (\(status))."
            case .invalidURL:
                return "The server address isn't valid."
            case .signedOut:
                return "The server no longer accepts this sign-in. Sign in again."
            case .notAdmin:
                return "This account isn't a server admin. Only admins can see server activity."
            case .unavailable:
                return "This server doesn't offer this information."
            case let .status(code, message):
                return message.map { "Server error \(code): \($0)" } ?? "The server answered with error \(code)."
            case let .transport(message):
                return message
            case let .decoding(message):
                return "The server's answer couldn't be read: \(message)"
            }
        }
    }

    nonisolated let origin: String
    private var accessToken: String
    private var refreshToken: String?
    private var refreshTask: Task<RefreshResult, Never>?
    private let session: URLSession
    /// Called with each refreshed access and refresh token.
    private let onTokensRefreshed: (@Sendable (String, String) -> Void)?

    /// Refuses HTTPS-to-HTTP redirects, which would resend the bearer token
    /// unencrypted.
    private static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(
            configuration: configuration,
            delegate: InsecureRedirectRefusingDelegate.shared,
            delegateQueue: nil
        )
    }()

    init(
        account: Account,
        session: URLSession? = nil,
        onTokensRefreshed: (@Sendable (String, String) -> Void)? = nil
    ) {
        self.origin = account.origin
        self.accessToken = account.accessToken ?? ""
        self.refreshToken = account.refreshToken
        self.session = session ?? Self.defaultSession
        self.onTokensRefreshed = onTokensRefreshed
    }

    // MARK: - Sign-in

    private struct LoginBody: Encodable { let username: String; let password: String }
    private struct OAuthCompleteBody: Encodable { let code: String; let codeVerifier: String }

    /// `POST /api/v2/auth/login`: a new session for `username` on `origin`.
    static func login(origin: String, username: String, password: String) async throws -> LoginTokens {
        try await postForTokens(origin: origin, path: "/api/v2/auth/login",
                                body: LoginBody(username: username, password: password))
    }

    /// `POST /api/v2/auth/oauth/complete`: redeems a native OAuth handshake's
    /// one-time code with its PKCE verifier. Single use, so never retried.
    static func completeOAuthLogin(origin: String, code: String, codeVerifier: String) async throws -> LoginTokens {
        try await postForTokens(origin: origin, path: "/api/v2/auth/oauth/complete",
                                body: OAuthCompleteBody(code: code, codeVerifier: codeVerifier))
    }

    /// `signInWithNetworkIdentity` at `apiPath` below the saved base: the
    /// provider's network says who owns this device. The body must be `{}`.
    static func signInWithNetworkIdentity(origin: String, apiPath: String) async throws -> LoginTokens {
        try await postForTokens(origin: origin, path: apiPath, body: EmptyBody())
    }

    private struct EmptyBody: Encodable {}

    /// A public GET without credentials, such as provider discovery.
    static func publicGet<T: Decodable & Sendable>(origin: String, path: String) async throws -> T {
        guard let url = url(origin, path: path) else { throw APIError.invalidURL }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        await applyClientHeaders(to: &request)
        let (data, http) = try await perform(request, session: defaultSession)
        guard (200..<300).contains(http.statusCode) else {
            throw publicFailure(status: http.statusCode, data: data)
        }
        do {
            return try decoder(serverURL: http.url ?? url).decode(T.self, from: data)
        } catch {
            throw APIError.decoding(describe(error))
        }
    }

    private static func postForTokens<Body: Encodable>(origin: String, path: String, body: Body) async throws -> LoginTokens {
        guard let url = url(origin, path: path) else { throw APIError.invalidURL }
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try encoder.encode(body)
        await applyClientHeaders(to: &request)
        let (data, http) = try await perform(request, session: defaultSession)
        guard (200..<300).contains(http.statusCode) else {
            throw publicFailure(status: http.statusCode, data: data)
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            return try decoder.decode(LoginTokens.self, from: data)
        } catch {
            throw APIError.decoding(describe(error))
        }
    }

    /// `POST /api/v2/auth/logout`: ends this session on the server. Best
    /// effort; a failure leaves the session to expire.
    /// An access token that expired while Silo Dash sat idle is refreshed
    /// once and the logout sent again, so the session really ends.
    func logout() async {
        guard let url = Self.url(origin, path: "/api/v2/auth/logout") else { return }
        func send(_ bearer: String) async -> Int? {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
            await Self.applyClientHeaders(to: &request)
            return try? await Self.perform(request, session: session).1.statusCode
        }
        let token = accessToken
        guard await send(token) == 401, case let .refreshed(fresh)? = await replacementToken(for: token) else { return }
        _ = await send(fresh)
    }

    // MARK: - Endpoints

    /// Every live playback session, across all pages.
    func playbackSessions() async throws -> [AdminPlaybackSession] {
        try await allPages(path: "/api/v2/admin/sessions", pageLimit: 100, maxPages: 20)
    }

    /// One page of finished playback attempts, newest first.
    func playbackHistory(
        userID: String?,
        completed: Bool?,
        endedAfter: Date? = nil,
        cursor: String?,
        limit: Int = 50
    ) async throws -> Page<AdminPlaybackHistoryEntry> {
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        if let userID { query.append(URLQueryItem(name: "user_id", value: userID)) }
        if let completed { query.append(URLQueryItem(name: "completed", value: completed ? "true" : "false")) }
        if let endedAfter {
            query.append(URLQueryItem(name: "ended_after", value: endedAfter.formatted(.iso8601)))
        }
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await get("/api/v2/admin/playback-history", query: query)
    }

    /// The account the credentials belong to.
    func currentAccount() async throws -> CurrentAccount {
        try await get("/api/v2/account/me")
    }

    /// Whether these credentials may read live sessions. Answers for an API
    /// key scoped to `admin:monitor:read`, which can't read `account/me`.
    func canMonitorSessions() async throws -> Bool {
        let capabilities: Capability = try await get("/api/v2/admin/sessions/capabilities")
        return capabilities.allowed && capabilities.available
    }

    private struct Capability: Decodable, Sendable {
        let allowed: Bool
        let available: Bool
    }

    /// The signed-in account's profiles. One unpaged list; the route
    /// rejects `limit`.
    func profiles() async throws -> [ProfileSummary] {
        let list: Page<ProfileSummary> = try await get("/api/v2/profiles")
        return list.items
    }

    /// Every account on the server.
    func users() async throws -> [AdminUser] {
        try await allPages(path: "/api/v2/admin/users", pageLimit: 100, maxPages: 20)
    }

    /// Artwork for one catalog item, as `profileID` sees it. Catalog reads are
    /// profile-scoped, unlike the admin routes.
    func itemArtwork(itemID: String, profileID: String) async throws -> CatalogItemArtwork {
        guard let segment = CatalogPathSegment.encode(itemID) else { throw APIError.invalidURL }
        return try await get(
            "/api/v2/catalog/items/\(segment)",
            query: [URLQueryItem(name: "poster_width", value: "400")],
            profileID: profileID
        )
    }

    // MARK: - Requests

    private func allPages<Item: Decodable & Sendable>(
        path: String,
        pageLimit: Int,
        maxPages: Int
    ) async throws -> [Item] {
        var items: [Item] = []
        var cursor: String?
        var seenCursors = Set<String>()
        for _ in 0..<maxPages {
            var query = [URLQueryItem(name: "limit", value: String(pageLimit))]
            if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
            let page: Page<Item> = try await get(path, query: query)
            items.append(contentsOf: page.items)
            guard page.page?.hasMore == true,
                  let next = page.page?.nextCursor,
                  seenCursors.insert(next).inserted else { break }
            cursor = next
        }
        return items
    }

    func get<T: Decodable & Sendable>(
        _ path: String,
        query: [URLQueryItem] = [],
        profileID: String? = nil
    ) async throws -> T {
        guard let url = Self.url(origin, path: path, query: query) else { throw APIError.invalidURL }

        let token = accessToken
        var (data, http) = try await send(url, bearer: token, profileID: profileID)
        if http.statusCode == 401 {
            switch await replacementToken(for: token) {
            case let .refreshed(fresh)?:
                (data, http) = try await send(url, bearer: fresh, profileID: profileID)
            case let .unavailable(reason)?:
                // The server couldn't answer the refresh: not a sign-out.
                throw APIError.transport(reason)
            case .rejected?, nil:
                break
            }
        }

        switch http.statusCode {
        case 200..<300:
            break
        case 401:
            throw APIError.signedOut
        case 403:
            throw APIError.notAdmin
        case 404, 501, 503:
            throw APIError.unavailable
        default:
            throw APIError.status(http.statusCode, Self.problemDetail(data))
        }

        let decoder = Self.decoder(serverURL: http.url ?? url)
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw APIError.decoding(Self.describe(error))
        }
    }

    private func send(_ url: URL, bearer: String, profileID: String?) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        if let profileID {
            request.setValue(profileID, forHTTPHeaderField: "X-Profile-Id")
        }
        await Self.applyClientHeaders(to: &request)
        return try await Self.perform(request, session: session)
    }

    /// How a refresh after a 401 went.
    private enum RefreshOutcome: Sendable {
        case refreshed(String)
        /// The server turned the refresh token down: signed out.
        case rejected
        /// The refresh never got an answer (network, server fault), so the
        /// session may well be fine.
        case unavailable(String)
    }

    /// The token to retry with after `rejected` drew a 401, or nil when there
    /// is no refresh token. Requests that hit the same expired token share
    /// one refresh.
    private func replacementToken(for rejected: String) async -> RefreshOutcome? {
        if accessToken != rejected { return .refreshed(accessToken) }
        if let refreshTask {
            let outcome = await refreshTask.value
            if case let .success(tokens) = outcome {
                return tokens.accessToken == rejected ? .rejected : .refreshed(tokens.accessToken)
            }
            return Self.outcome(outcome)
        }
        guard let refreshToken, !refreshToken.isEmpty else { return nil }
        let origin = origin
        let session = session
        let task = Task { await Self.refreshedTokens(origin: origin, refreshToken: refreshToken, session: session) }
        refreshTask = task
        let outcome = await task.value
        refreshTask = nil
        guard case let .success(fresh) = outcome else { return Self.outcome(outcome) }
        guard fresh.accessToken != rejected else { return .rejected }
        accessToken = fresh.accessToken
        if let rotated = fresh.refreshToken, !rotated.isEmpty {
            self.refreshToken = rotated
        }
        onTokensRefreshed?(fresh.accessToken, self.refreshToken ?? refreshToken)
        return .refreshed(fresh.accessToken)
    }

    private static func outcome(_ result: RefreshResult) -> RefreshOutcome {
        switch result {
        case let .success(tokens): return .refreshed(tokens.accessToken)
        case .rejected: return .rejected
        case let .unavailable(reason): return .unavailable(reason)
        }
    }

    // MARK: - Helpers

    private struct RefreshBody: Encodable { let refreshToken: String }
    private struct RefreshedTokens: Decodable, Sendable {
        let accessToken: String
        /// The token for the next refresh.
        let refreshToken: String?
    }

    private enum RefreshResult: Sendable {
        case success(RefreshedTokens)
        case rejected
        case unavailable(String)
    }

    /// `POST /api/v2/auth/refresh` without a bearer. A 400, 401 or 403 is the
    /// server turning the refresh token down; anything else that fails is
    /// reported as unavailable, not as a sign-out.
    private static func refreshedTokens(origin: String, refreshToken: String, session: URLSession) async -> RefreshResult {
        guard let url = url(origin, path: "/api/v2/auth/refresh") else { return .rejected }
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try? encoder.encode(RefreshBody(refreshToken: refreshToken))
        await applyClientHeaders(to: &request)
        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await perform(request, session: session)
        } catch {
            return .unavailable((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
        switch http.statusCode {
        case 200..<300:
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            guard let tokens = try? decoder.decode(RefreshedTokens.self, from: data) else {
                return .unavailable("The server's sign-in refresh couldn't be read.")
            }
            return .success(tokens)
        case 400, 401, 403:
            return .rejected
        default:
            return .unavailable(problemDetail(data) ?? "The server couldn't refresh the sign-in (\(http.statusCode)).")
        }
    }

    private static func perform(_ request: URLRequest, session: URLSession) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw APIError.status(0, nil) }
            return (data, http)
        } catch let error as APIError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw APIError.transport(error.localizedDescription)
        }
    }

    /// Names Silo Dash in the server's client list and admin Activity, apart
    /// from the Silo app on the same device.
    @MainActor
    private static func applyClientHeaders(to request: inout URLRequest) {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? ""
        let build = info["CFBundleVersion"] as? String ?? ""
        #if canImport(UIKit)
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let deviceName = UIDevice.current.name
        #else
        let isPad = false
        let deviceName = ""
        #endif
        let headers: [(String, String)] = [
            ("X-Silo-Client", "Silo Dash"),
            ("X-Silo-Client-Family", isPad ? "tablet" : "mobile"),
            ("X-Silo-Client-Version", version),
            ("X-Silo-Client-Build", build),
            ("X-Silo-Device-Platform", "iOS"),
            ("X-Silo-Device-Id", DashDeviceID.current),
            ("X-Silo-Device-Name", deviceName),
        ]
        for (field, value) in headers where !value.isEmpty {
            request.setValue(value, forHTTPHeaderField: field)
        }
    }

    static func url(_ origin: String, path: String, query: [URLQueryItem] = []) -> URL? {
        guard var components = URLComponents(string: origin) else { return nil }
        let base = components.percentEncodedPath
        let trimmed = base.hasSuffix("/") ? String(base.dropLast()) : base
        components.percentEncodedPath = trimmed + path
        if !query.isEmpty { components.queryItems = query }
        return components.url
    }

    private static func decoder(serverURL: URL) -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.userInfo[ArtworkURLResolver.serverURLKey] = serverURL
        decoder.dateDecodingStrategy = .custom { decoder in
            let raw = try decoder.singleValueContainer().decode(String.self)
            if let date = DashDateParser.parse(raw) { return date }
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "Unreadable date \(raw)"
            ))
        }
        return decoder
    }

    /// Classifies a refused public `/api/v2` call as the app does: Go's plain
    /// 404 is a v1-only server, a 410 `client_upgrade_required` is an app
    /// that needs updating, a problem document is a `.problem`, a plain 404
    /// is `.unavailable`, and anything else is a bare `.status`.
    private static func publicFailure(status: Int, data: Data) -> APIError {
        let body = String(data: data, encoding: .utf8)
        if status == 404, body == "404 page not found" || body == "404 page not found\n" {
            return .updateRequired(app: false)
        }
        let problem = try? JSONDecoder().decode(Problem.self, from: data)
        if let problem, problem.type != nil {
            if status == 410, problem.identifier == "client_upgrade_required" { return .updateRequired(app: true) }
            return .problem(status, problem.identifier, problem.detail ?? problem.title)
        }
        if status == 404 { return .unavailable }
        return .status(status, problem?.detail ?? problem?.title)
    }

    private struct Problem: Decodable {
        let type: String?
        let detail: String?
        let title: String?

        /// `.../problems/invalid_token` → `invalid_token`.
        var identifier: String? { type?.split(separator: "/").last.map(String.init) }
    }

    private static func problemDetail(_ data: Data) -> String? {
        guard let problem = try? JSONDecoder().decode(Problem.self, from: data) else { return nil }
        return problem.detail ?? problem.title
    }

    private static func describe(_ error: Error) -> String {
        guard let decoding = error as? DecodingError else { return error.localizedDescription }
        switch decoding {
        case let .keyNotFound(key, context):
            return "missing \(path(context.codingPath + [key]))"
        case let .typeMismatch(_, context), let .valueNotFound(_, context), let .dataCorrupted(context):
            return "\(path(context.codingPath)): \(context.debugDescription)"
        @unknown default:
            return error.localizedDescription
        }
    }

    private static func path(_ keys: [CodingKey]) -> String {
        keys.map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".")
    }
}

/// RFC 3339 timestamps, with or without fractional seconds, as Go writes them.
enum DashDateParser {
    static func parse(_ raw: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: raw) { return date }
        let whole = ISO8601DateFormatter()
        whole.formatOptions = [.withInternetDateTime]
        return whole.date(from: raw)
    }
}
