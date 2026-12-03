import SwiftUI

/// A 2:3 poster, or a placeholder with the media type's symbol.
struct PosterImage: View {
    let url: URL?
    var mediaType: String = ""
    var cornerRadius: CGFloat = 8

    var body: some View {
        Color.secondary.opacity(0.15)
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                if let url {
                    AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                        switch phase {
                        case let .success(image):
                            image.resizable().scaledToFill()
                        default:
                            placeholder
                        }
                    }
                } else {
                    placeholder
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .accessibilityHidden(true)
    }

    private var placeholder: some View {
        Image(systemName: Self.symbol(for: mediaType))
            .font(.title2)
            .foregroundStyle(.secondary)
    }

    static func symbol(for mediaType: String) -> String {
        switch mediaType.lowercased() {
        case "episode", "series", "season": return "tv"
        case "movie": return "film"
        case "track", "album", "song", "music": return "music.note"
        case "audiobook", "book": return "book"
        default: return "play.rectangle"
        }
    }
}

/// A small colored capsule: play method, state, location.
struct Badge: View {
    let text: String
    var systemImage: String?
    var color: Color = .secondary

    var body: some View {
        Label {
            Text(text)
        } icon: {
            if let systemImage { Image(systemName: systemImage) }
        }
        .labelStyle(BadgeLabelStyle(showsIcon: systemImage != nil))
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .foregroundStyle(color)
        .background(color.opacity(0.14), in: Capsule())
    }

    private struct BadgeLabelStyle: LabelStyle {
        let showsIcon: Bool
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 3) {
                if showsIcon { configuration.icon }
                configuration.title
            }
        }
    }
}

/// A user-filter menu shared by History and Recently Watched.
struct UserFilterMenu: View {
    @Environment(DashSession.self) private var session
    @Binding var userID: String?

    var body: some View {
        Menu {
            Picker("User", selection: $userID) {
                Text("All Users").tag(String?.none)
                ForEach(session.users) { user in
                    Text(user.username).tag(String?.some(user.id))
                }
            }
        } label: {
            Label(title, systemImage: userID == nil
                  ? "person.2"
                  : "person.fill")
        }
        .task { session.loadUsersIfNeeded() }
    }

    private var title: String {
        guard let userID else { return "All Users" }
        return session.users.first { $0.id == userID }?.username ?? "User"
    }
}

/// The full-screen error for a failed first load.
struct LoadErrorView: View {
    let error: Error
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(error.localizedDescription)
        } actions: {
            Button("Try Again", action: retry)
                .buttonStyle(.bordered)
        }
    }

    private var title: String {
        switch error as? DashAPIClient.APIError {
        case .notAdmin?: return "Admin Access Required"
        case .signedOut?: return "Signed Out"
        default: return "Couldn't Load"
        }
    }

    private var symbol: String {
        switch error as? DashAPIClient.APIError {
        case .notAdmin?: return "lock.shield"
        case .signedOut?: return "person.crop.circle.badge.exclamationmark"
        default: return "exclamationmark.triangle"
        }
    }
}

/// One label/value row, hidden when the value is empty.
struct DetailRow: View {
    let label: String
    let value: String?

    init(_ label: String, _ value: String?) {
        self.label = label
        self.value = DashFormat.nonEmpty(value)
    }

    var body: some View {
        if let value {
            LabeledContent(label) {
                Text(value)
                    .multilineTextAlignment(.trailing)
                    .textSelection(.enabled)
            }
        }
    }
}

/// The width a screen lays out for. The iPhone Duo's open display reports the
/// phone idiom and can report a compact size class while being iPad-wide, so
/// layouts key on measured width, never on idiom.
struct WidthReader<Content: View>: View {
    @ViewBuilder let content: (CGFloat) -> Content
    @State private var width: CGFloat = 0

    var body: some View {
        content(width)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}
