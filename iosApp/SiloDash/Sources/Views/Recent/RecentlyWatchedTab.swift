import SwiftUI
import Observation

/// The latest thing each person watched, one tile per title and viewer.
/// Built from playback history: replays and resumed attempts of a movie, and
/// every episode of a series, collapse into that viewer's most recent play.
/// Plays too short to count (a skim or an accidental start) are left out.
@MainActor
@Observable
final class RecentlyWatchedModel {
    struct Item: Identifiable, Hashable {
        let latest: AdminPlaybackHistoryEntry
        /// Every play of this title by this user in the loaded history.
        let playCount: Int
        var id: String { RecentlyWatchedModel.key(for: latest) }
    }

    /// Episodes group under their series (history carries its title, not its
    /// ID); everything else under its own item.
    nonisolated static func key(for entry: AdminPlaybackHistoryEntry) -> String {
        let title = entry.isEpisode && !entry.seriesTitle.isEmpty ? "series:\(entry.seriesTitle)" : "item:\(entry.mediaItemId)"
        return "\(entry.userId)|\(title)"
    }

    /// Plays shorter than this don't count as watching.
    static let minimumWatchedSeconds: Double = 60

    private(set) var items: [Item] = []
    private let history = HistoryModel(pageSize: 100)

    var isLoading: Bool { history.isLoading }
    var hasLoaded: Bool { history.hasLoaded }
    var hasMore: Bool { history.hasMore }
    var error: Error? { history.error }

    func reload(client: DashAPIClient?, userID: String?) async {
        await history.reload(client: client, filters: .init(userID: userID, completed: nil))
        rebuild()
        // A first page of short plays can leave the grid nearly empty; read
        // ahead a little so it opens with something to show.
        var extraPages = 0
        while items.count < 24, history.hasMore, extraPages < 3 {
            await history.loadMore(client: client)
            rebuild()
            extraPages += 1
        }
    }

    func loadMore(client: DashAPIClient?) async {
        await history.loadMore(client: client)
        rebuild()
    }

    private func rebuild() {
        var order: [String] = []
        var latest: [String: AdminPlaybackHistoryEntry] = [:]
        var counts: [String: Int] = [:]
        for entry in history.entries where entry.watchedSeconds >= Self.minimumWatchedSeconds || entry.completed {
            let key = Self.key(for: entry)
            counts[key, default: 0] += 1
            // History arrives newest first, so the first entry per key wins.
            if latest[key] == nil {
                latest[key] = entry
                order.append(key)
            }
        }
        items = order.compactMap { key in
            latest[key].map { Item(latest: $0, playCount: counts[key] ?? 1) }
        }
    }
}

struct RecentlyWatchedTab: View {
    @Environment(DashSession.self) private var session
    @State private var model = RecentlyWatchedModel()
    @State private var userID: String?

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Recently Watched")
                .navigationDestination(for: AdminPlaybackHistoryEntry.self) { entry in
                    HistoryDetailView(entry: entry)
                }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        UserFilterMenu(userID: $userID)
                    }
                }
        }
        .task(id: userID) {
            await model.reload(client: session.client, userID: userID)
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.items.isEmpty, let error = model.error {
            LoadErrorView(error: error) { reload() }
        } else if model.items.isEmpty, !model.hasLoaded || model.isLoading {
            ProgressView("Loading…")
        } else if model.items.isEmpty {
            ContentUnavailableView(
                "Nothing Watched Yet",
                systemImage: "rectangle.stack",
                description: Text("Titles appear here after someone watches at least a minute.")
            )
        } else {
            WidthReader { width in
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: width >= 560 ? 150 : 110), spacing: 14, alignment: .top)],
                        spacing: 20
                    ) {
                        ForEach(model.items) { item in
                            NavigationLink(value: item.latest) {
                                RecentTile(item: item, showsUser: userID == nil)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding()

                    if model.hasMore {
                        ProgressView()
                            .padding(.bottom, 24)
                            .task { await model.loadMore(client: session.client) }
                    }
                }
                .refreshable { await model.reload(client: session.client, userID: userID) }
            }
        }
    }

    private func reload() {
        Task { await model.reload(client: session.client, userID: userID) }
    }
}

private struct RecentTile: View {
    @Environment(DashSession.self) private var session
    let item: RecentlyWatchedModel.Item
    let showsUser: Bool

    private var entry: AdminPlaybackHistoryEntry { item.latest }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PosterImage(url: session.artwork.poster(for: entry.mediaItemId), mediaType: entry.mediaType)
                .overlay(alignment: .bottom) { progressBar }
                .overlay(alignment: .topTrailing) {
                    if entry.completed {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .green)
                            .font(.title3)
                            .padding(6)
                            .shadow(radius: 2)
                    }
                }

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.primaryTitle)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                if let secondary = entry.secondaryTitle {
                    Text(secondary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if showsUser {
                    Label(entry.username, systemImage: "person.fill")
                        .font(.caption)
                        .lineLimit(1)
                }
                Text(entry.endedAt, format: .relative(presentation: .named))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .task(id: "\(entry.mediaItemId)|\(session.artworkProfileID ?? "")") {
            guard let client = session.client else { return }
            await session.artwork.load(itemID: entry.mediaItemId, client: client, profileID: session.artworkProfileID)
        }
    }

    @ViewBuilder
    private var progressBar: some View {
        if !entry.completed, let fraction = entry.watchedFraction {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Rectangle().fill(.black.opacity(0.5))
                    Rectangle().fill(Color.accentColor).frame(width: proxy.size.width * fraction)
                }
            }
            .frame(height: 4)
            .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8))
        }
    }
}
