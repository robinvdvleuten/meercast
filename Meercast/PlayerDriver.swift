import AVFoundation
import MeercastKit
import Observation

/// Owns the one persistent `AVPlayer` for a playback screen and connects it
/// to `PlaybackModel`: swaps the item whenever the model's source changes
/// (never recreating the player, so HLS transcodes do not overlap), seeks to
/// the resume position before playing, and feeds player events back with
/// the player's position.
@MainActor
final class PlayerDriver {
    let player = AVPlayer()

    private weak var model: PlaybackModel?
    private var timeObserver: Any?
    private var observations: [NSKeyValueObservation] = []
    private var itemObservation: NSKeyValueObservation?
    private var endObserver: (any NSObjectProtocol)?
    private var loadedSource: PlaybackSource?
    /// Play state last forwarded for `loadedSource`; `nil` until its item is
    /// told to play, so buffering flips and the previous item's end-of-play
    /// pause are not reported against the new source.
    private var forwardedIsPlaying: Bool?

    private var position: Double? {
        let seconds = player.currentTime().seconds

        return seconds.isFinite ? seconds : nil
    }

    func attach(_ model: PlaybackModel) {
        self.model = model

        let interval = CMTime(seconds: Double(PlaybackModel.reportingInterval.components.seconds), preferredTimescale: 1)

        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, time.seconds.isFinite else {
                    return
                }

                let duration = self.player.currentItem?.duration.seconds

                self.model?.playerTimeUpdated(position: time.seconds, duration: duration?.isFinite == true ? duration : nil)
            }
        }
        observations.append(
            player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
                let status = player.timeControlStatus

                Task { @MainActor in
                    self?.timeControlStatusChanged(status)
                }
            }
        )
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) {
            [weak self] notification in
            let endedItem = (notification.object as AnyObject?).map(ObjectIdentifier.init)

            MainActor.assumeIsolated {
                guard let self, endedItem == self.player.currentItem.map(ObjectIdentifier.init) else {
                    return
                }

                self.model?.playerDidPlayToEnd(position: self.position ?? 0)
            }
        }
    }

    func detach() {
        model?.stop(at: position)
        player.pause()
        player.replaceCurrentItem(with: nil)

        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }

        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }

        timeObserver = nil
        endObserver = nil
        observations = []
        itemObservation = nil
        model = nil
    }

    func playUpNext() {
        model?.playUpNext(at: position)
    }

    /// Replaces the player's item with `source`. A `nil` source (the next
    /// item is still resolving) keeps the current item on screen.
    func load(_ source: PlaybackSource?) {
        guard let source, source != loadedSource else {
            return
        }

        loadedSource = source
        forwardedIsPlaying = nil

        // Direct sources authenticate through request headers; tokens never
        // go into the URL.
        let asset = AVURLAsset(url: source.url, options: ["AVURLAssetHTTPHeaderFieldsKey": source.headers])
        let item = AVPlayerItem(asset: asset)
        let title = AVMutableMetadataItem()

        title.identifier = .commonIdentifierTitle
        title.value = source.media.title as NSString
        item.externalMetadata = [title]

        Log.info("video.source_replace_started", ["itemId": source.media.itemId, "playSessionId": source.playSessionId])
        itemObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let status = item.status

            Task { @MainActor in
                self?.itemStatusChanged(status, source)
            }
        }
        player.replaceCurrentItem(with: item)
    }

    private func itemStatusChanged(_ status: AVPlayerItem.Status, _ source: PlaybackSource) {
        guard source == loadedSource else {
            return
        }

        switch status {
        case .readyToPlay:
            itemObservation = nil
            Log.info("video.source_replace_succeeded", ["itemId": source.media.itemId, "resumePositionSeconds": source.media.resumePositionSeconds])

            guard source.media.resumePositionSeconds > 0 else {
                startPlaying()
                return
            }

            let resume = CMTime(seconds: source.media.resumePositionSeconds, preferredTimescale: 600)

            player.seek(to: resume, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor in
                    guard let self, source == self.loadedSource else {
                        return
                    }

                    self.startPlaying()
                }
            }
        case .failed:
            itemObservation = nil
            model?.playerFailed("Unable to play this video.")
        default:
            break
        }
    }

    private func startPlaying() {
        forwardedIsPlaying = false
        player.play()
    }

    private func timeControlStatusChanged(_ status: AVPlayer.TimeControlStatus) {
        let isPlaying: Bool

        switch status {
        case .playing: isPlaying = true
        case .paused: isPlaying = false
        default: return
        }

        guard let forwardedIsPlaying, forwardedIsPlaying != isPlaying, let position else {
            return
        }

        self.forwardedIsPlaying = isPlaying
        model?.playerPlayingChanged(isPlaying: isPlaying, position: position)
    }
}
