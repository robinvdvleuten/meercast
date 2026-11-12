import Foundation

/// The logo ident that plays at launch, over the first screen while the
/// session restores and that screen loads, then fades out over it. It plays
/// on every process start (a cold launch), and again when the app returns
/// after at least `warmLaunchAway` in the background (a warm launch), over
/// the suggestion refreshing underneath.
/// It never delays the app: it ends when the video does, when the user skips
/// it, or when the player fails or stalls (`Deadline`), whichever is first.
/// The app target plays the video and reports what happened; this decides
/// what is on screen.
public struct LaunchIdent: Equatable, Sendable {
    /// Which launch the ident plays for, for the log.
    public enum Launch: String, Equatable, Sendable {
        /// The process started.
        case cold
        /// The app came back from the background after `warmLaunchAway`.
        case warm
    }

    /// How long the app must have been in the background for its return to
    /// replay the ident: long enough that it reads as a new visit, so a quick
    /// app switch resumes where it was.
    public static let warmLaunchAway: Duration = .seconds(60 * 60)

    public enum Phase: Equatable, Sendable {
        /// The video is loading: the background colour, the same as the
        /// launch screen and the video's first frame, covers the app.
        case loading
        /// The video has a frame on screen and plays.
        case playing
        /// Over: the last frame shown fades out over the app.
        case fadingOut
        /// Gone, or never shown.
        case finished
    }

    /// Why the ident ended, for the log.
    public enum EndReason: String, Equatable, Sendable {
        case ended
        case skipped
        case failed
        case stalled
        case backgrounded
        /// VoiceOver or Switch Control turned on while it played.
        case assistiveTechnology
    }

    /// The timers that keep a stalled player from holding the app.
    public enum Deadline: Equatable, Sendable {
        /// From the ident appearing: the first frame must be on screen.
        case firstFrame
        /// From the first frame: the video must have ended.
        case end

        /// Seconds until the deadline passes.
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
    /// The ident's player let go of the audio session and the session is
    /// set up for playback again.
    public private(set) var hasHandedBackAudio = false

    /// Plays unless Reduce Motion is on, the device cannot decode the HEVC
    /// video in hardware (Apple TV HD), where it would stutter, or VoiceOver
    /// or Switch Control is running: the ident is decoration, with nothing to
    /// navigate, and its sting would only play over the screen reader and
    /// delay a user who navigates by them, so they get the app at once.
    public init(motion: MotionPolicy, decodesHEVC: Bool, assistiveTechnologyRunning: Bool = false, launch: Launch = .cold) {
        self.launch = launch
        phase = motion.playsLaunchIdent && decodesHEVC && !assistiveTechnologyRunning ? .loading : .finished
    }

    /// Still loading or playing: an end (`end(_:)`, a deadline) applies.
    public var coversApp: Bool {
        phase == .loading || phase == .playing
    }

    /// The app underneath takes input and focus. Not before the ident has
    /// handed the audio session back to playback, so nothing can start
    /// playing under the ident's session, even while the picture fades out
    /// over it; at the latest once the ident is gone, so no path leaves the
    /// app disabled.
    public var allowsInput: Bool {
        switch phase {
        case .loading, .playing: false
        case .fadingOut: hasHandedBackAudio
        case .finished: true
        }
    }

    /// The video layer is on screen. Before its first frame only the
    /// background colour shows.
    public var showsVideo: Bool {
        phase == .playing || phase == .fadingOut
    }

    public var isVisible: Bool {
        phase != .finished
    }

    /// Whether the app returning from `away` in the background is a warm
    /// launch that replays the ident (as a new `LaunchIdent(launch: .warm)`,
    /// which still skips it with Reduce Motion or assistive technology).
    /// Never while the player is up, local or on AirPlay: the ident would
    /// play behind it and take its audio session.
    public func replaysOnReturn(after away: Duration, playerIsUp: Bool) -> Bool {
        !isVisible && !playerIsUp && away >= Self.warmLaunchAway
    }

    /// The video layer has its first frame to show.
    public mutating func didShowFirstFrame() {
        if phase == .loading {
            phase = .playing
        }
    }

    /// Ends the ident for `reason`. Returns whether this call ended it, so
    /// only the first reason is acted on.
    @discardableResult
    public mutating func end(_ reason: EndReason) -> Bool {
        guard coversApp else {
            return false
        }

        endReason = reason
        // Leaving for the background, nothing is on screen to fade out.
        phase = reason == .backgrounded ? .finished : .fadingOut
        return true
    }

    /// Whether the ident's sound fades out, over the same `Motion.crossFade`
    /// as the picture, instead of stopping where it is: it is cut short
    /// when skipped or interrupted, but has already ended, or never played,
    /// after its end, a failure or a stall.
    public var fadesAudio: Bool {
        switch endReason {
        case .skipped, .backgrounded, .assistiveTechnology: true
        case .ended, .failed, .stalled, nil: false
        }
    }

    /// The audio session is set up for playback again.
    public mutating func didHandBackAudio() {
        hasHandedBackAudio = true
    }

    /// The fade out is over.
    public mutating func didFadeOut() {
        if phase == .fadingOut {
            phase = .finished
        }
    }

    /// `deadline` passed. Ends the ident as stalled if it was still waiting
    /// for what the deadline guards; returns whether it did.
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

/// Which framing of the ident fits a window: portrait for a window taller
/// than wide (iPhone and iPad held upright), landscape otherwise (iPad and
/// iPhone on their side, Apple TV). Each fills more of its windows than the
/// other would.
public enum IdentFraming: String, Equatable, Sendable {
    case landscape
    case portrait

    public init(width: Double, height: Double) {
        self = width > 0 && height > width ? .portrait : .landscape
    }

    /// Bundled video names to try, best first. tvOS bundles the 4K
    /// landscape video and iOS the 1080p one, so each finds its own.
    public var resourceNames: [String] {
        switch self {
        case .landscape: ["ident-landscape", "ident-landscape-1080"]
        case .portrait: ["ident-portrait"]
        }
    }

    public static let resourceExtension = "mp4"
}
