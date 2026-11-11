import AVFoundation
import MeercastKit
import Observation
import UIKit

/// Owns the one persistent `AVPlayer` for a playback session and connects it
/// to `PlaybackModel`: swaps the item whenever the model's source changes
/// (never recreating the player, so HLS transcodes do not overlap), seeks to
/// the resume position before playing, applies the source's subtitle choice,
/// and feeds player events back with the player's position, including failures
/// at any point in an item's life.
@MainActor
final class PlayerDriver {
    let player = AVPlayer()

    private weak var model: PlaybackModel?
    private var timeObservers: [Any] = []
    private var observations: [NSKeyValueObservation] = []
    private var itemObservation: NSKeyValueObservation?
    private var endObserver: (any NSObjectProtocol)?
    private var failureObserver: (any NSObjectProtocol)?
    private var artworkTask: Task<Void, Never>?
    private var subtitleTask: Task<Void, Never>?
    private var loadedSource: PlaybackSource?
    /// Quiet until `loadedSource`'s item is told to play, so buffering flips
    /// and the previous item's end-of-play pause are not reported against it.
    private var playStateForwarding = PlayStateForwarding()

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
        // AirPlay receivers fetch the stream themselves, without the request
        // headers direct sources need; the model moves to HLS.
        observations.append(
            player.observe(\.isExternalPlaybackActive, options: [.new]) { [weak self] player, _ in
                let isActive = player.isExternalPlaybackActive

                Task { @MainActor in
                    guard let self else {
                        return
                    }

                    self.model?.externalPlaybackChanged(isActive: isActive, position: self.position)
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
        failureObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) {
            [weak self] notification in
            let failedItem = (notification.object as AnyObject?).map(ObjectIdentifier.init)
            let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? any Error

            MainActor.assumeIsolated {
                guard let self, failedItem == self.player.currentItem.map(ObjectIdentifier.init) else {
                    return
                }

                self.currentItemFailed(error)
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

        for observer in [endObserver, failureObserver].compactMap(\.self) {
            NotificationCenter.default.removeObserver(observer)
        }

        artworkTask?.cancel()
        subtitleTask?.cancel()
        timeObservers = []
        endObserver = nil
        failureObserver = nil
        observations = []
        itemObservation = nil
        model = nil
    }

    func playUpNext() {
        model?.playUpNext(at: position)
    }

    func retry() {
        model?.retry()
    }

    func selectAudioTrack(_ index: Int) {
        model?.selectAudioTrack(index, at: position)
    }

    func selectSubtitleTrack(_ index: Int?) {
        model?.selectSubtitleTrack(index, at: position)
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
        playStateForwarding.reset()

        // Direct sources authenticate through request headers; tokens never
        // go into the URL.
        let asset = AVURLAsset(url: source.url, options: ["AVURLAssetHTTPHeaderFieldsKey": source.headers])
        let item = AVPlayerItem(asset: asset)

        item.externalMetadata = Self.metadata(for: source.media)
        loadArtwork(for: source.media, into: item)

        Log.info("video.source_replace_started", ["itemId": source.media.itemId, "playSessionId": source.playSessionId])
        // Kept for the item's whole life: an item that was ready can still fail.
        itemObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let status = item.status
            let error = item.error

            Task { @MainActor in
                self?.itemStatusChanged(status, source, error)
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

    private func itemStatusChanged(_ status: AVPlayerItem.Status, _ source: PlaybackSource, _ error: (any Error)?) {
        guard source == loadedSource else {
            return
        }

        switch status {
        case .readyToPlay:
            Log.info("video.source_replace_succeeded", ["itemId": source.media.itemId, "resumePositionSeconds": source.media.resumePositionSeconds])
            applySubtitleSelection(source)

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
            currentItemFailed(error)
        default:
            break
        }
    }

    /// Reports the current item's failure once: the status change and the
    /// notification can both fire. Forgetting the source lets the model hand
    /// back an identical one for a retry.
    private func currentItemFailed(_ error: (any Error)?) {
        guard loadedSource != nil else {
            return
        }

        let lastEvent = player.currentItem?.errorLog()?.events.last
        let fallback = String(localized: "Unable to play this video.")

        loadedSource = nil
        playStateForwarding.reset()
        itemObservation = nil
        Log.error("video.item_failed", ["error": error, "errorDomain": lastEvent?.errorDomain, "errorStatusCode": lastEvent?.errorStatusCode])
        model?.playerFailed(error.map { errorMessage($0, fallback: fallback) } ?? fallback, position: position)
    }

    /// HLS lists every text subtitle in its manifest and `AVPlayer` would pick
    /// one by the device's language; the source's choice overrides that.
    /// Burned-in and direct sources have nothing to select. The player's own
    /// menu can still change it.
    private func applySubtitleSelection(_ source: PlaybackSource) {
        subtitleTask?.cancel()

        guard source.playMethod == .transcode, source.selectedSubtitle?.deliveryMethod != SubtitleDeliveryMethod.encode.rawValue, let item = player.currentItem
        else {
            return
        }

        subtitleTask = Task { [weak self] in
            guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible), !Task.isCancelled, self?.player.currentItem === item else {
                return
            }

            let selected = source.selectedSubtitle
            var option: AVMediaSelectionOption?

            if let selected {
                option = await Self.option(for: selected, in: group)

                if option == nil {
                    Log.warn("video.subtitle_option_missing", ["itemId": source.media.itemId, "optionCount": group.options.count])
                }
            }

            guard !Task.isCancelled else {
                return
            }

            item.select(option, in: group)
        }
    }

    /// The title metadata of each option is where Jellyfin's `DisplayTitle`
    /// lands; the choice itself is `subtitleOptionIndex`.
    private static func option(for track: PlaybackTrack, in group: AVMediaSelectionGroup) async -> AVMediaSelectionOption? {
        var candidates: [SubtitleOptionCandidate] = []

        for option in group.options {
            let titles = AVMetadataItem.metadataItems(from: option.commonMetadata, filteredByIdentifier: .commonIdentifierTitle)
            var title: String?

            if let item = titles.first {
                title = try? await item.load(.stringValue)
            }

            candidates.append(SubtitleOptionCandidate(title: title, languageTag: option.extendedLanguageTag))
        }

        return subtitleOptionIndex(for: track, in: candidates).map { group.options[$0] }
    }

    private func startPlaying() {
        playStateForwarding.itemStartedPlaying()
        player.play()
    }

    private func timeControlStatusChanged(_ status: AVPlayer.TimeControlStatus) {
        let isPlaying: Bool

        switch status {
        case .playing: isPlaying = true
        case .paused: isPlaying = false
        default: return
        }

        guard let position, playStateForwarding.accept(isPlaying) else {
            return
        }

        model?.playerPlayingChanged(isPlaying: isPlaying, position: position)
    }
}
