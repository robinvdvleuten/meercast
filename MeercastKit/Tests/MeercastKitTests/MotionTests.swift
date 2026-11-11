import Testing

@testable import MeercastKit

@Suite
struct MotionTests {
    private let full = MotionPolicy(reduceMotion: false)
    private let reduced = MotionPolicy(reduceMotion: true)

    @Test func staggersEntrancesInOrderUpToTheLimit() {
        let delays = (0...Motion.staggerLimit + 3).map { full.entranceDelay(index: $0) }

        #expect(delays.first == 0)
        #expect(zip(delays, delays.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(full.entranceDelay(index: 1) > 0)
        #expect(full.entranceDelay(index: Motion.staggerLimit) == full.entranceDelay(index: Motion.staggerLimit + 10))
        #expect(full.entranceDelay(index: -1) == 0)
    }

    @Test func entersEverythingTogetherWithReduceMotion() {
        #expect((0...10).allSatisfy { reduced.entranceDelay(index: $0) == 0 })
        #expect(reduced.entranceOffset == 0)
        #expect(full.entranceOffset > 0)
    }

    @Test func artworkTrailsScrolledContent() {
        let offset = full.parallaxOffset(scrolled: 100)

        #expect(offset > 0 && offset < 100)
        #expect(full.parallaxOffset(scrolled: 200) == 2 * offset)
        #expect(full.parallaxOffset(scrolled: 0) == 0)
        #expect(full.parallaxOffset(scrolled: -80) == 0)
    }

    @Test func dropsMovementWithReduceMotion() {
        #expect(full.drifts && full.shimmers && full.matchesGeometry && full.animatesLayout && full.playsLaunchIdent)
        #expect(!reduced.drifts && !reduced.shimmers && !reduced.matchesGeometry && !reduced.animatesLayout && !reduced.playsLaunchIdent)
        #expect(reduced.parallaxOffset(scrolled: 100) == 0)
        #expect(reduced.pressScale == 1 && full.pressScale < 1)
        #expect(reduced.focusScale == 1 && full.focusScale > 1)
    }
}
