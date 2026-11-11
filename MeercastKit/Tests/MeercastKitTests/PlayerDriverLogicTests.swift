import Testing

@testable import MeercastKit

@Suite
struct PlayerDriverLogicTests {
    private func track(title: String?, language: String?) -> PlaybackTrack {
        PlaybackTrack(displayTitle: title, index: 3, isDefault: false, language: language)
    }

    @Test func prefersTheExactTitleOverAnEarlierLanguageMatch() {
        let candidates = [
            SubtitleOptionCandidate(title: "English", languageTag: "eng"),
            SubtitleOptionCandidate(title: "English - SDH", languageTag: "eng"),
        ]

        #expect(subtitleOptionIndex(for: track(title: "English - SDH", language: "eng"), in: candidates) == 1)
    }

    @Test func fallsBackToTheFirstMatchingLanguage() {
        let candidates = [
            SubtitleOptionCandidate(title: "Deutsch", languageTag: "deu"),
            SubtitleOptionCandidate(title: "English", languageTag: "eng"),
            SubtitleOptionCandidate(title: "English - SDH", languageTag: "eng"),
        ]

        #expect(subtitleOptionIndex(for: track(title: "English (Forced)", language: "eng"), in: candidates) == 1)
    }

    @Test func choosesNothingWhenNeitherTitleNorLanguageMatches() {
        let candidates = [SubtitleOptionCandidate(title: "Deutsch", languageTag: "deu")]

        #expect(subtitleOptionIndex(for: track(title: "English", language: "eng"), in: candidates) == nil)
        #expect(subtitleOptionIndex(for: track(title: "English", language: "eng"), in: []) == nil)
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
