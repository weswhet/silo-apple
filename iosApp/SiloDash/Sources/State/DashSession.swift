import Foundation
import Observation

/// The Silo account Silo Dash reads the server as, and the client for it.
///
/// Accounts come from two places. The Silo app's saved accounts, read from
/// the shared keychain (`AccountStore`) and never written: signing in,
/// rotating, and signing out stay with the Silo app. And Silo Dash's own
/// `DashConnection`, a password sign-in or an API key, for devices where the
/// Silo app's keychain is out of reach. Both reload each time Silo Dash comes
/// to the foreground, so a sign-in in Silo shows up here.
@MainActor
@Observable
final class DashSession {
    private(set) var accounts: [Account] = []
    private(set) var selectedAccount: Account?
    private(set) var client: DashAPIClient?
    private(set) var loadError: String?
    private(set) var hasLoaded = false
    /// Silo Dash's own connection, when one is saved.
    private(set) var ownConnection: DashConnection?

    /// Every account on the selected server, for the user filters. Loaded
    /// once per account selection; `reloadUsers` refreshes it.
    private(set) var users: [AdminUser] = []
    private var usersTask: Task<Void, Never>?

    let artwork = ArtworkStore()

    private let store: AccountStore
    private let connectionStore: DashConnectionStore
    private let defaults: UserDefaults
    private static let selectionKey = "dash.selectedLocalAccountId"

    init(
        store: AccountStore = AccountStore(),
        connectionStore: DashConnectionStore = DashConnectionStore(),
        defaults: UserDefaults = .standard
    ) {
        self.store = store
        self.connectionStore = connectionStore
        self.defaults = defaults
        reloadAccounts()
    }

    /// Signs in to `server` with a username and password, saves the
    /// session, and selects it. Replaces Silo Dash's own connection, ending
    /// the session it held. Only admins are kept: another account's new
    /// session is signed out again at once.
    func signIn(server: String, username: String, password: String) async throws {
        guard let origin = ServerAddress.normalize(server) else {
            throw DashAPIClient.APIError.invalidURL
        }
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = try await DashAPIClient.login(origin: origin, username: name, password: password)
        try await keepAdminSession(tokens, origin: origin)
    }

    /// Saves a new session if its account is an admin; otherwise ends it on
    /// the server again at once.
    private func keepAdminSession(_ tokens: LoginTokens, origin: String) async throws {
        let connection = DashConnection(
            origin: origin,
            kind: .session,
            accessToken: tokens.accessToken,
            refreshToken: tokens.refreshToken,
            username: tokens.user.username
        )
        guard tokens.user.role.lowercased() == "admin" else {
            await DashAPIClient(account: connection.account).logout()
            throw DashAPIClient.APIError.notAdmin
        }
        try await replaceOwnConnection(with: connection)
    }

    /// Signs in through `provider` (Google, or another OAuth provider the
    /// server offers) with the server's native handshake, as the Silo app
    /// does. `authenticate` opens the start URL in the system's web
    /// authentication sheet and returns the callback URL it caught.
    func signIn(
        provider: AuthProvider,
        origin: String,
        serverId: String?,
        selectAccount: Bool,
        authenticate: (URL) async throws -> URL
    ) async throws {
        let flow = try DashOAuth.begin(provider, origin: origin, serverId: serverId, selectAccount: selectAccount)
        let callback = try await authenticate(flow.startURL)
        let code = try DashOAuth.code(from: callback, flow: flow)
        let tokens: LoginTokens
        do {
            tokens = try await DashAPIClient.completeOAuthLogin(origin: flow.origin, code: code, codeVerifier: flow.verifier)
        } catch {
            throw SignInFailure.completionError(error)
        }
        try await keepAdminSession(tokens, origin: flow.origin)
    }

    /// "Continue as …": the provider's network says who owns this device.
    func signInWithNetworkIdentity(provider: AuthProvider, origin: String) async throws {
        guard let path = SignInOptions.networkSignInPath(of: provider) else { throw SignInFailure.invalidStartURL }
        let tokens = try await DashAPIClient.signInWithNetworkIdentity(origin: origin, apiPath: path)
        try await keepAdminSession(tokens, origin: origin)
    }

    /// Checks `apiKey` against the server, saves it, and selects it.
    /// Replaces Silo Dash's own connection.
    func signIn(server: String, apiKey: String) async throws {
        guard let origin = ServerAddress.normalize(server) else {
            throw DashAPIClient.APIError.invalidURL
        }
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        var connection = DashConnection(origin: origin, kind: .apiKey, accessToken: key, refreshToken: nil, username: nil)
        let client = DashAPIClient(account: connection.account)
        do {
            let me = try await client.currentAccount()
            guard me.role.lowercased() == "admin" else { throw DashAPIClient.APIError.notAdmin }
            connection.username = me.username
        } catch DashAPIClient.APIError.notAdmin {
            // A key scoped to admin:monitor:read is refused `account/me` but
            // may read everything Silo Dash shows except history artwork.
            guard try await client.canMonitorSessions() else { throw DashAPIClient.APIError.notAdmin }
        }
        try await replaceOwnConnection(with: connection)
    }

    /// Forgets Silo Dash's own connection at once, then ends its session on
    /// the server in the background. An API key stays valid; revoke it on
    /// the server.
    func signOutOwnConnection() {
        let previous = connectionStore.load()
        connectionStore.delete()
        reloadAccounts()
        endSession(of: previous)
    }

    private func replaceOwnConnection(with connection: DashConnection) async throws {
        let previous = connectionStore.load()
        guard connectionStore.save(connection) else {
            endSession(of: connection)
            throw DashAPIClient.APIError.transport("The sign-in couldn't be saved to the keychain.")
        }
        defaults.set(connection.localAccountId, forKey: Self.selectionKey)
        reloadAccounts()
        endSession(of: previous)
    }

    /// Best-effort server logout for a connection Silo Dash no longer keeps.
    private func endSession(of connection: DashConnection?) {
        guard let connection, connection.kind == .session else { return }
        let client = DashAPIClient(account: connection.account)
        Task { await client.logout() }
    }

    /// Saves tokens a refresh rotated in. Runs on the main actor, in order
    /// with sign-in and sign-out, so it can't bring back a connection that
    /// was just replaced or removed.
    private func saveRefreshedTokens(localAccountId: String, accessToken: String, refreshToken: String) {
        connectionStore.saveRefreshedTokens(localAccountId: localAccountId, accessToken: accessToken, refreshToken: refreshToken)
        if ownConnection?.localAccountId == localAccountId {
            ownConnection?.accessToken = accessToken
            ownConnection?.refreshToken = refreshToken
        }
    }

    var serverHost: String {
        guard let origin = selectedAccount?.origin else { return "" }
        return URLComponents(string: origin)?.host ?? origin
    }

    func reloadAccounts() {
        do {
            accounts = try store.accounts()
                .filter(\.isSignedIn)
                .sorted { $0.lastUsedAt > $1.lastUsedAt }
            loadError = nil
        } catch {
            accounts = []
            loadError = error.localizedDescription
        }
        ownConnection = connectionStore.load()
        if let ownConnection {
            accounts.append(ownConnection.account)
        }
        hasLoaded = true

        let chosenID = defaults.string(forKey: Self.selectionKey)
        let siloActiveID = AccountScope.current?.localAccountId
        let next = accounts.first { $0.localAccountId == chosenID }
            ?? accounts.first { $0.localAccountId == siloActiveID }
            ?? accounts.first
        apply(next)
    }

    func select(_ account: Account) {
        defaults.set(account.localAccountId, forKey: Self.selectionKey)
        apply(account)
    }

    /// A display name for an account: `username @ host`.
    func label(for account: Account) -> String {
        let host = URLComponents(string: account.origin)?.host ?? account.origin
        guard let username = account.username, !username.isEmpty else { return host }
        return "\(username) @ \(host)"
    }

    /// A profile the catalog will answer for without a PIN, for artwork
    /// lookups. Nil when every cached profile is locked.
    var artworkProfileID: String? {
        selectedAccount?.cachedProfiles.first { !$0.hasPin }?.id ?? fetchedArtworkProfileID
    }

    /// An unlocked profile read from the server, for accounts with no cached
    /// profiles (Silo Dash's own connection).
    private(set) var fetchedArtworkProfileID: String?
    private var artworkProfileTask: Task<Void, Never>?

    private func loadArtworkProfileIfNeeded() {
        guard let client, let account = selectedAccount,
              !account.cachedProfiles.contains(where: { !$0.hasPin }),
              fetchedArtworkProfileID == nil, artworkProfileTask == nil else { return }
        let localAccountId = account.localAccountId
        artworkProfileTask = Task {
            let profiles = try? await client.profiles()
            // A late answer for an account no longer selected is dropped.
            guard !Task.isCancelled, selectedAccount?.localAccountId == localAccountId else { return }
            artworkProfileTask = nil
            guard let profiles else { return }
            let unlocked = profiles.filter { !$0.hasPin }
            fetchedArtworkProfileID = (unlocked.first { $0.isPrimary == true } ?? unlocked.first)?.id
        }
    }

    func loadUsersIfNeeded() {
        guard users.isEmpty, usersTask == nil else { return }
        reloadUsers()
    }

    func reloadUsers() {
        guard let client else { return }
        usersTask?.cancel()
        usersTask = Task {
            let loaded = (try? await client.users()) ?? []
            guard !Task.isCancelled else { return }
            if !loaded.isEmpty || users.isEmpty {
                users = loaded.sorted { $0.username.localizedCaseInsensitiveCompare($1.username) == .orderedAscending }
            }
            usersTask = nil
        }
    }

    /// A client for `account`. Silo Dash's own session saves the tokens each
    /// refresh rotates in; a borrowed Silo account keeps them in memory.
    private func makeClient(for account: Account) -> DashAPIClient {
        guard DashConnection.isOwned(account), ownConnection?.kind == .session else {
            return DashAPIClient(account: account)
        }
        let localAccountId = account.localAccountId
        return DashAPIClient(account: account) { [weak self] accessToken, refreshToken in
            Task { @MainActor in
                self?.saveRefreshedTokens(localAccountId: localAccountId, accessToken: accessToken, refreshToken: refreshToken)
            }
        }
    }

    private func apply(_ account: Account?) {
        guard let account else {
            selectedAccount = nil
            client = nil
            users = []
            artworkProfileTask?.cancel()
            artworkProfileTask = nil
            fetchedArtworkProfileID = nil
            return
        }
        // Keep the client, and the access token it may have refreshed, while
        // the account's credentials are unchanged.
        let previous = selectedAccount
        let switchedAccount = previous?.localAccountId != account.localAccountId
            || previous?.origin != account.origin
        let unchanged = !switchedAccount && previous?.credentials == account.credentials
        selectedAccount = account
        guard !unchanged || client == nil else {
            // Retries a profile lookup that failed earlier, on each reload.
            loadArtworkProfileIfNeeded()
            return
        }
        client = makeClient(for: account)
        if switchedAccount {
            usersTask?.cancel()
            usersTask = nil
            users = []
            artworkProfileTask?.cancel()
            artworkProfileTask = nil
            fetchedArtworkProfileID = nil
            artwork.reset()
        }
        loadArtworkProfileIfNeeded()
    }
}
