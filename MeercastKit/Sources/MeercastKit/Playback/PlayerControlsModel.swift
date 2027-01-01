import Foundation
import Observation

@MainActor
@Observable
public final class PlayerControlsModel {
    public static let skipSeconds = 10.0
    public static let holdStepInterval: Duration = .milliseconds(200)
    static let stepRepeatWindow: Duration = .milliseconds(500)
    static let stepsPerGrowth = 4
    static let maxStepFactor = 8.0

    public private(set) var isShown = true
    public private(set) var hideDeadline: ContinuousClock.Instant?
    public private(set) var scrubPosition: Double?

    public var isScrubbing: Bool { scrubPosition != nil }

    private let autoHideDelay: Duration
    private var isPlaying = false
    @ObservationIgnored private var isHeld = false
    @ObservationIgnored private var scrubDuration = 0.0
    @ObservationIgnored private var lastStep: (forward: Bool, at: ContinuousClock.Instant, count: Int)?

    public init(autoHideDelay: Duration = .seconds(5)) {
        self.autoHideDelay = autoHideDelay
    }

    public func isVisible(isFailed: Bool) -> Bool {
        isShown || !isPlaying || isFailed || isScrubbing
    }

    // MARK: Visibility

    public func reveal(at now: ContinuousClock.Instant) {
        isShown = true
        armHide(at: now)
    }

    public func playingChanged(_ isPlaying: Bool, at now: ContinuousClock.Instant) {
        guard isPlaying != self.isPlaying else {
            return
        }

        self.isPlaying = isPlaying

        if isShown {
            armHide(at: now)
        }
    }

    public func heldChanged(_ isHeld: Bool, at now: ContinuousClock.Instant) {
        guard isHeld != self.isHeld else {
            return
        }

        self.isHeld = isHeld

        if isShown {
            armHide(at: now)
        }
    }

    public func hideIfDue(at now: ContinuousClock.Instant) {
        guard let hideDeadline, now >= hideDeadline else {
            return
        }

        hide()
    }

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

    private func armHide(at now: ContinuousClock.Instant) {
        hideDeadline = isPlaying && !isScrubbing && !isHeld ? now + autoHideDelay : nil
    }

    // MARK: Scrubbing

    public func beginScrub(at position: Double, duration: Double?) {
        guard !isScrubbing, let duration, duration.isFinite, duration > 0 else {
            return
        }

        scrubDuration = duration
        scrubPosition = clamped(position)
        lastStep = nil
        hideDeadline = nil
    }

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

    public func moveScrub(byFraction fraction: Double) {
        guard let scrubPosition, fraction.isFinite else {
            return
        }

        self.scrubPosition = clamped(scrubPosition + fraction * scrubDuration)
    }

    public func commitScrub(at now: ContinuousClock.Instant) -> Double? {
        defer { cancelScrub(at: now) }

        return scrubPosition
    }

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
