import Foundation

/// Server-side resize hints; without them Jellyfin serves original full-resolution files.
private let thumbnailImageQuery = [URLQueryItem(name: "maxWidth", value: "1280"), URLQueryItem(name: "quality", value: "80")]
private let backdropImageQuery = [URLQueryItem(name: "maxWidth", value: "1920"), URLQueryItem(name: "quality", value: "80")]
private let logoImageQuery = [URLQueryItem(name: "maxWidth", value: "1000"), URLQueryItem(name: "quality", value: "90")]

// MARK: - Mapping and source selection

extension JellyfinClient {
    nonisolated func rank(_ items: [JellyfinItem], context: PlaybackQueueContext = PlaybackQueueContext()) -> [JellyfinItem] {
        let itemsById = Dictionary(items.compactMap { item in item.id.map { ($0, item) } }, uniquingKeysWith: { first, _ in first })

        return rankPlaybackCandidates(items.compactMap(playbackCandidate), context: context).compactMap { itemsById[$0.id] }
    }

    nonisolated func currentMedia(_ item: JellyfinItem) throws -> CurrentMedia {
        guard let itemId = item.id else {
            throw MeercastError(localized: "The meercast video is missing an item id.")
        }

        let positionTicks = item.userData?.playbackPositionTicks ?? 0
        let isEpisode = item.type == BaseItemKind.episode.rawValue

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
            thumbnailURL: item.imageTags?[ImageType.primary.rawValue].flatMap { imageURL(itemId: itemId, type: .primary, tag: $0, query: thumbnailImageQuery) },
            title: item.name ?? String(localized: "Meercast video", bundle: .module)
        )
    }

    nonisolated func logoURL(_ item: JellyfinItem) -> URL? {
        if let id = item.id, let tag = item.imageTags?[ImageType.logo.rawValue] {
            return imageURL(itemId: id, type: .logo, tag: tag, query: logoImageQuery)
        }

        if let parentId = item.parentLogoItemId, let tag = item.parentLogoImageTag {
            return imageURL(itemId: parentId, type: .logo, tag: tag, query: logoImageQuery)
        }

        return nil
    }

    nonisolated func backdropURL(_ item: JellyfinItem) -> URL? {
        if item.type != BaseItemKind.episode.rawValue, let id = item.id, let tag = item.backdropImageTags?.first {
            return imageURL(itemId: id, type: .backdrop, tag: tag, query: backdropImageQuery)
        }

        if let parentId = item.parentBackdropItemId, let tag = item.parentBackdropImageTags?.first {
            return imageURL(itemId: parentId, type: .backdrop, tag: tag, query: backdropImageQuery)
        }

        return nil
    }

    private nonisolated func imageURL(itemId: String, type: ImageType, tag: String, query: [URLQueryItem]) -> URL? {
        var query = Query(items: query)

        query.add("tag", tag)

        return api.optionalURL("/Items/\(itemId)/Images/\(type.rawValue)", query: query.items)
    }

    nonisolated func selectPlaybackSource(
        _ media: CurrentMedia,
        _ mediaSources: [MediaSourceInfo],
        _ options: PlaybackOptions,
        playSessionId: String?
    ) -> PlaybackSource? {
        var match: (source: PlaybackSource, info: MediaSourceInfo)?

        if options.allowsDirect {
            match =
                mediaSources.lazy.compactMap { info in self.directPlaySource(media, info, playSessionId).map { ($0, info) } }.first
                ?? mediaSources.lazy.compactMap { info in self.directStreamSource(media, info, playSessionId).map { ($0, info) } }.first
        }

        guard
            let (initialSource, mediaSource) = match
                ?? mediaSources.lazy.compactMap({ info in self.transcodeSource(media, info, playSessionId).map { ($0, info) } }).first
        else {
            return nil
        }

        var source = initialSource

        // Request's explicit choice wins because some servers omit echoing it.
        source.selectedAudioIndex = options.audioStreamIndex ?? mediaSource.defaultAudioStreamIndex ?? fileDefaultAudioIndex(source.audioTracks)
        source.selectedSubtitleIndex =
            switch options.subtitleSelection {
            case .serverDefault: mediaSource.defaultSubtitleStreamIndex.flatMap { $0 >= 0 ? $0 : nil }
            case .off: nil
            case .index(let index): index >= 0 ? index : nil
            }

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

        guard let url = api.optionalURL("/Videos/\(media.itemId)/stream.\(container)", query: query.items) else {
            return nil
        }

        return playbackSource(
            media, mediaSource, .directPlay, playSessionId,
            url: url,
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

        guard let url = api.optionalURL("/Videos/\(media.itemId)/stream.mp4", query: query.items) else {
            return nil
        }

        return playbackSource(
            media, mediaSource, .directStream, playSessionId,
            url: url,
            headers: playbackHeaders(mediaSource)
        )
    }

    // Jellyfin's transcoding URL already carries its own api key.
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
        let streams = (mediaSource.mediaStreams ?? []).compactMap { stream in
            stream.index.map { (stream, $0) }
        }

        return PlaybackSource(
            media: media,
            audioTracks: streams.filter { $0.0.type == MediaStreamType.audio.rawValue }.map { playbackTrack($0.0, index: $0.1) },
            subtitleTracks: streams.filter { $0.0.type == MediaStreamType.subtitle.rawValue }.map { stream, index in
                var track = playbackTrack(stream, index: index)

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

    nonisolated func playstateInfo(_ source: PlaybackSource, _ positionSeconds: Double) -> PlaystateInfo {
        PlaystateInfo(
            itemId: source.media.itemId,
            mediaSourceId: source.mediaSourceId,
            playSessionId: source.playSessionId,
            positionTicks: Int64(max(0, (positionSeconds * ticksPerSecond).rounded()))
        )
    }

    /// Jellyfin persists track preferences from playstate reports (`RememberAudioSelections`/`RememberSubtitleSelections`).
    nonisolated func activePlaystateInfo(_ source: PlaybackSource, _ positionSeconds: Double) -> PlaystateInfo {
        var info = playstateInfo(source, positionSeconds)

        info.audioStreamIndex = source.selectedAudioIndex
        info.canSeek = true
        info.playMethod = source.playMethod.rawValue
        info.subtitleStreamIndex = source.selectedSubtitleIndex ?? -1

        return info
    }
}

// MARK: - Item predicates

func candidateSeriesId(_ item: JellyfinItem) -> String? {
    item.type == BaseItemKind.series.rawValue ? item.id : item.seriesId
}

func playbackCandidate(_ item: JellyfinItem) -> PlaybackCandidate? {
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
        seriesId: candidateSeriesId(item),
        // The queue filter tag itself is not a sequence tag; otherwise the
        // whole queue would be one sequence group.
        sequenceTags: (item.tags ?? []).filter { $0.lowercased() != meercastTag }
    )
}

/// Jellyfin can leave residual position ticks on fully played items.
func isPartiallyWatched(_ item: JellyfinItem) -> Bool {
    (item.userData?.playbackPositionTicks ?? 0) > 0 && item.userData?.played != true
}

/// Series progress means actually watched: marked played or carrying a
/// resume position. Jellyfin bumps `PlayCount`/`LastPlayedDate` on playback
/// start, so an episode abandoned early (position reset, never played) must
/// not count, or the series would skip past it forever.
func hasPlaybackProgress(_ item: JellyfinItem) -> Bool {
    (item.userData?.playbackPositionTicks ?? 0) > 0 || item.userData?.played == true
}

func hasMeercastTag(_ item: JellyfinItem) -> Bool {
    (item.tags ?? []).contains { $0.lowercased() == meercastTag }
}

func isBeforeInSeries(_ left: JellyfinItem, _ right: JellyfinItem) -> Bool {
    EpisodeOrderKey(season: left.parentIndexNumber, episode: left.indexNumber, airDate: JellyfinDate.parse(left.premiereDate))
        < EpisodeOrderKey(season: right.parentIndexNumber, episode: right.indexNumber, airDate: JellyfinDate.parse(right.premiereDate))
}

func normalizedContainer(_ container: String?) -> String? {
    let first = container?.split(separator: ",").first?.trimmingCharacters(in: .whitespaces).lowercased()

    return first?.isEmpty == false ? first : nil
}

func playbackTrack(_ stream: MediaStream, index: Int) -> PlaybackTrack {
    PlaybackTrack(
        displayTitle: stream.displayTitle,
        index: index,
        isDefault: stream.isDefault ?? false,
        language: stream.language
    )
}

func guidKey(_ id: String) -> String {
    id.replacingOccurrences(of: "-", with: "").lowercased()
}

func orderedUnique(_ values: [String]) -> [String] {
    var seen = Set<String>()

    return values.filter { seen.insert($0).inserted }
}

extension String {
    fileprivate var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
