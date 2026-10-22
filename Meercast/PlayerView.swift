import AVKit
import MeercastKit
import Observation
import SwiftUI

extension View {
    /// Presents the system player for `media` while it is non-nil. The
    /// player is presented modally so it keeps its native chrome: the close
    /// button and swipe-down on iPhone and iPad, the Menu button on tvOS.
    func playerPresentation(media: Binding<CurrentMedia?>, session: ActiveSession) -> some View {
        background(PlayerPresenter(media: media, session: session))
    }
}

private struct PlayerPresenter: UIViewControllerRepresentable {
    @Binding var media: CurrentMedia?
    let session: ActiveSession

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

        coordinator.playback = PlaybackPresentation(session: session, media: media) {
            coordinator.playback = nil
            binding.wrappedValue = nil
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
    private let onDismiss: () -> Void
    private var isFinished = false

    init(session: ActiveSession, media: CurrentMedia, onDismiss: @escaping () -> Void) {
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
        onDismiss()
    }

    // MARK: Overlays

    private func addOverlays() {
        // Loading and error states sit between the video and the controls,
        // and never take touches or focus.
        let status = UIHostingController(rootView: PlayerStatusView(playback: playback))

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
            let actions = UIHostingController(rootView: PlayerActionsView(playback: playback, driver: driver))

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
        #endif
    }

    #if os(tvOS)
        /// Skip and Up Next use the transport bar's native contextual actions.
        private func updateContextualActions() {
            var actions: [UIAction] = []

            if let skipPrompt = playback.skipPrompt {
                actions.append(
                    UIAction(title: skipPrompt.title, image: UIImage(systemName: "forward.end.fill")) { [weak self] _ in
                        self?.driver.skip(to: skipPrompt.targetSeconds)
                    }
                )
            } else if let upNext = playback.upNext {
                // Static titles: the buttons truncate long text, and
                // rebuilding them every countdown second would move focus.
                actions.append(
                    UIAction(title: "Up Next: \(upNext.headline)", image: UIImage(systemName: "play.fill")) { [weak self] _ in
                        self?.driver.playUpNext()
                    }
                )

                if playback.isInCredits {
                    actions.append(
                        UIAction(title: "Watch Credits", image: UIImage(systemName: "text.alignleft")) { [weak self] _ in
                            self?.playback.watchCredits()
                        }
                    )
                }
            }

            playerViewController.contextualActions = actions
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

private struct PlayerStatusView: View {
    let playback: PlaybackModel

    var body: some View {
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
            EmptyView()
        }
    }
}

#if os(iOS)
    private struct PlayerActionsView: View {
        let playback: PlaybackModel
        let driver: PlayerDriver

        var body: some View {
            VStack(alignment: .trailing, spacing: 12) {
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

                if let upNext = playback.upNext {
                    UpNextCard(media: upNext, countdown: playback.upNextCountdown, isInCredits: playback.isInCredits) {
                        driver.playUpNext()
                    } watchCredits: {
                        playback.watchCredits()
                    }
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .foregroundStyle(.white)
            .animation(.easeInOut(duration: 0.25), value: playback.skipPrompt)
            .animation(.easeInOut(duration: 0.25), value: playback.upNext)
        }
    }

    private struct UpNextCard: View {
        let media: CurrentMedia
        let countdown: Int?
        let isInCredits: Bool
        let playNow: () -> Void
        let watchCredits: () -> Void

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    if let thumbnailURL = media.thumbnailURL {
                        ArtworkImage(url: thumbnailURL, contentMode: .fill) { Theme.surface }
                            .frame(width: 112, height: 63)
                            .background(Theme.surface)
                            .clipShape(.rect(cornerRadius: 8))
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Up Next")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.7))
                        Text(media.headline)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)

                        if let episodeLine = media.episodeLine {
                            Text(episodeLine)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.7))
                                .lineLimit(1)
                        }
                    }
                }

                HStack(spacing: 10) {
                    Button(action: playNow) {
                        Label(countdown.map { "Play in \($0)s" } ?? "Play Now", systemImage: "play.fill")
                            .monospacedDigit()
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.white)
                    .foregroundStyle(.black)

                    if isInCredits {
                        Button("Watch Credits", action: watchCredits)
                            .buttonStyle(.bordered)
                            .tint(.white)
                    }
                }
                .controlSize(.regular)
            }
            .padding(14)
            .frame(width: 340)
            .background(.ultraThinMaterial, in: .rect(cornerRadius: 18))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Up Next: \(media.headline)")
        }
    }
#endif
