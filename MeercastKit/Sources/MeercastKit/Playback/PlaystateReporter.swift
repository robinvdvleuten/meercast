import Foundation

protocol PlaystateReporting: Sendable {
    func reportPlaybackStarted(_ source: PlaybackSource, positionSeconds: Double) async throws
    func reportPlaybackProgress(_ source: PlaybackSource, positionSeconds: Double, isPaused: Bool) async throws
    func reportPlaybackStopped(_ source: PlaybackSource, positionSeconds: Double, failed: Bool) async throws
}

/// Serializes Jellyfin playstate reports so a stop never overtakes its start,
/// guarantees at-most-once stop per source, and logs failures without
/// affecting playback.
@MainActor
final class PlaystateReporter {
    private let client: any PlaystateReporting
    private var active: (source: PlaybackSource, position: Double)?
    private var chain: Task<Void, Never>?

    var isActive: Bool { active != nil }
    var activeSource: PlaybackSource? { active?.source }
    var currentPosition: Double? { active?.position }

    init(client: any PlaystateReporting) {
        self.client = client
    }

    func start(_ source: PlaybackSource) {
        active = (source, source.media.resumePositionSeconds)
        Log.info("video.reporting_start_sent", ["itemId": source.media.itemId, "playSessionId": source.playSessionId])
        enqueue("video.reporting_start_failed") { client in
            try await client.reportPlaybackStarted(source, positionSeconds: source.media.resumePositionSeconds)
        }
    }

    func updatePosition(_ position: Double?) {
        if let position, position.isFinite, active != nil {
            active?.position = position
        }
    }

    /// Updates the reported source metadata after an in-place native track
    /// switch so subsequent progress reports carry the new track indexes.
    func updateSource(_ source: PlaybackSource) {
        guard active != nil else {
            return
        }

        active?.source = source
    }

    func progress(isPaused: Bool) {
        guard let (source, position) = active else {
            return
        }

        enqueue(isPaused ? "video.reporting_pause_failed" : "video.reporting_progress_failed") { client in
            try await client.reportPlaybackProgress(source, positionSeconds: position, isPaused: isPaused)
        }
    }

    @discardableResult
    func stop(failed: Bool = false) -> (source: PlaybackSource, position: Double)? {
        guard let stopped = active else {
            return nil
        }

        active = nil
        Log.info("video.reporting_stop_sent", ["failed": failed, "itemId": stopped.source.media.itemId, "positionSeconds": stopped.position])
        enqueue("video.reporting_stop_failed") { client in
            try await client.reportPlaybackStopped(stopped.source, positionSeconds: stopped.position, failed: failed)
        }

        return stopped
    }

    private func enqueue(_ failureEvent: String, _ send: @escaping @Sendable (any PlaystateReporting) async throws -> Void) {
        let previous = chain
        let client = client

        chain = Task {
            await previous?.value

            do {
                try await send(client)
            } catch {
                Log.error(failureEvent, ["error": error])
            }
        }
    }
}
