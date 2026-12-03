import AuthenticationServices
import SwiftUI

/// The Silo app's sign-in screen (`LoginView`), in Silo Dash: the server's
/// network and browser providers (such as Google) from discovery and, when
/// the server takes passwords, username and password. Same layout, copy and
/// components. Silo Dash adds one way in the app doesn't have: an admin API
/// key, folded behind a plain button at the bottom.
struct LoginView: View {
    let serverURL: String
    /// Back to server setup.
    var onChangeServer: () -> Void
    /// A sign-in finished and was saved.
    var onSignedIn: () -> Void

    @Environment(DashSession.self) private var session
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @Environment(\.scenePhase) private var scenePhase
    @State private var viewModel: LoginViewModel
    @State private var server: SignInServerModel
    @State private var choosesProviderForAccountSwitch = false
    @State private var expandsPasswordForm = false
    @State private var expandsAPIKeyForm = false
    @State private var passwordFailures = 0
    @FocusState private var focusedField: Field?

    private enum Field: Hashable { case username, password, apiKey }

    init(serverURL: String, onChangeServer: @escaping () -> Void, onSignedIn: @escaping () -> Void) {
        self.serverURL = serverURL
        self.onChangeServer = onChangeServer
        self.onSignedIn = onSignedIn
        _viewModel = State(initialValue: LoginViewModel(serverURL: serverURL))
        _server = State(initialValue: SignInServerModel(serverURL: serverURL))
    }

    var body: some View {
        MarqueeStage(scrim: .bottomDeep, frostStart: 0.40, onBack: viewModel.isBusy ? nil : { onChangeServer() }) {
            MarqueeTopBar {
                MarqueeIconButton(systemImage: "chevron.backward",
                                  accessibilityLabel: AppLanguage.string(.commonChangeServer)) {
                    onChangeServer()
                }
                .disabled(viewModel.isBusy)
            } trailing: {
                serverMenu
            }
        } content: {
            MarqueeHeadline(
                title: AppLanguage.string(.signInTitle),
                lead: server.branding?.loginSubtitle ?? AppLanguage.string(.signInLead(server.serverName))
            )
            options
                .padding(.top, 24)
                .animation(.easeInOut(duration: 0.2), value: viewModel.error)
                .animation(.easeInOut(duration: 0.2), value: viewModel.networkSignInError)
                .animation(.easeInOut(duration: 0.2), value: viewModel.discovery)
                .sensoryFeedback(.error, trigger: viewModel.error) { _, error in error != nil }
                .sensoryFeedback(.error, trigger: viewModel.networkSignInError) { _, error in error != nil }
        }
        .task {
            MarqueeScene.shared.focus = .account
            MarqueeScene.shared.personalTint = nil
            await server.load()
        }
        .task {
            await viewModel.loadSignInOptions()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, !viewModel.isBusy, viewModel.discovery != .loading else { return }
            Task { await viewModel.loadSignInOptions(showsLoading: false) }
        }
        .confirmationDialog(.signInDifferentAccount, isPresented: $choosesProviderForAccountSwitch,
                            titleVisibility: .visible) {
            ForEach(viewModel.browserProviders) { provider in
                Button(SignInOptions.buttonTitle(for: provider)) { signIn(with: provider, choosingAccount: true) }
            }
            Button(.commonCancel, role: .cancel) {}
        }
        .marqueeTransparentNavigation()
        .navigationBarBackButtonHidden()
    }

    private var serverMenu: some View {
        Menu {
            Section(server.hostLabel) {
                Button {
                    onChangeServer()
                } label: {
                    Label(.signInUseDifferentServer, systemImage: "server.rack")
                }
            }
        } label: {
            MarqueeServerChipLabel(name: server.serverName, markURL: server.branding?.markURL)
        }
        .menuStyle(.button)
        .buttonStyle(.marqueePressable)
        .disabled(viewModel.isBusy)
        .accessibilityLabel(.shellMarqueeServerChip(server.serverName))
    }

    // MARK: - Options

    @ViewBuilder
    private var options: some View {
        if viewModel.discovery == .loading {
            loadingSkeleton
        } else {
            VStack(spacing: 0) {
                if !viewModel.networkProviders.isEmpty {
                    networkButtons
                    if let error = viewModel.networkSignInError {
                        MarqueeErrorText(error.message)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 10)
                    }
                    if !viewModel.browserProviders.isEmpty || viewModel.showsPasswordForm {
                        MarqueeLabeledDivider(text: AppLanguage.string(.signInDividerOr))
                            .padding(.vertical, 18)
                    }
                }

                if !viewModel.browserProviders.isEmpty {
                    providerButtons
                    if viewModel.offersAccountChoice {
                        differentAccountButton
                            .padding(.top, 6)
                    }
                }

                if viewModel.offersNoSignIn {
                    MarqueeErrorText(AppLanguage.string(.signInErrorNoUsableMethod))
                }

                if viewModel.discovery == .failed {
                    discoveryFailedRow
                        .padding(.bottom, 14)
                }

                if viewModel.showsPasswordForm {
                    if !viewModel.browserProviders.isEmpty {
                        MarqueeLabeledDivider(text: AppLanguage.string(foldsPasswordForm ? LocalizedStringResource.signInDividerOr : .signInDividerOrPassword))
                            .padding(.vertical, 18)
                    }
                    if foldsPasswordForm {
                        Button {
                            withAnimation(SiloTheme.springAnimation) { expandsPasswordForm = true }
                            focusedField = .username
                        } label: {
                            Label(.tvSignInActionPassword, systemImage: "key")
                        }
                        .buttonStyle(.marqueePlain)
                        .disabled(viewModel.isBusy)
                        if let error = viewModel.error, !expandsAPIKeyForm {
                            MarqueeErrorText(error.message)
                                .padding(.top, 14)
                        }
                    } else {
                        passwordForm
                    }
                } else if let error = viewModel.error, !expandsAPIKeyForm {
                    MarqueeErrorText(error.message)
                        .padding(.top, 14)
                }

                footnote

                apiKeyOption
                    .padding(.top, 18)
            }
        }
    }

    private var foldsPasswordForm: Bool {
        viewModel.browserProviders.count >= 2 && !expandsPasswordForm
    }

    private var loadingSkeleton: some View {
        VStack(spacing: 14) {
            SkeletonCapsule().frame(height: MarqueeMetrics.buttonHeight)
            SkeletonCapsule().frame(width: 140, height: 10)
            SkeletonCapsule(cornerRadius: MarqueeMetrics.fieldCorner).frame(height: MarqueeMetrics.fieldHeight * 2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(.signInLoadingOptions)
    }

    private var networkButtons: some View {
        VStack(spacing: 12) {
            ForEach(viewModel.networkProviders) { provider in
                let inFlight = viewModel.providerInFlight == provider.id
                Button {
                    signInWithNetworkIdentity(provider)
                } label: {
                    if inFlight {
                        Text(.tvSignInFormSubmitting)
                    } else {
                        MarqueeNetworkSignInLabel(
                            title: SignInOptions.networkButtonTitle(for: provider),
                            via: SignInOptions.networkViaLine(for: provider),
                            name: SignInOptions.providerName(for: provider),
                            iconURL: SignInOptions.iconURL(for: provider, serverURL: serverURL)
                        )
                    }
                }
                .buttonStyle(.marquee(.primary, isLoading: inFlight))
                .disabled(viewModel.isBusy)
            }
        }
    }

    private var providerButtons: some View {
        VStack(spacing: 12) {
            ForEach(Array(viewModel.browserProviders.enumerated()), id: \.element.id) { index, provider in
                let isPrimary = index == 0 && !viewModel.showsPasswordForm && viewModel.networkProviders.isEmpty
                let inFlight = viewModel.providerInFlight == provider.id
                Button {
                    signIn(with: provider)
                } label: {
                    if inFlight {
                        Text(.signInProviderWaiting)
                    } else {
                        MarqueeProviderLabel(
                            title: SignInOptions.buttonTitle(for: provider),
                            name: SignInOptions.providerName(for: provider),
                            iconURL: SignInOptions.iconURL(for: provider, serverURL: serverURL)
                        )
                    }
                }
                .buttonStyle(.marquee(isPrimary ? .primary : .glass, isLoading: inFlight))
                .disabled(viewModel.isBusy)
            }
        }
    }

    private var differentAccountButton: some View {
        Button(.signInDifferentAccount) {
            if viewModel.browserProviders.count == 1, let provider = viewModel.browserProviders.first {
                signIn(with: provider, choosingAccount: true)
            } else {
                choosesProviderForAccountSwitch = true
            }
        }
        .buttonStyle(.marqueePlain)
        .disabled(viewModel.isBusy)
    }

    private var discoveryFailedRow: some View {
        HStack(spacing: 10) {
            MarqueeErrorText(AppLanguage.string(.signInErrorOptionsUnavailable))
            Spacer(minLength: 8)
            Button(.commonRetry) {
                Task { await viewModel.loadSignInOptions() }
            }
            .buttonStyle(.marqueePressable)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Color.siloOnSurface)
            .disabled(viewModel.isBusy)
        }
    }

    private var passwordForm: some View {
        VStack(spacing: 0) {
            MarqueeFieldGroup(isError: viewModel.error != nil && !expandsAPIKeyForm) {
                MarqueeTextField(
                    systemImage: "person",
                    placeholder: AppLanguage.string(.tvSignInFormUsernamePlaceholder),
                    text: $viewModel.username,
                    focus: $focusedField,
                    equals: .username,
                    content: .username,
                    submitLabel: .next,
                    onSubmit: { focusedField = .password }
                )
                MarqueeTextField(
                    systemImage: "lock",
                    placeholder: AppLanguage.string(.tvSignInFormPasswordPlaceholder),
                    text: $viewModel.password,
                    focus: $focusedField,
                    equals: .password,
                    content: .password,
                    isSecure: true,
                    isError: viewModel.error != nil && !expandsAPIKeyForm,
                    submitLabel: .go,
                    onSubmit: signIn
                )
            }
            .modifier(MarqueeShake(trigger: passwordFailures))

            if let error = viewModel.error, !expandsAPIKeyForm {
                MarqueeErrorText(error.message)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 10)
                    .padding(.leading, 4)
            }

            Button(action: signIn) {
                Text(viewModel.isLoading && !expandsAPIKeyForm ? LocalizedStringResource.tvSignInFormSubmitting : .tvSignInFormSubmit)
            }
            .buttonStyle(.marquee(.primary, isLoading: viewModel.isLoading && !expandsAPIKeyForm))
            .keyboardShortcut(.defaultAction)
            .disabled(viewModel.isBusy)
            .padding(.top, 14)
        }
    }

    @ViewBuilder
    private var footnote: some View {
        if let options = viewModel.signInOptions {
            // Silo Dash has no password reset: point at the admin, as the
            // app does on a server without one.
            if options.browserProviders.isEmpty && options.showsPasswordForm {
                footnoteText(.signInForgotPassword)
            } else if !options.browserProviders.isEmpty && !options.showsPasswordForm {
                footnoteText(.signInErrorPasswordOff)
            }
        }
    }

    private func footnoteText(_ text: LocalizedStringResource) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Color.siloOnSurface.opacity(0.4))
            .frame(maxWidth: .infinity)
            .padding(.top, 16)
    }

    // MARK: - API key (Silo Dash only)

    @ViewBuilder
    private var apiKeyOption: some View {
        if expandsAPIKeyForm {
            VStack(spacing: 0) {
                MarqueeTextField(
                    systemImage: "key",
                    placeholder: "API key",
                    text: $viewModel.apiKey,
                    focus: $focusedField,
                    equals: .apiKey,
                    isSecure: true,
                    isError: viewModel.error != nil,
                    submitLabel: .go,
                    onSubmit: signInWithAPIKey
                )
                if let error = viewModel.error {
                    MarqueeErrorText(error.message)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 10)
                        .padding(.leading, 4)
                }
                Text("An admin API key, from API Keys in Silo's web admin.")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.siloOnSurface.opacity(0.4))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
                    .padding(.leading, 4)
                Button(action: signInWithAPIKey) {
                    Text(viewModel.isLoading ? LocalizedStringResource.tvSignInFormSubmitting : .tvSignInFormSubmit)
                }
                .buttonStyle(.marquee(.glass, isLoading: viewModel.isLoading))
                .disabled(viewModel.isBusy || viewModel.apiKey.trimmingCharacters(in: .whitespaces).isEmpty)
                .padding(.top, 12)
            }
        } else {
            Button {
                withAnimation(SiloTheme.springAnimation) { expandsAPIKeyForm = true }
                viewModel.error = nil
                focusedField = .apiKey
            } label: {
                Label("Use an API key", systemImage: "key.horizontal")
            }
            .buttonStyle(.marqueePlain)
            .disabled(viewModel.isBusy)
        }
    }

    // MARK: - Actions

    private func signIn() {
        guard !viewModel.isBusy else { return }
        focusedField = nil
        expandsAPIKeyForm = false
        Task {
            if await viewModel.login(session: session) {
                onSignedIn()
            } else {
                passwordFailures += 1
            }
        }
    }

    private func signInWithAPIKey() {
        guard !viewModel.isBusy else { return }
        focusedField = nil
        Task {
            if await viewModel.signInWithAPIKey(session: session) { onSignedIn() }
        }
    }

    private func signInWithNetworkIdentity(_ provider: AuthProvider) {
        guard !viewModel.isBusy else { return }
        focusedField = nil
        Task {
            if await viewModel.signInWithNetworkIdentity(provider, session: session) { onSignedIn() }
        }
    }

    private func signIn(with provider: AuthProvider, choosingAccount: Bool = false) {
        guard !viewModel.isBusy else { return }
        focusedField = nil
        expandsAPIKeyForm = false
        let webAuthenticationSession = webAuthenticationSession
        Task {
            let succeeded = await viewModel.signIn(with: provider, choosingAccount: choosingAccount, session: session) { url in
                // Not ephemeral, like the app: the browser's provider
                // sign-in carries over.
                try await webAuthenticationSession.authenticate(
                    using: url,
                    callback: .customScheme(DashOAuth.callbackScheme),
                    preferredBrowserSession: .shared,
                    additionalHeaderFields: [:]
                )
            }
            if succeeded { onSignedIn() }
        }
    }
}

/// A loading placeholder with a soft shimmer: the app's `SkeletonCapsule`.
struct SkeletonCapsule: View {
    var cornerRadius: CGFloat = 999
    @State private var shimmer = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.white.opacity(0.08))
            .overlay {
                GeometryReader { geo in
                    LinearGradient(colors: [.clear, .white.opacity(0.10), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: geo.size.width)
                        .offset(x: shimmer ? geo.size.width : -geo.size.width)
                }
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: false)) { shimmer = true }
            }
    }
}
