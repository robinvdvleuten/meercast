import AVFoundation
import MeercastKit
import Observation

/// Owns the one persistent `AVPlayer` for a playback session and adapts it to
/// `MeercastKit.PlayerEngine`: swaps items with `replaceCurrentItem` (never
/// recreating the player, so HLS transcodes do not overlap), seeks to the
/// resume position before playing, applies subtitle and native direct-play
/// track selections, and emits `PlayerEngineEvent` back to `PlaybackModel`.
@MainActor
@Observable
final class PlayerDriver: PlayerEngine {
    @ObservationIgnored let player = AVPlayer()
    @ObservationIgnored var onEvent: (@MainActor (PlayerEngineEvent) -> Void)?

    /// The position at the last UI tick (`PlaybackModel.tickInterval`).
    private(set) var currentTime: Double = 0
    /// The current item's duration at the last UI tick, once known.
    private(set) var duration: Double?
    /// The driver has started the loaded item (after its resume seek) and
    /// the player is playing or waiting to play it, rather than paused.
    /// False while an item loads, even though the player keeps its rate
    /// across `replaceCurrentItem`.
    private(set) var isPlaying = false

    /// `loadedSource`'s item was told to play, after its resume seek.
    @ObservationIgnored private var hasStartedItem = false
    @ObservationIgnored private var timeObservers: [Any] = []
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var itemObservation: NSKeyValueObservation?
    @ObservationIgnored private var endObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var failureObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var subtitleTask: Task<Void, Never>?
    @ObservationIgnored private var loadedSource: PlaybackSource?
    /// Quiet until `loadedSource`'s item is told to play, so buffering flips
    /// and the previous item's end-of-play pause are not reported against it.
    @ObservationIgnored private var playStateForwarding = PlayStateForwarding()

    private var position: Double? {
        let seconds = player.currentTime().seconds

        return seconds.isFinite ? seconds : nil
    }

    private var itemDuration: Double? {
        let seconds = player.currentItem?.duration.seconds

        return seconds?.isFinite == true ? seconds : nil
    }

    init() {
        player.allowsExternalPlayback = false
        attachObservers()
    }

    func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)

        for observer in timeObservers {
            player.removeTimeObserver(observer)
        }

        for observer in [endObserver, failureObserver].compactMap(\.self) {
            NotificationCenter.default.removeObserver(observer)
        }

        subtitleTask?.cancel()
        timeObservers = []
        endObserver = nil
        failureObserver = nil
        observations = []
        itemObservation = nil
        loadedSource = nil
        onEvent = nil
    }

    /// Does nothing until the driver has started the loaded item, so a press
    /// while it loads or seeks to its resume position cannot start it early
    /// or play it without its play state being reported.
    func togglePlayPause() {
        guard hasStartedItem else {
            return
        }

        if player.timeControlStatus == .paused {
            player.play()
        } else {
            player.pause()
        }
    }

    func pause() {
        player.pause()
    }

    /// Moves `currentTime` straight away, so a bar drawn from it does not
    /// jump back until the next tick.
    func seek(to seconds: Double) {
        currentTime = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Moves `seconds` forward (or back, when negative), within the item.
    func skip(by seconds: Double) {
        guard let position else {
            return
        }

        let target = max(0, position + seconds)

        seek(to: itemDuration.map { min(target, $0) } ?? target)
    }

    /// Replaces the player's item with `source`.
    func load(_ source: PlaybackSource) {
        guard source != loadedSource else {
            return
        }

        loadedSource = source
        playStateForwarding.reset()
        hasStartedItem = false
        updateIsPlaying()
        currentTime = source.media.resumePositionSeconds
        duration = nil

        // Direct sources authenticate through request headers; tokens never
        // go into the URL.
        let asset = AVURLAsset(url: source.url, options: ["AVURLAssetHTTPHeaderFieldsKey": source.headers])
        let item = AVPlayerItem(asset: asset)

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

    /// Switches audio natively on a direct-play container when the asset
    /// exposes a matching audible option.
    func selectNativeAudioTrack(_ track: PlaybackTrack) async -> Bool {
        guard let item = player.currentItem, let group = try? await item.asset.loadMediaSelectionGroup(for: .audible) else {
            return false
        }

        guard let option = await Self.option(for: track, in: group), player.currentItem === item else {
            return false
        }

        item.select(option, in: group)
        return true
    }

    /// Switches subtitles natively on a direct-play container (`nil` turns
    /// subtitles off) when the asset exposes a matching legible option.
    func selectNativeSubtitleTrack(_ track: PlaybackTrack?) async -> Bool {
        guard let item = player.currentItem, let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) else {
            return false
        }

        guard player.currentItem === item else {
            return false
        }

        guard let track else {
            item.select(nil, in: group)
            return true
        }

        guard let option = await Self.option(for: track, in: group), player.currentItem === item else {
            return false
        }

        item.select(option, in: group)
        return true
    }

    // MARK: Observers

    private func attachObservers() {
        timeObservers = [
            addTimeObserver(every: PlaybackModel.reportingInterval) { driver, position in
                driver.onEvent?(.reportingTick(position: position))
            },
            addTimeObserver(every: PlaybackModel.tickInterval) { driver, position in
                let duration = driver.itemDuration

                driver.currentTime = position
                driver.duration = duration
                driver.onEvent?(.tick(position: position, duration: duration))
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

                self.onEvent?(.ended(position: self.position ?? 0))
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
        hasStartedItem = false
        updateIsPlaying()
        itemObservation = nil
        Log.error("video.item_failed", ["error": error, "errorDomain": lastEvent?.errorDomain, "errorStatusCode": lastEvent?.errorStatusCode])
        onEvent?(.failed(message: error.map { errorMessage($0, fallback: fallback) } ?? fallback, position: position))
    }

    /// HLS lists every text subtitle in its manifest and `AVPlayer` would pick
    /// one by the device's language; the source's choice overrides that.
    /// Burned-in and direct sources have nothing to select up front.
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

    /// Extracts each option's title metadata and language tag, delegating
    /// matching to `mediaOptionIndex`.
    private static func option(for track: PlaybackTrack, in group: AVMediaSelectionGroup) async -> AVMediaSelectionOption? {
        var candidates: [MediaOptionCandidate] = []

        for option in group.options {
            let titles = AVMetadataItem.metadataItems(from: option.commonMetadata, filteredByIdentifier: .commonIdentifierTitle)
            var title: String?

            if let item = titles.first {
                title = try? await item.load(.stringValue)
            }

            candidates.append(MediaOptionCandidate(title: title, languageTag: option.extendedLanguageTag))
        }

        return mediaOptionIndex(for: track, in: candidates).map { group.options[$0] }
    }

    private func startPlaying() {
        playStateForwarding.itemStartedPlaying()
        hasStartedItem = true
        player.play()
        updateIsPlaying()
    }

    private func updateIsPlaying() {
        let isPlaying = hasStartedItem && player.timeControlStatus != .paused

        if self.isPlaying != isPlaying {
            self.isPlaying = isPlaying
        }
    }

    private func timeControlStatusChanged(_ status: AVPlayer.TimeControlStatus) {
        updateIsPlaying()

        let isPlaying: Bool

        switch status {
        case .playing: isPlaying = true
        case .paused: isPlaying = false
        default: return
        }

        guard let position, playStateForwarding.accept(isPlaying) else {
            return
        }

        onEvent?(.playingChanged(isPlaying: isPlaying, position: position))
    }
}
