import Foundation
import Synchronization
import Testing

@testable import MeercastKit

@MainActor
@Suite
struct PlaystateReporterTests {
    private final class RecordingClient: PlaystateReporting, Sendable {
        private let events = Mutex<[String]>([])
        private let startGate = Mutex<CheckedContinuation<Void, Never>?>(nil)
        private let holdStart: Bool
        private let failStart: Bool

        init(holdStart: Bool = false, failStart: Bool = false) {
            self.holdStart = holdStart
            self.failStart = failStart
        }

        var recorded: [String] { events.withLock { $0 } }

        var isWaitingOnStart: Bool { startGate.withLock { $0 != nil } }

        func releaseStart() {
            startGate.withLock { continuation in
                continuation?.resume()
                continuation = nil
            }
        }

        func reportPlaybackStarted(_ source: PlaybackSource, positionSeconds: Double) async throws {
            if holdStart {
                await withCheckedContinuation { continuation in
                    startGate.withLock { $0 = continuation }
                }
            }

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
        let client = RecordingClient(holdStart: true)
        let reporter = PlaystateReporter(client: client)
        var source = sampleSource()

        reporter.start(source)
        await eventually { client.isWaitingOnStart }

        reporter.updatePosition(25)
        source.selectedAudioIndex = 2
        reporter.updateSource(source)
        reporter.progress(isPaused: false)

        let firstStop = reporter.stop()
        let secondStop = reporter.stop()

        #expect(firstStop?.position == 25)
        #expect(secondStop == nil)
        // Progress and stop must wait for the in-flight start report.
        #expect(client.recorded.isEmpty)

        client.releaseStart()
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
