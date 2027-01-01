import Testing

@testable import MeercastKit

@Suite
struct PlayerDriverLogicTests {
    private func track(title: String?, language: String?) -> PlaybackTrack {
        PlaybackTrack(displayTitle: title, index: 3, isDefault: false, language: language)
    }

    @Test func prefersTheExactTitleOverAnEarlierLanguageMatch() {
        let candidates = [
            MediaOptionCandidate(title: "English", languageTag: "eng"),
            MediaOptionCandidate(title: "English - SDH", languageTag: "eng"),
        ]

        #expect(mediaOptionIndex(for: track(title: "English - SDH", language: "eng"), in: candidates) == 1)
    }

    @Test func fallsBackToTheFirstMatchingLanguageIncludingIsoCodeVariants() {
        let candidates = [
            MediaOptionCandidate(title: "Deutsch", languageTag: "de"),
            MediaOptionCandidate(title: "English", languageTag: "en-US"),
            MediaOptionCandidate(title: "English - SDH", languageTag: "en"),
        ]

        #expect(mediaOptionIndex(for: track(title: "English (Forced)", language: "eng"), in: candidates) == 1)
        #expect(mediaOptionIndex(for: track(title: nil, language: "deu"), in: candidates) == 0)
    }

    @Test func choosesNothingWhenNeitherTitleNorLanguageMatches() {
        let candidates = [MediaOptionCandidate(title: "Deutsch", languageTag: "deu")]

        #expect(mediaOptionIndex(for: track(title: "English", language: "eng"), in: candidates) == nil)
        #expect(mediaOptionIndex(for: track(title: "English", language: "eng"), in: []) == nil)
    }

    @Test func forwardsNothingUntilTheItemIsToldToPlay() {
        var forwarding = PlayStateForwarding()

        let r1 = forwarding.accept(true)
        #expect(!r1)
        let r2 = forwarding.accept(false)
        #expect(!r2)
    }

    @Test func forwardsOnlyChangesOnceTheItemPlays() {
        var forwarding = PlayStateForwarding()

        forwarding.itemStartedPlaying()

        let r3 = forwarding.accept(false)
        #expect(!r3)
        let r4 = forwarding.accept(true)
        #expect(r4)
        let r5 = forwarding.accept(true)
        #expect(!r5)
        let r6 = forwarding.accept(false)
        #expect(r6)
    }

    @Test func aNewItemStartsQuietAgain() {
        var forwarding = PlayStateForwarding()

        forwarding.itemStartedPlaying()
        _ = forwarding.accept(true)
        forwarding.reset()

        let r7 = forwarding.accept(false)
        #expect(!r7)
    }
}
