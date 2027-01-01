import Foundation

public enum PlayerEngineEvent: Equatable, Sendable {
    case reportingTick(position: Double)
    case tick(position: Double, duration: Double?)
    case playingChanged(isPlaying: Bool, position: Double)
    case ended(position: Double)
    case failed(message: String, position: Double?)
}

@MainActor
public protocol PlayerEngine: AnyObject {
    var currentTime: Double { get }
    var isPlaying: Bool { get }
    var onEvent: (@MainActor (PlayerEngineEvent) -> Void)? { get set }

    func load(_ source: PlaybackSource)
    func selectNativeAudioTrack(_ track: PlaybackTrack) async -> Bool
    func selectNativeSubtitleTrack(_ track: PlaybackTrack?) async -> Bool
    func seek(to seconds: Double)
    func stop()
}
