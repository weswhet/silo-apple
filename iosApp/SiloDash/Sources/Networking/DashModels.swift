import Foundation

// Wire models for the admin routes Silo Dash reads. Decoded with
// `.convertFromSnakeCase`, so `client_ip` arrives as `clientIp`. Fields the
// contract marks optional or nullable are optional here; unknown fields are
// ignored, so newer servers keep decoding.

struct PageInfo: Decodable, Sendable {
    let hasMore: Bool
    let nextCursor: String?
}

struct Page<Item: Decodable & Sendable>: Decodable, Sendable {
    let items: [Item]
    let page: PageInfo?
}

/// `GET /api/v2/admin/sessions`: one live playback, as last reported.
struct AdminPlaybackSession: Decodable, Sendable, Identifiable, Hashable {
    var id: String { sessionId }

    let sessionId: String
    let userId: String
    let username: String
    let profileId: String
    let profileName: String?

    let mediaTitle: String
    let mediaType: String
    let seriesName: String?
    let seasonNumber: Int?
    let episodeNumber: Int?
    let episodeName: String?
    let contentId: String?
    @ArtworkURL var posterUrl: String?

    let positionSeconds: Double
    /// Seconds.
    let fileDuration: Int?
    let isPaused: Bool
    let startedAt: Date
    let updatedAt: Date

    let playMethod: String
    let effectivePlayMethod: String?
    let videoDecision: String?
    let audioDecision: String?
    let streamLocation: String
    let hasPlaybackControl: Bool?

    let clientName: String?
    let clientLabel: String?
    let clientLabelFull: String?
    let clientVersion: String?
    let clientBuild: String?
    let clientChannel: String?
    let clientIp: String?
    let clientUserAgent: String?
    let deviceId: String?
    let devicePlatform: String?
    let isJellyfinClient: Bool?

    let mediaFileId: String
    let requestedMediaFileId: String
    let sourceContainer: String?
    let sourceVideoCodec: String?
    let sourceVideoResolution: String?
    let sourceVideoHeight: Int?
    let sourceBitrateKbps: Int?
    let sourceAudioCodec: String?
    let sourceAudioChannels: Int?
    let sourceAudioLayout: String?
    let sourceAudioLanguage: String?
    let sourceAudioTitle: String?
    let audioTrackIndex: Int?

    let outputContainer: String?
    let outputProtocol: String?
    let streamBitrateKbps: Int?
    let targetBitrateKbps: Int?
    let targetResolution: String?
    let targetVideoCodec: String?
    let targetAudioCodec: String?
    let targetAudioChannels: Int?
    let transcodeAudio: Bool?
    let transcodeHwAccel: String?
    let toneMapMode: String?
    let requestedVideoCodec: String?
    let requestedVideoResolution: String?

    let reportingNode: String?
    let nodeDisplayName: String?
    let routingWorkload: String?
    let routingExecution: String?
    let routingExecutionNodeName: String?
    let routingEgress: String?
    let routingEgressNodeName: String?
    let routingNetworkProvider: String?
}

/// `GET /api/v2/admin/playback-history`: one finished playback attempt.
struct AdminPlaybackHistoryEntry: Decodable, Sendable, Identifiable, Hashable {
    /// A session can finish more than once (a stop, then a resume and a
    /// later stop), so the session ID alone doesn't identify an attempt.
    var id: String { "\(sessionId)#\(lifecycleSeq ?? 0)#\(endedAt.timeIntervalSince1970)" }

    let sessionId: String
    let lifecycleSeq: Int?
    let userId: String
    let username: String
    let profileId: String
    let profileName: String

    let mediaItemId: String
    let mediaFileId: String
    let mediaTitle: String
    let mediaType: String
    let seriesTitle: String
    let seasonNumber: Int?
    let episodeNumber: Int?

    let startedAt: Date
    let endedAt: Date
    let completed: Bool
    let endReason: String?
    let watchedSeconds: Double
    let playedSeconds: Double?
    let pausedSeconds: Double?
    let durationSeconds: Double?
    let startPositionSeconds: Double?

    let playMethod: String
    let videoDecision: String?
    let audioDecision: String?

    let clientName: String?
    let clientVersion: String?
    let clientIp: String?
    let deviceId: String?
    let devicePlatform: String?
}

/// `GET /api/v2/admin/users`: the fields Silo Dash shows.
struct AdminUser: Decodable, Sendable, Identifiable, Hashable {
    let id: String
    let username: String
    let role: String
    let enabled: Bool
    let lastActiveAt: Date?
}

/// The artwork fields of `GET /api/v2/catalog/items/{id}`.
struct CatalogItemArtwork: Decodable, Sendable {
    let type: String?
    let title: String?
    let year: Int?
    @ArtworkURL var posterUrl: String?
    @ArtworkURL var seriesPosterUrl: String?
    @ArtworkURL var backdropUrl: String?
    let posterIsEpisodeStill: Bool?

    /// A portrait poster: the series poster for an episode, whose own
    /// poster is often a landscape still.
    var portraitPosterURL: URL? {
        let raw = seriesPosterUrl ?? (posterIsEpisodeStill == true ? nil : posterUrl) ?? posterUrl
        return raw.flatMap(URL.init(string:))
    }
}

/// `GET /api/v2/profiles`: enough to pick a profile for catalog reads.
struct ProfileSummary: Decodable, Sendable {
    let id: String
    let hasPin: Bool
    let isPrimary: Bool?
}
