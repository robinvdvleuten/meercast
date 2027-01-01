import Observation
import Synchronization
import Testing

@testable import MeercastKit

@MainActor
@Suite
struct PlayerControlsModelTests {
    private let start = ContinuousClock.now

    private func at(_ milliseconds: Int) -> ContinuousClock.Instant {
        start + .milliseconds(milliseconds)
    }

    // MARK: Visibility

    /// Controls revealed at 0 ms with playback running.
    private func playing(delay: Duration = .seconds(5)) -> PlayerControlsModel {
        let controls = PlayerControlsModel(autoHideDelay: delay)

        controls.playingChanged(true, at: at(0))
        controls.reveal(at: at(0))

        return controls
    }

    @Test func hidesOnceTheDeadlinePassesWhilePlaying() {
        let controls = playing()

        controls.hideIfDue(at: at(4_999))
        #expect(controls.isShown)

        controls.hideIfDue(at: at(5_000))
        #expect(!controls.isShown)
        #expect(controls.hideDeadline == nil)
        #expect(!controls.isVisible(isFailed: false))
    }

    @Test func anyPressRestartsTheCountdown() {
        let controls = playing()

        controls.reveal(at: at(3_000))
        controls.hideIfDue(at: at(5_000))

        #expect(controls.isShown)
        #expect(controls.hideDeadline == at(8_000))
    }

    @Test func noCountdownBeforePlaybackStarts() {
        let controls = PlayerControlsModel()

        controls.reveal(at: at(0))

        #expect(controls.hideDeadline == nil)
        #expect(controls.isVisible(isFailed: false))
    }

    @Test func pausingStopsTheCountdownAndResumingStartsAFullOne() {
        let controls = playing()

        controls.playingChanged(false, at: at(4_000))
        #expect(controls.hideDeadline == nil)

        controls.hideIfDue(at: at(60_000))
        #expect(controls.isShown)

        controls.playingChanged(true, at: at(60_000))
        #expect(controls.hideDeadline == at(65_000))
    }

    @Test func repeatedPlayingStateKeepsTheCountdown() {
        let controls = playing()

        controls.playingChanged(true, at: at(3_000))

        #expect(controls.hideDeadline == at(5_000))
    }

    @Test func pausingWhileHiddenNotifiesVisibilityObservers() {
        let controls = playing()

        controls.hideIfDue(at: at(5_000))
        #expect(!controls.isVisible(isFailed: false))

        let notified = Mutex(false)

        withObservationTracking {
            _ = controls.isVisible(isFailed: false)
        } onChange: {
            notified.withLock { $0 = true }
        }

        controls.playingChanged(false, at: at(6_000))

        #expect(notified.withLock { $0 })
        #expect(controls.isVisible(isFailed: false))
    }

    @Test func resumingDoesNotShowHiddenControls() {
        let controls = playing()

        controls.hideIfDue(at: at(5_000))
        controls.playingChanged(false, at: at(6_000))
        #expect(controls.isVisible(isFailed: false))

        controls.playingChanged(true, at: at(7_000))
        #expect(!controls.isShown)
        #expect(controls.hideDeadline == nil)
    }

    @Test func failedPlaybackShowsHiddenControls() {
        let controls = playing()

        _ = controls.menuPressed(isFailed: false, at: at(0))

        #expect(!controls.isShown)
        #expect(controls.isVisible(isFailed: true))
    }

    @Test func menuHidesControlsThatCanHideThenCloses() {
        let controls = playing()

        let first = controls.menuPressed(isFailed: false, at: at(0))
        #expect(!first)
        #expect(!controls.isShown)

        let second = controls.menuPressed(isFailed: false, at: at(0))
        #expect(second)
    }

    @Test func menuClosesWhenTheControlsCannotHide() {
        let paused = PlayerControlsModel()

        let pausedCloses = paused.menuPressed(isFailed: false, at: at(0))
        #expect(pausedCloses)

        let failedCloses = playing().menuPressed(isFailed: true, at: at(0))
        #expect(failedCloses)
    }

    @Test func menuOnlyCancelsAScrub() {
        let controls = playing()

        controls.beginScrub(at: 100, duration: 600)

        let closes = controls.menuPressed(isFailed: false, at: at(1_000))
        #expect(!closes)
        #expect(!controls.isScrubbing)
        #expect(controls.isShown)
    }

    @Test func scrubbingStopsTheCountdownAndEndingItStartsAFullOne() {
        let controls = playing()

        controls.beginScrub(at: 100, duration: 600)
        #expect(controls.hideDeadline == nil)
        #expect(controls.isVisible(isFailed: false))

        controls.reveal(at: at(2_000))
        #expect(controls.hideDeadline == nil)

        _ = controls.commitScrub(at: at(9_000))
        #expect(controls.hideDeadline == at(14_000))
    }

    @Test func holdingStopsTheCountdownAndReleasingStartsAFullOne() {
        let controls = playing()

        controls.heldChanged(true, at: at(1_000))
        #expect(controls.hideDeadline == nil)

        controls.reveal(at: at(2_000))
        #expect(controls.hideDeadline == nil)

        controls.heldChanged(false, at: at(30_000))
        #expect(controls.hideDeadline == at(35_000))
    }

    @Test func menuStillHidesHeldControls() {
        let controls = playing()

        controls.heldChanged(true, at: at(0))

        let closes = controls.menuPressed(isFailed: false, at: at(0))
        #expect(!closes)
        #expect(!controls.isShown)

        controls.heldChanged(false, at: at(1_000))
        #expect(controls.hideDeadline == nil)
    }

    // MARK: Scrubbing

    @Test func stepsMoveThePendingPositionWithoutCommitting() {
        let controls = PlayerControlsModel()

        controls.beginScrub(at: 100, duration: 600)
        controls.stepScrub(forward: true, at: at(0))
        #expect(controls.scrubPosition == 110)

        controls.stepScrub(forward: false, at: at(100))
        #expect(controls.scrubPosition == 100)
    }

    @Test func repeatedStepsGrowAndAPauseResetsThem() {
        let controls = PlayerControlsModel()

        controls.beginScrub(at: 0, duration: 10_000)

        for step in 0..<9 {
            controls.stepScrub(forward: true, at: at(step * 200))
        }

        // 4 × 10 + 4 × 20 + 1 × 40
        #expect(controls.scrubPosition == 160)

        controls.stepScrub(forward: true, at: at(8 * 200 + 501))
        #expect(controls.scrubPosition == 170)
    }

    @Test func turningAroundResetsTheStep() {
        let controls = PlayerControlsModel()

        controls.beginScrub(at: 1_000, duration: 10_000)

        for step in 0..<5 {
            controls.stepScrub(forward: true, at: at(step * 100))
        }

        #expect(controls.scrubPosition == 1_060)

        controls.stepScrub(forward: false, at: at(500))
        #expect(controls.scrubPosition == 1_050)
    }

    @Test func stepsGrowNoFurtherThanTheMaximum() {
        let controls = PlayerControlsModel()

        controls.beginScrub(at: 0, duration: 100_000)

        for step in 0..<20 {
            controls.stepScrub(forward: true, at: at(step * 100))
        }

        let before = controls.scrubPosition ?? 0

        controls.stepScrub(forward: true, at: at(2_000))
        #expect(controls.scrubPosition == before + 80)
    }

    @Test func swipesMoveByTheirShareOfTheDuration() {
        let controls = PlayerControlsModel()

        controls.beginScrub(at: 300, duration: 1_200)
        controls.moveScrub(byFraction: 0.25)

        #expect(controls.scrubPosition == 600)
    }

    @Test func clampsToTheItem() {
        let controls = PlayerControlsModel()

        controls.beginScrub(at: 590, duration: 600)
        controls.stepScrub(forward: true, at: at(0))
        #expect(controls.scrubPosition == 600)

        controls.moveScrub(byFraction: -2)
        #expect(controls.scrubPosition == 0)
    }

    @Test func doesNotScrubWithoutADuration() {
        let controls = PlayerControlsModel()

        controls.beginScrub(at: 0, duration: nil)
        #expect(!controls.isScrubbing)

        controls.beginScrub(at: 0, duration: 0)
        #expect(!controls.isScrubbing)
    }

    @Test func commitReturnsTheTargetAndEndsTheScrub() {
        let controls = PlayerControlsModel()

        controls.beginScrub(at: 100, duration: 600)
        controls.stepScrub(forward: true, at: at(0))

        #expect(controls.commitScrub(at: at(0)) == 110)
        #expect(!controls.isScrubbing)
        #expect(controls.commitScrub(at: at(0)) == nil)
    }

    @Test func beginningAgainKeepsAScrubInProgress() {
        let controls = PlayerControlsModel()

        controls.beginScrub(at: 100, duration: 600)
        controls.stepScrub(forward: true, at: at(0))
        controls.beginScrub(at: 300, duration: 600)

        #expect(controls.scrubPosition == 110)
    }

    @Test func stepsAndSwipesDoNothingOutsideAScrub() {
        let controls = PlayerControlsModel()

        controls.stepScrub(forward: true, at: at(0))
        controls.moveScrub(byFraction: 0.5)

        #expect(controls.scrubPosition == nil)
    }
}
