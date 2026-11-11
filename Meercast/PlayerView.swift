import AVKit
import MeercastKit
import Observation
import SwiftUI

extension View {
    /// Presents the system player for `media` while it is non-nil. The
    /// player is presented modally so it keeps its native chrome: the close
    /// button and swipe-down on iPhone and iPad, the Menu button on tvOS.
    /// `onSignInRequired` runs after dismissal when the server rejected the
    /// user's token during playback.
    func playerPresentation(media: Binding<CurrentMedia?>, session: ActiveSession, onSignInRequired: @escaping () -> Void) -> some View {
        background(PlayerPresenter(media: media, session: session, onSignInRequired: onSignInRequired))
    }
}

private struct PlayerPresenter: UIViewControllerRepresentable {
    @Binding var media: CurrentMedia?
    let session: ActiveSession
    let onSignInRequired: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context: Context) -> UIViewController {
        UIViewController()
    }

    func updateUIViewController(_ host: UIViewController, context: Context) {
        guard let media, context.coordinator.playback == nil else {
            return
        }

        let binding = $media
        let coordinator = context.coordinator
        let onSignInRequired = onSignInRequired

        coordinator.playback = PlaybackPresentation(session: session, media: media) { requiresSignIn in
            coordinator.playback = nil
            binding.wrappedValue = nil

            if requiresSignIn {
                onSignInRequired()
            }
        }

        // Present once the update pass is over and the host is in a window.
        DispatchQueue.main.async {
            coordinator.playback?.present(from: host)
        }
    }

    @MainActor
    final class Coordinator {
        var playback: PlaybackPresentation?
    }
}

/// One playback session: the model, the driver with its single `AVPlayer`,
/// and the system player controller with Meercast's overlays.
@MainActor
final class PlaybackPresentation: NSObject, AVPlayerViewControllerDelegate {
    private let playback: PlaybackModel
    private let driver = PlayerDriver()
    private let playerViewController = AVPlayerViewController()
    private let onDismiss: (_ requiresSignIn: Bool) -> Void
    private var isFinished = false
    #if os(iOS)
        private let trackButton = TrackButtonVisibility()
    #endif

    init(session: ActiveSession, media: CurrentMedia, onDismiss: @escaping (_ requiresSignIn: Bool) -> Void) {
        playback = PlaybackModel(session: session, media: media)
        self.onDismiss = onDismiss
        super.init()
    }

    func present(from host: UIViewController) {
        playerViewController.player = driver.player
        playerViewController.delegate = self
        #if os(iOS)
            playerViewController.modalPresentationStyle = .fullScreen
            playerViewController.allowsPictureInPicturePlayback = false
            playerViewController.updatesNowPlayingInfoCenter = false
        #else
            // The Audio and Subtitles menu owns subtitles. AVKit's own menu cannot
            // tell which one the driver selected, so it would show them as off.
            playerViewController.allowedSubtitleOptionLanguages = []
        #endif

        addOverlays()
        driver.attach(playback)
        playback.start()
        track { [weak self] in
            guard let self else {
                return
            }

            driver.load(playback.source)
        }
        #if os(tvOS)
            track { [weak self] in
                self?.updateContextualActions()
            }
            track { [weak self] in
                self?.updateTransportBarItems()
            }
        #endif

        host.present(playerViewController, animated: true)
    }

    // MARK: Dismissal

    #if os(iOS)
        nonisolated func playerViewController(
            _ playerViewController: AVPlayerViewController,
            willEndFullScreenPresentationWithAnimationCoordinator coordinator: any UIViewControllerTransitionCoordinator
        ) {
            MainActor.assumeIsolated {
                // A swipe-down can be cancelled half way.
                _ = coordinator.animate(alongsideTransition: nil) { [weak self] context in
                    guard !context.isCancelled else {
                        return
                    }

                    MainActor.assumeIsolated {
                        guard let self else {
                            return
                        }

                        self.finish()
                    }
                }
            }
        }
    #else
        nonisolated func playerViewControllerDidEndDismissalTransition(_ playerViewController: AVPlayerViewController) {
            MainActor.assumeIsolated {
                finish()
            }
        }
    #endif

    private func finish() {
        guard !isFinished else {
            return
        }

        isFinished = true
        driver.detach()
        onDismiss(playback.requiresSignIn)
    }

    // MARK: Overlays

    private func addOverlays() {
        // Loading and error states, and the Up Next tile on tvOS, sit between
        // the video and the controls, and never take touches or focus.
        let status = UIHostingController(rootView: PlayerContentOverlay(playback: playback))

        status.view.backgroundColor = .clear
        status.view.isUserInteractionEnabled = false
        status.view.frame = playerViewController.contentOverlayView?.bounds ?? .zero
        status.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        playerViewController.addChild(status)
        playerViewController.contentOverlayView?.addSubview(status.view)
        status.didMove(toParent: playerViewController)

        #if os(iOS)
            // Skip and Up Next stay visible whatever the controls do, sized
            // to their content so the rest of the screen keeps its gestures,
            // and placed above the scrubber and its trailing buttons.
            let actions = UIHostingController(rootView: PlayerActionsView(playback: playback, driver: driver, trackButton: trackButton))

            actions.sizingOptions = .intrinsicContentSize
            actions.view.backgroundColor = .clear
            actions.view.translatesAutoresizingMaskIntoConstraints = false
            playerViewController.addChild(actions)
            playerViewController.view.addSubview(actions.view)
            NSLayoutConstraint.activate([
                actions.view.trailingAnchor.constraint(equalTo: playerViewController.view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
                actions.view.bottomAnchor.constraint(equalTo: playerViewController.view.safeAreaLayoutGuide.bottomAnchor, constant: -132),
            ])
            actions.didMove(toParent: playerViewController)

            // AVKit has no hook for custom controls on iOS and does not say
            // when its own appear, so the track button follows the same cue:
            // a tap shows it for a while.
            let tap = UITapGestureRecognizer(target: self, action: #selector(playerTapped))

            tap.cancelsTouchesInView = false
            tap.delegate = self
            playerViewController.view.addGestureRecognizer(tap)
            trackButton.reveal()
        #endif
    }

    #if os(iOS)
        @objc private func playerTapped() {
            trackButton.reveal()
        }
    #endif

    #if os(tvOS)
        /// Skip and Up Next's actions use the transport bar's native contextual
        /// actions; the tile above them only shows what is next.
        private func updateContextualActions() {
            var actions: [UIAction] = []

            if let skipPrompt = playback.skipPrompt {
                actions.append(
                    UIAction(title: skipPrompt.title, image: UIImage(systemName: "forward.end.fill")) { [weak self] _ in
                        self?.driver.skip(to: skipPrompt.targetSeconds)
                    }
                )
            } else if playback.upNext != nil {
                // Static titles: rebuilding the buttons every countdown second
                // would move focus. The tile counts down instead.
                actions.append(
                    UIAction(title: String(localized: "Play Now"), image: UIImage(systemName: "play.fill")) { [weak self] _ in
                        self?.driver.playUpNext()
                    }
                )

                if playback.isInCredits {
                    actions.append(
                        UIAction(title: String(localized: "Watch Credits"), image: UIImage(systemName: "text.alignleft")) { [weak self] _ in
                            self?.playback.watchCredits()
                        }
                    )
                }
            }

            playerViewController.contextualActions = actions
        }

        /// One Audio and Subtitles menu in the transport bar, or Try Again after
        /// a failure: AVKit keeps the bar up on a failed item and shows no
        /// contextual actions there. While the next source loads, the previous
        /// items stay rather than flicker away.
        private func updateTransportBarItems() {
            if case .failed = playback.state {
                playerViewController.transportBarCustomMenuItems = [
                    UIAction(title: String(localized: "Try Again"), image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in
                        self?.driver.retry()
                    }
                ]
                return
            }

            guard let source = playback.source else {
                return
            }

            guard source.offersTrackChoice else {
                playerViewController.transportBarCustomMenuItems = []
                return
            }

            var sections: [UIMenu] = []

            if source.audioTracks.count > 1 {
                sections.append(
                    UIMenu(
                        title: String(localized: "Audio"), options: .displayInline,
                        children: source.audioTracks.map { track in
                            UIAction(title: track.title, state: track.index == source.selectedAudioIndex ? .on : .off) { [weak self] _ in
                                self?.driver.selectAudioTrack(track.index)
                            }
                        }
                    )
                )
            }

            if !source.subtitleTracks.isEmpty {
                let off = UIAction(title: String(localized: "Off"), state: source.selectedSubtitleIndex == nil ? .on : .off) { [weak self] _ in
                    self?.driver.selectSubtitleTrack(nil)
                }

                sections.append(
                    UIMenu(
                        title: String(localized: "Subtitles"), options: .displayInline,
                        children: [off]
                            + source.subtitleTracks.map { track in
                                UIAction(title: track.title, state: track.index == source.selectedSubtitleIndex ? .on : .off) { [weak self] _ in
                                    self?.driver.selectSubtitleTrack(track.index)
                                }
                            }
                    )
                )
            }

            playerViewController.transportBarCustomMenuItems = [
                UIMenu(title: String(localized: "Audio and Subtitles"), image: UIImage(systemName: "text.bubble"), children: sections)
            ]
        }
    #endif

    /// Runs `apply` now and again whenever an observed value it reads changes.
    private func track(_ apply: @escaping @MainActor @Sendable () -> Void) {
        withObservationTracking(apply) { [weak self] in
            Task { @MainActor in
                guard let self, !self.isFinished else {
                    return
                }

                self.track(apply)
            }
        }
    }
}

#if os(iOS)
    extension PlaybackPresentation: UIGestureRecognizerDelegate {
        /// Watches taps without taking them from the player's own gestures.
        nonisolated func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }

    /// Fades the track button out with the player's controls. It stays in the
    /// view hierarchy when hidden, so an open menu does not close under the
    /// user's finger.
    @MainActor
    @Observable
    private final class TrackButtonVisibility {
        private(set) var isVisible = false
        @ObservationIgnored private var hideTask: Task<Void, Never>?

        func reveal() {
            isVisible = true
            hideTask?.cancel()
            hideTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))

                if !Task.isCancelled {
                    self?.isVisible = false
                }
            }
        }
    }
#endif

private struct PlayerContentOverlay: View {
    let playback: PlaybackModel

    @Environment(\.motion) private var motion

    var body: some View {
        status
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            #if os(tvOS)
                .overlay(alignment: .bottomTrailing) {
                    if let upNext = playback.upNext {
                        UpNextTile(media: upNext, playback: playback) {
                            if let overview = upNext.overview {
                                Text(overview)
                                .font(.footnote)
                                .foregroundStyle(.white.opacity(0.75))
                                .lineLimit(2)
                            }
                        }
                        // Above the contextual actions.
                        .padding(.bottom, 120)
                        .transition(.motionMove(edge: .trailing, motion))
                    }
                }
                .animation(.motionQuick, value: playback.upNext)
            #endif
    }

    @ViewBuilder
    private var status: some View {
        switch playback.state {
        case .loading:
            StatusRow(text: "Starting playback...")
                .padding(20)
                .background(.ultraThinMaterial, in: .rect(cornerRadius: 16))
        case .failed(let message):
            Text(message)
                .foregroundStyle(Theme.danger)
                .padding(20)
                .background(.ultraThinMaterial, in: .rect(cornerRadius: 16))
        case .ready:
            Color.clear
        }
    }
}

/// What plays next, built from the item's own artwork and metadata: its still
/// or backdrop, title art, episode line, ratings, resume progress, and the
/// countdown. `footer` holds what differs per platform: the buttons on iOS,
/// the overview on tvOS, where the buttons are contextual actions.
private struct UpNextTile<Footer: View>: View {
    let media: CurrentMedia
    let playback: PlaybackModel
    @ViewBuilder let footer: Footer

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.upNextSpacing) {
            HStack(alignment: .top) {
                Text("Up Next")
                    .font(Theme.badgeFont)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.55), in: .capsule)

                Spacer(minLength: 0)

                if let seconds = playback.upNextCountdown, let progress = playback.upNextCountdownProgress {
                    CountdownRing(seconds: seconds, progress: progress, size: Theme.upNextRingSize, style: .scrim) {
                        Text(seconds, format: .number)
                            .font(.system(size: Theme.upNextRingSize * 0.4, weight: .semibold))
                            .monospacedDigit()
                            .numericTextTransition(countsDown: true)
                            .animation(.motionQuick, value: seconds)
                    }
                }
            }

            Spacer(minLength: 0)
            titleArt

            if let episodeLine = media.episodeLine {
                Text(episodeLine)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }

            MediaMetadataLine(media: media)
                .font(.footnote.weight(.medium))
                .lineLimit(1)

            if let progress = media.progress, let remainingLabel = media.remainingLabel {
                ResumeProgressRow(progress: progress, remainingLabel: remainingLabel)
                    .font(.footnote.weight(.medium))
            }

            footer
        }
        .foregroundStyle(.white)
        .padding(Theme.upNextPadding)
        .frame(width: Theme.upNextTileWidth, alignment: .leading)
        // Its own height, not the screen's, and taller if the text needs it.
        .frame(minHeight: Theme.upNextTileHeight, idealHeight: Theme.upNextTileHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background { artwork }
        .clipShape(.rect(cornerRadius: Theme.upNextCornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.upNextCornerRadius).stroke(.white.opacity(0.15))
        }
        .shadow(color: .black.opacity(0.4), radius: 16, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Up Next: \(media.headline)")
    }

    private var artwork: some View {
        ZStack {
            Theme.surface

            if let url = media.landscapeArtworkURL {
                ArtworkImage(url: url, contentMode: .fill, shimmers: true)
            }

            // Keeps the title and metadata readable over any artwork.
            LinearGradient(
                stops: [.init(color: .clear, location: 0.2), .init(color: .black.opacity(0.9), location: 0.8)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    @ViewBuilder
    private var titleArt: some View {
        if let logoURL = media.logoURL {
            ArtworkImage(url: logoURL, contentMode: .fit) {
                headline
            }
            // A fixed-height box, so the tile does not shift when the logo
            // finishes loading.
            .frame(maxWidth: Theme.upNextTileWidth * 0.6, alignment: .bottomLeading)
            .frame(height: Theme.upNextLogoHeight, alignment: .bottomLeading)
            .accessibilityLabel(media.headline)
        } else {
            headline
        }
    }

    private var headline: some View {
        Text(media.headline)
            .font(.title3.bold())
            .lineLimit(2)
    }
}

/// What plays next as one row: a thumbnail, the title, and the countdown
/// with a play glyph. It covers little of the picture, for the final seconds
/// of an item without credits, when what is on screen is still the item.
struct UpNextCompactCard: View {
    let media: CurrentMedia
    let playback: PlaybackModel

    var body: some View {
        MaxWidthLayout(maxWidth: Theme.upNextCompactMaxWidth) {
            HStack(spacing: Theme.upNextCompactSpacing) {
                thumbnail

                VStack(alignment: .leading, spacing: 2) {
                    Text("Up Next")
                        .font(Theme.badgeFont)
                        .foregroundStyle(.white.opacity(0.7))

                    Text(media.headline)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }

                // The play glyph is the card's call to action, so it shows
                // even when the time left, and so the countdown, is unknown.
                CountdownRing(
                    seconds: playback.upNextCountdown,
                    progress: playback.upNextCountdownProgress,
                    size: Theme.upNextCompactRingSize,
                    style: .accent
                ) {
                    Image(systemName: "play.fill")
                        .font(.system(size: Theme.upNextCompactRingSize * 0.36, weight: .semibold))
                }
                // As tall as the thumbnail, so the ring sits as far from
                // the capsule's end as the thumbnail does from its start.
                .frame(width: Theme.upNextCompactThumbnailHeight, height: Theme.upNextCompactThumbnailHeight)
            }
            .padding(Theme.upNextCompactPadding)
        }
        .foregroundStyle(.white)
        .background(.ultraThinMaterial, in: .capsule)
        .overlay {
            Capsule().stroke(.white.opacity(0.15))
        }
        .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
    }

    private var thumbnail: some View {
        ZStack {
            Theme.surface

            if let url = media.landscapeArtworkURL {
                ArtworkImage(url: url, contentMode: .fill)
            }
        }
        .frame(width: Theme.upNextCompactThumbnailHeight * 16 / 9, height: Theme.upNextCompactThumbnailHeight)
        .clipShape(.capsule)
    }
}

/// Sizes its content to fit, up to `maxWidth`. The iOS actions are measured
/// at their ideal size, where `frame(maxWidth:)` would not stop a long title.
private struct MaxWidthLayout: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = min(proposal.width ?? .infinity, maxWidth)

        return subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: proposal.height)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// `content` in a circle, ringed by an arc that drains as the next item
/// nears, when the time left is known: the number on the tile, a play glyph
/// on the compact card.
private struct CountdownRing<Content: View>: View {
    enum Style {
        /// A dark circle with a coral arc, over artwork.
        case scrim
        /// A coral circle with a white arc, as a call to action.
        case accent
    }

    let seconds: Int?
    let progress: Double?
    let size: CGFloat
    let style: Style
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(width: size, height: size)
            .background(fill, in: .circle)
            .overlay {
                if let progress {
                    Circle()
                        .stroke(.white.opacity(0.25), lineWidth: size * 0.08)
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(arc, style: StrokeStyle(lineWidth: size * 0.08, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        // One tick per second, so the ring moves continuously.
                        .animation(.linear(duration: 1), value: progress)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(seconds.map { Text("Starts in \($0) seconds") } ?? Text(verbatim: ""))
            .accessibilityHidden(seconds == nil)
    }

    private var fill: Color {
        switch style {
        case .scrim: .black.opacity(0.55)
        case .accent: .accentColor
        }
    }

    private var arc: Color {
        switch style {
        case .scrim: .accentColor
        case .accent: .white
        }
    }
}

#if os(iOS)
    private struct PlayerActionsView: View {
        let playback: PlaybackModel
        let driver: PlayerDriver
        let trackButton: TrackButtonVisibility

        @Environment(\.motion) private var motion

        var body: some View {
            VStack(alignment: .trailing, spacing: 12) {
                if case .failed = playback.state {
                    Button {
                        driver.retry()
                    } label: {
                        Label("Try Again", systemImage: "arrow.clockwise")
                            .font(.headline)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                            .background(.ultraThinMaterial, in: .capsule)
                    }
                    .buttonStyle(.plain)
                }

                if let skipPrompt = playback.skipPrompt {
                    Button {
                        driver.skip(to: skipPrompt.targetSeconds)
                    } label: {
                        Label(skipPrompt.title, systemImage: "forward.end.fill")
                            .font(.headline)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                            .background(.ultraThinMaterial, in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .transition(.opacity)
                }

                // The large tile only over the credits: before them, the
                // picture is still the item, so Up Next stays one compact row.
                if let upNext = playback.upNext, playback.isInCredits {
                    UpNextTile(media: upNext, playback: playback) {
                        HStack(spacing: 10) {
                            Button {
                                driver.playUpNext()
                            } label: {
                                Label("Play Now", systemImage: "play.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)

                            Button("Watch Credits") {
                                playback.watchCredits()
                            }
                            .buttonStyle(.bordered)
                            .tint(.white)
                        }
                        .padding(.top, 4)
                    }
                    .transition(.motionMove(edge: .trailing, motion))
                } else if let upNext = playback.upNext {
                    Button {
                        driver.playUpNext()
                    } label: {
                        UpNextCompactCard(media: upNext, playback: playback)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Up Next: \(upNext.headline)")
                    .accessibilityValue(playback.upNextCountdown.map { Text("Starts in \($0) seconds") } ?? Text(verbatim: ""))
                    .accessibilityHint("Play Now")
                    .transition(.motionMove(edge: .trailing, motion))
                }

                if let source = playback.source, source.offersTrackChoice {
                    TrackMenu(source: source, driver: driver)
                        .opacity(trackButton.isVisible ? 1 : 0)
                        .allowsHitTesting(trackButton.isVisible)
                }
            }
            .foregroundStyle(.white)
            .animation(.motionQuick, value: playback.skipPrompt)
            .animation(.motionQuick, value: playback.upNext)
            .animation(.motionQuick, value: playback.isInCredits)
            .animation(.motionQuick, value: trackButton.isVisible)
        }
    }

    private struct TrackMenu: View {
        let source: PlaybackSource
        let driver: PlayerDriver

        var body: some View {
            Menu {
                if source.audioTracks.count > 1 {
                    Section("Audio") {
                        ForEach(source.audioTracks, id: \.index) { track in
                            choice(track.title, isSelected: track.index == source.selectedAudioIndex) {
                                driver.selectAudioTrack(track.index)
                            }
                        }
                    }
                }

                if !source.subtitleTracks.isEmpty {
                    Section("Subtitles") {
                        choice(String(localized: "Off"), isSelected: source.selectedSubtitleIndex == nil) {
                            driver.selectSubtitleTrack(nil)
                        }

                        ForEach(source.subtitleTracks, id: \.index) { track in
                            choice(track.title, isSelected: track.index == source.selectedSubtitleIndex) {
                                driver.selectSubtitleTrack(track.index)
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "text.bubble")
                    .font(.headline)
                    .frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: .circle)
                    .accessibilityLabel("Audio and Subtitles")
            }
        }

        /// A toggle gets the menu's native checkmark and, unlike an inline
        /// picker, keeps its section's header. Choosing the current track
        /// again does nothing in the model.
        private func choice(_ title: String, isSelected: Bool, select: @escaping () -> Void) -> some View {
            Toggle(title, isOn: Binding(get: { isSelected }, set: { _ in select() }))
        }
    }
#endif
