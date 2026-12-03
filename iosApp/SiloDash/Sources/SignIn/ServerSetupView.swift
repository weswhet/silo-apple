import SwiftUI

/// The Silo app's first screen (`ServerSetupView`), in Silo Dash: the address
/// field over the brand light, servers found nearby and recent servers below
/// it, and protocol and port under "Advanced options". Same layout, copy and
/// components; only where a connect goes differs.
struct ServerSetupView: View {
    /// Leaves sign-in (Settings › Sign In to Another Server). Nil on first
    /// launch, where the wordmark shows instead.
    var onClose: (() -> Void)?
    /// A server answered and is ready for sign-in: its normalized address.
    var onConnected: (String) -> Void

    @State private var viewModel = ServerSetupViewModel()
    @State private var discovery = ServerDiscovery()
    @FocusState private var focusedField: Field?
    @State private var submittedWithKeyboard = false

    private enum Field: Hashable { case host, port }

    private struct Recent: Identifiable {
        let url: String
        var id: String { url }
    }

    private var recentServers: [Recent] { RecentServers.all.map(Recent.init) }

    var body: some View {
        MarqueeStage(scrim: .bottom, frostStart: 0.30,
                     onBack: onClose != nil && !viewModel.isLoading ? { onClose?() } : nil) {
            MarqueeTopBar {
                if let onClose {
                    MarqueeIconButton(systemImage: "chevron.backward", accessibilityLabel: AppLanguage.string(.commonBack)) {
                        onClose()
                    }
                    .disabled(viewModel.isLoading)
                } else {
                    SiloWordmarkView(width: 92)
                }
            } trailing: {
                if viewModel.isLoading {
                    Button(.commonCancel) { viewModel.cancelConnect() }
                        .buttonStyle(.marquee(.plain, fullWidth: false))
                        .padding(.trailing, -MarqueeMetrics.buttonPadding)
                }
            }
        } content: {
            MarqueeHeadline(title: AppLanguage.string(.setupConnectHeadline), lead: AppLanguage.string(.setupBody))

            MarqueeTextField(
                systemImage: "globe",
                placeholder: AppLanguage.string(.setupPlaceholder),
                text: $viewModel.host,
                focus: $focusedField,
                equals: .host,
                content: .url,
                showsClearButton: true,
                isError: viewModel.error != nil,
                submitLabel: .go,
                onSubmit: connect
            )
            .padding(.top, 20)

            if let error = viewModel.error {
                MarqueeErrorText(error.message)
                    .padding(.top, 10)
                    .padding(.leading, 4)
            }

            advancedOptions
                .padding(.top, 12)

            if focusedField == nil, !(viewModel.isLoading && submittedWithKeyboard) {
                DiscoveredServerList(
                    servers: discovery.servers,
                    isConnecting: viewModel.isLoading,
                    connectingID: viewModel.connectingServerID
                ) { server in
                    submittedWithKeyboard = false
                    viewModel.begin { await viewModel.connect(to: server) }
                }
                .padding(.top, 22)
                if let error = viewModel.discoveryError {
                    MarqueeErrorText(error.message)
                        .padding(.top, 10)
                        .padding(.leading, 4)
                }
            }

            if !recentServers.isEmpty, focusedField == nil, !(viewModel.isLoading && submittedWithKeyboard) {
                Text(.setupRecent)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.siloOnSurface.opacity(0.62))
                    .padding(.top, 22)
                    .padding(.leading, 2)
                    .padding(.bottom, 10)
                recentList
                    .disabled(viewModel.isLoading)
            }

            Button(action: connect) {
                Text(viewModel.isLoading ? LocalizedStringResource.setupConnecting : .setupContinue)
            }
            .buttonStyle(.marquee(.primary, isLoading: viewModel.isLoading))
            .disabled(viewModel.isLoading)
            .keyboardShortcut(.defaultAction)
            .padding(.top, 22)
        }
        .animation(.easeInOut(duration: 0.2), value: viewModel.error)
        .animation(.easeInOut(duration: 0.2), value: viewModel.discoveryError)
        .animation(SiloTheme.springAnimation, value: viewModel.showsAdvancedOptions)
        .animation(.easeOut(duration: 0.25), value: focusedField)
        .animation(.easeInOut(duration: 0.2), value: discovery.servers)
        .sensoryFeedback(.error, trigger: viewModel.error) { _, error in error != nil }
        .sensoryFeedback(.error, trigger: viewModel.discoveryError) { _, error in error != nil }
        .serverInsecurePromptAlert(viewModel)
        .onAppear {
            MarqueeScene.shared.showGeneric()
            viewModel.reset()
            viewModel.onConnected = { [viewModel] url, needsSetup in
                if needsSetup {
                    viewModel.showNeedsSetup()
                } else {
                    onConnected(url)
                }
            }
            discovery.start()
        }
        .onDisappear {
            discovery.stop()
            viewModel.cancelConnect()
        }
        .marqueeTransparentNavigation()
        .keepsSubmittedServerInputs(viewModel)
    }

    private func connect() {
        guard !viewModel.isLoading else { return }
        submittedWithKeyboard = focusedField != nil
        viewModel.begin { await viewModel.connect() }
    }

    // MARK: - Advanced options

    @ViewBuilder
    private var advancedOptions: some View {
        Button {
            viewModel.showsAdvancedOptions.toggle()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "gearshape")
                Text(.setupAdvancedShow)
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .rotationEffect(.degrees(viewModel.showsAdvancedOptions ? 180 : 0))
            }
            .font(.system(size: 14))
            .foregroundStyle(Color.siloOnSurface.opacity(0.62))
            .padding(.leading, 4)
            .frame(minHeight: 32)
        }
        .buttonStyle(.marqueePressable)
        .disabled(viewModel.isLoading)
        .accessibilityValue(viewModel.showsAdvancedOptions ? LocalizedStringResource.setupAdvancedExpanded : .setupAdvancedCollapsed)

        if viewModel.showsAdvancedOptions {
            VStack(alignment: .leading, spacing: 8) {
                VStack(spacing: 0) {
                    HStack {
                        Text(.setupProtocolField)
                        Spacer()
                        Picker(.setupProtocolField, selection: $viewModel.selectedScheme) {
                            ForEach(ServerSetupScheme.allCases) { scheme in
                                Text(scheme.label).tag(scheme)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 190)
                    }
                    .padding(.horizontal, 16)
                    .frame(height: MarqueeMetrics.fieldHeight)
                    Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
                    HStack {
                        Text(.setupPortField)
                        Spacer()
                        TextField(text: $viewModel.port, prompt: Text(.setupPortAuto)) { Text(.setupPortAuto) }
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .port)
                            .keyboardType(.numberPad)
                            .frame(width: 120)
                    }
                    .padding(.horizontal, 16)
                    .frame(height: MarqueeMetrics.fieldHeight)
                }
                .font(.system(size: MarqueeMetrics.fieldFont))
                .foregroundStyle(Color.siloOnSurface)
                .background(
                    RoundedRectangle(cornerRadius: MarqueeMetrics.fieldCorner, style: .continuous)
                        .fill(Color.white.opacity(0.07))
                        .overlay(
                            RoundedRectangle(cornerRadius: MarqueeMetrics.fieldCorner, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                        )
                )
                Text(.setupAdvancedHint)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.siloOnSurface.opacity(0.4))
                    .padding(.leading, 4)
            }
            .padding(.top, 8)
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }

    // MARK: - Recent servers

    private var recentList: some View {
        ServerPickerList(recentServers) { server in
            ServerPickerRow(
                name: ServerBranding.hostLabel(server.url),
                markName: nil,
                markURL: nil,
                detail: server.url
            ) {
                viewModel.useRecent(server.url)
                connect()
            }
        }
    }
}
