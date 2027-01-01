import Testing

@testable import MeercastKit

@Suite
struct PlaybackTimelineTests {
    private let segments = [
        MediaSegment(kind: .intro, startSeconds: 10, endSeconds: 40),
        MediaSegment(kind: .recap, startSeconds: 42, endSeconds: 60),
        MediaSegment(kind: .outro, startSeconds: 90, endSeconds: 100),
    ]

    @Test func promptsToSkipIntroAndRecapUntilOneSecondBeforeEnd() {
        let before = PlaybackTimeline.evaluate(
            position: 5, duration: 100, segments: segments, hasNextMedia: true, isCreditsDismissed: false, isScrubbing: false)
        let inIntro = PlaybackTimeline.evaluate(
            position: 15, duration: 100, segments: segments, hasNextMedia: true, isCreditsDismissed: false, isScrubbing: false)
        let endOfIntro = PlaybackTimeline.evaluate(
            position: 39.2, duration: 100, segments: segments, hasNextMedia: true, isCreditsDismissed: false, isScrubbing: false)
        let inRecap = PlaybackTimeline.evaluate(
            position: 45, duration: 100, segments: segments, hasNextMedia: true, isCreditsDismissed: false, isScrubbing: false)

        #expect(before.skipPrompt == nil)
        #expect(inIntro.skipPrompt == PlaybackTimeline.SkipPrompt(title: "Skip Intro", targetSeconds: 40))
        #expect(endOfIntro.skipPrompt == nil)
        #expect(inRecap.skipPrompt == PlaybackTimeline.SkipPrompt(title: "Skip Recap", targetSeconds: 60))
    }

    @Test func countsDownInTerminalCreditsAndSignalsAutoAdvance() {
        let start = PlaybackTimeline.evaluate(
            position: 91, duration: 100, segments: segments, hasNextMedia: true, isCreditsDismissed: false, isScrubbing: false)
        let expired = PlaybackTimeline.evaluate(
            position: 100.1, duration: 101, segments: segments, hasNextMedia: true, isCreditsDismissed: false, isScrubbing: false)

        #expect(start.isInCredits)
        #expect(start.isNearEnd)
        #expect(start.upNextCountdown == 9)
        #expect(start.upNextCountdownProgress == 0.9)
        #expect(!start.shouldAdvanceFromCredits)

        #expect(expired.shouldAdvanceFromCredits)
        #expect(expired.upNextCountdown == nil)
    }

    @Test func treatsNonTerminalOutroAsSkippableAndFallsBackToFinalThirtySeconds() {
        let earlyOutro = [MediaSegment(kind: .outro, startSeconds: 50, endSeconds: 60)]
        let inside = PlaybackTimeline.evaluate(
            position: 55, duration: 100, segments: earlyOutro, hasNextMedia: true, isCreditsDismissed: false, isScrubbing: false)
        let nearEnd = PlaybackTimeline.evaluate(
            position: 80, duration: 100, segments: earlyOutro, hasNextMedia: true, isCreditsDismissed: false, isScrubbing: false)

        #expect(inside.skipPrompt == PlaybackTimeline.SkipPrompt(title: "Skip Credits", targetSeconds: 60))
        #expect(!inside.isInCredits)
        #expect(!inside.isNearEnd)

        #expect(!nearEnd.isInCredits)
        #expect(nearEnd.isNearEnd)
        #expect(nearEnd.upNextCountdown == 20)
    }

    @Test func suppressesCountdownAndCreditsAdvanceWhileScrubbingOrDismissed() {
        let scrubbing = PlaybackTimeline.evaluate(
            position: 100.5, duration: 101, segments: segments, hasNextMedia: true, isCreditsDismissed: false, isScrubbing: true)
        let dismissed = PlaybackTimeline.evaluate(
            position: 100.5, duration: 101, segments: segments, hasNextMedia: true, isCreditsDismissed: true, isScrubbing: false)

        #expect(!scrubbing.shouldAdvanceFromCredits)
        #expect(scrubbing.upNextCountdown == nil)
        #expect(!dismissed.shouldAdvanceFromCredits)
        #expect(dismissed.upNextCountdown == nil)
    }
}
