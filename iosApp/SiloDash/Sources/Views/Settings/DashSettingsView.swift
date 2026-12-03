import SwiftUI

struct DashSettingsView: View {
    static let pollIntervalKey = "dash.activityPollSeconds"
    static let defaultPollInterval: Double = 5

    @Environment(DashSession.self) private var session
    @AppStorage(Self.pollIntervalKey) private var pollInterval = Self.defaultPollInterval
    @State private var showsSignIn = false
    @State private var confirmsSignOut = false

    var body: some View {
        Form {
            Section {
                ForEach(session.accounts) { account in
                    Button {
                        session.select(account)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(account.username ?? (DashConnection.isOwned(account) ? "Monitor key" : "Account"))
                                        .foregroundStyle(.primary)
                                    if DashConnection.isOwned(account) {
                                        ownBadge
                                    }
                                }
                                Text(account.origin)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if account.localAccountId == session.selectedAccount?.localAccountId {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Color.accentColor)
                                    .accessibilityLabel("Selected")
                            }
                        }
                    }
                }
                Button("Reload Accounts") { session.reloadAccounts() }
            } header: {
                Text("Account")
            } footer: {
                Text("Silo Dash uses the accounts you signed in with in the Silo app on this device, when it can read them, and the one sign-in it keeps itself.")
            }

            Section {
                Button(session.ownConnection == nil ? "Sign In to a Server" : "Sign In to Another Server") {
                    showsSignIn = true
                }
                if let connection = session.ownConnection {
                    Button(connection.kind == .session ? "Sign Out" : "Remove API Key", role: .destructive) {
                        confirmsSignOut = true
                    }
                }
            } header: {
                Text("Silo Dash Sign-In")
            } footer: {
                Text("Sign in as a server admin with Google, a password or an API key, to use Silo Dash without the Silo app. Silo Dash keeps one sign-in; a new one replaces it.")
            }

            Section("Activity") {
                Picker("Refresh Every", selection: $pollInterval) {
                    Text("2 seconds").tag(2.0)
                    Text("5 seconds").tag(5.0)
                    Text("10 seconds").tag(10.0)
                    Text("30 seconds").tag(30.0)
                }
            }

            Section("About") {
                LabeledContent("Version", value: version)
                LabeledContent("Server", value: session.serverHost)
            }
        }
        .navigationTitle("Settings")
        .fullScreenCover(isPresented: $showsSignIn) {
            SignInFlow(onClose: { showsSignIn = false }, onSignedIn: { showsSignIn = false })
        }
        .confirmationDialog(signOutTitle, isPresented: $confirmsSignOut, titleVisibility: .visible) {
            Button(session.ownConnection?.kind == .apiKey ? "Remove API Key" : "Sign Out", role: .destructive) {
                session.signOutOwnConnection()
            }
        } message: {
            if session.ownConnection?.kind == .apiKey {
                Text("The key stays valid on the server. Revoke it in Silo's web admin if you no longer need it.")
            }
        }
    }

    private var signOutTitle: String {
        guard let connection = session.ownConnection else { return "" }
        let host = URLComponents(string: connection.origin)?.host ?? connection.origin
        return connection.kind == .apiKey ? "Remove the API key for \(host)?" : "Sign out of \(host)?"
    }

    @ViewBuilder
    private var ownBadge: some View {
        if session.ownConnection?.kind == .apiKey {
            Badge(text: "API Key", systemImage: "key.fill", color: .secondary)
        } else {
            Badge(text: "Silo Dash", systemImage: "person.badge.key.fill", color: .secondary)
        }
    }

    private var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}
