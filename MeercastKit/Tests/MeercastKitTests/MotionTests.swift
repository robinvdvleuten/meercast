import Testing

@testable import MeercastKit

@Suite
struct MotionTests {
    private let full = MotionPolicy(reduceMotion: false)
    private let reduced = MotionPolicy(reduceMotion: true)

    @Test func staggersEntrancesUpToTheLimit() {
        #expect(full.entranceDelay(index: 0) == 0)
        #expect(full.entranceDelay(index: 2) == 2 * Motion.staggerStep)
        #expect(full.entranceDelay(index: Motion.staggerLimit + 10) == Double(Motion.staggerLimit) * Motion.staggerStep)
        #expect(full.entranceDelay(index: -1) == 0)
    }

    @Test func entersEverythingTogetherWithReduceMotion() {
        #expect(reduced.entranceDelay(index: 0) == 0)
        #expect(reduced.entranceDelay(index: 4) == 0)
        #expect(reduced.entranceOffset == 0)
        #expect(full.entranceOffset == Motion.entranceOffset)
    }

    @Test func artworkTrailsScrolledContent() {
        #expect(full.parallaxOffset(scrolled: 100) == 100 * Motion.parallaxFactor)
        #expect(full.parallaxOffset(scrolled: 0) == 0)
        #expect(full.parallaxOffset(scrolled: -80) == 0)
    }

    @Test func dropsMovementWithReduceMotion() {
        #expect(full.drifts && full.shimmers && full.matchesGeometry)
        #expect(!reduced.drifts && !reduced.shimmers && !reduced.matchesGeometry)
        #expect(reduced.parallaxOffset(scrolled: 100) == 0)
        #expect(reduced.pressScale == 1)
        #expect(full.pressScale == Motion.pressScale)
    }
}
