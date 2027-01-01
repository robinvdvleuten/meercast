import Foundation

/// An audible or legible player option reduced to what track matching needs.
public struct MediaOptionCandidate: Equatable, Sendable {
    /// The option's title metadata; Jellyfin puts `DisplayTitle` here in HLS
    /// manifests, and MP4 tracks carry their track name here.
    public var title: String?
    public var languageTag: String?

    public init(title: String?, languageTag: String?) {
        self.title = title
        self.languageTag = languageTag
    }
}

/// The index of the player option that matches `track`. Exact title matches
/// win because language alone cannot distinguish two tracks in the same
/// language (such as commentary vs. stereo, or forced vs. full subtitles);
/// language match (normalized for 2- and 3-letter ISO codes) is the fallback.
public func mediaOptionIndex(for track: PlaybackTrack, in candidates: [MediaOptionCandidate]) -> Int? {
    if let title = track.displayTitle, !title.isEmpty, let index = candidates.firstIndex(where: { $0.title == title }) {
        return index
    }

    guard let trackLanguage = normalizedLanguageCode(track.language) else {
        return nil
    }

    return candidates.firstIndex { normalizedLanguageCode($0.languageTag) == trackLanguage }
}

private func normalizedLanguageCode(_ tag: String?) -> String? {
    guard let tag = tag?.trimmingCharacters(in: .whitespacesAndNewlines), !tag.isEmpty else {
        return nil
    }

    let primary = tag.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? tag
    let locale = Locale(identifier: primary)

    return locale.language.languageCode?.identifier.lowercased() ?? primary.lowercased()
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
