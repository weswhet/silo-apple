import SwiftUI

/// One live stream in the Activity grid.
struct SessionCard: View {
    let session: AdminPlaybackSession

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                PosterImage(url: session.posterUrl.flatMap(URL.init(string:)), mediaType: session.mediaType)
                    .frame(width: 64)

                VStack(alignment: .leading, spacing: 4) {
                    Text(session.primaryTitle)
                        .font(.headline)
                        .lineLimit(2)
                    if let secondary = session.secondaryTitle {
                        Text(secondary)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Label(session.viewerName, systemImage: "person.fill")
                        .font(.subheadline)
                        .lineLimit(1)
                    Label(session.clientDisplayName, systemImage: "laptopcomputer.and.iphone")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            badges

            progress
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var badges: some View {
        // Wraps onto a second line on a narrow card.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { badgeContent }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) { primaryBadges }
                HStack(spacing: 6) { secondaryBadges }
            }
        }
    }

    @ViewBuilder private var badgeContent: some View {
        primaryBadges
        secondaryBadges
    }

    @ViewBuilder private var primaryBadges: some View {
        Badge(text: session.method.label, systemImage: session.method.systemImage, color: session.method.color)
        Badge(
            text: session.isPaused ? "Paused" : "Playing",
            systemImage: session.isPaused ? "pause.fill" : "play.fill",
            color: session.isPaused ? .secondary : .green
        )
    }

    @ViewBuilder private var secondaryBadges: some View {
        Badge(
            text: session.isRemote ? "Remote" : "Local",
            systemImage: session.isRemote ? "globe" : "house",
            color: session.isRemote ? .purple : .secondary
        )
        if let bitrate = DashFormat.bitrate(kbps: session.deliveredBitrateKbps) {
            Badge(text: bitrate, color: .secondary)
        }
    }

    private var progress: some View {
        VStack(spacing: 4) {
            ProgressView(value: session.progress ?? 0)
                .tint(session.isPaused ? .secondary : session.method.color)
            HStack {
                Text(DashFormat.clock(session.positionSeconds))
                Spacer()
                if let duration = session.fileDuration, duration > 0 {
                    Text("-" + DashFormat.clock(Double(duration) - session.positionSeconds))
                }
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }
}
