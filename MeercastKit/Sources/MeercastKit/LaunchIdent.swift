import Foundation

public struct LaunchIdent: Equatable, Sendable {
    public enum Launch: String, Equatable, Sendable {
        case cold
        case warm
    }

    public static let warmLaunchAway: Duration = .seconds(60 * 60)

    public enum Phase: Equatable, Sendable {
        case loading
        case playing
        case fadingOut
        case finished
    }

    public enum EndReason: String, Equatable, Sendable {
        case ended
        case skipped
        case failed
        case stalled
        case backgrounded
        case assistiveTechnology
    }

    public enum Deadline: Equatable, Sendable {
        case firstFrame
        case end

        public var delay: Double {
            switch self {
            case .firstFrame: Motion.identStartTimeout
            case .end: Motion.identLength + Motion.identOverrun
            }
        }
    }

    public let launch: Launch
    public private(set) var phase: Phase
    public private(set) var endReason: EndReason?
    public private(set) var hasHandedBackAudio = false

    /// Skipped without hardware HEVC decoding (Apple TV HD stutters) or while
    /// VoiceOver/Switch Control runs (the sting would talk over the screen reader).
    public init(motion: MotionPolicy, decodesHEVC: Bool, assistiveTechnologyRunning: Bool = false, launch: Launch = .cold) {
        self.launch = launch
        phase = motion.playsLaunchIdent && decodesHEVC && !assistiveTechnologyRunning ? .loading : .finished
    }

    public var coversApp: Bool {
        phase == .loading || phase == .playing
    }

    public var allowsInput: Bool {
        switch phase {
        case .loading, .playing: false
        case .fadingOut: hasHandedBackAudio
        case .finished: true
        }
    }

    public var showsVideo: Bool {
        phase == .playing || phase == .fadingOut
    }

    public var isVisible: Bool {
        phase != .finished
    }

    public func replaysOnReturn(after away: Duration, playerIsUp: Bool) -> Bool {
        !isVisible && !playerIsUp && away >= Self.warmLaunchAway
    }

    public mutating func didShowFirstFrame() {
        if phase == .loading {
            phase = .playing
        }
    }

    @discardableResult
    public mutating func end(_ reason: EndReason) -> Bool {
        guard coversApp else {
            return false
        }

        endReason = reason
        phase = reason == .backgrounded ? .finished : .fadingOut
        return true
    }

    public var fadesAudio: Bool {
        switch endReason {
        case .skipped, .backgrounded, .assistiveTechnology: true
        case .ended, .failed, .stalled, nil: false
        }
    }

    public mutating func didHandBackAudio() {
        hasHandedBackAudio = true
    }

    public mutating func didFadeOut() {
        if phase == .fadingOut {
            phase = .finished
        }
    }

    @discardableResult
    public mutating func deadlinePassed(_ deadline: Deadline) -> Bool {
        switch (deadline, phase) {
        case (.firstFrame, .loading), (.end, .loading), (.end, .playing):
            end(.stalled)
        default:
            false
        }
    }
}
