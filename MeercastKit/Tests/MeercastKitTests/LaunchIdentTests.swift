import Testing

@testable import MeercastKit

@Suite
struct LaunchIdentTests {
    private func loading() -> LaunchIdent {
        LaunchIdent(motion: MotionPolicy(reduceMotion: false), decodesHEVC: true)
    }

    private func playing() -> LaunchIdent {
        var ident = loading()
        ident.didShowFirstFrame()
        return ident
    }

    @Test func coversTheAppWithTheBackgroundUntilTheFirstFrame() {
        var ident = loading()

        #expect(ident.phase == .loading)
        #expect(ident.isVisible && ident.coversApp && !ident.showsVideo)

        ident.didShowFirstFrame()

        #expect(ident.phase == .playing)
        #expect(ident.coversApp && ident.showsVideo)
    }

    @Test func neverPlaysWithReduceMotionAssistiveTechnologyOrWithoutHEVCDecoding() {
        let reduced = LaunchIdent(motion: MotionPolicy(reduceMotion: true), decodesHEVC: true)
        let noHEVC = LaunchIdent(motion: MotionPolicy(reduceMotion: false), decodesHEVC: false)
        let voiceOver = LaunchIdent(motion: MotionPolicy(reduceMotion: false), decodesHEVC: true, assistiveTechnologyRunning: true)

        for ident in [reduced, noHEVC, voiceOver] {
            #expect(ident.phase == .finished)
            #expect(!ident.isVisible && !ident.coversApp && !ident.showsVideo)
        }
    }

    @Test func fadesOutOverTheAppWhenItEndsOrIsSkipped() {
        for reason in [LaunchIdent.EndReason.ended, .skipped, .failed, .stalled, .assistiveTechnology] {
            var ident = playing()
            let ended = ident.end(reason)

            #expect(ended)
            #expect(ident.phase == .fadingOut && ident.endReason == reason)
            // The app takes input as soon as the fade starts; the last frame
            // stays on the layer while it fades.
            #expect(!ident.coversApp && ident.showsVideo && ident.isVisible)

            ident.didFadeOut()

            #expect(ident.phase == .finished && !ident.isVisible)
        }
    }

    @Test func actsOnlyOnTheFirstEnd() {
        var ident = playing()
        let skipped = ident.end(.skipped)
        let endedAfterSkip = ident.end(.ended)
        let stalledAfterSkip = ident.end(.stalled)

        #expect(skipped && !endedAfterSkip && !stalledAfterSkip)
        #expect(ident.endReason == .skipped)

        ident.didFadeOut()
        ident.didShowFirstFrame()
        let skippedAfterFinish = ident.end(.skipped)

        #expect(!skippedAfterFinish)
        #expect(ident.phase == .finished)
    }

    @Test func goesAtOnceWhenTheAppLeavesForTheBackground() {
        var ident = playing()
        let ended = ident.end(.backgrounded)

        #expect(ended)
        #expect(ident.phase == .finished && ident.endReason == .backgrounded)
    }

    @Test func aFailureBeforeTheFirstFrameFadesTheBackgroundOut() {
        var ident = loading()
        let ended = ident.end(.failed)

        #expect(ended)
        #expect(ident.phase == .fadingOut && !ident.coversApp)
    }

    @Test func deadlinesEndAStalledIdent() {
        var noFrame = loading()
        let noFrameEnded = noFrame.deadlinePassed(.firstFrame)

        #expect(noFrameEnded)
        #expect(noFrame.endReason == .stalled && noFrame.phase == .fadingOut)

        var stuck = playing()
        let endedAtFirstFrameDeadline = stuck.deadlinePassed(.firstFrame)

        #expect(!endedAtFirstFrameDeadline)
        #expect(stuck.phase == .playing)

        let endedAtEndDeadline = stuck.deadlinePassed(.end)

        #expect(endedAtEndDeadline)
        #expect(stuck.endReason == .stalled)

        var skipped = playing()
        skipped.end(.skipped)
        let endedAfterSkip = skipped.deadlinePassed(.end)

        #expect(!endedAfterSkip)
        #expect(skipped.endReason == .skipped)
    }

    @Test func fadesTheSoundOnlyWhenItIsCutShort() {
        for reason in [LaunchIdent.EndReason.skipped, .backgrounded, .assistiveTechnology] {
            var ident = playing()
            ident.end(reason)

            #expect(ident.fadesAudio)
        }

        for reason in [LaunchIdent.EndReason.ended, .failed, .stalled] {
            var ident = playing()
            ident.end(reason)

            #expect(!ident.fadesAudio)
        }

        #expect(!playing().fadesAudio)
    }

    @Test func takesInputOnlyOnceTheAudioSessionIsHandedBack() {
        var ident = playing()

        #expect(!ident.allowsInput)

        ident.end(.skipped)

        // The picture fades out while the sound ramps down; the app stays
        // disabled until the session is back to playback.
        #expect(ident.phase == .fadingOut && !ident.allowsInput)

        ident.didHandBackAudio()

        #expect(ident.allowsInput && ident.phase == .fadingOut)
    }

    @Test func takesInputOnceGoneEvenIfTheHandBackIsLate() {
        var ident = playing()
        ident.end(.ended)
        ident.didFadeOut()

        #expect(ident.phase == .finished && !ident.hasHandedBackAudio && ident.allowsInput)

        var backgrounded = playing()
        backgrounded.end(.backgrounded)

        #expect(backgrounded.allowsInput)
    }

    @Test func takesInputAtOnceWhenItNeverPlays() {
        let reduced = LaunchIdent(motion: MotionPolicy(reduceMotion: true), decodesHEVC: true)

        #expect(reduced.allowsInput)
        #expect(!loading().allowsInput)
    }

    @Test func replaysAsAWarmLaunchOnlyAfterAnHourAway() {
        var cold = playing()
        cold.end(.backgrounded)

        #expect(cold.launch == .cold)
        #expect(!cold.replaysOnReturn(after: .seconds(5), playerIsUp: false))
        #expect(!cold.replaysOnReturn(after: .seconds(59 * 60), playerIsUp: false))
        #expect(cold.replaysOnReturn(after: LaunchIdent.warmLaunchAway, playerIsUp: false))
        #expect(cold.replaysOnReturn(after: .seconds(24 * 60 * 60), playerIsUp: false))

        let warm = LaunchIdent(motion: MotionPolicy(reduceMotion: false), decodesHEVC: true, launch: .warm)

        #expect(warm.launch == .warm && warm.phase == .loading && !warm.allowsInput)
    }

    @Test func neverReplaysOverThePlayer() {
        let skipped = LaunchIdent(motion: MotionPolicy(reduceMotion: true), decodesHEVC: true)

        #expect(!skipped.replaysOnReturn(after: .seconds(2 * 60 * 60), playerIsUp: true))
        // Still on screen (a scene that never left the foreground): nothing
        // to replay.
        #expect(!loading().replaysOnReturn(after: .seconds(2 * 60 * 60), playerIsUp: false))
    }

    @Test func aWarmLaunchStillSkipsForReduceMotionAndAssistiveTechnology() {
        let reduced = LaunchIdent(motion: MotionPolicy(reduceMotion: true), decodesHEVC: true, launch: .warm)
        let voiceOver = LaunchIdent(
            motion: MotionPolicy(reduceMotion: false), decodesHEVC: true, assistiveTechnologyRunning: true, launch: .warm)

        #expect(!reduced.isVisible && reduced.allowsInput)
        #expect(!voiceOver.isVisible && voiceOver.allowsInput)
    }

    @Test func deadlinesNeverCutTheVideoShort() {
        #expect(LaunchIdent.Deadline.end.delay > Motion.identLength)
        #expect(LaunchIdent.Deadline.firstFrame.delay > 0)
        #expect(LaunchIdent.Deadline.firstFrame.delay < Motion.identLength)
    }

    @Test func picksTheFramingThatFillsTheWindow() {
        #expect(IdentFraming(width: 402, height: 874) == .portrait)  // iPhone upright
        #expect(IdentFraming(width: 1032, height: 1376) == .portrait)  // iPad upright
        #expect(IdentFraming(width: 874, height: 402) == .landscape)  // iPhone on its side
        #expect(IdentFraming(width: 1376, height: 1032) == .landscape)  // iPad on its side
        #expect(IdentFraming(width: 1920, height: 1080) == .landscape)  // Apple TV
        #expect(IdentFraming(width: 500, height: 500) == .landscape)
        #expect(IdentFraming(width: 0, height: 0) == .landscape)
    }

    @Test func triesTheSharpestBundledVideoFirst() {
        #expect(IdentFraming.landscape.resourceNames == ["ident-landscape", "ident-landscape-1080"])
        #expect(IdentFraming.portrait.resourceNames == ["ident-portrait"])
    }
}
