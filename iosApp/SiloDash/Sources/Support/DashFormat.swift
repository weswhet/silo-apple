import SwiftUI

/// How a stream reaches the client, from cheapest to most expensive for the
/// server.
enum PlayMethod: String {
    case directPlay
    case remux
    case directStream
    case transcode
    case unknown

    init(raw: String?) {
        switch raw?.lowercased() {
        case "direct", "directplay", "direct_play": self = .directPlay
        case "remux": self = .remux
        case "direct_stream", "directstream": self = .directStream
        case "transcode": self = .transcode
        default: self = .unknown
        }
    }

    var label: String {
        switch self {
        case .directPlay: return "Direct Play"
        case .remux: return "Remux"
        case .directStream: return "Direct Stream"
        case .transcode: return "Transcode"
        case .unknown: return "Unknown"
        }
    }

    var color: Color {
        switch self {
        case .directPlay: return .green
        case .remux: return .teal
        case .directStream: return .blue
        case .transcode: return .orange
        case .unknown: return .gray
        }
    }

    var systemImage: String {
        switch self {
        case .directPlay: return "play.circle"
        case .remux: return "shippingbox"
        case .directStream: return "arrow.triangle.branch"
        case .transcode: return "cpu"
        case .unknown: return "questionmark.circle"
        }
    }
}

/// A per-track decision (`direct`, `remux`, `transcode`), labeled for display.
enum TrackDecision {
    static func label(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        switch raw.lowercased() {
        case "direct", "copy": return "Direct"
        case "remux": return "Remux"
        case "transcode": return "Transcode"
        default: return raw.capitalized
        }
    }
}

enum DashFormat {
    /// `1:02:03` or `4:05`.
    static func clock(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "--:--" }
        let total = Int(seconds.rounded(.down))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    /// `1h 23m`, `12m`, `45s`.
    static func duration(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "—" }
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total)s" }
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if hours > 0 { return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h" }
        return "\(minutes)m"
    }

    /// `12.4 Mbps` or `850 kbps`.
    static func bitrate(kbps: Int?) -> String? {
        guard let kbps, kbps > 0 else { return nil }
        if kbps >= 1000 {
            return String(format: "%.1f Mbps", Double(kbps) / 1000)
        }
        return "\(kbps) kbps"
    }

    /// `5.1`, `7.1`, `Stereo`, `Mono`.
    static func channels(_ count: Int?) -> String? {
        guard let count, count > 0 else { return nil }
        switch count {
        case 1: return "Mono"
        case 2: return "Stereo"
        case 3: return "2.1"
        case 6: return "5.1"
        case 7: return "6.1"
        case 8: return "7.1"
        case 10: return "7.1.2"
        case 12: return "7.1.4"
        default: return "\(count) ch"
        }
    }

    static func codec(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        switch raw.lowercased() {
        case "h264", "avc", "avc1": return "H.264"
        case "hevc", "h265", "hvc1", "hev1": return "HEVC"
        case "av1", "av01": return "AV1"
        case "vp9": return "VP9"
        case "mpeg2video": return "MPEG-2"
        case "aac": return "AAC"
        case "ac3": return "AC3"
        case "eac3": return "E-AC3"
        case "truehd": return "TrueHD"
        case "dts": return "DTS"
        case "flac": return "FLAC"
        case "opus": return "Opus"
        case "mp3": return "MP3"
        default: return raw.uppercased()
        }
    }

    /// Values joined with ` · `, skipping empty ones. Nil when none remain.
    static func joined(_ parts: [String?]) -> String? {
        let kept = parts.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return kept.isEmpty ? nil : kept.joined(separator: " · ")
    }

    /// `S2 E5`, or nil when neither number is known.
    static func episodeCode(season: Int?, episode: Int?) -> String? {
        switch (season, episode) {
        case let (s?, e?): return "S\(s) E\(e)"
        case let (s?, nil): return "Season \(s)"
        case let (nil, e?): return "Episode \(e)"
        default: return nil
        }
    }

    /// A server identifier such as `direct_play` as words ("Direct play").
    /// Nil for empty values and the server's "none".
    static func words(_ raw: String?) -> String? {
        guard let raw = nonEmpty(raw), raw.lowercased() != "none" else { return nil }
        let spaced = raw.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        return spaced.prefix(1).uppercased() + spaced.dropFirst()
    }

    static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// "Today", "Yesterday", or a date, for history section headers.
    static func dayTitle(_ date: Date, calendar: Calendar = .current) -> String {
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day().year())
    }
}

extension AdminPlaybackSession {
    var method: PlayMethod {
        PlayMethod(raw: effectivePlayMethod ?? playMethod)
    }

    var isEpisode: Bool {
        mediaType.lowercased() == "episode" || seriesName?.isEmpty == false
    }

    /// The series for an episode, the title otherwise.
    var primaryTitle: String {
        if isEpisode, let series = DashFormat.nonEmpty(seriesName) { return series }
        return mediaTitle
    }

    /// `S2 E5 · Episode name` for an episode.
    var secondaryTitle: String? {
        guard isEpisode else { return nil }
        let name = DashFormat.nonEmpty(episodeName) ?? (seriesName == nil ? nil : mediaTitle)
        return DashFormat.joined([DashFormat.episodeCode(season: seasonNumber, episode: episodeNumber), name])
    }

    var clientDisplayName: String {
        DashFormat.nonEmpty(clientLabel) ?? DashFormat.nonEmpty(clientName) ?? "Unknown client"
    }

    var viewerName: String {
        guard let profile = DashFormat.nonEmpty(profileName), profile.caseInsensitiveCompare(username) != .orderedSame else {
            return username
        }
        return "\(username) · \(profile)"
    }

    /// 0...1, or nil without a known duration.
    var progress: Double? {
        guard let fileDuration, fileDuration > 0 else { return nil }
        return min(max(positionSeconds / Double(fileDuration), 0), 1)
    }

    /// The bitrate going over the wire, best known first.
    var deliveredBitrateKbps: Int? {
        streamBitrateKbps ?? targetBitrateKbps ?? (method == .transcode ? nil : sourceBitrateKbps)
    }

    var isRemote: Bool { streamLocation.lowercased() == "remote" }

    var sourceVideoSummary: String? {
        DashFormat.joined([
            DashFormat.codec(sourceVideoCodec),
            DashFormat.nonEmpty(sourceVideoResolution) ?? sourceVideoHeight.map { "\($0)p" },
        ])
    }

    var sourceAudioSummary: String? {
        DashFormat.joined([
            DashFormat.codec(sourceAudioCodec),
            DashFormat.nonEmpty(sourceAudioLayout) ?? DashFormat.channels(sourceAudioChannels),
            DashFormat.nonEmpty(sourceAudioLanguage)?.uppercased(),
        ])
    }

    var deliveredVideoSummary: String? {
        guard PlayMethod(raw: videoDecision) == .transcode || (videoDecision == nil && method == .transcode) else {
            return sourceVideoSummary
        }
        return DashFormat.joined([DashFormat.codec(targetVideoCodec), DashFormat.nonEmpty(targetResolution)])
    }

    var deliveredAudioSummary: String? {
        guard transcodeAudio == true || PlayMethod(raw: audioDecision) == .transcode else {
            return sourceAudioSummary
        }
        return DashFormat.joined([DashFormat.codec(targetAudioCodec), DashFormat.channels(targetAudioChannels)])
    }
}

extension AdminPlaybackHistoryEntry {
    var method: PlayMethod { PlayMethod(raw: playMethod) }

    var isEpisode: Bool {
        mediaType.lowercased() == "episode" || !seriesTitle.isEmpty
    }

    var primaryTitle: String {
        isEpisode && !seriesTitle.isEmpty ? seriesTitle : mediaTitle
    }

    var secondaryTitle: String? {
        guard isEpisode else { return nil }
        return DashFormat.joined([
            DashFormat.episodeCode(season: seasonNumber, episode: episodeNumber),
            seriesTitle.isEmpty ? nil : mediaTitle,
        ])
    }

    var viewerName: String {
        guard !profileName.isEmpty, profileName.caseInsensitiveCompare(username) != .orderedSame else {
            return username
        }
        return "\(username) · \(profileName)"
    }

    var clientDisplayName: String? {
        DashFormat.joined([DashFormat.nonEmpty(clientName), DashFormat.nonEmpty(devicePlatform)])
    }

    var endReasonLabel: String? {
        switch endReason?.lowercased() {
        case "stopped": return "Stopped"
        case "terminated": return "Ended by an admin"
        case "expired": return "Timed out"
        case "aborted": return "Aborted"
        case "replaced": return "Replaced by a new session"
        case let other?: return other.capitalized
        case nil: return nil
        }
    }

    /// 0...1 of the file watched, when its length is known.
    var watchedFraction: Double? {
        guard let durationSeconds, durationSeconds > 0 else { return nil }
        return min(max(watchedSeconds / durationSeconds, 0), 1)
    }
}
