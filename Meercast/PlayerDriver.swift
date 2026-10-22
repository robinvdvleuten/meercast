import AVFoundation
import MeercastKit
import Observation
import UIKit

/// Owns the one persistent `AVPlayer` for a playback session and connects it
/// to `PlaybackModel`: swaps the item whenever the model's source changes
/// (never recreating the player, so HLS transcodes do not overlap), seeks to
/// the resume position before playing, and feeds player events back with
/// the player's position.
@MainActor
final class PlayerDriver {
    let player = AVPlayer()

    private weak var model: PlaybackModel?
    private var timeObservers: [Any] = []
    private var observations: [NSKeyValueObservation] = []
    private var itemObservation: NSKeyValueObservation?
    private var endObserver: (any NSObjectProtocol)?
    private var artworkTask: Task<Void, Never>?
    private var loadedSource: PlaybackSource?
    /// Play state last forwarded for `loadedSource`; `nil` until its item is
    /// told to play, so buffering flips and the previous item's end-of-play
    /// pause are not reported against the new source.
    private var forwardedIsPlaying: Bool?

    private var position: Double? {
        let seconds = player.currentTime().seconds

        return seconds.isFinite ? seconds : nil
    }

    private var duration: Double? {
        let seconds = player.currentItem?.duration.seconds

        return seconds?.isFinite == true ? seconds : nil
    }

    func attach(_ model: PlaybackModel) {
        self.model = model

        timeObservers = [
            addTimeObserver(every: PlaybackModel.reportingInterval) { driver, position in
                driver.model?.playerTimeUpdated(position: position)
            },
            addTimeObserver(every: PlaybackModel.tickInterval) { driver, position in
                driver.model?.playerTick(position: position, duration: driver.duration)
            },
        ]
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

        for observer in timeObservers {
            player.removeTimeObserver(observer)
        }

        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }

        artworkTask?.cancel()
        timeObservers = []
        endObserver = nil
        observations = []
        itemObservation = nil
        model = nil
    }

    func playUpNext() {
        model?.playUpNext(at: position)
    }

    func skip(to seconds: Double) {
        Log.info("video.skip_segment", ["targetSeconds": seconds])
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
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

        item.externalMetadata = Self.metadata(for: source.media)
        loadArtwork(for: source.media, into: item)

        Log.info("video.source_replace_started", ["itemId": source.media.itemId, "playSessionId": source.playSessionId])
        itemObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let status = item.status

            Task { @MainActor in
                self?.itemStatusChanged(status, source)
            }
        }
        player.replaceCurrentItem(with: item)
    }

    // MARK: Metadata

    /// Shown by the player UI (title, subtitle, description) and, on tvOS,
    /// in the swipe-down info panel.
    private static func metadata(for media: CurrentMedia) -> [AVMetadataItem] {
        var items: [AVMetadataItem] = [metadataItem(.commonIdentifierTitle, media.headline as NSString)]

        if let episodeLine = media.episodeLine {
            items.append(metadataItem(.iTunesMetadataTrackSubTitle, episodeLine as NSString))
        }

        if let overview = media.overview {
            items.append(metadataItem(.commonIdentifierDescription, overview as NSString))
        }

        if let officialRating = media.officialRating {
            items.append(metadataItem(.iTunesMetadataContentRating, officialRating as NSString))
        }

        return items
    }

    private static func metadataItem(_ identifier: AVMetadataIdentifier, _ value: any NSCopying & NSObjectProtocol) -> AVMutableMetadataItem {
        let item = AVMutableMetadataItem()

        item.identifier = identifier
        item.value = value
        item.extendedLanguageTag = "und"

        return item
    }

    /// Artwork arrives after the item starts; Jellyfin may serve WebP, so it
    /// is re-encoded as JPEG for the info panel.
    private func loadArtwork(for media: CurrentMedia, into item: AVPlayerItem) {
        artworkTask?.cancel()

        guard let url = media.thumbnailURL ?? media.backdropURL else {
            return
        }

        artworkTask = Task { [weak self] in
            guard
                let (data, _) = try? await URLSession.shared.data(from: url),
                let jpeg = UIImage(data: data)?.jpegData(compressionQuality: 0.85),
                !Task.isCancelled,
                let self, self.player.currentItem === item
            else {
                return
            }

            let artwork = Self.metadataItem(.commonIdentifierArtwork, jpeg as NSData)

            artwork.dataType = kCMMetadataBaseDataType_JPEG as String
            item.externalMetadata.append(artwork)
        }
    }

    // MARK: Player events

    private func addTimeObserver(every interval: Duration, _ handler: @escaping @MainActor (PlayerDriver, Double) -> Void) -> Any {
        let time = CMTime(seconds: Double(interval.components.seconds), preferredTimescale: 1)

        return player.addPeriodicTimeObserver(forInterval: time, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, time.seconds.isFinite else {
                    return
                }

                handler(self, time.seconds)
            }
        }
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
