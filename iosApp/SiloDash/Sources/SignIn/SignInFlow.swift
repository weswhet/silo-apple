import SwiftUI

/// Silo Dash's sign-in: the Silo app's server setup, then its sign-in screen,
/// over the drifting brand light. Shown on first launch, and from Settings ›
/// Sign In to Another Server.
struct SignInFlow: View {
    /// Leaves without signing in. Nil on first launch, which has nowhere to go.
    var onClose: (() -> Void)?
    /// A sign-in finished and was saved.
    var onSignedIn: () -> Void = {}

    @State private var path: [String] = []

    var body: some View {
        NavigationStack(path: $path) {
            ServerSetupView(onClose: onClose) { serverURL in
                path = [serverURL]
            }
            .navigationDestination(for: String.self) { serverURL in
                LoginView(serverURL: serverURL, onChangeServer: { path = [] }, onSignedIn: onSignedIn)
            }
        }
        // The brand light sits outside the stack so it keeps drifting while
        // setup and sign-in change in front of it, as in the app.
        .background { MarqueeBackdrop() }
        .preferredColorScheme(.dark)
    }
}
