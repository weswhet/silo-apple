import Foundation
import OSLog
import SwiftUI

// The Silo app's `ServerSetupViewModel`, ported to Silo Dash: the same
// address parsing, candidate order (HTTPS, then HTTP, then Silo's port 8090),
// bare-name lookup, plain-HTTP prompt and errors. A successful connect hands
// the server's address to `onConnected` instead of saving it in the app's
// server registry, which Silo Dash must never write.

enum ServerSetupScheme: String, CaseIterable, Identifiable {
    case auto = "Auto"
    case https = "HTTPS"
    case http = "HTTP"

    var id: String { rawValue }

    var label: LocalizedStringResource {
        switch self {
        case .auto: .setupSchemeAuto
        case .https: .setupSchemeHttps
        case .http: .setupSchemeHttp
        }
    }

    var urlScheme: String? {
        switch self {
        case .auto: nil
        case .https: "https"
        case .http: "http"
        }
    }
}

/// `GET /api/v2/system/setup`.
struct SetupStatus: Decodable, Sendable {
    let needsSetup: Bool
}

/// Servers Silo Dash connected to, newest first, for the Recent list.
enum RecentServers {
    private static let key = "dash.recentServers"
    private static let limit = 3

    static var all: [String] {
        UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    static func remember(_ url: String) {
        var list = all.filter { $0.caseInsensitiveCompare(url) != .orderedSame }
        list.insert(url, at: 0)
        UserDefaults.standard.set(Array(list.prefix(limit)), forKey: key)
    }
}

@MainActor
@Observable
final class ServerSetupViewModel {
    var host: String = ""
    var selectedScheme: ServerSetupScheme = .auto
    var port: String = ""
    @ObservationIgnored private var submitted: (host: String, scheme: ServerSetupScheme, port: String)?
    @ObservationIgnored private var connectTask: Task<Void, Never>?
    var showsAdvancedOptions: Bool = false
    var isLoading: Bool = false
    private(set) var error: FormError?
    private(set) var discoveryError: FormError?
    private(set) var connectingServerID: DiscoveredServer.ID?

    /// Host port the stock silo-server compose file publishes for the API.
    static let nativeServerPort = "8090"

    typealias ServerCheck = @Sendable (String) async throws -> (url: String, status: SetupStatus)
    typealias BareNameResolver = @Sendable (String) async -> String?

    private let checkServer: ServerCheck
    private let resolveBareName: BareNameResolver
    /// Where a connected server goes: its normalized address, and whether
    /// it still needs setup.
    @ObservationIgnored var onConnected: @MainActor (String, Bool) -> Void = { _, _ in }

    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "org.siloserver.silo.dash",
                                       category: "ServerSetup")

    init(
        checkServer: @escaping ServerCheck = ServerSetupViewModel.probe,
        resolveBareName: @escaping BareNameResolver = {
            await OverlayNameResolver(timeout: ServerIdentity.probeTimeout).resolve(name: $0)?.origin
        }
    ) {
        self.checkServer = checkServer
        self.resolveBareName = resolveBareName
    }

    /// Probes one candidate by explicit URL, as `AuthService.checkServer`
    /// does, without saving anything: a plain-HTTP address its overlay
    /// redirects to HTTPS becomes that HTTPS origin, then the server must
    /// answer setup status.
    nonisolated static func probe(_ url: String) async throws -> (url: String, status: SetupStatus) {
        var normalized = ServerRegistry.normalize(url: url)
        if normalized.lowercased().hasPrefix("http://"),
           let secure = await OverlayNameResolver(timeout: ServerIdentity.probeTimeout).secureOrigin(redirectedFrom: normalized) {
            normalized = secure
        }
        try Task.checkCancellation()
        let status: SetupStatus = try await DashAPIClient.publicGet(origin: normalized, path: "/api/v2/system/setup")
        return (normalized, status)
    }

    fileprivate enum Source: Equatable {
        case typed(bareName: String?)
        case discovered(DiscoveredServer.ID)
    }

    struct InsecurePrompt: Equatable {
        let address: String
        fileprivate let remaining: [String]
        fileprivate let attempted: [String]
        fileprivate let source: Source
    }

    private(set) var insecurePrompt: InsecurePrompt?

    func begin(_ attempt: @escaping @MainActor () async -> Void) {
        guard connectTask == nil else { return }
        connectTask = Task {
            await attempt()
            connectTask = nil
        }
    }

    func cancelConnect() {
        connectTask?.cancel()
    }

    func connect() async {
        guard !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            error = FormError(AppLanguage.string(.setupErrorEmpty))
            return
        }

        var candidates: [String]
        do {
            candidates = try buildCandidateURLs()
        } catch {
            let portTypedInAddress = (try? parseInput())?.portOverride != nil
            let portFieldAtFault = (error as? ServerSetupValidationError) == .invalidPort && !portTypedInAddress
            if portFieldAtFault { showsAdvancedOptions = true }
            self.error = FormError(error.localizedDescription, field: portFieldAtFault ? .port : nil)
            return
        }

        insecurePrompt = nil
        let allowInsecure = selectedScheme == .http || typedScheme == "http"
        let bareName = selectedScheme == .auto && port.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && OverlayNameResolver.isBareName(host) ? host.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        await run(candidates: candidates, attempted: [], allowInsecure: allowInsecure, source: .typed(bareName: bareName))
    }

    func connect(to server: DiscoveredServer) async {
        guard !isLoading else { return }
        insecurePrompt = nil
        await run(candidates: [server.url], attempted: [], allowInsecure: false, source: .discovered(server.id))
    }

    func useRecent(_ url: String) {
        host = url
        selectedScheme = .auto
        port = ""
    }

    func confirmInsecure(_ prompt: InsecurePrompt? = nil) async {
        guard let prompt = prompt ?? insecurePrompt else { return }
        insecurePrompt = nil
        await run(candidates: prompt.remaining, attempted: prompt.attempted, allowInsecure: true, source: prompt.source)
    }

    func restoreSubmittedInputs() {
        guard let submitted else { return }
        if host != submitted.host { host = submitted.host }
        if selectedScheme != submitted.scheme { selectedScheme = submitted.scheme }
        if port != submitted.port { port = submitted.port }
    }

    func clearError() {
        error = nil
        discoveryError = nil
    }

    func dismissInsecurePrompt() {
        insecurePrompt = nil
    }

    func cancelInsecure(_ prompt: InsecurePrompt? = nil) {
        let source = (prompt ?? insecurePrompt)?.source
        insecurePrompt = nil
        if case .typed = source {
            error = FormError(AppLanguage.string(.setupErrorHttpsOnly))
        }
    }

    /// The server answered but still needs its first-run setup: the app's
    /// "This server isn't ready" copy, on the address field.
    func showNeedsSetup() {
        reset()
        error = FormError(AppLanguage.string(.setupNotReadyTitle) + ". " + AppLanguage.string(.setupNotReadyLead))
    }

    /// The connect finished somewhere else (the sign-in screen); the
    /// "Connecting…" state it kept for the transition ends.
    func reset() {
        isLoading = false
        submitted = nil
        connectingServerID = nil
    }

    private func run(candidates: [String], attempted previous: [String], allowInsecure: Bool, source: Source) async {
        isLoading = true
        submitted = (host, selectedScheme, port)
        if case .discovered(let id) = source { connectingServerID = id }
        clearError()
        var connected = false
        defer {
            if !connected {
                isLoading = false
                submitted = nil
                connectingServerID = nil
            }
        }

        var candidates = candidates
        var attempted = previous
        var lastError: Error?
        /// A version mismatch one candidate proved; it explains the whole
        /// attempt (the app's `UpdateRequirement`).
        var updateRequirement: DashAPIClient.APIError?
        var lookedUpBareName = false
        var index = 0
        while index < candidates.count {
            guard !Task.isCancelled else { return }
            let candidate = candidates[index]
            if !allowInsecure, candidate.lowercased().hasPrefix("http://") {
                // A secure address already proved a version mismatch; asking to
                // drop encryption would not change the answer.
                if let updateRequirement {
                    fail(FormError(updateRequirement.localizedDescription), source: source)
                    return
                }
                if case .typed(let bareName?) = source, !lookedUpBareName {
                    lookedUpBareName = true
                    if let origin = await resolveBareName(bareName), !attempted.contains(origin) {
                        candidates.insert(origin, at: index)
                    }
                    continue
                }
                insecurePrompt = InsecurePrompt(
                    address: ServerBranding.hostLabel(candidate),
                    remaining: Array(candidates[index...]),
                    attempted: attempted,
                    source: source
                )
                return
            }
            index += 1
            attempted.append(candidate)
            do {
                let result = try await checkServer(candidate)
                guard !Task.isCancelled else { return }
                connected = true
                RecentServers.remember(result.url)
                onConnected(result.url, result.status.needsSetup)
                return
            } catch let connectError {
                lastError = connectError
                if case DashAPIClient.APIError.updateRequired = connectError, updateRequirement == nil {
                    updateRequirement = connectError as? DashAPIClient.APIError
                }
            }
        }

        guard !Task.isCancelled else { return }
        Self.logger.error(
            "Server autodiscovery failed candidates=\(attempted.joined(separator: ", "), privacy: .public) lastError=\(String(describing: lastError), privacy: .public)"
        )
        fail(FormError(updateRequirement?.localizedDescription ?? AppLanguage.string(.setupErrorUnreachable)), source: source)
    }

    private func fail(_ failure: FormError, source: Source) {
        switch source {
        case .typed: error = failure
        case .discovered: discoveryError = failure
        }
    }

    private var typedScheme: String? {
        let raw = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = raw.range(of: "://") else { return nil }
        return raw[..<range.lowerBound].lowercased()
    }

    func buildCandidateURLs() throws -> [String] {
        let parsed = try parseInput()
        let explicitPort = try normalizedPort(parsed.portOverride ?? port)
        let schemes = candidateSchemes(parsedScheme: parsed.schemeOverride)

        var candidates: [String] = []
        for scheme in schemes {
            candidates.append(try makeURL(scheme: scheme, host: parsed.host, port: explicitPort, path: parsed.path))
        }
        if selectedScheme == .auto, explicitPort == nil {
            candidates.append(try makeURL(scheme: "http", host: parsed.host, port: Self.nativeServerPort, path: parsed.path))
        }
        var seen = Set<String>()
        return candidates.filter { seen.insert($0).inserted }
    }

    private func candidateSchemes(parsedScheme: String?) -> [String] {
        if let explicit = selectedScheme.urlScheme { return [explicit] }
        if let parsedScheme { return [parsedScheme] }
        return ["https", "http"]
    }

    private func parseInput() throws -> ParsedServerInput {
        let rawHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !rawHost.isEmpty else { throw ServerSetupValidationError.missingHost }

        let parseValue = rawHost.contains("://") ? rawHost : "https://\(rawHost)"
        if let components = URLComponents(string: parseValue),
           let parsedHost = components.host?.trimmingCharacters(in: .whitespacesAndNewlines),
           !parsedHost.isEmpty {
            let parsedScheme = rawHost.contains("://") ? components.scheme?.lowercased() : nil
            return ParsedServerInput(
                schemeOverride: parsedScheme,
                host: parsedHost,
                portOverride: components.port.map(String.init),
                path: normalizedPath(components.percentEncodedPath)
            )
        }
        throw ServerSetupValidationError.invalidHost
    }

    private func normalizedPort(_ value: String) throws -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.allSatisfy(\.isNumber), let intValue = Int(trimmed), (1...65535).contains(intValue) else {
            throw ServerSetupValidationError.invalidPort
        }
        return String(intValue)
    }

    private func normalizedPath(_ path: String) -> String {
        guard !path.isEmpty, path != "/" else { return "" }
        var normalized = path
        while normalized.hasSuffix("/") { normalized.removeLast() }
        return normalized
    }

    private func makeURL(scheme: String, host: String, port: String?, path: String) throws -> String {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        if let port, !((scheme == "https" && port == "443") || (scheme == "http" && port == "80")) {
            components.port = Int(port)
        }
        components.percentEncodedPath = path
        guard let url = components.url?.absoluteString else { throw ServerSetupValidationError.invalidHost }
        return ServerRegistry.normalize(url: url)
    }
}

private struct ParsedServerInput {
    let schemeOverride: String?
    let host: String
    let portOverride: String?
    let path: String
}

private enum ServerSetupValidationError: LocalizedError {
    case missingHost
    case invalidHost
    case invalidPort

    var errorDescription: String? {
        switch self {
        case .missingHost: return AppLanguage.string(.setupErrorEmpty)
        case .invalidHost: return AppLanguage.string(.setupErrorInvalidAddress)
        case .invalidPort: return AppLanguage.string(.setupErrorInvalidPort)
        }
    }
}

extension View {
    /// Puts back the submitted address, protocol and port when one is edited
    /// during a connect.
    func keepsSubmittedServerInputs(_ model: ServerSetupViewModel) -> some View {
        onChange(of: model.host) { model.restoreSubmittedInputs() }
            .onChange(of: model.selectedScheme) { model.restoreSubmittedInputs() }
            .onChange(of: model.port) { model.restoreSubmittedInputs() }
    }

    /// Asks before a connect continues over plain HTTP.
    func serverInsecurePromptAlert(_ model: ServerSetupViewModel) -> some View {
        alert(
            Text(.setupCleartextTitle),
            isPresented: Binding(
                get: { model.insecurePrompt != nil },
                set: { if !$0 { model.dismissInsecurePrompt() } }
            ),
            presenting: model.insecurePrompt
        ) { prompt in
            Button(.commonCancel, role: .cancel) { model.cancelInsecure(prompt) }
            Button(.setupCleartextConnect) {
                model.begin { await model.confirmInsecure(prompt) }
            }
        } message: { prompt in
            Text(.setupCleartextBody(prompt.address))
        }
    }
}
