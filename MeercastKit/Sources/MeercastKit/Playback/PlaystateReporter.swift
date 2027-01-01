import Foundation

/// Serializes Jellyfin playstate reports for one playback session so a stop
/// never overtakes its start, guarantees at-most-once stop per source, and
/// swallows/logs reporting errors so they never affect playback.
@MainActor
final class PlaystateReporter {
    private let client: any JellyfinMediaClient
    private var active: (source: PlaybackSource, position: Double)?
    private var chain: Task<Void, Never>?

    var isActive: Bool { active != nil }
    var activeSource: PlaybackSource? { active?.source }
    var currentPosition: Double? { active?.position }

    init(client: any JellyfinMediaClient) {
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

    /// Ends the active report once and returns the stopped `(source, position)`
    /// pair, or `nil` if no report was active.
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

    private func enqueue(_ failureEvent: String, _ send: @escaping @Sendable (any JellyfinMediaClient) async throws -> Void) {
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
