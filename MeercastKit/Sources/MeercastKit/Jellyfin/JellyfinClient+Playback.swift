import Foundation

// MARK: - Playback negotiation, metadata, and playstate reporting

extension JellyfinClient {
    /// Jellyfin only returns a `TranscodingUrl` once direct play is disabled, so
    /// non-default tracks take a second request. Text subtitles also require TS
    /// because Jellyfin 12.4 offsets them by 10 s for TS segments, making them
    /// 10 s late in fMP4 (remove once servers send `VttTimestampMapMpegts`).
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
        streamed.selectTracks(mediaSourceId: source.mediaSourceId, audio: source.selectedAudioIndex, subtitle: source.selectedSubtitleIndex)

        do {
            return try await negotiatedSource(for: media, streamed, maxBitrate: maxBitrate)
        } catch {
            guard !Task.isCancelled else {
                throw error
            }

            Log.info("jellyfin.track_stream_unavailable", ["error": error, "itemId": media.itemId])
            return source
        }
    }

    private func negotiatedSource(for media: CurrentMedia, _ options: PlaybackOptions, maxBitrate: Int) async throws -> PlaybackSource {
        let body = PlaybackInfoDto(
            allowAudioStreamCopy: options.allowsAudioCopy,
            allowVideoStreamCopy: options.allowsVideoCopy,
            audioStreamIndex: options.audioStreamIndex,
            deviceProfile: avPlayerDeviceProfile(decodesHEVC: decodesHEVC, maxBitrate: maxBitrate, requiresTSSegments: options.requiresTSSegments),
            enableDirectPlay: options.allowsDirect,
            enableDirectStream: options.allowsDirect,
            maxStreamingBitrate: maxBitrate,
            mediaSourceId: options.mediaSourceId,
            subtitleStreamIndex: options.wireSubtitleStreamIndex,
            userId: userId
        )

        let info: PlaybackInfoResponse = try await api.post(
            "/Items/\(media.itemId)/PlaybackInfo",
            query: body.queryItems,
            body: body
        )

        guard let source = selectPlaybackSource(media, info.mediaSources ?? [], options, playSessionId: info.playSessionId) else {
            throw MeercastError(localized: "Unable to start playback.")
        }

        return source
    }

    public func prepareForPlayback() async {
        _ = await maxStreamingBitrate()
    }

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
