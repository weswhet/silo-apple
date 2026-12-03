import SwiftUI

/// Everything the server reports about one live stream. Reads the session
/// from the polling model, so it stays current and says so when the stream
/// ends.
struct SessionDetailView: View {
    let model: ActivityModel
    let sessionID: String
    /// The last copy seen, kept on screen after the stream ends.
    @State private var lastSeen: AdminPlaybackSession?

    var body: some View {
        let current = model.session(id: sessionID)
        Group {
            if let playback = current ?? lastSeen {
                SessionDetailList(session: playback, hasEnded: current == nil)
            } else {
                ContentUnavailableView("Stream Ended", systemImage: "stop.circle")
            }
        }
        .navigationTitle(current?.primaryTitle ?? lastSeen?.primaryTitle ?? "Stream")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { lastSeen = current ?? lastSeen }
        .onChange(of: current) { _, new in
            if let new { lastSeen = new }
        }
    }
}

private struct SessionDetailList: View {
    let session: AdminPlaybackSession
    let hasEnded: Bool

    var body: some View {
        List {
            Section {
                header
            }

            Section("Viewer") {
                DetailRow("User", session.username)
                DetailRow("Profile", session.profileName)
                DetailRow("IP address", session.clientIp)
                DetailRow("Location", session.isRemote ? "Remote" : "Local")
                DetailRow("Network", session.routingNetworkProvider.map { $0.isEmpty ? "Default" : $0 })
            }

            Section("Client") {
                DetailRow("App", session.clientLabelFull ?? session.clientLabel ?? session.clientName)
                DetailRow("Version", session.clientVersion)
                DetailRow("Build", session.clientBuild)
                DetailRow("Channel", session.clientChannel)
                DetailRow("Platform", session.devicePlatform)
                DetailRow("Device ID", session.deviceId)
                if session.isJellyfinClient == true {
                    DetailRow("Protocol", "Jellyfin")
                }
                DetailRow("User agent", session.clientUserAgent)
            }

            Section("Playback") {
                LabeledContent("Method") {
                    Badge(text: session.method.label, systemImage: session.method.systemImage, color: session.method.color)
                }
                DetailRow("State", session.isPaused ? "Paused" : "Playing")
                DetailRow("Position", positionText)
                DetailRow("Started", session.startedAt.formatted(date: .abbreviated, time: .standard))
                DetailRow("Last report", session.updatedAt.formatted(date: .omitted, time: .standard))
                DetailRow("Output", DashFormat.joined([session.outputContainer?.uppercased(), session.outputProtocol?.uppercased()]))
                DetailRow("Stream bitrate", DashFormat.bitrate(kbps: session.streamBitrateKbps))
                DetailRow("Target bitrate", DashFormat.bitrate(kbps: session.targetBitrateKbps))
            }

            Section("Video") {
                DetailRow("Decision", TrackDecision.label(session.videoDecision))
                DetailRow("Source", DashFormat.joined([
                    session.sourceVideoSummary,
                    session.sourceContainer?.uppercased(),
                    DashFormat.bitrate(kbps: session.sourceBitrateKbps),
                ]))
                DetailRow("Delivered", session.deliveredVideoSummary)
                DetailRow("Requested", DashFormat.joined([
                    DashFormat.codec(session.requestedVideoCodec),
                    session.requestedVideoResolution,
                ]))
                DetailRow("Hardware", session.transcodeHwAccel)
                DetailRow("Tone mapping", DashFormat.words(session.toneMapMode))
            }

            Section("Audio") {
                DetailRow("Decision", TrackDecision.label(session.audioDecision)
                    ?? (session.transcodeAudio == true ? "Transcode" : nil))
                DetailRow("Source", session.sourceAudioSummary)
                DetailRow("Track", session.sourceAudioTitle)
                DetailRow("Delivered", session.deliveredAudioSummary)
                DetailRow("Track index", session.audioTrackIndex.map(String.init))
            }

            Section("Server") {
                DetailRow("Node", session.nodeDisplayName ?? session.reportingNode)
                DetailRow("Workload", DashFormat.words(session.routingWorkload))
                DetailRow("Runs on", session.routingExecutionNodeName ?? DashFormat.words(session.routingExecution))
                DetailRow("Sent from", session.routingEgressNodeName ?? DashFormat.words(session.routingEgress))
            }

            Section("Identifiers") {
                DetailRow("Session", session.sessionId)
                DetailRow("User ID", session.userId)
                DetailRow("Profile ID", session.profileId)
                DetailRow("Content ID", session.contentId)
                DetailRow("Media file", session.mediaFileId)
                if session.requestedMediaFileId != session.mediaFileId {
                    DetailRow("Requested file", session.requestedMediaFileId)
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private var positionText: String {
        guard let duration = session.fileDuration, duration > 0 else {
            return DashFormat.clock(session.positionSeconds)
        }
        let percent = Int(((session.progress ?? 0) * 100).rounded())
        return "\(DashFormat.clock(session.positionSeconds)) of \(DashFormat.clock(Double(duration))) (\(percent)%)"
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            PosterImage(url: session.posterUrl.flatMap(URL.init(string:)), mediaType: session.mediaType)
                .frame(width: 96)
            VStack(alignment: .leading, spacing: 6) {
                Text(session.primaryTitle)
                    .font(.title3.weight(.semibold))
                if let secondary = session.secondaryTitle {
                    Text(secondary).foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    if hasEnded {
                        Badge(text: "Ended", systemImage: "stop.fill", color: .red)
                    } else {
                        Badge(
                            text: session.isPaused ? "Paused" : "Playing",
                            systemImage: session.isPaused ? "pause.fill" : "play.fill",
                            color: session.isPaused ? .secondary : .green
                        )
                    }
                    Badge(text: session.method.label, color: session.method.color)
                }
                ProgressView(value: session.progress ?? 0)
                    .tint(session.method.color)
                    .padding(.top, 4)
                Text(positionText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}
