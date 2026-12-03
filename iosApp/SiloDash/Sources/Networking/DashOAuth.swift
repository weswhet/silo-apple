import CryptoKit
import Foundation
import Security

/// Silo Dash's side of the server's native OAuth handshake, the one the Silo
/// app runs (`NativeSignIn` in `ExternalSignIn.swift`; silo-server
/// `docs/architecture/external-sign-in.md`, "Native apps"):
///
/// 1. Make a random `app_state` and a PKCE verifier; send the S256 challenge.
/// 2. Open the provider's native start, always under the saved server base,
///    in the system's web authentication sheet.
/// 3. The server finishes with the provider and redirects to the fixed app
///    URI `org.siloserver.silo:/auth/callback` with `code`, `state`, `server`
///    and `iss` (the origin where the native start first arrived), or
///    `error`. The authentication sheet catches it, so Silo Dash needs no
///    URL scheme of its own.
/// 4. Check `state`, `server`, and `iss`, then redeem the code with the
///    verifier at the same base (`DashAPIClient.completeOAuthLogin`).
///
/// Neither the code, the verifier, nor any token is logged.
enum DashOAuth {
    static let callbackScheme = "org.siloserver.silo"
    static let callbackPath = "/auth/callback"

    /// One handshake in progress.
    struct Flow: Sendable {
        let origin: String
        let startURL: URL
        let verifier: String
        let state: String
        let serverId: String
        let issuer: String
    }

    /// Starts a handshake for `provider` on the server at `origin`, whose
    /// verified identity is `serverId`. The start URL keeps only the API path
    /// of `native_start_path`, under the saved base, so the browser never
    /// opens another origin. `selectAccount` asks the provider to let the
    /// person pick another account ("Use a different account").
    static func begin(_ provider: AuthProvider, origin: String, serverId: String?, selectAccount: Bool) throws -> Flow {
        guard let serverId, !serverId.isEmpty else { throw SignInFailure.serverIdentityUnavailable }
        guard let start = SignInOptions.nativeStart(of: provider),
              let base = URL(string: ServerRegistry.normalize(url: origin)),
              let issuer = Self.origin(of: base),
              var components = URLComponents(url: base, resolvingAgainstBaseURL: false),
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            throw SignInFailure.invalidStartURL
        }
        components.percentEncodedPath = ServerRegistry.normalize(url: components.percentEncodedPath) + start.apiPath

        let verifier = randomToken()
        let state = randomToken()
        var own = [
            URLQueryItem(name: "code_challenge", value: challenge(for: verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "app_state", value: state),
        ]
        if selectAccount { own.append(URLQueryItem(name: "prompt", value: "select_account")) }
        let names = Set(own.map(\.name))
        components.queryItems = start.queryItems.filter { !names.contains($0.name) } + own
        guard let url = components.url, Self.origin(of: url) == issuer else { throw SignInFailure.invalidStartURL }
        return Flow(origin: origin, startURL: url, verifier: verifier, state: state, serverId: serverId, issuer: issuer)
    }

    /// The one-time code in `callback`, after checking it belongs to `flow`.
    static func code(from callback: URL, flow: Flow) throws -> String {
        guard callback.scheme?.lowercased() == callbackScheme,
              let components = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              components.path == callbackPath else {
            throw SignInFailure.incompleteCallback
        }
        var values: [String: String] = [:]
        for item in components.queryItems ?? [] where values[item.name] == nil {
            values[item.name] = item.value ?? ""
        }
        guard let state = values["state"], !state.isEmpty, state == flow.state else { throw SignInFailure.stateMismatch }
        guard let server = values["server"], !server.isEmpty, server == flow.serverId else { throw SignInFailure.differentServer }
        guard let issuer = values["iss"].flatMap(issuerOrigin), issuer == flow.issuer else { throw SignInFailure.differentServer }
        if let reason = values["error"] { throw SignInFailure.provider(reason: reason) }
        guard let code = values["code"], !code.isEmpty, values["link"] != "1" else { throw SignInFailure.incompleteCallback }
        return code
    }

    // MARK: - Helpers

    /// `scheme://host[:port]`, lowercased, with a default port dropped and
    /// an IPv6 host in RFC 5952 form. The server writes `iss` from the Host
    /// header the browser sent, which compresses IPv6, so a saved
    /// `[fd00:0:0:0:0:0:0:5]` must compare as `[fd00::5]`. Same rule as the
    /// Silo app's `NativeSignIn.origin(of:)`.
    static func origin(of url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              var host = components.percentEncodedHost?.lowercased(), !host.isEmpty else { return nil }
        if host.contains(":") {
            let literal = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
            host = "[\(compressIPv6(literal) ?? literal)]"
        }
        var port = components.port
        if (scheme == "https" && port == 443) || (scheme == "http" && port == 80) { port = nil }
        return "\(scheme)://\(host)" + (port.map { ":\($0)" } ?? "")
    }

    /// An IPv6 literal in RFC 5952 form. Ported from the Silo app.
    static func compressIPv6(_ literal: String) -> String? {
        let halves = literal.components(separatedBy: "::")
        guard halves.count <= 2 else { return nil }
        func groups(_ part: String) -> [String] { part.isEmpty ? [] : part.components(separatedBy: ":") }
        let left = groups(halves[0])
        let right = halves.count == 2 ? groups(halves[1]) : []
        let missing = 8 - left.count - right.count
        guard halves.count == 2 ? missing >= 1 : missing == 0 else { return nil }
        var values: [UInt16] = []
        for group in left + Array(repeating: "0", count: missing) + right {
            guard (1...4).contains(group.count), group.allSatisfy(\.isHexDigit),
                  let value = UInt16(group, radix: 16) else { return nil }
            values.append(value)
        }
        var bestStart = -1
        var bestLength = 1
        var index = 0
        while index < values.count {
            guard values[index] == 0 else {
                index += 1
                continue
            }
            let start = index
            while index < values.count, values[index] == 0 { index += 1 }
            if index - start > bestLength {
                bestStart = start
                bestLength = index - start
            }
        }
        let hex = values.map { String($0, radix: 16) }
        guard bestStart >= 0 else { return hex.joined(separator: ":") }
        return hex[..<bestStart].joined(separator: ":") + "::" + hex[(bestStart + bestLength)...].joined(separator: ":")
    }

    /// The redirect's `iss` as an origin: an absolute http(s) URL with no
    /// credentials, path, query or fragment.
    static func issuerOrigin(_ raw: String) -> String? {
        guard let url = URL(string: raw),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.percentEncodedPath.isEmpty || components.percentEncodedPath == "/" else { return nil }
        return origin(of: url)
    }

    /// 32 random bytes as unpadded base64url: a valid PKCE verifier and
    /// `app_state`.
    static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "system random source unavailable")
        return base64URL(Data(bytes))
    }

    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
