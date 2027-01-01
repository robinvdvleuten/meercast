import Foundation

public struct MediaOptionCandidate: Equatable, Sendable {
    /// Jellyfin writes `DisplayTitle` into HLS manifest titles, and MP4 tracks carry their track name here.
    public var title: String?
    public var languageTag: String?

    public init(title: String?, languageTag: String?) {
        self.title = title
        self.languageTag = languageTag
    }
}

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

/// Suppresses buffering flips and end-of-play pauses from a previous item
/// until the newly loaded item has been told to play.
public struct PlayStateForwarding: Equatable, Sendable {
    private var forwarded: Bool?

    public init() {}

    public mutating func reset() {
        forwarded = nil
    }

    public mutating func itemStartedPlaying() {
        forwarded = false
    }

    public mutating func accept(_ isPlaying: Bool) -> Bool {
        guard let forwarded, forwarded != isPlaying else {
            return false
        }

        self.forwarded = isPlaying

        return true
    }
}
