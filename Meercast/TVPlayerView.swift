#if os(tvOS)
    import AVFoundation
    import AVKit
    import ImageIO
    import MeercastKit
    import SwiftUI
    import UIKit

    /// The Apple TV player: the driver's `AVPlayer` in an `AVPlayerLayer`, with
    /// Meercast's own focusable controls over it. `AVPlayerViewController`
    /// cannot host focusable views over the video, which the Up Next card is.
    /// It also does here what the system player did on its own: pausing when
    /// the app leaves the foreground, and asking the TV to match the video's
    /// frame rate and dynamic range. `onDismissed` runs once it is gone,
    /// whatever dismissed it.
    ///
    /// Scrub input SwiftUI has no hook for is recognized here: a swipe on the
    /// touch surface, and holding left or right on the clickpad. Both only
    /// while the transport bar is focused, so they never take a swipe or
    /// press the focus engine needs to move between buttons.
    final class TVPlayerViewController: UIViewController, UIGestureRecognizerDelegate {
        /// How often a held direction steps the scrub.
        private static let holdStepInterval: Duration = .milliseconds(200)

        private let playback: PlaybackModel
        private let driver: PlayerDriver
        private let controlsModel = PlayerControlsModel()
        /// Scrub preview sheets, kept for as long as this screen.
        private let trickplaySheets: TrickplaySheetCache<CGImage>
        private let onDismissed: () -> Void
        private var controls: UIHostingController<TVPlayerControls>?
        private var isTransportFocused = false
        /// As last told by the controls: the Audio and Subtitles menu is open.
        private var isTrackMenuOpen = false
        private var holdLeft: UILongPressGestureRecognizer?
        private var holdRight: UILongPressGestureRecognizer?
        private var holdTask: Task<Void, Never>?
        private var displayManager: AVDisplayManager?
        private var currentItemObservation: NSKeyValueObservation?
        private var displayCriteriaTask: Task<Void, Never>?
        private var displayCriteriaItem: ObjectIdentifier?
        private var backgroundObserver: (any NSObjectProtocol)?

        init(playback: PlaybackModel, driver: PlayerDriver, onDismissed: @escaping () -> Void) {
            self.playback = playback
            self.driver = driver
            self.onDismissed = onDismissed

            let client = playback.session.client

            trickplaySheets = TrickplaySheetCache { sheet in
                try await decodedTrickplaySheet(await client.trickplaySheet(sheet))
            }
            super.init(nibName: nil, bundle: nil)
            modalPresentationStyle = .fullScreen
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            nil
        }

        override func loadView() {
            let video = PlayerLayerView()

            video.backgroundColor = .black
            video.playerLayer.player = driver.player
            video.playerLayer.videoGravity = .resizeAspect
            view = video
        }

        override func viewDidLoad() {
            super.viewDidLoad()

            let controls = UIHostingController(
                rootView: TVPlayerControls(
                    playback: playback,
                    driver: driver,
                    controls: controlsModel,
                    trickplaySheets: trickplaySheets,
                    transportFocusChanged: { [weak self] isFocused in
                        self?.isTransportFocused = isFocused
                    },
                    trackMenuOpenChanged: { [weak self] isOpen in
                        self?.isTrackMenuOpen = isOpen
                    }
                )
            )

            controls.view.backgroundColor = .clear
            controls.view.frame = view.bounds
            controls.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addChild(controls)
            view.addSubview(controls.view)
            controls.didMove(toParent: self)
            self.controls = controls
            addScrubGestures()
            addMenuGesture()

            // With a bare player layer, the `.playback` audio session and the
            // `audio` background mode would keep the sound going after Home.
            // It stays paused on return.
            backgroundObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.driver.pause()
                }
            }
        }

        override var preferredFocusEnvironments: [any UIFocusEnvironment] {
            controls.map { [$0] } ?? []
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)

            guard displayManager == nil else {
                return
            }

            displayManager = view.window?.avDisplayManager
            currentItemObservation = driver.player.observe(\.currentItem, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor in
                    self?.currentItemChanged()
                }
            }
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)

            guard isBeingDismissed else {
                return
            }

            currentItemObservation = nil
            displayCriteriaTask?.cancel()
            holdTask?.cancel()
            // A dismissal mid-scrub must not keep a sheet downloading and decoding.
            trickplaySheets.request(nil)
            displayManager?.preferredDisplayCriteria = nil

            if let backgroundObserver {
                NotificationCenter.default.removeObserver(backgroundObserver)
            }

            backgroundObserver = nil
            onDismissed()
        }

        // MARK: Menu

        /// Menu is recognized here, not with `onExitCommand` on the controls,
        /// whose action never ran in the hosting controller on tvOS 26. A
        /// recognizer for the press also keeps the system from handling it.
        private func addMenuGesture() {
            let menu = UITapGestureRecognizer(target: self, action: #selector(menuPressed))

            menu.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
            view.addGestureRecognizer(menu)
        }

        /// Cancels a scrub, else hides controls that can hide, else closes.
        /// A press that reaches us while the track menu seems open is
        /// swallowed once (the menu closes itself), never more, so the next
        /// press always hides the controls or closes the player.
        @objc private func menuPressed() {
            if isTrackMenuOpen {
                isTrackMenuOpen = false
                return
            }

            let isFailed = if case .failed = playback.state { true } else { false }

            if controlsModel.menuPressed(isFailed: isFailed, at: .now) {
                dismiss(animated: true)
            }
        }

        // MARK: Scrubbing

        private func addScrubGestures() {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))

            pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
            pan.delegate = self
            view.addGestureRecognizer(pan)

            for press in [UIPress.PressType.leftArrow, .rightArrow] {
                let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))

                hold.allowedPressTypes = [NSNumber(value: press.rawValue)]
                // Presses only: a thumb resting on the touch surface is not a hold.
                hold.allowedTouchTypes = []
                // Clicks are not delayed, so a click skips 10 s at once; a
                // press that turns into a hold scrubs from where that skip
                // landed, because `seek(to:)` already moved `currentTime`.
                hold.delegate = self
                view.addGestureRecognizer(hold)

                if press == .leftArrow {
                    holdLeft = hold
                } else {
                    holdRight = hold
                }
            }
        }

        private var controlsVisible: Bool {
            let isFailed = if case .failed = playback.state { true } else { false }

            return controlsModel.isVisible(isFailed: isFailed)
        }

        /// Scrub input needs the bar focused and a ready item to move through.
        private var acceptsScrubInput: Bool {
            isTransportFocused && playback.source != nil
        }

        private func beginScrub() {
            controlsModel.beginScrub(at: driver.currentTime, duration: driver.duration)
            controlsModel.reveal(at: .now)
        }

        /// A swipe moves the pending position by its share of the screen's
        /// width, which stands for the whole touch surface.
        @objc private func panned(_ pan: UIPanGestureRecognizer) {
            switch pan.state {
            case .began:
                beginScrub()
            case .changed:
                let dx = pan.translation(in: view).x

                pan.setTranslation(.zero, in: view)
                controlsModel.moveScrub(byFraction: dx / max(view.bounds.width, 1))
                controlsModel.reveal(at: .now)
            default:
                break
            }
        }

        @objc private func held(_ hold: UILongPressGestureRecognizer) {
            switch hold.state {
            case .began:
                let forward = hold === holdRight

                beginScrub()
                controlsModel.stepScrub(forward: forward, at: .now)
                holdTask?.cancel()
                holdTask = Task { [weak self] in
                    while !Task.isCancelled {
                        do {
                            try await Task.sleep(for: Self.holdStepInterval)
                        } catch {
                            return
                        }

                        guard let self else {
                            return
                        }

                        self.controlsModel.stepScrub(forward: forward, at: .now)
                        self.controlsModel.reveal(at: .now)
                    }
                }
            case .ended, .cancelled, .failed:
                holdTask?.cancel()
                holdTask = nil
            default:
                break
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive press: UIPress) -> Bool {
            acceptsScrubInput
        }

        /// Holds need the bar focused and a ready item; swipes also need it on screen (a
        /// thumb brushing the remote while watching is not a scrub) and must
        /// be mostly horizontal, leaving up and down to the focus engine.
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard acceptsScrubInput else {
                return false
            }

            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else {
                return true
            }

            let velocity = pan.velocity(in: view)

            return controlsVisible && abs(velocity.x) > abs(velocity.y)
        }

        // MARK: Display mode matching

        /// Asks the TV for the new item's frame rate and dynamic range. The
        /// previous item's criteria stay until the new ones are known, so
        /// consecutive items with the same format do not switch modes twice;
        /// no item means back to the TV's default mode.
        private func currentItemChanged() {
            let item = driver.player.currentItem
            let id = item.map(ObjectIdentifier.init)

            guard id != displayCriteriaItem else {
                return
            }

            displayCriteriaItem = id
            displayCriteriaTask?.cancel()

            guard let item else {
                displayManager?.preferredDisplayCriteria = nil
                return
            }

            let asset = item.asset

            displayCriteriaTask = Task { [weak self] in
                let criteria: AVDisplayCriteria?

                do {
                    criteria = try await asset.load(.preferredDisplayCriteria)
                } catch {
                    Log.warn("video.display_criteria_unavailable", ["error": error])
                    criteria = nil
                }

                guard !Task.isCancelled, let self, self.displayCriteriaItem == id else {
                    return
                }

                self.displayManager?.preferredDisplayCriteria = criteria
            }
        }
    }

    /// Shows the player's video, aspect-fit, with the subtitles `AVPlayerLayer`
    /// renders itself.
    private final class PlayerLayerView: UIView {
        override static var layerClass: AnyClass {
            AVPlayerLayer.self
        }

        var playerLayer: AVPlayerLayer {
            // `layerClass` makes it one.
            layer as! AVPlayerLayer
        }
    }

    private struct UndecodableTrickplaySheet: Error {}

    /// Decodes a sheet's JPEG up front, so cropping one thumbnail out of it
    /// while scrubbing is cheap. A nonisolated async function, so the decode
    /// runs off the main actor.
    private func decodedTrickplaySheet(_ data: Data) async throws -> CGImage {
        guard
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else {
            throw UndecodableTrickplaySheet()
        }

        return image
    }

    /// Everything over the video: loading and failure, Meercast's buttons,
    /// and the transport bar. Skip and Up Next show whether or not the bar
    /// does, and take focus when they appear while it is hidden, so one
    /// Select runs them. The bar stays focusable while hidden, so the remote
    /// always has a target: Select plays or pauses, left and right skip.
    struct TVPlayerControls: View {
        let playback: PlaybackModel
        let driver: PlayerDriver
        let controls: PlayerControlsModel
        let trickplaySheets: TrickplaySheetCache<CGImage>
        /// Tells the controller when its scrub gestures may act.
        let transportFocusChanged: (Bool) -> Void
        /// Tells the controller, which takes Menu, when the track menu opens.
        let trackMenuOpenChanged: (Bool) -> Void

        @FocusState private var focus: PlayerFocus?
        /// Focus left the Audio and Subtitles control for its menu, which is
        /// outside these views, while the control was still on screen. Only
        /// so the controls do not hide under the menu, never the model.
        @State private var isTrackMenuOpen = false

        private var isFailed: Bool {
            if case .failed = playback.state { true } else { false }
        }

        private var controlsVisible: Bool {
            controls.isVisible(isFailed: isFailed)
        }

        /// The bar and its scrim only show once there is an item to show:
        /// not under "Starting playback..." or between items.
        private var barVisible: Bool {
            controlsVisible && playback.source != nil
        }

        private var showsTrackMenu: Bool {
            barVisible && playback.source?.offersTrackChoice == true
        }

        /// Playing as far as the controls care: an item is ready and the
        /// driver has started it. Not while the next one loads, when the
        /// player may still report a rate.
        private var isPlayingForControls: Bool {
            driver.isPlaying && playback.source != nil
        }

        /// The sheet the scrub preview shows from; `nil` when not scrubbing or
        /// without trickplay.
        private var previewSheet: TrickplaySheet? {
            guard let position = controls.scrubPosition, let trickplay = playback.trickplay else {
                return nil
            }

            return trickplay.sheet(trickplay.tile(at: position).sheetIndex)
        }

        /// The next logical action: Try Again, then Skip, then Up Next, else
        /// the bar.
        private var preferredFocus: PlayerFocus {
            if isFailed {
                .retry
            } else if playback.skipPrompt != nil {
                .skip
            } else if playback.upNext != nil {
                playback.isInCredits ? .playNow : .upNext
            } else {
                .transport
            }
        }

        var body: some View {
            VStack(alignment: .trailing, spacing: Theme.transportSpacing * 2) {
                Spacer(minLength: 0)

                PlayerActionsView(playback: playback, driver: driver, focus: $focus)

                // Hidden inside its label: the focus engine never moves focus
                // to a view at opacity 0, so a hidden button could keep focus
                // but not take it back after another button went away.
                Button(action: selectPressed) {
                    TransportBar(
                        media: playback.media,
                        trickplay: playback.trickplay,
                        driver: driver,
                        controls: controls,
                        trickplaySheets: trickplaySheets
                    )
                    .opacity(barVisible ? 1 : 0)
                }
                .buttonStyle(SelfFocusedButtonStyle())
                .focused($focus, equals: .transport)
                .accessibilityLabel("Playback position")
                .accessibilityValue(accessibilityPosition)
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: skip(forward: true)
                    case .decrement: skip(forward: false)
                    @unknown default: break
                    }
                }

                if showsTrackMenu, let source = playback.source {
                    HStack {
                        Menu {
                            TrackMenuSections(source: source, driver: driver)
                        } label: {
                            ActionLabel(title: "Audio and Subtitles", systemImage: "text.bubble")
                        }
                        .menuStyle(.button)
                        .secondaryActionStyle()
                        .focused($focus, equals: .tracks)

                        Spacer(minLength: 0)
                    }
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                PlayerStatusView(playback: playback)
            }
            .background(alignment: .bottom) {
                // Keeps the title and times readable over any picture.
                // Out of the safe area first, so the frame's height counts
                // from the screen's bottom edge, not the safe area's.
                LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                    .frame(height: Theme.transportScrimHeight)
                    .opacity(barVisible ? 1 : 0)
            }
            .defaultFocus($focus, preferredFocus)
            // Try Again takes focus whenever playback fails, because the
            // failure keeps the controls up; Skip and Up Next only while the
            // controls are hidden, so they never pull focus off the bar or
            // the track control the user is on.
            .onChange(of: preferredFocus) { _, preferred in
                if preferred == .retry || !controlsVisible {
                    focus = preferred
                }
            }
            .onChange(of: focus, initial: true) { old, new in
                transportFocusChanged(new == .transport)

                // Only an open menu takes focus away from a control that is
                // still on screen; a row that just went away (hidden
                // controls, a reload) is not a menu.
                if new == nil, old == .tracks, showsTrackMenu {
                    isTrackMenuOpen = true
                } else if new != nil {
                    isTrackMenuOpen = false
                } else {
                    // The focused button went away (Up Next advanced, Skip
                    // or Try Again ended) and the engine found no successor:
                    // without focus the remote reaches nothing.
                    focus = preferredFocus
                }

                updateHeld()
            }
            .onChange(of: showsTrackMenu) { _, shows in
                if !shows {
                    isTrackMenuOpen = false
                    updateHeld()
                }
            }
            .onChange(of: controls.isScrubbing, initial: true) { _, isScrubbing in
                playback.scrubbingChanged(isScrubbing)
            }
            // A pending position belongs to the item it was picked in.
            .onChange(of: playback.media.itemId) {
                controls.cancelScrub(at: .now)
            }
            .onChange(of: playback.source == nil) { _, isLoading in
                guard isLoading else {
                    return
                }

                controls.cancelScrub(at: .now)

                // A track switch reloads the source, which removes the
                // Audio and Subtitles row; the bar keeps focus meanwhile.
                if focus == .tracks || isTrackMenuOpen {
                    focus = .transport
                }
            }
            // Only the sheet the scrub is in is fetched; moving off it or
            // ending the scrub cancels its load.
            .onChange(of: previewSheet, initial: true) { _, sheet in
                trickplaySheets.request(sheet)
            }
            .onChange(of: isPlayingForControls, initial: true) { _, isPlaying in
                controls.playingChanged(isPlaying, at: .now)
            }
            .onAppear {
                controls.reveal(at: .now)
            }
            .onPlayPauseCommand(perform: selectPressed)
            .onMoveCommand(perform: movePressed)
            // Menu hid the controls from the track control: its row goes
            // away, so focus moves to the bar first and the row's
            // disappearance is never taken for an open menu.
            .onChange(of: controls.isShown) { _, isShown in
                if !isShown, focus == .tracks {
                    focus = .transport
                }
            }
            .task(id: controls.hideDeadline) {
                guard let deadline = controls.hideDeadline else {
                    return
                }

                try? await Task.sleep(until: deadline, clock: .continuous)

                if !Task.isCancelled {
                    controls.hideIfDue(at: .now)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: controlsVisible)
        }

        private var accessibilityPosition: Text {
            let format = TimeFormat(duration: driver.duration)

            return Text("\(format.string(driver.currentTime)) of \(format.string(driver.duration ?? 0))")
        }

        /// The controls must not hide under the track control or its menu.
        private func updateHeld() {
            controls.heldChanged(focus == .tracks || isTrackMenuOpen, at: .now)
            trackMenuOpenChanged(isTrackMenuOpen)
        }

        /// Select and Play/Pause: end a scrub at its position, else play or pause.
        private func selectPressed() {
            if let target = controls.commitScrub(at: .now) {
                driver.seek(to: target)
            } else {
                driver.togglePlayPause()
            }

            controls.reveal(at: .now)
        }

        /// Left and right step a scrub, or skip 10 s with the bar focused or
        /// hidden. Any direction shows the controls.
        private func movePressed(_ direction: MoveCommandDirection) {
            let forward: Bool

            switch direction {
            case .left: forward = false
            case .right: forward = true
            default:
                controls.reveal(at: .now)
                return
            }

            if controls.isScrubbing {
                controls.stepScrub(forward: forward, at: .now)
            } else if focus == .transport || !controlsVisible {
                skip(forward: forward)
            }

            controls.reveal(at: .now)
        }

        /// 10 s either way, only once an item is ready to move through.
        private func skip(forward: Bool) {
            guard playback.source != nil else {
                return
            }

            driver.skip(by: forward ? PlayerControlsModel.skipSeconds : -PlayerControlsModel.skipSeconds)
        }
    }

    /// The item's title art or name, its episode line, and a progress bar
    /// between the elapsed and remaining time, at the pending position while
    /// scrubbing, with the preview thumbnail above it when there is trickplay.
    /// The glyph is what Select does: pause while playing, play while paused.
    private struct TransportBar: View {
        nonisolated private static let space = "transportBar"

        let media: CurrentMedia
        let trickplay: TrickplayManifest?
        let driver: PlayerDriver
        let controls: PlayerControlsModel
        let trickplaySheets: TrickplaySheetCache<CGImage>

        @Environment(\.isFocused) private var isFocused
        /// Where the track is in the bar, and the bar's width: the preview
        /// follows the track's position but stays inside the bar.
        @State private var trackFrame = CGRect.zero
        @State private var barWidth: CGFloat = 0

        var body: some View {
            let position = controls.scrubPosition ?? driver.currentTime
            let format = TimeFormat(duration: driver.duration)

            VStack(alignment: .leading, spacing: Theme.transportSpacing) {
                title

                if let episodeLine = media.episodeLine {
                    Text(episodeLine)
                        .font(Theme.episodeFont)
                        .lineLimit(1)
                }

                HStack(spacing: Theme.transportSpacing) {
                    Image(systemName: glyph)
                        .font(.title3)
                        .frame(width: 44)

                    Text(format.string(position))

                    track(position: position)
                        .onGeometryChange(for: CGRect.self) { geometry in
                            geometry.frame(in: .named(Self.space))
                        } action: { frame in
                            trackFrame = frame
                        }

                    if let duration = driver.duration {
                        Text("-\(format.string(max(0, duration - position)))")
                    }
                }
                .font(.callout.monospacedDigit())
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
            .coordinateSpace(.named(Self.space))
            .onGeometryChange(for: CGFloat.self) { geometry in
                geometry.size.width
            } action: { width in
                barWidth = width
            }
            .overlay(alignment: .topLeading) {
                if let scrubPosition = controls.scrubPosition, let trickplay {
                    preview(trickplay, at: scrubPosition, time: format.string(scrubPosition))
                }
            }
            .animation(.easeOut(duration: 0.15), value: isFocused)
        }

        /// Centred over the pending position, just above the track; a
        /// failed sheet shows none.
        @ViewBuilder
        private func preview(_ trickplay: TrickplayManifest, at position: Double, time: String) -> some View {
            let tile = trickplay.tile(at: position)
            let sheet = trickplay.sheet(tile.sheetIndex)
            let width = Theme.scrubPreviewWidth
            let height = width * CGFloat(tile.height) / CGFloat(tile.width)
            let center = trackFrame.minX + trackFrame.width * fraction(position)

            if !trickplaySheets.hasFailed(sheet) {
                ScrubPreview(
                    thumbnail: trickplaySheets.sheet(sheet)?.cropping(
                        to: CGRect(x: tile.x, y: tile.y, width: tile.width, height: tile.height)
                    ),
                    time: time
                )
                .frame(width: width, height: height)
                .offset(
                    x: max(0, min(center - width / 2, barWidth - width)),
                    y: trackFrame.minY - height - Theme.transportSpacing
                )
            }
        }

        private var glyph: String {
            if controls.isScrubbing {
                "arrow.left.and.right"
            } else {
                driver.isPlaying ? "pause.fill" : "play.fill"
            }
        }

        @ViewBuilder
        private var title: some View {
            if let logoURL = media.logoURL {
                ArtworkImage(url: logoURL, contentMode: .fit) {
                    headline
                }
                .frame(maxWidth: Theme.transportLogoMaxWidth, alignment: .bottomLeading)
                .frame(height: Theme.transportLogoHeight, alignment: .bottomLeading)
                .accessibilityLabel(media.headline)
            } else {
                headline
            }
        }

        private var headline: some View {
            Text(media.headline)
                .font(.title2.bold())
                .lineLimit(1)
        }

        /// White while focused, so the bar reads as the remote's target; the
        /// played part in the accent, and the pending part while scrubbing.
        private func track(position: Double) -> some View {
            let height = isFocused ? Theme.transportFocusedTrackHeight : Theme.transportTrackHeight

            return GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(isFocused ? 0.45 : 0.3))

                    Capsule()
                        .fill(controls.isScrubbing ? Color.white : Color.accentColor)
                        .frame(width: geometry.size.width * fraction(position))
                }
            }
            .frame(height: height)
        }

        private func fraction(_ position: Double) -> Double {
            guard let duration = driver.duration, duration > 0 else {
                return 0
            }

            return min(1, max(0, position / duration))
        }
    }

    /// One scrub thumbnail with the pending time on it, or a plain frame
    /// while its sheet loads.
    private struct ScrubPreview: View {
        let thumbnail: CGImage?
        let time: String

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Theme.scrubPreviewCornerRadius)

            ZStack(alignment: .bottom) {
                if let thumbnail {
                    Image(decorative: thumbnail, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Rectangle()
                        .fill(.black.opacity(0.6))
                }

                Text(time)
                    .font(.callout.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(8)
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.8), lineWidth: 2))
            .shadow(color: .black.opacity(0.5), radius: 12)
        }
    }

    /// Times as the system formats durations: minutes and seconds, with
    /// hours once the item is an hour or longer.
    private struct TimeFormat {
        let duration: Double?

        func string(_ seconds: Double) -> String {
            let pattern: Duration.TimeFormatStyle.Pattern = (duration ?? 0) >= 3600 ? .hourMinuteSecond : .minuteSecond

            return Duration.seconds(max(0, seconds.isFinite ? seconds : 0)).formatted(.time(pattern: pattern))
        }
    }
#endif
