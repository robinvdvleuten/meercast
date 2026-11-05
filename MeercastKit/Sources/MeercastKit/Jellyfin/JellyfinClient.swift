import CoreMedia
import Foundation
import VideoToolbox

/// The lightweight item metadata shown by preview and handed to playback.
public struct CurrentMedia: Hashable, Identifiable, Sendable {
    public var itemId: String
    public var backdropURL: URL?
    public var communityRating: Double?
    /// Episode number; only set for episodes.
    public var episodeNumber: Int?
    /// Title artwork (the item's own logo, else its series logo).
    public var logoURL: URL?
    public var officialRating: String?
    public var overview: String?
    public var productionYear: Int?
    public var resumePositionSeconds: Double
    public var runtimeSeconds: Double?
    /// Season number; only set for episodes.
    public var seasonNumber: Int?
    public var seriesId: String?
    public var seriesName: String?
    public var thumbnailURL: URL?
    public var title: String

    public var id: String { itemId }

    public init(
        itemId: String,
        backdropURL: URL? = nil,
        communityRating: Double? = nil,
        episodeNumber: Int? = nil,
        logoURL: URL? = nil,
        officialRating: String? = nil,
        overview: String? = nil,
        productionYear: Int? = nil,
        resumePositionSeconds: Double = 0,
        runtimeSeconds: Double? = nil,
        seasonNumber: Int? = nil,
        seriesId: String? = nil,
        seriesName: String? = nil,
        thumbnailURL: URL? = nil,
        title: String
    ) {
        self.itemId = itemId
        self.backdropURL = backdropURL
        self.communityRating = communityRating
        self.episodeNumber = episodeNumber
        self.logoURL = logoURL
        self.officialRating = officialRating
        self.overview = overview
        self.productionYear = productionYear
        self.resumePositionSeconds = resumePositionSeconds
        self.runtimeSeconds = runtimeSeconds
        self.seasonNumber = seasonNumber
        self.seriesId = seriesId
        self.seriesName = seriesName
        self.thumbnailURL = thumbnailURL
        self.title = title
    }

    /// "48 min", or `nil` without a runtime.
    public var runtimeLabel: String? {
        guard let runtimeSeconds else {
            return nil
        }

        let minutes = Int((runtimeSeconds / 60).rounded())

        return minutes > 0 ? "\(minutes) min" : nil
    }

    /// The series name for episodes, else the item title.
    public var headline: String {
        seriesName ?? title
    }

    /// "S1 · E2 · Episode" for episodes; `nil` for standalone items.
    public var episodeLine: String? {
        let line = [episodeLabel, seriesName == nil ? nil : title].compactMap(\.self).joined(separator: " · ")

        return line.isEmpty ? nil : line
    }

    /// "S1 · E2" for episodes; either part alone when the other is missing.
    public var episodeLabel: String? {
        let parts = [seasonNumber.map { "S\($0)" }, episodeNumber.map { "E\($0)" }].compactMap(\.self)

        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Widescreen artwork for a tile: an episode's own still, else the show
    /// backdrop; other items prefer their backdrop, because their primary
    /// image is usually a portrait poster.
    public var landscapeArtworkURL: URL? {
        seriesId == nil ? backdropURL ?? thumbnailURL : thumbnailURL ?? backdropURL
    }

    /// Watched fraction for a resumable item with a known runtime.
    public var progress: Double? {
        guard resumePositionSeconds > 0, let runtimeSeconds, runtimeSeconds > 0 else {
            return nil
        }

        return min(1, resumePositionSeconds / runtimeSeconds)
    }

    /// "12 min left" for a resumable item with a known runtime.
    public var remainingLabel: String? {
        guard progress != nil, let runtimeSeconds else {
            return nil
        }

        let minutes = Int((max(0, runtimeSeconds - resumePositionSeconds) / 60).rounded(.up))

        return minutes > 0 ? "\(minutes) min left" : "Almost done"
    }
}

/// The Jellyfin playstate method; independent of the stream's format.
public enum PlayMethod: String, Sendable {
    case directPlay = "DirectPlay"
    case directStream = "DirectStream"
    case transcode = "Transcode"
}

/// An audio or subtitle stream from Jellyfin `MediaStreams`.
public struct PlaybackTrack: Equatable, Sendable {
    public var displayTitle: String?
    public var index: Int
    public var isDefault: Bool
    public var language: String?
    /// Subtitle-only fields; `nil`/`false` for audio tracks.
    public var deliveryMethod: String?
    public var isExternal = false
    public var isForced = false
    /// A text subtitle, as opposed to an image format the server burns in.
    public var isText = false

    /// What the track menus show.
    public var title: String {
        displayTitle ?? language ?? "Track \(index)"
    }
}

/// How to negotiate a playable source. The defaults take the best source
/// Jellyfin offers with the tracks it prefers for the user; playback narrows
/// them to recover from failures and apply the user's track choices.
public struct PlaybackOptions: Equatable, Sendable {
    public var allowsAudioCopy = true
    public var allowsDirect = true
    public var allowsVideoCopy = true
    public var audioStreamIndex: Int?
    /// Jellyfin ignores stream indexes without the media source they belong to.
    public var mediaSourceId: String?
    /// A negative index turns subtitles off.
    public var subtitleStreamIndex: Int?
    /// Ask for HLS in TS only, for text subtitles to line up with the video.
    var requiresTSSegments = false

    public init() {}
}

/// A skippable part of an item, from Jellyfin media segments (10.10+).
public struct MediaSegment: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case intro = "Intro"
        case recap = "Recap"
        case outro = "Outro"
    }

    public var kind: Kind
    public var startSeconds: Double
    public var endSeconds: Double

    public init(kind: Kind, startSeconds: Double, endSeconds: Double) {
        self.kind = kind
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
    }
}

public struct PlaybackSource: Equatable, Sendable {
    public var media: CurrentMedia
    public var audioTracks: [PlaybackTrack]
    public var subtitleTracks: [PlaybackTrack]
    /// Request headers for direct sources. Tokens travel here, never in URLs.
    public var headers: [String: String]
    public var mediaSourceId: String?
    public var playMethod: PlayMethod
    public var playSessionId: String?
    /// The audio stream this source plays.
    public var selectedAudioIndex: Int?
    /// The subtitle stream this source shows; `nil` when subtitles are off.
    public var selectedSubtitleIndex: Int?
    public var url: URL

    public var selectedSubtitle: PlaybackTrack? {
        subtitleTracks.first { $0.index == selectedSubtitleIndex }
    }

    /// Whether there is anything to choose in the track menus.
    public var offersTrackChoice: Bool {
        audioTracks.count > 1 || !subtitleTracks.isEmpty
    }

    /// A direct source only ever plays the file's default audio and no
    /// subtitles; any other selection has to come through HLS.
    var playsFileDefaultTracks: Bool {
        selectedSubtitleIndex == nil && selectedAudioIndex == fileDefaultAudioIndex(audioTracks)
    }
}

let meercastTag = "meercast"
private let videoItemTypes = ["Movie", "Episode", "Video", "MusicVideo", "Trailer"]
private let previewImageTypes = ["Primary", "Backdrop", "Logo"]
private let progressiveDirectPlayContainers = ["mp4", "m4v", "mov"]
private let ticksPerSecond = 10_000_000.0
/// Random sample size for the tagged queue page: a representative slice of
/// the tagged library, well above `recentItemHistoryLimit` so soft demotion
/// always leaves fresh candidates.
private let taggedQueueSampleLimit = 100
/// Tag eligibility is filtered client-side, so a tagged resumable item past
/// this page would be missed; keep it larger than any realistic Continue
/// Watching list.
private let resumeItemsLookupLimit = 100
private let seriesEpisodesLookupLimit = 1_000
/// Server-side resize hints; without them Jellyfin serves original files.
/// Thumbnails fill the Up Next tile, at most 640pt wide on a 2x TV.
private let thumbnailImageQuery = [URLQueryItem(name: "maxWidth", value: "1280"), URLQueryItem(name: "quality", value: "80")]
private let backdropImageQuery = [URLQueryItem(name: "maxWidth", value: "1920"), URLQueryItem(name: "quality", value: "80")]
private let logoImageQuery = [URLQueryItem(name: "maxWidth", value: "1000"), URLQueryItem(name: "quality", value: "90")]

/// The cap when the connection cannot be measured, and the most any
/// measurement asks for.
private let maxPlaybackBitrate = 120_000_000
private let minPlaybackBitrate = 1_000_000
/// Each download only runs when the previous one came in above its threshold:
/// a small download on a fast link mostly measures latency.
private let bitrateTestSteps: [(bytes: Int, nextAbove: Double)] = [(500_000, 5_000_000), (2_000_000, 25_000_000), (8_000_000, .infinity)]
/// Headroom for the variance a short download does not show.
private let bitrateTestHeadroom = 0.7
/// Devices move between networks, so a measurement does not last for ever.
private let bitrateMeasurementLifetime = Duration.seconds(600)

/// What `AVPlayer` plays. Apple's HLS only carries HEVC in fMP4, so that comes
/// first: Jellyfin remuxes H.264 and HEVC into it rather than re-encoding, and
/// encodes to H.264 when it has to. TS stays as the fallback for media Jellyfin
/// flags as needing the most compatible profile, and is the only option for
/// text subtitles (see `playbackSource(for:options:)`). Hls precedes External
/// so transcoded text subtitles join the manifest.
///
/// The codec conditions cover what `AVPlayer` cannot show yet does not report:
/// 10-bit H.264 plays as a black picture and `hev1`-tagged HEVC as audio only,
/// both with the clock running, so recovery never sees a failure. Jellyfin
/// re-encodes the former and remuxes the latter with the `hvc1` tag.
private func avPlayerDeviceProfile(decodesHEVC: Bool, maxBitrate: Int, requiresTSSegments: Bool) -> DeviceProfile {
    let fmp4 = DeviceProfile.TranscodingProfile(
        audioCodec: "aac,ac3,eac3", container: "mp4", context: "Streaming", enableSubtitlesInManifest: true, protocol: "hls", type: "Video",
        videoCodec: decodesHEVC ? "h264,hevc" : "h264")
    let ts = DeviceProfile.TranscodingProfile(
        audioCodec: "aac,mp3,ac3,eac3", container: "ts", context: "Streaming", enableSubtitlesInManifest: true, protocol: "hls", type: "Video",
        videoCodec: "h264")

    return DeviceProfile(
        codecProfiles: [
            .init(codec: "h264", conditions: [.init(condition: "LessThanEqual", property: "VideoBitDepth", value: "8")]),
            .init(codec: "hevc", conditions: [.init(condition: "EqualsAny", property: "VideoCodecTag", value: "hvc1|dvh1")]),
        ],
        directPlayProfiles: [
            .init(
                audioCodec: "aac,mp3,ac3,eac3", container: progressiveDirectPlayContainers.joined(separator: ","), type: "Video",
                videoCodec: decodesHEVC ? "h264,hevc" : "h264")
        ],
        maxStaticBitrate: maxBitrate,
        maxStreamingBitrate: maxBitrate,
        name: "Meercast AVPlayer",
        subtitleProfiles: [
            .init(format: "vtt", method: "Hls"),
            .init(format: "vtt", method: "External"),
        ],
        transcodingProfiles: requiresTSSegments ? [ts] : [fmp4, ts]
    )
}

/// The simulator reports no hardware decoder, yet plays HEVC through its host.
private func deviceDecodesHEVC() -> Bool {
    #if targetEnvironment(simulator)
        true
    #else
        VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
    #endif
}

private func measuredPlaybackBitrate(_ api: JellyfinAPI) async -> Int {
    var measured: Double?

    for step in bitrateTestSteps {
        let clock = ContinuousClock()
        let started = clock.now

        guard let data = try? await api.bitrateTestData(size: step.bytes), !data.isEmpty else {
            break
        }

        let elapsed = started.duration(to: clock.now) / .seconds(1)
        let bitsPerSecond = elapsed > 0 ? Double(data.count * 8) / elapsed : Double(maxPlaybackBitrate)

        measured = bitsPerSecond

        if bitsPerSecond < step.nextAbove {
            break
        }
    }

    guard let measured else {
        Log.info("jellyfin.bitrate_test_unavailable")
        return maxPlaybackBitrate
    }

    let bitrate = min(maxPlaybackBitrate, max(minPlaybackBitrate, Int(measured * bitrateTestHeadroom)))

    Log.info("jellyfin.bitrate_measured", ["bitrate": bitrate])

    return bitrate
}

/// The metadata every item that can become `CurrentMedia` needs. Reading
/// `Tags` or `Overview` needs them in `fields`, reading `UserData` needs
/// `enableUserData`, and image tags (including an episode's inherited series
/// logo) are only returned for the `enableImageTypes` listed. A server-side
/// `tags` filter alone does not return `Tags`.
private func itemDetailQuery(userId: String) -> Query {
    var query = Query()

    query.add("enableImages", true)
    query.add("enableImageTypes", previewImageTypes)
    query.add("enableUserData", true)
    query.add("fields", ["Tags", "Overview"])
    query.add("imageTypeLimit", 1)
    query.add("userId", userId)

    return query
}

/// The shared request shape for meercast item lists.
private func meercastItemQuery(userId: String) -> Query {
    var query = itemDetailQuery(userId: userId)

    query.add("includeItemTypes", videoItemTypes)
    query.add("mediaTypes", ["Video"])

    return query
}

/// The authenticated media and playback surface, bound to one user. A new
/// session creates a new client, so per-session caches die with it.
public actor JellyfinClient {
    nonisolated let api: JellyfinAPI
    public nonisolated let userId: String
    /// Series episode pages: shuffle and up-next resolution hit the same
    /// series repeatedly. Tasks are cached so concurrent callers share one
    /// request; failures are evicted so the next call retries.
    private var seriesEpisodesCache: [String: Task<[JellyfinItem], any Error>] = [:]
    private var bitrateMeasurement: (task: Task<Int, Never>, startedAt: ContinuousClock.Instant)?
    private nonisolated let decodesHEVC: Bool

    public init(api: JellyfinAPI, userId: String) {
        self.init(api: api, userId: userId, decodesHEVC: deviceDecodesHEVC())
    }

    init(api: JellyfinAPI, userId: String, decodesHEVC: Bool) {
        self.api = api
        self.userId = userId
        self.decodesHEVC = decodesHEVC
    }

    // MARK: Queue selection

    /// Startup selection: tagged Continue Watching first, then a still-valid
    /// `lastActive` hint, then the ranked queue.
    public func startupMedia(
        lastActiveItemId: String?,
        recentItemIds: [String],
        recentSeriesIds: [String]
    ) async throws -> CurrentMedia {
        if let resumeItem = try await firstResumableTaggedItem() {
            return try currentMedia(resumeItem)
        }

        // The hint lookup and the ranked queue page are independent, so fire
        // both (hint first): a stale hint costs no extra round trip before
        // the fallback. The page is only awaited on the fallback path, so an
        // accepted hint neither waits for it nor fails when it fails.
        async let lastActiveLookup = item(id: lastActiveItemId)
        let queuePage = Task { try await self.taggedQueuePage() }

        defer { queuePage.cancel() }

        if let lastActiveItem = try await lastActiveLookup,
            isPartiallyWatched(lastActiveItem),
            try await !eligibleTaggedItems([lastActiveItem]).isEmpty
        {
            Log.info("jellyfin.startup_media_last_active_selected", ["itemId": lastActiveItem.id, "userId": userId])
            return try currentMedia(lastActiveItem)
        }

        let queueItems = try await queuePage.value

        Log.info(
            "jellyfin.startup_media_ranked_fallback",
            ["recentItemIdCount": recentItemIds.count, "recentSeriesIds": recentSeriesIds, "userId": userId]
        )

        guard
            let ranked = rank(queueItems, context: PlaybackQueueContext(recentItemIds: recentItemIds, recentSeriesIds: recentSeriesIds)).first
        else {
            throw MeercastError("No meercast video found.")
        }

        return try currentMedia(await resolveSeriesPlayableItem(ranked) ?? ranked)
    }

    /// The ranked candidate to play after `current`. The current item is
    /// always excluded, including from series resolution, so this can never
    /// resolve to the currently playing episode. Returns `nil` when the
    /// exclusions exhaust the tagged pool.
    public func rankedNextMedia(after current: CurrentMedia, context: PlaybackQueueContext) async throws -> CurrentMedia? {
        let excludeItemIds = [current.itemId] + context.excludeItemIds
        let rankedItems = rank(
            try await taggedQueuePage(),
            context: PlaybackQueueContext(
                excludeItemIds: excludeItemIds,
                excludeSeriesIds: context.excludeSeriesIds,
                recentItemIds: pushRecentItem(context.recentItemIds, current.itemId),
                recentSeriesIds: pushRecentSeries(context.recentSeriesIds, current.seriesId)
            )
        )
        // A series whose remaining episodes are all excluded resolves to
        // nothing; move on to the next ranked candidate of another series.
        var exhaustedSeriesIds = Set<String>()

        for item in rankedItems {
            if let seriesId = item.seriesId, exhaustedSeriesIds.contains(seriesId) {
                continue
            }

            if let resolved = try await resolveSeriesPlayableItem(item, excluding: excludeItemIds) {
                return try currentMedia(resolved)
            }

            if let seriesId = item.seriesId {
                exhaustedSeriesIds.insert(seriesId)
            }
        }

        return nil
    }

    // MARK: Playback

    /// Negotiates a playable source: direct play, then direct stream, then
    /// HLS. Jellyfin only offers HLS once direct play is ruled out, so tracks
    /// a direct source cannot play take a second request; if that fails, what
    /// the first one found is still better than nothing.
    ///
    /// Text subtitles also take TS. Jellyfin 12.4 times them for TS, whose
    /// segments it offsets by 10 seconds, so with fMP4 they show 10 seconds
    /// late. That costs a re-encode for HEVC, which TS cannot carry. Jellyfin's
    /// master branch sends the right timing for fMP4; drop this once the
    /// supported servers do.
    public func playbackSource(for media: CurrentMedia, options: PlaybackOptions = PlaybackOptions()) async throws -> PlaybackSource {
        let maxBitrate = await maxStreamingBitrate()
        let source = try await negotiatedSource(for: media, options, maxBitrate: maxBitrate)
        let showsTextSubtitle = source.selectedSubtitle?.isText == true
        let directCannotPlayTracks = source.playMethod != .transcode && !source.playsFileDefaultTracks

        guard directCannotPlayTracks || (showsTextSubtitle && !options.requiresTSSegments) else {
            return source
        }

        var streamed = options

        streamed.allowsDirect = false
        streamed.requiresTSSegments = showsTextSubtitle
        streamed.audioStreamIndex = source.selectedAudioIndex
        streamed.mediaSourceId = source.mediaSourceId
        streamed.subtitleStreamIndex = source.selectedSubtitleIndex ?? -1

        do {
            return try await negotiatedSource(for: media, streamed, maxBitrate: maxBitrate)
        } catch {
            Log.info("jellyfin.track_stream_unavailable", ["error": error, "itemId": media.itemId])
            return source
        }
    }

    private func negotiatedSource(for media: CurrentMedia, _ options: PlaybackOptions, maxBitrate: Int) async throws -> PlaybackSource {
        var query = Query()

        query.add("allowAudioStreamCopy", options.allowsAudioCopy)
        query.add("allowVideoStreamCopy", options.allowsVideoCopy)
        query.add("audioStreamIndex", options.audioStreamIndex)
        query.add("enableDirectPlay", options.allowsDirect)
        query.add("enableDirectStream", options.allowsDirect)
        query.add("enableTranscoding", true)
        query.add("maxStreamingBitrate", maxBitrate)
        query.add("mediaSourceId", options.mediaSourceId)
        query.add("subtitleStreamIndex", options.subtitleStreamIndex)
        query.add("userId", userId)

        let info: PlaybackInfoResponse = try await api.post(
            "/Items/\(media.itemId)/PlaybackInfo",
            query: query.items,
            body: PlaybackInfoDto(
                allowAudioStreamCopy: options.allowsAudioCopy,
                allowVideoStreamCopy: options.allowsVideoCopy,
                audioStreamIndex: options.audioStreamIndex,
                deviceProfile: avPlayerDeviceProfile(decodesHEVC: decodesHEVC, maxBitrate: maxBitrate, requiresTSSegments: options.requiresTSSegments),
                enableDirectPlay: options.allowsDirect,
                enableDirectStream: options.allowsDirect,
                maxStreamingBitrate: maxBitrate,
                mediaSourceId: options.mediaSourceId,
                subtitleStreamIndex: options.subtitleStreamIndex,
                userId: userId
            )
        )

        guard let source = selectPlaybackSource(media, info.mediaSources ?? [], options, playSessionId: info.playSessionId) else {
            throw MeercastError("Unable to start playback.")
        }

        return source
    }

    /// The connection's capacity, measured against the server and shared by
    /// concurrent callers. Never throws: without a measurement Jellyfin gets
    /// the device's upper limit.
    private func maxStreamingBitrate() async -> Int {
        if let bitrateMeasurement, bitrateMeasurement.startedAt.duration(to: .now) < bitrateMeasurementLifetime {
            return await bitrateMeasurement.task.value
        }

        let api = api
        let task = Task { await measuredPlaybackBitrate(api) }

        bitrateMeasurement = (task, .now)

        return await task.value
    }

    /// Forgets every cached series page, for when watch state may have changed
    /// elsewhere (another device, while the app was in the background).
    public func discardCachedSeriesEpisodes() {
        seriesEpisodesCache = [:]
    }

    /// Intro, recap, and outro (credits) segments of an item, ordered by
    /// start. Servers without media segment support answer 404.
    public func mediaSegments(itemId: String) async throws -> [MediaSegment] {
        var query = Query()

        query.add("includeSegmentTypes", [MediaSegment.Kind.intro, .recap, .outro].map(\.rawValue))

        let result: MediaSegmentsResult = try await api.get("/MediaSegments/\(itemId)", query: query.items)

        return (result.items ?? [])
            .compactMap { segment -> MediaSegment? in
                guard
                    let kind = segment.type.flatMap(MediaSegment.Kind.init(rawValue:)),
                    let start = segment.startTicks, let end = segment.endTicks, end > start
                else {
                    return nil
                }

                return MediaSegment(kind: kind, startSeconds: Double(start) / ticksPerSecond, endSeconds: Double(end) / ticksPerSecond)
            }
            .sorted { $0.startSeconds < $1.startSeconds }
    }

    public func reportPlaybackStarted(_ source: PlaybackSource, positionSeconds: Double) async throws {
        invalidateSeriesEpisodes(source.media.seriesId)

        try await api.post("/Sessions/Playing", body: activePlaystateInfo(source, positionSeconds))
    }

    public func reportPlaybackProgress(_ source: PlaybackSource, positionSeconds: Double, isPaused: Bool) async throws {
        var info = activePlaystateInfo(source, positionSeconds)

        info.isPaused = isPaused

        try await api.post("/Sessions/Playing/Progress", body: info)
    }

    public func reportPlaybackStopped(_ source: PlaybackSource, positionSeconds: Double, failed: Bool = false) async throws {
        invalidateSeriesEpisodes(source.media.seriesId)

        var info = playstateInfo(source, positionSeconds)

        info.failed = failed

        try await api.post("/Sessions/Playing/Stopped", body: info)
    }

    // MARK: Item requests

    /// A random server-side sample, so successive pages cover the whole
    /// tagged library instead of always returning the same first page.
    private func taggedQueuePage() async throws -> [JellyfinItem] {
        var query = meercastItemQuery(userId: userId)

        query.add("limit", taggedQueueSampleLimit)
        query.add("recursive", true)
        query.add("sortBy", ["Random"])
        query.add("tags", [meercastTag])

        let result: ItemsResult = try await api.get("/Items", query: query.items)

        return result.items ?? []
    }

    private func item(id: String?) async throws -> JellyfinItem? {
        guard let id else {
            return nil
        }

        var query = meercastItemQuery(userId: userId)

        query.add("ids", [id])
        query.add("limit", 1)
        query.add("recursive", true)

        let result: ItemsResult = try await api.get("/Items", query: query.items)

        return result.items?.first { $0.id != nil }
    }

    private func firstResumableTaggedItem() async throws -> JellyfinItem? {
        var query = meercastItemQuery(userId: userId)

        query.add("limit", resumeItemsLookupLimit)

        let result: ItemsResult = try await api.get("/UserItems/Resume", query: query.items)
        let resumeItems = result.items ?? []
        let resumableItems = resumeItems.filter { $0.id != nil && isPartiallyWatched($0) }

        if let first = resumableItems.first, hasMeercastTag(first) {
            Log.info("jellyfin.resume_tagged_item_selected", ["itemId": first.id, "userId": userId])
            return first
        }

        if let item = try await eligibleTaggedItems(resumableItems).first {
            Log.info(
                hasMeercastTag(item) ? "jellyfin.resume_tagged_item_selected" : "jellyfin.resume_series_tagged_item_selected",
                ["itemId": item.id, "userId": userId]
            )
            return item
        }

        Log.info(
            resumableItems.isEmpty ? "jellyfin.resume_tagged_item_empty" : "jellyfin.resume_tagged_item_no_match",
            ["resumableItemCount": resumableItems.count, "resumeItemCount": resumeItems.count, "userId": userId]
        )
        return nil
    }

    /// Startup eligibility: an item qualifies when it is tagged itself or
    /// when its series is tagged. Untagged items' series are batch-checked
    /// in one tagged-series request. This is not general tag inheritance;
    /// ranking and browsing only see directly tagged items.
    private func eligibleTaggedItems(_ items: [JellyfinItem]) async throws -> [JellyfinItem] {
        guard !items.isEmpty else {
            return []
        }

        let seriesIds = orderedUnique(items.filter { !hasMeercastTag($0) }.compactMap(\.seriesId))
        var taggedSeriesIds = Set<String>()

        if !seriesIds.isEmpty {
            var query = Query()

            query.add("fields", ["Tags"])
            query.add("ids", seriesIds)
            query.add("includeItemTypes", ["Series"])
            query.add("limit", seriesIds.count)
            query.add("tags", [meercastTag])
            query.add("userId", userId)

            let result: ItemsResult = try await api.get("/Items", query: query.items)

            taggedSeriesIds = Set((result.items ?? []).compactMap(\.id))
        }

        return items.filter { hasMeercastTag($0) || $0.seriesId.map(taggedSeriesIds.contains) == true }
    }

    private func seriesEpisodes(_ seriesId: String) async throws -> [JellyfinItem] {
        if let cached = seriesEpisodesCache[seriesId] {
            return try await cached.value
        }

        let api = api
        let userId = userId
        let request = Task {
            var query = itemDetailQuery(userId: userId)

            query.add("limit", seriesEpisodesLookupLimit)

            let result: ItemsResult = try await api.get("/Shows/\(seriesId)/Episodes", query: query.items)

            return (result.items ?? []).filter { $0.seriesId == seriesId }
        }

        seriesEpisodesCache[seriesId] = request

        do {
            return try await request.value
        } catch {
            if seriesEpisodesCache[seriesId] == request {
                seriesEpisodesCache[seriesId] = nil
            }

            throw error
        }
    }

    /// Playback changes a series' watch state, so its cached page is stale
    /// once playback starts or stops.
    private func invalidateSeriesEpisodes(_ seriesId: String?) {
        if let seriesId {
            seriesEpisodesCache[seriesId] = nil
        }
    }

    // MARK: Series resolution

    /// Resolves a ranked series candidate to the episode that should play:
    /// a partially watched episode, else the first unplayed episode after
    /// the furthest progress, else the ranker's pick of a fully watched
    /// series. Excluded ids are dropped from the series page first; returns
    /// `nil` when that leaves nothing.
    private func resolveSeriesPlayableItem(_ item: JellyfinItem, excluding excludeItemIds: [String] = []) async throws -> JellyfinItem? {
        guard let itemId = item.id, let seriesId = item.seriesId else {
            return item
        }

        let seriesPage = try await seriesEpisodes(seriesId)

        guard seriesPage.contains(where: { $0.id == itemId }) else {
            return item
        }

        let excluded = Set(excludeItemIds)
        let seriesItems = seriesPage.filter { $0.id.map(excluded.contains) != true }

        guard !seriesItems.isEmpty else {
            return nil
        }

        let ranked = rank(seriesItems)

        if let partial = ranked.first(where: isPartiallyWatched) {
            return partial
        }

        let ordered = seriesItems.sorted(by: isBeforeInSeries)
        let afterProgress = ordered.lastIndex(where: hasPlaybackProgress).map { ordered.index(after: $0) } ?? 0

        if let next = ordered[afterProgress...].first(where: { !hasPlaybackProgress($0) }) {
            return next
        }

        return ranked.first ?? seriesItems[0]
    }

    // MARK: Mapping

    private nonisolated func rank(_ items: [JellyfinItem], context: PlaybackQueueContext = PlaybackQueueContext()) -> [JellyfinItem] {
        let itemsById = Dictionary(items.compactMap { item in item.id.map { ($0, item) } }, uniquingKeysWith: { first, _ in first })

        return rankPlaybackCandidates(items.compactMap(playbackCandidate), context: context).compactMap { itemsById[$0.id] }
    }

    private nonisolated func currentMedia(_ item: JellyfinItem) throws -> CurrentMedia {
        guard let itemId = item.id else {
            throw MeercastError("The meercast video is missing an item id.")
        }

        let positionTicks = item.userData?.playbackPositionTicks ?? 0
        let isEpisode = item.type == "Episode"

        return CurrentMedia(
            itemId: itemId,
            backdropURL: backdropURL(item),
            communityRating: item.communityRating,
            episodeNumber: isEpisode ? item.indexNumber : nil,
            logoURL: logoURL(item),
            officialRating: item.officialRating,
            overview: item.overview?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty,
            productionYear: item.productionYear,
            resumePositionSeconds: positionTicks > 0 ? Double(positionTicks) / ticksPerSecond : 0,
            runtimeSeconds: item.runTimeTicks.flatMap { $0 > 0 ? Double($0) / ticksPerSecond : nil },
            seasonNumber: isEpisode ? item.parentIndexNumber : nil,
            seriesId: item.seriesId,
            seriesName: item.seriesName,
            thumbnailURL: item.imageTags?["Primary"].map { imageURL(itemId: itemId, type: "Primary", tag: $0, query: thumbnailImageQuery) },
            title: item.name ?? "Meercast video"
        )
    }

    /// The item's own logo, else the logo it inherits from its series.
    private nonisolated func logoURL(_ item: JellyfinItem) -> URL? {
        if let id = item.id, let tag = item.imageTags?["Logo"] {
            return imageURL(itemId: id, type: "Logo", tag: tag, query: logoImageQuery)
        }

        if let parentId = item.parentLogoItemId, let tag = item.parentLogoImageTag {
            return imageURL(itemId: parentId, type: "Logo", tag: tag, query: logoImageQuery)
        }

        return nil
    }

    /// The show backdrop. Episodes use only their parent's backdrop, never
    /// their own still.
    private nonisolated func backdropURL(_ item: JellyfinItem) -> URL? {
        if item.type != "Episode", let id = item.id, let tag = item.backdropImageTags?.first {
            return imageURL(itemId: id, type: "Backdrop", tag: tag, query: backdropImageQuery)
        }

        if let parentId = item.parentBackdropItemId, let tag = item.parentBackdropImageTags?.first {
            return imageURL(itemId: parentId, type: "Backdrop", tag: tag, query: backdropImageQuery)
        }

        return nil
    }

    private nonisolated func imageURL(itemId: String, type: String, tag: String, query: [URLQueryItem]) -> URL {
        var query = Query(items: query)

        query.add("tag", tag)

        return api.url("/Items/\(itemId)/Images/\(type)", query: query.items)
    }

    private nonisolated func selectPlaybackSource(
        _ media: CurrentMedia,
        _ mediaSources: [MediaSourceInfo],
        _ options: PlaybackOptions,
        playSessionId: String?
    ) -> PlaybackSource? {
        var source: PlaybackSource?

        if options.allowsDirect {
            source =
                mediaSources.lazy.compactMap { self.directPlaySource(media, $0, playSessionId) }.first
                ?? mediaSources.lazy.compactMap { self.directStreamSource(media, $0, playSessionId) }.first
        }

        guard var source = source ?? mediaSources.lazy.compactMap({ self.transcodeSource(media, $0, playSessionId) }).first else {
            return nil
        }

        // The request's choice wins; Jellyfin's echo may be missing on servers
        // that do not report it.
        let mediaSource = mediaSources.first { $0.id == source.mediaSourceId }

        source.selectedAudioIndex = options.audioStreamIndex ?? mediaSource?.defaultAudioStreamIndex ?? fileDefaultAudioIndex(source.audioTracks)
        source.selectedSubtitleIndex = (options.subtitleStreamIndex ?? mediaSource?.defaultSubtitleStreamIndex).flatMap { $0 >= 0 ? $0 : nil }

        return source
    }

    private nonisolated func directPlaySource(_ media: CurrentMedia, _ mediaSource: MediaSourceInfo, _ playSessionId: String?) -> PlaybackSource? {
        guard
            mediaSource.supportsDirectPlay == true,
            let mediaSourceId = mediaSource.id,
            let container = normalizedContainer(mediaSource.container),
            progressiveDirectPlayContainers.contains(container)
        else {
            return nil
        }

        var query = Query()

        query.add("deviceId", api.deviceId)
        query.add("mediaSourceId", mediaSourceId)
        query.add("playSessionId", playSessionId)
        query.add("static", true)

        return playbackSource(
            media, mediaSource, .directPlay, playSessionId,
            url: api.url("/Videos/\(media.itemId)/stream.\(container)", query: query.items),
            headers: playbackHeaders(mediaSource)
        )
    }

    private nonisolated func directStreamSource(_ media: CurrentMedia, _ mediaSource: MediaSourceInfo, _ playSessionId: String?) -> PlaybackSource? {
        guard mediaSource.supportsDirectStream == true, let mediaSourceId = mediaSource.id else {
            return nil
        }

        var query = Query()

        query.add("allowAudioStreamCopy", true)
        query.add("allowVideoStreamCopy", true)
        query.add("deviceId", api.deviceId)
        query.add("enableAutoStreamCopy", true)
        query.add("mediaSourceId", mediaSourceId)
        query.add("playSessionId", playSessionId)

        return playbackSource(
            media, mediaSource, .directStream, playSessionId,
            url: api.url("/Videos/\(media.itemId)/stream.mp4", query: query.items),
            headers: playbackHeaders(mediaSource)
        )
    }

    /// Jellyfin's transcoding URL already carries its own api key.
    private nonisolated func transcodeSource(_ media: CurrentMedia, _ mediaSource: MediaSourceInfo, _ playSessionId: String?) -> PlaybackSource? {
        guard let transcodingUrl = mediaSource.transcodingUrl, let url = api.absoluteURL(transcodingUrl) else {
            return nil
        }

        return playbackSource(media, mediaSource, .transcode, playSessionId, url: url, headers: [:])
    }

    private nonisolated func playbackSource(
        _ media: CurrentMedia,
        _ mediaSource: MediaSourceInfo,
        _ playMethod: PlayMethod,
        _ playSessionId: String?,
        url: URL,
        headers: [String: String]
    ) -> PlaybackSource {
        let streams = (mediaSource.mediaStreams ?? []).filter { $0.index != nil }

        return PlaybackSource(
            media: media,
            audioTracks: streams.filter { $0.type == "Audio" }.map { playbackTrack($0) },
            subtitleTracks: streams.filter { $0.type == "Subtitle" }.map { stream in
                var track = playbackTrack(stream)

                track.deliveryMethod = stream.deliveryMethod
                track.isExternal = stream.isExternal ?? false
                track.isForced = stream.isForced ?? false
                track.isText = stream.isTextSubtitleStream ?? false

                return track
            },
            headers: headers,
            mediaSourceId: mediaSource.id,
            playMethod: playMethod,
            playSessionId: playSessionId,
            url: url
        )
    }

    private nonisolated func playbackHeaders(_ mediaSource: MediaSourceInfo) -> [String: String] {
        let required = (mediaSource.requiredHttpHeaders ?? [:]).compactMapValues { $0 }

        return ["Authorization": api.authorizationHeader].merging(required) { _, required in required }
    }

    private nonisolated func playstateInfo(_ source: PlaybackSource, _ positionSeconds: Double) -> PlaystateInfo {
        PlaystateInfo(
            itemId: source.media.itemId,
            mediaSourceId: source.mediaSourceId,
            playSessionId: source.playSessionId,
            positionTicks: Int64(max(0, (positionSeconds * ticksPerSecond).rounded()))
        )
    }

    /// Reporting the tracks in use is how Jellyfin remembers the user's choice
    /// (`RememberAudioSelections`, `RememberSubtitleSelections`), so the app
    /// keeps no track preference of its own.
    private nonisolated func activePlaystateInfo(_ source: PlaybackSource, _ positionSeconds: Double) -> PlaystateInfo {
        var info = playstateInfo(source, positionSeconds)

        info.audioStreamIndex = source.selectedAudioIndex
        info.canSeek = true
        info.playMethod = source.playMethod.rawValue
        info.subtitleStreamIndex = source.selectedSubtitleIndex ?? -1

        return info
    }
}

// MARK: - Item predicates

private func playbackCandidate(_ item: JellyfinItem) -> PlaybackCandidate? {
    guard let id = item.id else {
        return nil
    }

    return PlaybackCandidate(
        id: id,
        airDate: item.premiereDate,
        episodeIndex: item.indexNumber,
        lastPlayedDate: item.userData?.lastPlayedDate,
        playbackPositionTicks: item.userData?.playbackPositionTicks,
        played: item.userData?.played,
        seasonIndex: item.parentIndexNumber,
        seriesId: item.seriesId,
        // The queue filter tag itself is not a sequence tag; otherwise the
        // whole queue would be one sequence group.
        sequenceTags: (item.tags ?? []).filter { $0.lowercased() != meercastTag }
    )
}

private func isPartiallyWatched(_ item: JellyfinItem) -> Bool {
    (item.userData?.playbackPositionTicks ?? 0) > 0
}

/// Series progress means actually watched: marked played or carrying a
/// resume position. Jellyfin bumps `PlayCount`/`LastPlayedDate` on playback
/// start, so an episode abandoned early (position reset, never played) must
/// not count, or the series would skip past it forever.
private func hasPlaybackProgress(_ item: JellyfinItem) -> Bool {
    isPartiallyWatched(item) || item.userData?.played == true
}

private func hasMeercastTag(_ item: JellyfinItem) -> Bool {
    (item.tags ?? []).contains { $0.lowercased() == meercastTag }
}

private func isBeforeInSeries(_ left: JellyfinItem, _ right: JellyfinItem) -> Bool {
    compareTuple(
        [RankKey.number(left.parentIndexNumber), RankKey.number(left.indexNumber), RankKey.date(left.premiereDate)],
        [RankKey.number(right.parentIndexNumber), RankKey.number(right.indexNumber), RankKey.date(right.premiereDate)]
    ) < 0
}

private func normalizedContainer(_ container: String?) -> String? {
    let first = container?.split(separator: ",").first?.trimmingCharacters(in: .whitespaces).lowercased()

    return first?.isEmpty == false ? first : nil
}

/// The audio stream a file plays when nothing asks for another.
private func fileDefaultAudioIndex(_ tracks: [PlaybackTrack]) -> Int? {
    (tracks.first(where: \.isDefault) ?? tracks.first)?.index
}

private func playbackTrack(_ stream: MediaStream) -> PlaybackTrack {
    PlaybackTrack(
        displayTitle: stream.displayTitle,
        index: stream.index ?? 0,
        isDefault: stream.isDefault ?? false,
        language: stream.language
    )
}

extension String {
    fileprivate var nonEmpty: String? {
        isEmpty ? nil : self
    }
}

private func orderedUnique(_ values: [String]) -> [String] {
    var seen = Set<String>()

    return values.filter { seen.insert($0).inserted }
}
