import Foundation

public struct CurrentMedia: Hashable, Identifiable, Sendable {
    public var itemId: String
    public var backdropURL: URL?
    public var communityRating: Double?
    public var episodeNumber: Int?
    public var logoURL: URL?
    public var officialRating: String?
    public var overview: String?
    public var productionYear: Int?
    public var resumePositionSeconds: Double
    public var runtimeSeconds: Double?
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

    public var runtimeLabel: String? {
        guard let runtimeSeconds else {
            return nil
        }

        let minutes = Int((runtimeSeconds / 60).rounded())

        return minutes > 0 ? String(localized: "\(minutes) min", bundle: .module) : nil
    }

    public var headline: String {
        seriesName ?? title
    }

    public var episodeLine: String? {
        let line = [episodeLabel, seriesName == nil ? nil : title].compactMap(\.self).joined(separator: " · ")

        return line.isEmpty ? nil : line
    }

    public var episodeLabel: String? {
        let parts = [seasonNumber.map { "S\($0)" }, episodeNumber.map { "E\($0)" }].compactMap(\.self)

        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Standalone items have portrait posters as their primary image, so prefer their backdrop.
    public var landscapeArtworkURL: URL? {
        seriesId == nil ? backdropURL ?? thumbnailURL : thumbnailURL ?? backdropURL
    }

    public var progress: Double? {
        guard resumePositionSeconds > 0, let runtimeSeconds, runtimeSeconds > 0 else {
            return nil
        }

        return min(1, resumePositionSeconds / runtimeSeconds)
    }

    public var remainingLabel: String? {
        guard progress != nil, let runtimeSeconds else {
            return nil
        }

        let minutes = Int((max(0, runtimeSeconds - resumePositionSeconds) / 60).rounded(.up))

        return minutes > 0 ? String(localized: "\(minutes) min left", bundle: .module) : String(localized: "Almost done", bundle: .module)
    }
}

public enum PlayMethod: String, Sendable {
    case directPlay = "DirectPlay"
    case directStream = "DirectStream"
    case transcode = "Transcode"
}

public struct PlaybackTrack: Equatable, Sendable {
    public var displayTitle: String?
    public var index: Int
    public var isDefault: Bool
    public var language: String?
    public var deliveryMethod: String?
    public var isExternal = false
    public var isForced = false
    public var isText = false

    public var title: String {
        displayTitle ?? language ?? String(localized: "Track \(index)", bundle: .module)
    }
}

public struct PlaybackOptions: Equatable, Sendable {
    public enum SubtitleSelection: Equatable, Sendable {
        case serverDefault
        case off
        case index(Int)
    }

    public var allowsAudioCopy = true
    public var allowsDirect = true
    public var allowsVideoCopy = true
    public var audioStreamIndex: Int?
    /// Jellyfin ignores stream indexes without the media source they belong to.
    public var mediaSourceId: String?
    public var subtitleSelection: SubtitleSelection = .serverDefault
    var requiresTSSegments = false

    public init() {}

    /// Jellyfin uses `-1` on the wire to mean subtitles off.
    var wireSubtitleStreamIndex: Int? {
        switch subtitleSelection {
        case .serverDefault: nil
        case .off: -1
        case .index(let index): index
        }
    }

    public mutating func selectTracks(mediaSourceId: String?, audio: Int?, subtitle: Int?) {
        self.mediaSourceId = mediaSourceId
        audioStreamIndex = audio
        subtitleSelection = subtitle.map(SubtitleSelection.index) ?? .off
    }
}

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

public struct TrickplayManifest: Hashable, Sendable {
    public struct Tile: Equatable, Sendable {
        public var sheetIndex: Int
        public var x: Int
        public var y: Int
        public var width: Int
        public var height: Int
    }

    /// Jellyfin's default trickplay width.
    public static let preferredWidth = 320

    public var itemId: String
    public var mediaSourceId: String
    public var width: Int
    public var thumbnailWidth: Int
    public var thumbnailHeight: Int
    public var columns: Int
    public var rows: Int
    public var intervalMilliseconds: Int
    public var thumbnailCount: Int

    public init?(
        itemId: String,
        mediaSourceId: String,
        width: Int,
        thumbnailWidth: Int,
        thumbnailHeight: Int,
        columns: Int,
        rows: Int,
        intervalMilliseconds: Int,
        thumbnailCount: Int
    ) {
        guard [width, thumbnailWidth, thumbnailHeight, columns, rows, intervalMilliseconds, thumbnailCount].allSatisfy({ $0 > 0 }) else {
            return nil
        }

        self.itemId = itemId
        self.mediaSourceId = mediaSourceId
        self.width = width
        self.thumbnailWidth = thumbnailWidth
        self.thumbnailHeight = thumbnailHeight
        self.columns = columns
        self.rows = rows
        self.intervalMilliseconds = intervalMilliseconds
        self.thumbnailCount = thumbnailCount
    }

    public func tile(at positionSeconds: Double) -> Tile {
        let exact = positionSeconds.isNaN ? 0 : (positionSeconds * 1000 / Double(intervalMilliseconds)).rounded(.down)
        let thumbnail = Int(min(max(0, exact), Double(thumbnailCount - 1)))
        let perSheet = columns * rows
        let offset = thumbnail % perSheet

        return Tile(
            sheetIndex: thumbnail / perSheet,
            x: offset % columns * thumbnailWidth,
            y: offset / columns * thumbnailHeight,
            width: thumbnailWidth,
            height: thumbnailHeight
        )
    }

    public func sheet(_ index: Int) -> TrickplaySheet {
        TrickplaySheet(itemId: itemId, mediaSourceId: mediaSourceId, width: width, index: index)
    }

    public func sheet(at positionSeconds: Double) -> TrickplaySheet {
        sheet(tile(at: positionSeconds).sheetIndex)
    }
}

public struct TrickplaySheet: Hashable, Sendable {
    public var itemId: String
    public var mediaSourceId: String
    public var width: Int
    public var index: Int
}

public struct PlaybackSource: Equatable, Sendable {
    public var media: CurrentMedia
    public var audioTracks: [PlaybackTrack]
    public var subtitleTracks: [PlaybackTrack]
    public var headers: [String: String]
    public var mediaSourceId: String?
    public var playMethod: PlayMethod
    public var playSessionId: String?
    public var selectedAudioIndex: Int?
    public var selectedSubtitleIndex: Int?
    public var url: URL

    public var selectedSubtitle: PlaybackTrack? {
        subtitleTracks.first { $0.index == selectedSubtitleIndex }
    }

    public var offersTrackChoice: Bool {
        audioTracks.count > 1 || !subtitleTracks.isEmpty
    }

    public var requiresManifestSubtitleSelection: Bool {
        playMethod == .transcode && selectedSubtitle?.deliveryMethod != SubtitleDeliveryMethod.encode.rawValue
    }

    var playsFileDefaultTracks: Bool {
        selectedSubtitleIndex == nil && selectedAudioIndex == fileDefaultAudioIndex(audioTracks)
    }
}

func fileDefaultAudioIndex(_ tracks: [PlaybackTrack]) -> Int? {
    (tracks.first(where: \.isDefault) ?? tracks.first)?.index
}
