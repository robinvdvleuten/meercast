import Foundation

/// Events a native player engine emits back to `PlaybackModel`.
public enum PlayerEngineEvent: Equatable, Sendable {
    /// Periodic Jellyfin playstate reporting tick (`PlaybackModel.reportingInterval`).
    case reportingTick(position: Double)
    /// Periodic UI tick (`PlaybackModel.tickInterval`).
    case tick(position: Double, duration: Double?)
    /// Play/pause state changed after the loaded item started playing.
    case playingChanged(isPlaying: Bool, position: Double)
    /// The current item played naturally to its end.
    case ended(position: Double)
    /// The player failed to load or finish the current item.
    case failed(message: String, position: Double?)
}

/// The native player surface that `PlaybackModel` drives. `PlayerDriver` in
/// the app target conforms to this with `AVPlayer`; tests can substitute a
/// lightweight in-memory spy.
@MainActor
public protocol PlayerEngine: AnyObject {
    var currentTime: Double { get }
    var duration: Double? { get }
    var isPlaying: Bool { get }
    var onEvent: (@MainActor (PlayerEngineEvent) -> Void)? { get set }

    func load(_ source: PlaybackSource)
    /// Attempts to switch audio natively on the loaded item without reloading.
    /// Returns `true` when the track was matched and selected in place.
    func selectNativeAudioTrack(_ track: PlaybackTrack) async -> Bool
    /// Attempts to switch subtitles natively on the loaded item (`nil` turns
    /// subtitles off). Returns `true` when applied in place.
    func selectNativeSubtitleTrack(_ track: PlaybackTrack?) async -> Bool
    func seek(to seconds: Double)
    func skip(by seconds: Double)
    func togglePlayPause()
    func pause()
    func stop()
}
