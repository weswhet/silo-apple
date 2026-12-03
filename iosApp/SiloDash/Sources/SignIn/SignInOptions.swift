import Foundation

// The Silo app's sign-in discovery rules (`APIv2ExternalSignInModels.swift`,
// `NetworkSignIn.swift`, `ExternalSignInError`), ported onto Silo Dash's own
// models so the login screen offers exactly what the app's does.

/// One entry of `GET /api/v2/auth/providers`.
struct AuthProvider: Decodable, Hashable, Sendable, Identifiable {
    let id: String
    let displayName: String
    /// `credentials`, `oauth` (the browser handshake) or `network` (the
    /// provider's network says who owns the device). Others are ignored.
    let mode: String
    var iconUrl: String? = nil
    var nativeStartPath: String? = nil
    var networkSignInPath: String? = nil
    var networkIdentity: NetworkIdentity? = nil

    struct NetworkIdentity: Decodable, Hashable, Sendable {
        var displayName: String? = nil
        var username: String? = nil

        var name: String? {
            for value in [displayName, username] {
                if let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty { return trimmed }
            }
            return nil
        }
    }

    var isOAuth: Bool { mode == "oauth" }
    var isNetwork: Bool { mode == "network" }
}

/// `GET /api/v2/auth/providers`.
struct AuthProviderList: Decodable, Sendable {
    let items: [AuthProvider]
    /// Absent from servers that predate external sign-in, which took one.
    var passwordLogin: Bool? = nil
}

/// `GET /api/v2/auth/oauth/capabilities`.
struct OAuthCapabilities: Decodable, Sendable {
    var available: Bool? = nil
    var native: Bool? = nil
    var selectAccount: Bool? = nil

    var supportsNative: Bool { native == true && available != false }
}

/// `GET /api/v2/system/identity`.
struct ServerIdentityDocument: Decodable, Hashable, Sendable {
    let serverId: String
}

/// What a server offers the login screen: the app's `SignInOptions`.
struct SignInOptions: Equatable, Sendable {
    /// OAuth providers this app can run in a browser.
    let browserProviders: [AuthProvider]
    let acceptsPasswords: Bool
    let supportsSelectAccount: Bool
    /// "Continue as …" providers with a usable sign-in path.
    let networkProviders: [AuthProvider]

    var showsPasswordForm: Bool { acceptsPasswords }
    var offersNoSignIn: Bool { !acceptsPasswords && browserProviders.isEmpty && networkProviders.isEmpty }

    static let passwordOnly = SignInOptions(browserProviders: [], acceptsPasswords: true,
                                            supportsSelectAccount: false, networkProviders: [])

    init(browserProviders: [AuthProvider], acceptsPasswords: Bool, supportsSelectAccount: Bool,
         networkProviders: [AuthProvider]) {
        self.browserProviders = browserProviders
        self.acceptsPasswords = acceptsPasswords
        self.supportsSelectAccount = supportsSelectAccount
        self.networkProviders = networkProviders
    }

    /// The app's rule: passwords unless discovery says no provider takes
    /// one; a browser provider needs a native start of the expected shape on
    /// a server that serves apps; a network provider needs a sign-in path.
    init(providers: AuthProviderList?, oauth: OAuthCapabilities?) {
        guard let providers else {
            self = .passwordOnly
            return
        }
        let native = oauth?.supportsNative == true
        browserProviders = native ? providers.items.filter { $0.isOAuth && Self.nativeStart(of: $0) != nil } : []
        acceptsPasswords = providers.passwordLogin ?? true
        supportsSelectAccount = native && oauth?.selectAccount == true
        networkProviders = providers.items.filter { $0.isNetwork && Self.networkSignInPath(of: $0) != nil }
    }

    struct NativeStart: Equatable, Sendable {
        let apiPath: String
        let queryItems: [URLQueryItem]
    }

    static func nativeStart(of provider: AuthProvider) -> NativeStart? {
        ServerAuthPath.relative(provider.nativeStartPath, suffix: ServerAuthPath.nativeStart, allowsQuery: true)
            .map { NativeStart(apiPath: $0.apiPath, queryItems: $0.queryItems) }
    }

    /// `/api/v2/auth/network/<id>/sign-in` below the saved base.
    static func networkSignInPath(of provider: AuthProvider) -> String? {
        guard provider.isNetwork else { return nil }
        return ServerAuthPath.relative(provider.networkSignInPath, suffix: ServerAuthPath.networkSignIn,
                                       allowsQuery: false)?.apiPath
    }

    /// "Sign in with <name>", unless the plugin wrote the whole label.
    static func buttonTitle(for provider: AuthProvider) -> String {
        let name = provider.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return "Sign in with single sign-on" }
        let lowered = name.lowercased()
        if ["sign in", "log in", "login", "continue with"].contains(where: { lowered.hasPrefix($0) }) {
            return name
        }
        return "Sign in with \(name)"
    }

    static func providerName(for provider: AuthProvider) -> String {
        let name = provider.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["sign in with ", "log in with ", "login with ", "continue with "]
        where name.lowercased().hasPrefix(prefix) {
            let rest = String(name.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty { return rest }
        }
        return name.isEmpty ? "single sign-on" : name
    }

    static func iconURL(for provider: AuthProvider, serverURL: String) -> URL? {
        guard let raw = provider.iconUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let resolved: URL?
        if raw.hasPrefix("/") && !raw.hasPrefix("//") {
            resolved = URL(string: ServerRegistry.normalize(url: serverURL) + raw)
        } else {
            resolved = URL(string: raw)
        }
        guard let resolved, let scheme = resolved.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return nil }
        return resolved
    }

    // MARK: Network sign-in copy (the app's `NetworkSignIn`)

    static func networkButtonTitle(for provider: AuthProvider) -> String {
        if let name = provider.networkIdentity?.name { return AppLanguage.string(.tvSignInNetworkContinueAs(name)) }
        return AppLanguage.string(.tvSignInNetworkContinueWith(providerName(for: provider)))
    }

    static func networkViaLine(for provider: AuthProvider) -> String? {
        guard provider.networkIdentity?.name != nil else { return nil }
        return AppLanguage.string(.tvSignInNetworkVia(providerName(for: provider)))
    }
}

/// The login screen's state of discovery: the app's `SignInDiscovery`.
enum SignInDiscovery: Equatable, Sendable {
    case loading
    /// A read failed. The password form shows with a retry.
    case failed
    case loaded(SignInOptions)

    var options: SignInOptions? {
        if case .loaded(let options) = self { return options }
        return nil
    }
}

/// Why a browser or network sign-in didn't finish, worded as the app words it
/// (`ExternalSignInError`). `.canceled` shows nothing.
enum SignInFailure: LocalizedError, Equatable {
    case canceled
    case invalidStartURL
    case serverIdentityUnavailable
    case stateMismatch
    case differentServer
    case incompleteCallback
    case provider(reason: String)

    var errorDescription: String? { message }

    var message: String {
        switch self {
        case .canceled: return ""
        case .invalidStartURL: return AppLanguage.string(.signInProviderInvalidStartUrl)
        case .serverIdentityUnavailable: return AppLanguage.string(.signInProviderServerIdentityUnavailable)
        case .stateMismatch: return Self.reasonText("state_invalid")
        case .differentServer: return AppLanguage.string(.signInProviderDifferentServer)
        case .incompleteCallback: return Self.reasonText("login_failed")
        case .provider(let reason): return Self.reasonText(reason)
        }
    }

    static func reasonText(_ reason: String) -> String {
        let text: LocalizedStringResource = switch reason {
        case "not_permitted": .signInProviderReasonNotPermitted
        case "email_in_use": .signInErrorEmailInUse
        case "identity_linked_elsewhere": .signInProviderReasonLinkedElsewhere
        case "account_disabled": .signInProviderAccountDisabled
        case "provider_unavailable": .signInProviderReasonUnavailable
        case "state_invalid": .signInProviderReasonStateInvalid
        case "session_expired": .signInProviderReasonSessionExpired
        case "already_linked": .signInProviderReasonAlreadyLinked
        case "password_expired": .signInProviderReasonPasswordExpired
        case "account_required": .tvSignInErrorAccountRequired
        default: .signInProviderReasonFailed
        }
        return AppLanguage.string(text)
    }

    /// A completion refusal as the same copy: an expired, used or mismatched
    /// code means starting again.
    static func completionError(_ error: Error) -> Error {
        guard case let DashAPIClient.APIError.problem(status, identifier, _) = error, let identifier else { return error }
        switch identifier {
        case "invalid_grant": return SignInFailure.provider(reason: "state_invalid")
        case "invalid_token", "session_expired": return SignInFailure.provider(reason: "session_expired")
        case "not_permitted", "identity_linked_elsewhere", "email_in_use", "provider_unavailable", "account_disabled",
             "already_linked", "password_expired", "account_required":
            return SignInFailure.provider(reason: identifier)
        case "conflict" where status == 409:
            return SignInFailure.provider(reason: "already_linked")
        default: return error
        }
    }
}
