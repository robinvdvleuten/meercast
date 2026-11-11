import Foundation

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

        return minutes > 0 ? String(localized: "\(minutes) min", bundle: .module) : nil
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

        return minutes > 0 ? String(localized: "\(minutes) min left", bundle: .module) : String(localized: "Almost done", bundle: .module)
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
        displayTitle ?? language ?? String(localized: "Track \(index)", bundle: .module)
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

/// The audio stream a file plays when nothing asks for another.
func fileDefaultAudioIndex(_ tracks: [PlaybackTrack]) -> Int? {
    (tracks.first(where: \.isDefault) ?? tracks.first)?.index
}
