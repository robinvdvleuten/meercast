import AVFoundation
import AVKit
import MeercastKit
import Observation
import SwiftUI
import UIKit

extension View {
    func playerPresentation(media: Binding<CurrentMedia?>, session: ActiveSession, onSignInRequired: @escaping () -> Void) -> some View {
        fullScreenCover(item: media) { initialMedia in
            PlayerScreen(session: session, media: initialMedia, onSignInRequired: onSignInRequired)
                .ignoresSafeArea()
        }
        .preference(key: PlayerIsUpKey.self, value: media.wrappedValue != nil)
    }
}

struct PlayerIsUpKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

private struct PlayerScreen: View {
    let onSignInRequired: () -> Void

    @State private var driver: PlayerDriver
    @State private var playback: PlaybackModel
    @State private var didFinish = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.imageLoader) private var imageLoader

    init(session: ActiveSession, media: CurrentMedia, onSignInRequired: @escaping () -> Void) {
        let driver = PlayerDriver()

        self.onSignInRequired = onSignInRequired
        _driver = State(initialValue: driver)
        _playback = State(initialValue: PlaybackModel(session: session, media: media, engine: driver))
    }

    var body: some View {
        TVPlayerContainer(playback: playback, driver: driver) {
            dismiss()
        }
        .onAppear {
            playback.start()
        }
        .onChange(of: playback.nextMedia) { _, next in
            if let next {
                imageLoader.prefetch([next.landscapeArtworkURL, next.logoURL].compactMap(\.self))
            }
        }
        .onDisappear {
            finish()
        }
    }

    private func finish() {
        guard !didFinish else {
            return
        }

        didFinish = true
        playback.stop()

        if playback.requiresSignIn {
            onSignInRequired()
        }
    }
}

@MainActor
@Observable
private final class PlayerInteractionState {
    var isTransportFocused = false
    var isTrackControlFocused = false
    var isTrackMenuOpen = false

    var isControlsHeld: Bool {
        isTrackControlFocused || isTrackMenuOpen
    }
}

private struct TVPlayerContainer: UIViewControllerRepresentable {
    let playback: PlaybackModel
    let driver: PlayerDriver
    let onClose: () -> Void

    func makeUIViewController(context: Context) -> TVPlayerViewController {
        TVPlayerViewController(playback: playback, driver: driver, onClose: onClose)
    }

    func updateUIViewController(_ controller: TVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: TVPlayerViewController, coordinator: ()) {
        controller.teardown()
    }
}

/// Hosts `driver.player` in an `AVPlayerLayer` with focusable SwiftUI controls
/// over it (`AVPlayerViewController.contentOverlayView` cannot take focus),
/// pauses on background entry, matches display mode via `AVDisplayManager`, and
/// handles remote scrub/Menu gestures that SwiftUI has no hooks for.
final class TVPlayerViewController: UIViewController, UIGestureRecognizerDelegate {
    private let playback: PlaybackModel
    private let driver: PlayerDriver
    private let controlsModel = PlayerControlsModel()
    private let interaction = PlayerInteractionState()
    private let trickplaySheets: TrickplaySheetCache<CGImage>
    private let onClose: () -> Void
    private var controls: UIHostingController<TVPlayerControls>?
    private var holdLeft: UILongPressGestureRecognizer?
    private var holdRight: UILongPressGestureRecognizer?
    private var holdTask: Task<Void, Never>?
    private var displayManager: AVDisplayManager?
    private var currentItemObservation: NSKeyValueObservation?
    private var displayCriteriaTask: Task<Void, Never>?
    private var displayCriteriaItem: ObjectIdentifier?
    private var backgroundObserver: (any NSObjectProtocol)?

    init(playback: PlaybackModel, driver: PlayerDriver, onClose: @escaping () -> Void) {
        self.playback = playback
        self.driver = driver
        self.onClose = onClose

        let client = playback.session.client

        trickplaySheets = TrickplaySheetCache { sheet in
            try await decodedCGImage(await client.trickplaySheet(sheet))
        }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func loadView() {
        let video = PlayerLayerView(backgroundColor: .black, allowsInteraction: true)

        video.playerLayer.player = driver.player
        view = video
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        let controls = UIHostingController(
            rootView: TVPlayerControls(
                playback: playback,
                driver: driver,
                controls: controlsModel,
                interaction: interaction,
                trickplaySheets: trickplaySheets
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

        // A bare `AVPlayerLayer` does not pause automatically when backgrounded.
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

        if isBeingDismissed || isMovingFromParent || parent?.isBeingDismissed == true {
            teardown()
        }
    }

    func teardown() {
        currentItemObservation = nil
        displayCriteriaTask?.cancel()
        displayCriteriaTask = nil
        holdTask?.cancel()
        holdTask = nil
        trickplaySheets.request(nil)
        displayManager?.preferredDisplayCriteria = nil
        displayManager = nil

        if let backgroundObserver {
            NotificationCenter.default.removeObserver(backgroundObserver)
        }

        backgroundObserver = nil
    }

    // MARK: Menu

    /// Recognized in UIKit so the press never falls through to leave the app.
    private func addMenuGesture() {
        let menu = UITapGestureRecognizer(target: self, action: #selector(menuPressed))

        menu.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        view.addGestureRecognizer(menu)
    }

    @objc private func menuPressed() {
        if interaction.isTrackMenuOpen {
            interaction.isTrackMenuOpen = false
            controlsModel.heldChanged(interaction.isControlsHeld, at: .now)
            return
        }

        if controlsModel.menuPressed(isFailed: playback.isFailed, at: .now) {
            onClose()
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
            // Presses only so a thumb resting on the touch surface is not a hold.
            hold.allowedTouchTypes = []
            hold.delegate = self
            view.addGestureRecognizer(hold)

            if press == .leftArrow {
                holdLeft = hold
            } else {
                holdRight = hold
            }
        }
    }

    private var acceptsScrubInput: Bool {
        interaction.isTransportFocused && playback.source != nil
    }

    private func beginScrub() {
        controlsModel.beginScrub(at: driver.currentTime, duration: driver.duration)
        controlsModel.reveal(at: .now)
    }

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
                        try await Task.sleep(for: PlayerControlsModel.holdStepInterval)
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

    /// Swipes require visible controls (a thumb brushing the remote while
    /// watching must not scrub) and must be mostly horizontal so vertical
    /// swipes stay with the focus engine.
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard acceptsScrubInput else {
            return false
        }

        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else {
            return true
        }

        let velocity = pan.velocity(in: view)

        return controlsModel.isVisible(isFailed: playback.isFailed) && abs(velocity.x) > abs(velocity.y)
    }

    // MARK: Display mode matching

    /// Keeps the previous item's display criteria until the new item's load
    /// so consecutive items in the same format do not switch TV modes twice.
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

private struct TVPlayerControls: View {
    let playback: PlaybackModel
    let driver: PlayerDriver
    let controls: PlayerControlsModel
    let interaction: PlayerInteractionState
    let trickplaySheets: TrickplaySheetCache<CGImage>

    @FocusState private var focus: PlayerFocus?

    private var controlsVisible: Bool {
        controls.isVisible(isFailed: playback.isFailed)
    }

    private var barVisible: Bool {
        controlsVisible && playback.source != nil
    }

    private var showsTrackMenu: Bool {
        barVisible && playback.source?.offersTrackChoice == true
    }

    private var isPlayingForControls: Bool {
        driver.isPlaying && playback.source != nil
    }

    private var previewSheet: TrickplaySheet? {
        guard let position = controls.scrubPosition, let trickplay = playback.trickplay else {
            return nil
        }

        return trickplay.sheet(at: position)
    }

    private var preferredFocus: PlayerFocus {
        if playback.isFailed {
            .retry
        } else if playback.skipPrompt != nil {
            .skip
        } else if playback.upNext != nil {
            playback.isInCredits ? .playNow : .upNext
        } else {
            .transport
        }
    }

    private var transportButton: some View {
        // Fade the label instead of the button: the tvOS focus engine never
        // moves focus to a view at opacity 0.
        Button(action: selectPressed) {
            TransportBar(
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
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: Theme.transportSpacing * 2) {
            Spacer(minLength: 0)

            VStack(spacing: Theme.transportSpacing) {
                HStack(alignment: .bottom, spacing: Theme.transportSpacing) {
                    TransportTitle(media: playback.media)
                        .opacity(barVisible ? 1 : 0)

                    Spacer(minLength: 0)

                    PlayerActionsView(playback: playback, focus: $focus)
                        .layoutPriority(1)
                }

                transportButton
            }

            if showsTrackMenu, let source = playback.source {
                HStack {
                    Menu {
                        TrackMenuSections(source: source, playback: playback)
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
            LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .frame(height: Theme.transportScrimHeight)
                .opacity(barVisible ? 1 : 0)
        }
        .defaultFocus($focus, preferredFocus)
        .onChange(of: preferredFocus) { _, preferred in
            if preferred == .retry || !controlsVisible {
                focus = preferred
            }
        }
        .onChange(of: focus, initial: true) { old, new in
            interaction.isTransportFocused = new == .transport
            interaction.isTrackControlFocused = new == .tracks

            // An open SwiftUI Menu moves focus outside this view hierarchy while
            // the trigger row remains mounted; a removed row is not an open menu.
            if new == nil, old == .tracks, showsTrackMenu {
                interaction.isTrackMenuOpen = true
            } else if new != nil {
                interaction.isTrackMenuOpen = false
            } else {
                focus = preferredFocus
            }

            controls.heldChanged(interaction.isControlsHeld, at: .now)
        }
        .onChange(of: showsTrackMenu) { _, shows in
            if !shows {
                if focus == .tracks || interaction.isTrackMenuOpen {
                    focus = .transport
                }

                interaction.isTrackMenuOpen = false
                controls.heldChanged(interaction.isControlsHeld, at: .now)
            }
        }
        .onChange(of: controls.isScrubbing, initial: true) { _, isScrubbing in
            playback.scrubbingChanged(isScrubbing)
        }
        .onChange(of: playback.media.itemId) {
            controls.cancelScrub(at: .now)
        }
        .onChange(of: playback.source == nil) { _, isLoading in
            if isLoading {
                controls.cancelScrub(at: .now)
            }
        }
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
        .task(id: controls.hideDeadline) {
            guard let deadline = controls.hideDeadline else {
                return
            }

            try? await Task.sleep(until: deadline, clock: .continuous)

            if !Task.isCancelled {
                controls.hideIfDue(at: .now)
            }
        }
        .animation(.motionControlFade, value: controlsVisible)
    }

    private var accessibilityPosition: Text {
        let format = TimeFormat(duration: driver.duration)

        return Text("\(format.string(driver.currentTime)) of \(format.string(driver.duration ?? 0))")
    }

    private func selectPressed() {
        if let target = controls.commitScrub(at: .now) {
            driver.seek(to: target)
        } else {
            driver.togglePlayPause()
        }

        controls.reveal(at: .now)
    }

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

    private func skip(forward: Bool) {
        guard playback.source != nil else {
            return
        }

        driver.skip(by: forward ? PlayerControlsModel.skipSeconds : -PlayerControlsModel.skipSeconds)
    }
}
