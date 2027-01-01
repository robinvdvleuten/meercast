import Foundation

// Wire fields stay `String?` and compare through `rawValue` so a value a newer
// Jellyfin server adds never fails decoding.

enum BaseItemKind: String {
    case episode = "Episode"
    case movie = "Movie"
    case musicVideo = "MusicVideo"
    case series = "Series"
    case trailer = "Trailer"
    case video = "Video"
}

enum ImageType: String {
    case backdrop = "Backdrop"
    case logo = "Logo"
    case primary = "Primary"
}

enum MediaStreamType: String {
    case audio = "Audio"
    case subtitle = "Subtitle"
}

public enum SubtitleDeliveryMethod: String, Sendable {
    case encode = "Encode"
    case external = "External"
    case hls = "Hls"
}

public struct PublicUser: Decodable, Hashable, Identifiable, Sendable {
    public var id: String?
    public var name: String?
    public var primaryImageTag: String?

    public init(id: String?, name: String?, primaryImageTag: String? = nil) {
        self.id = id
        self.name = name
        self.primaryImageTag = primaryImageTag
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case primaryImageTag = "PrimaryImageTag"
    }
}

struct QuickConnectResult: Decodable, Sendable {
    var authenticated: Bool?
    var code: String?
    var secret: String?

    enum CodingKeys: String, CodingKey {
        case authenticated = "Authenticated"
        case code = "Code"
        case secret = "Secret"
    }
}

struct UserItemData: Decodable, Equatable, Sendable {
    var lastPlayedDate: String?
    var playbackPositionTicks: Int64?
    var played: Bool?

    enum CodingKeys: String, CodingKey {
        case lastPlayedDate = "LastPlayedDate"
        case playbackPositionTicks = "PlaybackPositionTicks"
        case played = "Played"
    }
}

struct JellyfinItem: Decodable, Equatable, Sendable {
    var backdropImageTags: [String]?
    var communityRating: Double?
    var id: String?
    var imageTags: [String: String]?
    var indexNumber: Int?
    var name: String?
    var officialRating: String?
    var overview: String?
    var parentBackdropImageTags: [String]?
    var parentBackdropItemId: String?
    var parentIndexNumber: Int?
    var parentLogoImageTag: String?
    var parentLogoItemId: String?
    var premiereDate: String?
    var productionYear: Int?
    var runTimeTicks: Int64?
    var seriesId: String?
    var seriesName: String?
    var tags: [String]?
    /// Keyed by media source id, then width; requires `fields=Trickplay` (Jellyfin 10.9+).
    var trickplay: [String: [String: TrickplayInfo]?]?
    var type: String?
    var userData: UserItemData?

    enum CodingKeys: String, CodingKey {
        case backdropImageTags = "BackdropImageTags"
        case communityRating = "CommunityRating"
        case id = "Id"
        case imageTags = "ImageTags"
        case indexNumber = "IndexNumber"
        case name = "Name"
        case officialRating = "OfficialRating"
        case overview = "Overview"
        case parentBackdropImageTags = "ParentBackdropImageTags"
        case parentBackdropItemId = "ParentBackdropItemId"
        case parentIndexNumber = "ParentIndexNumber"
        case parentLogoImageTag = "ParentLogoImageTag"
        case parentLogoItemId = "ParentLogoItemId"
        case premiereDate = "PremiereDate"
        case productionYear = "ProductionYear"
        case runTimeTicks = "RunTimeTicks"
        case seriesId = "SeriesId"
        case seriesName = "SeriesName"
        case tags = "Tags"
        case trickplay = "Trickplay"
        case type = "Type"
        case userData = "UserData"
    }
}

struct TrickplayInfo: Decodable, Equatable, Sendable {
    var height: Int?
    var interval: Int?
    var thumbnailCount: Int?
    var tileHeight: Int?
    var tileWidth: Int?
    var width: Int?

    enum CodingKeys: String, CodingKey {
        case height = "Height"
        case interval = "Interval"
        case thumbnailCount = "ThumbnailCount"
        case tileHeight = "TileHeight"
        case tileWidth = "TileWidth"
        case width = "Width"
    }
}

struct ItemsResult: Decodable, Sendable {
    var items: [JellyfinItem]?

    enum CodingKeys: String, CodingKey {
        case items = "Items"
    }
}

struct MediaStream: Decodable, Sendable {
    var deliveryMethod: String?
    var displayTitle: String?
    var index: Int?
    var isDefault: Bool?
    var isExternal: Bool?
    var isForced: Bool?
    var isTextSubtitleStream: Bool?
    var language: String?
    var type: String?

    enum CodingKeys: String, CodingKey {
        case deliveryMethod = "DeliveryMethod"
        case displayTitle = "DisplayTitle"
        case index = "Index"
        case isDefault = "IsDefault"
        case isExternal = "IsExternal"
        case isForced = "IsForced"
        case isTextSubtitleStream = "IsTextSubtitleStream"
        case language = "Language"
        case type = "Type"
    }
}

struct MediaSourceInfo: Decodable, Sendable {
    var container: String?
    var defaultAudioStreamIndex: Int?
    /// A negative subtitle index means off.
    var defaultSubtitleStreamIndex: Int?
    var id: String?
    var mediaStreams: [MediaStream]?
    var requiredHttpHeaders: [String: String?]?
    var supportsDirectPlay: Bool?
    var supportsDirectStream: Bool?
    var transcodingUrl: String?

    enum CodingKeys: String, CodingKey {
        case container = "Container"
        case defaultAudioStreamIndex = "DefaultAudioStreamIndex"
        case defaultSubtitleStreamIndex = "DefaultSubtitleStreamIndex"
        case id = "Id"
        case mediaStreams = "MediaStreams"
        case requiredHttpHeaders = "RequiredHttpHeaders"
        case supportsDirectPlay = "SupportsDirectPlay"
        case supportsDirectStream = "SupportsDirectStream"
        case transcodingUrl = "TranscodingUrl"
    }
}

struct MediaSegmentDto: Decodable, Sendable {
    var endTicks: Int64?
    var startTicks: Int64?
    var type: String?

    enum CodingKeys: String, CodingKey {
        case endTicks = "EndTicks"
        case startTicks = "StartTicks"
        case type = "Type"
    }
}

struct MediaSegmentsResult: Decodable, Sendable {
    var items: [MediaSegmentDto]?

    enum CodingKeys: String, CodingKey {
        case items = "Items"
    }
}

struct PlaybackInfoResponse: Decodable, Sendable {
    var mediaSources: [MediaSourceInfo]?
    var playSessionId: String?

    enum CodingKeys: String, CodingKey {
        case mediaSources = "MediaSources"
        case playSessionId = "PlaySessionId"
    }
}

struct QuickConnectDto: Encodable {
    var secret: String

    enum CodingKeys: String, CodingKey {
        case secret = "Secret"
    }
}

struct DeviceProfile: Encodable, Sendable {
    struct CodecProfile: Encodable, Sendable {
        struct Condition: Encodable, Sendable {
            var condition: String
            var isRequired = true
            var property: String
            var value: String

            enum CodingKeys: String, CodingKey {
                case condition = "Condition"
                case isRequired = "IsRequired"
                case property = "Property"
                case value = "Value"
            }
        }

        var codec: String
        var conditions: [Condition]
        var type = "Video"

        enum CodingKeys: String, CodingKey {
            case codec = "Codec"
            case conditions = "Conditions"
            case type = "Type"
        }
    }

    struct DirectPlayProfile: Encodable, Sendable {
        var audioCodec: String
        var container: String
        var type: String
        var videoCodec: String

        enum CodingKeys: String, CodingKey {
            case audioCodec = "AudioCodec"
            case container = "Container"
            case type = "Type"
            case videoCodec = "VideoCodec"
        }
    }

    struct SubtitleProfile: Encodable, Sendable {
        var format: String
        var method: String

        enum CodingKeys: String, CodingKey {
            case format = "Format"
            case method = "Method"
        }
    }

    struct TranscodingProfile: Encodable, Sendable {
        var audioCodec: String
        var container: String
        var context: String
        var enableSubtitlesInManifest: Bool
        var `protocol`: String
        var type: String
        var videoCodec: String

        enum CodingKeys: String, CodingKey {
            case audioCodec = "AudioCodec"
            case container = "Container"
            case context = "Context"
            case enableSubtitlesInManifest = "EnableSubtitlesInManifest"
            case `protocol` = "Protocol"
            case type = "Type"
            case videoCodec = "VideoCodec"
        }
    }

    var codecProfiles: [CodecProfile]
    var directPlayProfiles: [DirectPlayProfile]
    var maxStaticBitrate: Int
    var maxStreamingBitrate: Int
    var name: String
    var subtitleProfiles: [SubtitleProfile]
    var transcodingProfiles: [TranscodingProfile]

    enum CodingKeys: String, CodingKey {
        case codecProfiles = "CodecProfiles"
        case directPlayProfiles = "DirectPlayProfiles"
        case maxStaticBitrate = "MaxStaticBitrate"
        case maxStreamingBitrate = "MaxStreamingBitrate"
        case name = "Name"
        case subtitleProfiles = "SubtitleProfiles"
        case transcodingProfiles = "TranscodingProfiles"
    }
}

struct PlaybackInfoDto: Encodable {
    var allowAudioStreamCopy: Bool
    var allowVideoStreamCopy: Bool
    var audioStreamIndex: Int?
    var deviceProfile: DeviceProfile
    var enableDirectPlay: Bool
    var enableDirectStream: Bool
    var enableTranscoding = true
    var maxStreamingBitrate: Int
    var mediaSourceId: String?
    var subtitleStreamIndex: Int?
    var userId: String

    enum CodingKeys: String, CodingKey {
        case allowAudioStreamCopy = "AllowAudioStreamCopy"
        case allowVideoStreamCopy = "AllowVideoStreamCopy"
        case audioStreamIndex = "AudioStreamIndex"
        case deviceProfile = "DeviceProfile"
        case enableDirectPlay = "EnableDirectPlay"
        case enableDirectStream = "EnableDirectStream"
        case enableTranscoding = "EnableTranscoding"
        case maxStreamingBitrate = "MaxStreamingBitrate"
        case mediaSourceId = "MediaSourceId"
        case subtitleStreamIndex = "SubtitleStreamIndex"
        case userId = "UserId"
    }

    var queryItems: [URLQueryItem] {
        var query = Query()

        query.add("allowAudioStreamCopy", allowAudioStreamCopy)
        query.add("allowVideoStreamCopy", allowVideoStreamCopy)
        query.add("audioStreamIndex", audioStreamIndex)
        query.add("enableDirectPlay", enableDirectPlay)
        query.add("enableDirectStream", enableDirectStream)
        query.add("enableTranscoding", enableTranscoding)
        query.add("maxStreamingBitrate", maxStreamingBitrate)
        query.add("mediaSourceId", mediaSourceId)
        query.add("subtitleStreamIndex", subtitleStreamIndex)
        query.add("userId", userId)

        return query.items
    }
}

struct PlaystateInfo: Encodable {
    var audioStreamIndex: Int?
    var canSeek: Bool?
    var failed: Bool?
    var isPaused: Bool?
    var itemId: String
    var mediaSourceId: String?
    var playMethod: String?
    var playSessionId: String?
    var positionTicks: Int64
    var subtitleStreamIndex: Int?

    enum CodingKeys: String, CodingKey {
        case audioStreamIndex = "AudioStreamIndex"
        case canSeek = "CanSeek"
        case failed = "Failed"
        case isPaused = "IsPaused"
        case itemId = "ItemId"
        case mediaSourceId = "MediaSourceId"
        case playMethod = "PlayMethod"
        case playSessionId = "PlaySessionId"
        case positionTicks = "PositionTicks"
        case subtitleStreamIndex = "SubtitleStreamIndex"
    }
}
