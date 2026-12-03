import SwiftUI

/// Everything the server recorded about one finished playback.
struct HistoryDetailView: View {
    @Environment(DashSession.self) private var session
    let entry: AdminPlaybackHistoryEntry

    var body: some View {
        List {
            Section {
                HStack(alignment: .top, spacing: 16) {
                    PosterImage(url: session.artwork.poster(for: entry.mediaItemId), mediaType: entry.mediaType)
                        .frame(width: 96)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(entry.primaryTitle)
                            .font(.title3.weight(.semibold))
                        if let secondary = entry.secondaryTitle {
                            Text(secondary).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 6) {
                            Badge(
                                text: entry.completed ? "Finished" : "Unfinished",
                                systemImage: entry.completed ? "checkmark" : "circle.lefthalf.filled",
                                color: entry.completed ? .green : .secondary
                            )
                            Badge(text: entry.method.label, color: entry.method.color)
                        }
                        if let fraction = entry.watchedFraction {
                            ProgressView(value: fraction)
                                .tint(entry.method.color)
                                .padding(.top, 4)
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            Section("Viewer") {
                DetailRow("User", entry.username)
                DetailRow("Profile", entry.profileName)
                DetailRow("IP address", entry.clientIp)
            }

            Section("Client") {
                DetailRow("App", entry.clientName)
                DetailRow("Version", entry.clientVersion)
                DetailRow("Platform", entry.devicePlatform)
                DetailRow("Device ID", entry.deviceId)
            }

            Section("Playback") {
                DetailRow("Method", entry.method.label)
                DetailRow("Video", TrackDecision.label(entry.videoDecision))
                DetailRow("Audio", TrackDecision.label(entry.audioDecision))
                DetailRow("Ended because", entry.endReasonLabel)
            }

            Section("Time") {
                DetailRow("Started", entry.startedAt.formatted(date: .abbreviated, time: .shortened))
                DetailRow("Ended", entry.endedAt.formatted(date: .abbreviated, time: .shortened))
                DetailRow("Watched", DashFormat.duration(entry.watchedSeconds))
                DetailRow("Played", entry.playedSeconds.map(DashFormat.duration))
                DetailRow("Paused", entry.pausedSeconds.map(DashFormat.duration))
                DetailRow("Started at", entry.startPositionSeconds.flatMap { $0 > 0 ? DashFormat.clock($0) : nil })
                DetailRow("Length", entry.durationSeconds.map(DashFormat.clock))
            }

            Section("Identifiers") {
                DetailRow("Session", entry.sessionId)
                DetailRow("Item", entry.mediaItemId)
                DetailRow("Media file", entry.mediaFileId)
                DetailRow("User ID", entry.userId)
                DetailRow("Profile ID", entry.profileId)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(entry.primaryTitle)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(entry.mediaItemId)|\(session.artworkProfileID ?? "")") {
            guard let client = session.client else { return }
            await session.artwork.load(
                itemID: entry.mediaItemId,
                client: client,
                profileID: session.artworkProfileID
            )
        }
    }
}
