import Foundation
import Synchronization
import Testing

@testable import MeercastKit

@MainActor
@Suite
struct PlaystateReporterTests {
    private final class RecordingClient: JellyfinMediaClient, Sendable {
        let userId = "user-1"
        private let events = Mutex<[String]>([])
        private let failStart: Bool

        init(failStart: Bool = false) {
            self.failStart = failStart
        }

        var recorded: [String] { events.withLock { $0 } }

        func startupMedia(lastActiveItemId: String?, recentItemIds: [String], recentSeriesIds: [String]) async throws -> CurrentMedia {
            CurrentMedia(itemId: "unused", title: "Unused")
        }

        func rankedNextMedia(after current: CurrentMedia, context: PlaybackQueueContext) async throws -> CurrentMedia? { nil }
        func playbackSource(for media: CurrentMedia, options: PlaybackOptions) async throws -> PlaybackSource {
            PlaybackSource(
                media: media, audioTracks: [], subtitleTracks: [], headers: [:], playMethod: .directPlay, url: URL(string: "https://example.test/v.mp4")!)
        }
        func prepareForPlayback() async {}
        func discardCachedSeriesEpisodes() async {}
        func mediaSegments(itemId: String) async throws -> [MediaSegment] { [] }
        func trickplayManifest(itemId: String, mediaSourceId: String, preferredWidth: Int) async throws -> TrickplayManifest? { nil }
        func trickplaySheet(_ sheet: TrickplaySheet) async throws -> Data { Data() }

        func reportPlaybackStarted(_ source: PlaybackSource, positionSeconds: Double) async throws {
            events.withLock { $0.append("start:\(source.media.itemId)@\(Int(positionSeconds))") }

            if failStart {
                throw JellyfinHTTPError(status: 500)
            }
        }

        func reportPlaybackProgress(_ source: PlaybackSource, positionSeconds: Double, isPaused: Bool) async throws {
            events.withLock {
                $0.append("progress:\(source.media.itemId)@\(Int(positionSeconds)):paused=\(isPaused):audio=\(source.selectedAudioIndex ?? -1)")
            }
        }

        func reportPlaybackStopped(_ source: PlaybackSource, positionSeconds: Double, failed: Bool) async throws {
            events.withLock { $0.append("stop:\(source.media.itemId)@\(Int(positionSeconds)):failed=\(failed)") }
        }
    }

    private func sampleSource(itemId: String = "a", resume: Double = 10, audioIndex: Int? = 1) -> PlaybackSource {
        PlaybackSource(
            media: CurrentMedia(itemId: itemId, resumePositionSeconds: resume, title: itemId),
            audioTracks: [],
            subtitleTracks: [],
            headers: [:],
            playMethod: .directPlay,
            selectedAudioIndex: audioIndex,
            url: URL(string: "https://example.test/\(itemId).mp4")!
        )
    }

    @Test func serializesStartProgressAndAtMostOnceStop() async {
        let client = RecordingClient()
        let reporter = PlaystateReporter(client: client)
        var source = sampleSource()

        reporter.start(source)
        reporter.updatePosition(25)
        source.selectedAudioIndex = 2
        reporter.updateSource(source)
        reporter.progress(isPaused: false)

        let firstStop = reporter.stop()
        let secondStop = reporter.stop()

        #expect(firstStop?.position == 25)
        #expect(secondStop == nil)

        await eventually { client.recorded.count == 3 }
        #expect(client.recorded == ["start:a@10", "progress:a@25:paused=false:audio=2", "stop:a@25:failed=false"])
    }

    @Test func continuesReportingEvenWhenStartFails() async {
        let client = RecordingClient(failStart: true)
        let reporter = PlaystateReporter(client: client)

        reporter.start(sampleSource())
        reporter.stop(failed: true)

        await eventually { client.recorded.count == 2 }
        #expect(client.recorded == ["start:a@10", "stop:a@10:failed=true"])
    }
}
