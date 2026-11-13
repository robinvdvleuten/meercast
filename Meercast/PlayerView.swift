import MeercastKit
import Observation
import SwiftUI

extension View {
    /// Presents the player for `media` while it is non-nil, modally and full
    /// screen, closed with Menu. `onSignInRequired` runs after dismissal when
    /// the server rejected the user's token during playback. Publishes
    /// `PlayerIsUpKey` while the player is up.
    func playerPresentation(media: Binding<CurrentMedia?>, session: ActiveSession, onSignInRequired: @escaping () -> Void) -> some View {
        background(PlayerPresenter(media: media, session: session, onSignInRequired: onSignInRequired))
            .preference(key: PlayerIsUpKey.self, value: media.wrappedValue != nil)
    }
}

/// Whether a `playerPresentation` has its player up, so a return from the
/// background never replays the launch ident behind it.
struct PlayerIsUpKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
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
/// and the player screen, `TVPlayerViewController`.
@MainActor
final class PlaybackPresentation {
    private let playback: PlaybackModel
    private let driver = PlayerDriver()
    private let onDismiss: (_ requiresSignIn: Bool) -> Void
    private var isFinished = false

    init(session: ActiveSession, media: CurrentMedia, onDismiss: @escaping (_ requiresSignIn: Bool) -> Void) {
        playback = PlaybackModel(session: session, media: media)
        self.onDismiss = onDismiss
    }

    func present(from host: UIViewController) {
        let controller = TVPlayerViewController(playback: playback, driver: driver) { [weak self] in
            self?.finish()
        }

        driver.attach(playback)
        playback.start()
        track { [weak self] in
            guard let self else {
                return
            }

            driver.load(playback.source)
        }

        host.present(controller, animated: true)
    }

    /// Runs once, whichever way the player was dismissed.
    private func finish() {
        guard !isFinished else {
            return
        }

        isFinished = true
        driver.detach()
        onDismiss(playback.requiresSignIn)
    }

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

/// Loading and failure, centred over the video.
struct PlayerStatusView: View {
    let playback: PlaybackModel

    var body: some View {
        Group {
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// What plays next, built from the item's own artwork and metadata: its still
/// or backdrop, title art, episode line, ratings, resume progress, and the
/// countdown, with `footer` (the Play Now and Watch Credits buttons) last.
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

    // The card is the label of a button with no system focus effect
    // (`SelfFocusedButtonStyle`), so it lifts and rings itself.
    @Environment(\.isFocused) private var isFocused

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
            Capsule().stroke(isFocused ? .white : .white.opacity(0.15), lineWidth: isFocused ? 4 : 1)
        }
        .scaleEffect(isFocused ? 1.08 : 1)
        .shadow(color: .black.opacity(isFocused ? 0.6 : 0.4), radius: isFocused ? 20 : 12, y: isFocused ? 10 : 4)
        .animation(.easeOut(duration: 0.15), value: isFocused)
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

/// Sizes its content to fit, up to `maxWidth`. Unlike `frame(maxWidth:)`, it
/// also stops a long title in content measured at its ideal size.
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

/// The buttons Meercast adds to the player, whatever its controls do: Try
/// Again after a failure, Skip Intro or Recap, and Up Next (a compact card
/// before the credits, the tile with Play Now and Watch Credits in them), in
/// the system focus styles and each bound to `focus`.
struct PlayerActionsView: View {
    let playback: PlaybackModel
    let driver: PlayerDriver
    let focus: FocusState<PlayerFocus?>.Binding

    @Environment(\.motion) private var motion

    var body: some View {
        VStack(alignment: .trailing, spacing: 12) {
            if case .failed = playback.state {
                overlayButton(ActionLabel(title: "Try Again", systemImage: "arrow.clockwise"), .retry) {
                    driver.retry()
                }
            }

            if let skipPrompt = playback.skipPrompt {
                overlayButton(ActionLabel(verbatim: skipPrompt.title, systemImage: "forward.end.fill"), .skip) {
                    driver.skip(to: skipPrompt.targetSeconds)
                }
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
                            ActionLabel(title: "Play Now", systemImage: "play.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .primaryActionStyle()
                        .focused(focus, equals: .playNow)

                        Button {
                            playback.watchCredits()
                        } label: {
                            ActionLabel(title: "Watch Credits")
                        }
                        .secondaryActionStyle()
                        .focused(focus, equals: .watchCredits)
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
                .buttonStyle(SelfFocusedButtonStyle())
                .focused(focus, equals: .upNext)
                .accessibilityLabel("Up Next: \(upNext.headline)")
                .accessibilityValue(playback.upNextCountdown.map { Text("Starts in \($0) seconds") } ?? Text(verbatim: ""))
                .accessibilityHint("Play Now")
                .transition(.motionMove(edge: .trailing, motion))
            }
        }
        .foregroundStyle(.white)
        .animation(.motionQuick, value: playback.skipPrompt)
        .animation(.motionQuick, value: playback.upNext)
        .animation(.motionQuick, value: playback.isInCredits)
    }

    private func overlayButton(_ label: ActionLabel, _ target: PlayerFocus, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            label
        }
        .secondaryActionStyle()
        .focused(focus, equals: target)
    }
}

/// The player's focusable buttons, for `@FocusState`.
enum PlayerFocus: Hashable {
    /// The transport bar, which stays focusable while hidden: Select plays,
    /// pauses or ends a scrub, left and right skip or scrub.
    case transport
    case retry
    case skip
    case upNext
    case playNow
    case watchCredits
    /// The Audio and Subtitles menu under the transport bar.
    case tracks
}

/// The Audio and Subtitles menu's content, in the transport row's menu: an
/// Audio section when there is a choice, and Subtitles with Off, each with
/// the current track checked.
struct TrackMenuSections: View {
    let source: PlaybackSource
    let driver: PlayerDriver

    var body: some View {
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
    }

    /// A toggle gets the menu's native checkmark and, unlike an inline
    /// picker, keeps its section's header. Choosing the current track
    /// again does nothing in the model.
    private func choice(_ title: String, isSelected: Bool, select: @escaping () -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { isSelected }, set: { _ in select() }))
    }
}
