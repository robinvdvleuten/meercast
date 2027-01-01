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

    @Test func disablesStaggerRiseAndFocusLiftWithReduceMotion() {
        #expect((0...10).allSatisfy { reduced.entranceDelay(index: $0) == 0 })
        #expect(reduced.entranceOffset == 0 && full.entranceOffset > 0)
        #expect(reduced.focusScale == 1 && full.focusScale > 1)
        #expect(reduced.compactFocusScale == 1 && full.compactFocusScale > 1)
    }
}
