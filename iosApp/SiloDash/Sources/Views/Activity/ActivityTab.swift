import SwiftUI
import Observation

/// Live playback sessions, polled while the tab is on screen.
@MainActor
@Observable
final class ActivityModel {
    private(set) var sessions: [AdminPlaybackSession] = []
    private(set) var lastUpdated: Date?
    private(set) var error: Error?
    private(set) var isLoading = false

    func refresh(using client: DashAPIClient?) async {
        guard let client, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let loaded = try await client.playbackSessions()
            sessions = loaded.sorted(by: Self.order)
            lastUpdated = Date()
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error
        }
    }

    /// Playing before paused, then the most recently started first.
    private static func order(_ lhs: AdminPlaybackSession, _ rhs: AdminPlaybackSession) -> Bool {
        if lhs.isPaused != rhs.isPaused { return !lhs.isPaused }
        return lhs.startedAt > rhs.startedAt
    }

    func session(id: String) -> AdminPlaybackSession? {
        sessions.first { $0.sessionId == id }
    }
}

struct ActivityTab: View {
    @Environment(DashSession.self) private var session
    @AppStorage(DashSettingsView.pollIntervalKey) private var pollInterval = DashSettingsView.defaultPollInterval
    @State private var model = ActivityModel()

    var body: some View {
        NavigationStack {
            ActivityView(model: model)
                .navigationDestination(for: SessionRoute.self) { route in
                    SessionDetailView(model: model, sessionID: route.id)
                }
        }
        // On the stack, not its root, so polling continues while a session's
        // details are pushed.
        .task(id: pollInterval) {
            while !Task.isCancelled {
                await model.refresh(using: session.client)
                try? await Task.sleep(for: .seconds(max(pollInterval, 2)))
            }
        }
    }
}

struct SessionRoute: Hashable {
    let id: String
}

struct ActivityView: View {
    @Environment(DashSession.self) private var session
    let model: ActivityModel

    var body: some View {
        Group {
            if model.sessions.isEmpty, let error = model.error {
                LoadErrorView(error: error) { Task { await model.refresh(using: session.client) } }
            } else if model.sessions.isEmpty, model.lastUpdated == nil {
                ProgressView("Loading activity…")
            } else {
                content
            }
        }
        .navigationTitle("Activity")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let lastUpdated = model.lastUpdated {
                    UpdatedLabel(date: lastUpdated, failed: model.error != nil)
                }
            }
        }
    }

    private var content: some View {
        WidthReader { width in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ActivitySummary(sessions: model.sessions, isWide: width >= 560)
                    if model.sessions.isEmpty {
                        ContentUnavailableView(
                            "Nothing Playing",
                            systemImage: "play.slash",
                            description: Text("Streams appear here as soon as someone starts playing.")
                        )
                        .padding(.top, 40)
                    } else {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: width >= 560 ? 360 : 300), spacing: 16)],
                            spacing: 16
                        ) {
                            ForEach(model.sessions) { playback in
                                NavigationLink(value: SessionRoute(id: playback.sessionId)) {
                                    SessionCard(session: playback)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding()
            }
            .refreshable { await model.refresh(using: session.client) }
        }
    }
}

/// "Updated 4 seconds ago", or a warning once a refresh has failed.
private struct UpdatedLabel: View {
    let date: Date
    let failed: Bool

    var body: some View {
        HStack(spacing: 4) {
            if failed {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            } else {
                Circle().fill(.green).frame(width: 7, height: 7)
            }
            Text(date, style: .relative)
                .monospacedDigit()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(failed ? "Refresh failed" : "Live")
    }
}

/// Counts across every live stream.
struct ActivitySummary: View {
    let sessions: [AdminPlaybackSession]
    let isWide: Bool

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: isWide ? 5 : 3)
        LazyVGrid(columns: columns, spacing: 12) {
            stat("Streams", "\(sessions.count)", "play.rectangle.on.rectangle", .accentColor)
            stat("Transcoding", "\(count(.transcode))", "cpu", .orange)
            stat("Direct", "\(count(.directPlay) + count(.remux) + count(.directStream))", "bolt.horizontal", .green)
            if isWide {
                stat("Remote", "\(sessions.filter(\.isRemote).count)", "globe", .purple)
            }
            stat("Bandwidth", bandwidth, "speedometer", .blue)
        }
    }

    private func count(_ method: PlayMethod) -> Int {
        sessions.filter { $0.method == method }.count
    }

    private var bandwidth: String {
        let total = sessions.compactMap(\.deliveredBitrateKbps).reduce(0, +)
        return DashFormat.bitrate(kbps: total) ?? "0"
    }

    private func stat(_ title: String, _ value: String, _ symbol: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: symbol)
                .font(.caption)
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
