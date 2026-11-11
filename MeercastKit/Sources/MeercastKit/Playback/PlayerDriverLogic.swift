import Foundation

/// A legible option the player offers, reduced to what choosing one needs.
public struct SubtitleOptionCandidate: Equatable, Sendable {
    /// The option's title metadata; Jellyfin puts `DisplayTitle` here.
    public var title: String?
    public var languageTag: String?

    public init(title: String?, languageTag: String?) {
        self.title = title
        self.languageTag = languageTag
    }
}

/// The index of the player option that is `track`. Jellyfin puts `DisplayTitle`
/// in the manifest's NAME, which AVFoundation exposes as the option's title;
/// its `displayName` is reduced to the language. The language alone cannot tell
/// two English tracks apart, so it is only the fallback.
public func subtitleOptionIndex(for track: PlaybackTrack, in candidates: [SubtitleOptionCandidate]) -> Int? {
    candidates.firstIndex { $0.title != nil && $0.title == track.displayTitle }
        ?? candidates.firstIndex { $0.languageTag == track.language }
}

/// Which play/pause changes reach the model. Nothing is forwarded until the
/// current item has been told to play, so buffering flips and the previous
/// item's end-of-play pause are not reported against the new source; after
/// that, only changes are.
public struct PlayStateForwarding: Equatable, Sendable {
    private var forwarded: Bool?

    public init() {}

    /// The item changed, or failed: wait for it to start playing again.
    public mutating func reset() {
        forwarded = nil
    }

    /// The item was told to play; the player is not playing yet.
    public mutating func itemStartedPlaying() {
        forwarded = false
    }

    /// Whether to forward `isPlaying`, remembering it when so.
    public mutating func accept(_ isPlaying: Bool) -> Bool {
        guard let forwarded, forwarded != isPlaying else {
            return false
        }

        self.forwarded = isPlaying

        return true
    }
}
