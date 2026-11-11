#if os(tvOS)
    import AVFoundation
    import AVKit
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
    final class TVPlayerViewController: UIViewController {
        private let playback: PlaybackModel
        private let driver: PlayerDriver
        private let onDismissed: () -> Void
        private var controls: UIHostingController<TVPlayerControls>?
        private var displayManager: AVDisplayManager?
        private var currentItemObservation: NSKeyValueObservation?
        private var displayCriteriaTask: Task<Void, Never>?
        private var displayCriteriaItem: ObjectIdentifier?
        private var backgroundObserver: (any NSObjectProtocol)?

        init(playback: PlaybackModel, driver: PlayerDriver, onDismissed: @escaping () -> Void) {
            self.playback = playback
            self.driver = driver
            self.onDismissed = onDismissed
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
                rootView: TVPlayerControls(playback: playback, driver: driver) { [weak self] in
                    self?.dismiss(animated: true)
                }
            )

            controls.view.backgroundColor = .clear
            controls.view.frame = view.bounds
            controls.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addChild(controls)
            view.addSubview(controls.view)
            controls.didMove(toParent: self)
            self.controls = controls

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
            displayManager?.preferredDisplayCriteria = nil

            if let backgroundObserver {
                NotificationCenter.default.removeObserver(backgroundObserver)
            }

            backgroundObserver = nil
            onDismissed()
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

    /// Everything over the video: loading and failure, the play state, and
    /// Meercast's buttons. Skip and Up Next show whether or not the controls
    /// do, and take focus when they appear while the controls are hidden, so
    /// one Select runs them. With no button on screen the video itself is
    /// focused, and Select plays or pauses.
    struct TVPlayerControls: View {
        static let autoHideDelay: Duration = .seconds(5)

        let playback: PlaybackModel
        let driver: PlayerDriver
        let dismiss: () -> Void

        @FocusState private var focus: PlayerFocus?
        /// The controls were shown by input and have not timed out. Paused
        /// or failed playback shows them regardless.
        @State private var isShown = true
        /// Bumped by every press, restarting the auto-hide countdown.
        @State private var inputCount = 0

        private var isFailed: Bool {
            if case .failed = playback.state { true } else { false }
        }

        private var controlsVisible: Bool {
            isShown || !driver.isPlaying || isFailed
        }

        private var hasActions: Bool {
            isFailed || playback.skipPrompt != nil || playback.upNext != nil
        }

        /// The next logical action: Try Again, then Skip, then Up Next, else
        /// the video.
        private var preferredFocus: PlayerFocus {
            if isFailed {
                .retry
            } else if playback.skipPrompt != nil {
                .skip
            } else if playback.upNext != nil {
                playback.isInCredits ? .playNow : .upNext
            } else {
                .surface
            }
        }

        var body: some View {
            ZStack {
                // Only focusable while no button is shown, so it never
                // competes with them in the focus engine.
                if !hasActions {
                    Button(action: selectPressed) {
                        Color.clear
                    }
                    .buttonStyle(SurfaceButtonStyle())
                    .focused($focus, equals: .surface)
                    .accessibilityLabel(driver.isPlaying ? Text("Pause") : Text("Play"))
                }

                PlayerStatusView(playback: playback)

                if controlsVisible, playback.source != nil {
                    playState
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .transition(.opacity)
                }

                PlayerActionsView(playback: playback, driver: driver, focus: $focus)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
            .defaultFocus($focus, preferredFocus)
            .onChange(of: preferredFocus) { _, preferred in
                if !controlsVisible {
                    focus = preferred
                }
            }
            .onPlayPauseCommand {
                reveal()
                driver.togglePlayPause()
            }
            .onMoveCommand { _ in
                reveal()
            }
            .onExitCommand(perform: exitPressed)
            .task(id: AutoHide(isShown: isShown, isPlaying: driver.isPlaying, inputCount: inputCount)) {
                guard isShown, driver.isPlaying else {
                    return
                }

                try? await Task.sleep(for: Self.autoHideDelay)

                if !Task.isCancelled {
                    isShown = false
                }
            }
            .animation(.easeInOut(duration: 0.25), value: controlsVisible)
        }

        /// Where the transport bar will go; for now, whether it plays.
        private var playState: some View {
            Image(systemName: driver.isPlaying ? "play.fill" : "pause.fill")
                .font(.title2)
                .foregroundStyle(.white)
                .frame(width: 80, height: 80)
                .background(.ultraThinMaterial, in: .circle)
                .accessibilityHidden(true)
        }

        private func reveal() {
            isShown = true
            inputCount += 1
        }

        private func selectPressed() {
            reveal()
            driver.togglePlayPause()
        }

        /// Menu hides controls that can hide, and otherwise closes the player.
        private func exitPressed() {
            if isShown, driver.isPlaying, !isFailed {
                isShown = false
            } else {
                dismiss()
            }
        }

        private struct AutoHide: Hashable {
            var isShown: Bool
            var isPlaying: Bool
            var inputCount: Int
        }
    }

    /// The video as a button: no platter and no focus effect, because it is
    /// the whole screen.
    private struct SurfaceButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(.rect)
        }
    }
#endif
