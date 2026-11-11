import Foundation
import Observation

/// The tvOS player's controls, independent of the views: whether they show,
/// when they hide on their own, and the pending position of a scrub. Times
/// are passed in, so the auto-hide deadline and the step growth are
/// deterministic.
@MainActor
@Observable
public final class PlayerControlsModel {
    /// What a left or right click skips, and the smallest scrub step.
    public static let skipSeconds = 10.0
    /// Steps closer together than this count as one held or repeated
    /// direction, and grow.
    static let stepRepeatWindow: Duration = .milliseconds(500)
    /// Every this many repeated steps, the step doubles, up to `maxStepFactor`.
    static let stepsPerGrowth = 4
    static let maxStepFactor = 8.0

    /// Shown by input and not yet timed out. Paused, failed or scrubbing
    /// playback shows the controls regardless (`isVisible`).
    public private(set) var isShown = true
    /// When the controls hide on their own. Only set while they can hide:
    /// shown, playing, not scrubbing and not held. Resuming playback, ending a
    /// scrub or releasing a hold starts a full `autoHideDelay`.
    public private(set) var hideDeadline: ContinuousClock.Instant?
    /// Where a scrub would seek to; `nil` when not scrubbing.
    public private(set) var scrubPosition: Double?

    public var isScrubbing: Bool { scrubPosition != nil }

    private let autoHideDelay: Duration
    /// As last told by `playingChanged`.
    @ObservationIgnored private var isPlaying = false
    /// As last told by `heldChanged`.
    @ObservationIgnored private var isHeld = false
    /// The item's duration while scrubbing.
    @ObservationIgnored private var scrubDuration = 0.0
    @ObservationIgnored private var lastStep: (forward: Bool, at: ContinuousClock.Instant, count: Int)?

    public init(autoHideDelay: Duration = .seconds(5)) {
        self.autoHideDelay = autoHideDelay
    }

    public func isVisible(isFailed: Bool) -> Bool {
        isShown || !isPlaying || isFailed || isScrubbing
    }

    // MARK: Visibility

    /// Any press: show the controls and restart the auto-hide countdown.
    public func reveal(at now: ContinuousClock.Instant) {
        isShown = true
        armHide(at: now)
    }

    /// The player started or stopped playing. Pausing stops the countdown;
    /// resuming starts a full one for controls that are shown.
    public func playingChanged(_ isPlaying: Bool, at now: ContinuousClock.Instant) {
        guard isPlaying != self.isPlaying else {
            return
        }

        self.isPlaying = isPlaying

        if isShown {
            armHide(at: now)
        }
    }

    /// Something on the controls must not vanish under the user, such as an
    /// open menu: no countdown while held, a full one once released.
    public func heldChanged(_ isHeld: Bool, at now: ContinuousClock.Instant) {
        guard isHeld != self.isHeld else {
            return
        }

        self.isHeld = isHeld

        if isShown {
            armHide(at: now)
        }
    }

    /// Hides the controls once their deadline has passed.
    public func hideIfDue(at now: ContinuousClock.Instant) {
        guard let hideDeadline, now >= hideDeadline else {
            return
        }

        hide()
    }

    /// Menu: cancel a scrub, else hide controls that can hide. Returns
    /// whether the player should close instead.
    public func menuPressed(isFailed: Bool, at now: ContinuousClock.Instant) -> Bool {
        if isScrubbing {
            cancelScrub(at: now)
            return false
        }

        if isShown, isPlaying, !isFailed {
            hide()
            return false
        }

        return true
    }

    private func hide() {
        isShown = false
        hideDeadline = nil
    }

    /// A full delay while the controls can hide, none while they cannot.
    private func armHide(at now: ContinuousClock.Instant) {
        hideDeadline = isPlaying && !isScrubbing && !isHeld ? now + autoHideDelay : nil
    }

    // MARK: Scrubbing

    /// Starts a scrub at `position`; a scrub in progress keeps its position.
    /// Without a known duration (nothing loaded yet) there is nothing to
    /// scrub through, so it does not start.
    public func beginScrub(at position: Double, duration: Double?) {
        guard !isScrubbing, let duration, duration.isFinite, duration > 0 else {
            return
        }

        scrubDuration = duration
        scrubPosition = clamped(position)
        lastStep = nil
        hideDeadline = nil
    }

    /// One step left or right. Steps in the same direction within
    /// `stepRepeatWindow` of each other grow: 10 s, then 20 s, 40 s and 80 s,
    /// every `stepsPerGrowth` steps.
    public func stepScrub(forward: Bool, at now: ContinuousClock.Instant) {
        guard let scrubPosition else {
            return
        }

        var count = 0

        if let lastStep, lastStep.forward == forward, now - lastStep.at <= Self.stepRepeatWindow {
            count = lastStep.count + 1
        }

        let factor = min(pow(2, Double(count / Self.stepsPerGrowth)), Self.maxStepFactor)

        lastStep = (forward, now, count)
        self.scrubPosition = clamped(scrubPosition + (forward ? 1 : -1) * Self.skipSeconds * factor)
    }

    /// A swipe on the touch surface, as a fraction of its width: a swipe
    /// across all of it moves through the whole item, like the bar on screen.
    public func moveScrub(byFraction fraction: Double) {
        guard let scrubPosition, fraction.isFinite else {
            return
        }

        self.scrubPosition = clamped(scrubPosition + fraction * scrubDuration)
    }

    /// Ends the scrub and returns where to seek.
    public func commitScrub(at now: ContinuousClock.Instant) -> Double? {
        defer { cancelScrub(at: now) }

        return scrubPosition
    }

    /// Ends the scrub without seeking; the auto-hide countdown starts over.
    public func cancelScrub(at now: ContinuousClock.Instant) {
        guard isScrubbing else {
            return
        }

        scrubPosition = nil
        lastStep = nil

        if isShown {
            armHide(at: now)
        }
    }

    private func clamped(_ position: Double) -> Double {
        min(max(0, position), scrubDuration)
    }
}
