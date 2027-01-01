import Foundation

// MARK: - Playback negotiation, metadata, and playstate reporting

extension JellyfinClient {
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
            throw MeercastError(localized: "Unable to start playback.")
        }

        return source
    }

    /// Starts the bitrate measurement `playbackSource` needs (for remote
    /// servers), so pressing Play does not wait for it. Local servers return
    /// immediately at the device limit. Never throws.
    public func prepareForPlayback() async {
        _ = await maxStreamingBitrate()
    }

    /// The connection's capacity, measured against remote servers and shared by
    /// concurrent callers. Never throws: without a measurement Jellyfin gets
    /// the device's upper limit.
    private func maxStreamingBitrate() async -> Int {
        if let bitrateMeasurement, bitrateMeasurement.startedAt.duration(to: monotonicNow()) < bitrateMeasurementLifetime {
            return await bitrateMeasurement.task.value
        }

        let api = api
        let now = monotonicNow
        let task = Task { await measuredPlaybackBitrate(api, now: now) }

        bitrateMeasurement = (task, now())

        return await task.value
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

    /// Where a media source's scrub thumbnails are, at the width closest to
    /// `preferredWidth` (the wider one on a tie); `nil` when the server has
    /// none for it. Asked for on its own because it is keyed by the media
    /// source `PlaybackInfo` picks, and carrying it on every queue and
    /// episode page would cost far more than this one lookup.
    public func trickplayManifest(
        itemId: String,
        mediaSourceId: String,
        preferredWidth: Int = TrickplayManifest.preferredWidth
    ) async throws -> TrickplayManifest? {
        var query = Query()

        query.add("enableImages", false)
        query.add("fields", ["Trickplay"])
        query.add("ids", [itemId])
        query.add("limit", 1)
        query.add("recursive", true)
        query.add("userId", userId)

        let result: ItemsResult = try await api.get("/Items", query: query.items)
        // Both are GUIDs, which Jellyfin writes without dashes; compare the
        // GUIDs, not their spelling.
        let sourceKey = guidKey(mediaSourceId)
        let widths =
            result.items?
            .first { $0.id.map(guidKey) == guidKey(itemId) }?
            .trickplay?
            .first { guidKey($0.key) == sourceKey }?
            .value ?? [:]
        let manifests = widths.compactMap { key, info -> TrickplayManifest? in
            guard let width = Int(key) else {
                return nil
            }

            return TrickplayManifest(
                itemId: itemId,
                mediaSourceId: mediaSourceId,
                width: width,
                thumbnailWidth: info.width ?? 0,
                thumbnailHeight: info.height ?? 0,
                columns: info.tileWidth ?? 0,
                rows: info.tileHeight ?? 0,
                intervalMilliseconds: info.interval ?? 0,
                thumbnailCount: info.thumbnailCount ?? 0
            )
        }

        return manifests.min { left, right in
            let leftDistance = abs(left.width - preferredWidth)
            let rightDistance = abs(right.width - preferredWidth)

            return leftDistance == rightDistance ? left.width > right.width : leftDistance < rightDistance
        }
    }

    /// One trickplay sheet's JPEG bytes. Servers without it answer 404.
    public func trickplaySheet(_ sheet: TrickplaySheet) async throws -> Data {
        var query = Query()

        query.add("mediaSourceId", sheet.mediaSourceId)

        return try await api.imageData("/Videos/\(sheet.itemId)/Trickplay/\(sheet.width)/\(sheet.index).jpg", query: query.items)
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
}
