import Foundation
import Observation

/// The server the login screen signs in to, and its branding: the app's
/// `SignInServerModel`. Tints the brand light with the server's accent.
@MainActor
@Observable
final class SignInServerModel {
    let serverURL: String
    private(set) var branding: ServerBranding?

    init(serverURL: String) {
        self.serverURL = serverURL
    }

    var serverName: String { ServerBranding.displayName(branding, serverURL: serverURL) }
    var hostLabel: String { ServerBranding.hostLabel(serverURL) }

    func load() async {
        MarqueeScene.shared.showServer(accentHex: nil)
        guard let document: ServerBrandingDocument = try? await DashAPIClient.publicGet(
            origin: serverURL, path: ServerIdentity.brandingPath
        ), !Task.isCancelled else { return }
        let fresh = ServerBranding(document: document, baseURL: serverURL)
        branding = fresh
        MarqueeScene.shared.showServer(accentHex: fresh.accentColor)
    }
}

/// The app's `LoginViewModel`, ported to Silo Dash: the same discovery rules,
/// password, browser (Google) and network sign-in, and error copy. Sign-ins
/// end in `DashSession`, which keeps only admin accounts. Silo Dash also
/// accepts an admin API key here.
@MainActor
@Observable
final class LoginViewModel {
    let serverURL: String
    var username: String = ""
    var password: String = ""
    var apiKey: String = ""
    var isLoading: Bool = false
    var error: FormError?
    var discovery: SignInDiscovery = .loading
    @ObservationIgnored private var discoveryReads = 0
    /// The verified identity the browser handshake's redirect must name.
    private(set) var serverId: String?
    var providerInFlight: String?
    var networkSignInError: FormError?

    init(serverURL: String) {
        self.serverURL = serverURL
    }

    var signInOptions: SignInOptions? { discovery.options }

    var showsPasswordForm: Bool {
        switch discovery {
        case .loading: return false
        case .failed: return true
        case .loaded(let options): return options.showsPasswordForm
        }
    }

    var browserProviders: [AuthProvider] { signInOptions?.browserProviders ?? [] }
    var networkProviders: [AuthProvider] { signInOptions?.networkProviders ?? [] }
    var offersNoSignIn: Bool { signInOptions?.offersNoSignIn == true }
    var offersAccountChoice: Bool { signInOptions?.supportsSelectAccount == true && !browserProviders.isEmpty }
    var isBusy: Bool { isLoading || providerInFlight != nil }

    /// Reads provider discovery. `showsLoading: false` refreshes behind the
    /// current screen and keeps loaded options when that read fails.
    func loadSignInOptions(showsLoading: Bool = true) async {
        discoveryReads += 1
        let read = discoveryReads
        if showsLoading { discovery = .loading }
        let origin = serverURL
        async let identity: ServerIdentityDocument? = try? DashAPIClient.publicGet(origin: origin, path: ServerIdentity.identityPath)
        // Both discovery documents read as the app reads them: one the server
        // doesn't serve is "older server" (nil), any other failure fails
        // discovery, which shows Retry rather than silently hiding providers.
        async let providers: Result<AuthProviderList?, Error> = Self.discoveryRead(origin: origin, path: "/api/v2/auth/providers")
        async let oauth: Result<OAuthCapabilities?, Error> = Self.discoveryRead(origin: origin, path: "/api/v2/auth/oauth/capabilities")
        let (identityValue, providersValue, oauthValue) = await (identity, providers, oauth)
        guard !Task.isCancelled, read == discoveryReads else { return }
        serverId = ServerIdentity.usable(identityValue?.serverId) ?? serverId
        if case .success(let list) = providersValue, case .success(let capabilities) = oauthValue {
            discovery = .loaded(SignInOptions(providers: list, oauth: capabilities))
        } else if showsLoading || discovery.options == nil {
            discovery = .failed
        }
    }

    private static func discoveryRead<T: Decodable & Sendable>(origin: String, path: String) async -> Result<T?, Error> {
        do {
            return .success(try await DashAPIClient.publicGet(origin: origin, path: path))
        } catch DashAPIClient.APIError.unavailable {
            return .success(nil)
        } catch DashAPIClient.APIError.updateRequired(app: false) {
            return .success(nil)
        } catch {
            return .failure(error)
        }
    }

    /// The server's verified identity, read again when discovery missed it,
    /// as the app reads it before every browser sign-in.
    private func verifiedServerId() async -> String? {
        if let serverId { return serverId }
        let document: ServerIdentityDocument? = try? await DashAPIClient.publicGet(origin: serverURL, path: ServerIdentity.identityPath)
        serverId = ServerIdentity.usable(document?.serverId)
        return serverId
    }

    @discardableResult
    func login(session: DashSession) async -> Bool {
        guard !username.trimmingCharacters(in: .whitespaces).isEmpty else {
            error = FormError(AppLanguage.string(.signInErrorUsernameMissing), field: .username)
            return false
        }
        guard !password.isEmpty else {
            error = FormError(AppLanguage.string(.signInErrorPasswordMissing))
            return false
        }
        isLoading = true
        error = nil
        networkSignInError = nil
        defer { isLoading = false }
        do {
            try await session.signIn(server: serverURL, username: username, password: password)
            return true
        } catch let loginError {
            error = FormError(Self.message(for: loginError, browserProviders: browserProviders))
            return false
        }
    }

    @discardableResult
    func signInWithAPIKey(session: DashSession) async -> Bool {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            try await session.signIn(server: serverURL, apiKey: apiKey)
            return true
        } catch DashAPIClient.APIError.signedOut {
            error = FormError("The server didn't accept this API key.")
            return false
        } catch let keyError {
            error = FormError(keyError.localizedDescription)
            return false
        }
    }

    @discardableResult
    func signInWithNetworkIdentity(_ provider: AuthProvider, session: DashSession) async -> Bool {
        guard !isBusy else { return false }
        providerInFlight = provider.id
        error = nil
        networkSignInError = nil
        defer { providerInFlight = nil }
        do {
            try await session.signInWithNetworkIdentity(provider: provider, origin: serverURL)
            return true
        } catch let networkError {
            networkSignInError = Self.networkSignInMessage(for: networkError, provider: provider).map { FormError($0) }
            return false
        }
    }

    /// Signs in through `provider` in the system browser. Closing the sheet
    /// is not an error.
    @discardableResult
    func signIn(
        with provider: AuthProvider,
        choosingAccount: Bool,
        session: DashSession,
        authenticate: @escaping (URL) async throws -> URL
    ) async -> Bool {
        guard !isBusy else { return false }
        let selectAccount = signInOptions?.supportsSelectAccount == true && choosingAccount
        providerInFlight = provider.id
        error = nil
        networkSignInError = nil
        defer { providerInFlight = nil }
        do {
            let serverId = await verifiedServerId()
            try await session.signIn(provider: provider, origin: serverURL, serverId: serverId,
                                     selectAccount: selectAccount, authenticate: authenticate)
            return true
        } catch {
            self.error = Self.browserSignInMessage(for: error).map { FormError($0) }
            return false
        }
    }

    /// Copy for a failed browser sign-in; nil when the person canceled it.
    static func browserSignInMessage(for error: Error) -> String? {
        if let failure = error as? SignInFailure { return failure == .canceled ? nil : failure.message }
        if error is CancellationError { return nil }
        if (error as NSError).domain == "com.apple.AuthenticationServices.WebAuthenticationSession",
           (error as NSError).code == 1 { return nil }
        return message(for: error)
    }

    /// The sign-in failure as the login form shows it, worded as the app
    /// words it. Only a problem document's status blames the credentials; a
    /// bare 401 or 403 may come from a proxy in front of the server.
    static func message(for error: Error, browserProviders: [AuthProvider] = []) -> String {
        // A bare 429 still reads as rate limiting: limiters may answer
        // without a problem body. Any other bare status, from a proxy in
        // front of the server, never blames the credentials.
        if case DashAPIClient.APIError.status(429, _) = error { return AppLanguage.string(.signInErrorTooManyAttempts) }
        guard case let DashAPIClient.APIError.problem(status, identifier, _) = error else {
            return error.localizedDescription
        }
        if let identifier, let text = externalSignInText(identifier, browserProviders: browserProviders) {
            return text
        }
        switch status {
        case 401: return AppLanguage.string(.tvSignInErrorInvalidCredentials)
        case 403: return AppLanguage.string(.signInErrorCantSignIn)
        case 400, 422: return AppLanguage.string(.signInErrorCheckCredentials)
        case 429: return AppLanguage.string(.signInErrorTooManyAttempts)
        default: return error.localizedDescription
        }
    }

    /// Copy for a failed "Continue as …": the app's
    /// `NetworkSignIn.signInMessage`. Nil when it was canceled.
    static func networkSignInMessage(for error: Error, provider: AuthProvider) -> String? {
        if error is CancellationError { return nil }
        let name = SignInOptions.providerName(for: provider)
        let status: Int
        switch error {
        case let DashAPIClient.APIError.problem(code, identifier, _):
            switch identifier {
            case "network_identity_required":
                return AppLanguage.string(.tvSignInErrorNetworkIdentityRequired(name))
            case "not_permitted":
                return AppLanguage.string(.tvSignInErrorNetworkNotPermitted(name))
            case "email_in_use":
                return AppLanguage.string(.signInErrorNetworkEmailInUse(name))
            case "permission_denied":
                return SignInFailure.reasonText("account_disabled")
            case "account_required", "identity_linked_elsewhere", "provider_unavailable":
                return SignInFailure.reasonText(identifier ?? "")
            default:
                status = code
            }
        case let DashAPIClient.APIError.status(code, _):
            status = code
        default:
            return message(for: error)
        }
        switch status {
        case 404: return AppLanguage.string(.settingsSignInProviderGone)
        case 429: return AppLanguage.string(.signInErrorTooManyAttempts)
        case 503: return SignInFailure.reasonText("provider_unavailable")
        default: return SignInFailure.reasonText("login_failed")
        }
    }

    private static func externalSignInText(_ identifier: String, browserProviders: [AuthProvider]) -> String? {
        switch identifier {
        case "local_login_disabled":
            switch browserProviders.count {
            case 0: return AppLanguage.string(.signInErrorPasswordOff)
            case 1: return AppLanguage.string(.signInErrorPasswordOffUseProvider(SignInOptions.providerName(for: browserProviders[0])))
            default: return AppLanguage.string(.signInErrorPasswordOffUseProviderAbove)
            }
        case "password_expired", "not_permitted", "email_in_use", "identity_linked_elsewhere", "provider_unavailable",
             "account_required":
            return SignInFailure.reasonText(identifier)
        default:
            return nil
        }
    }
}
