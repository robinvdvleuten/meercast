import MeercastKit
import SwiftUI

enum PlayerFocus: Hashable {
    case transport
    case retry
    case skip
    case upNext
    case playNow
    case watchCredits
    case tracks
}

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

struct PlayerActionsView: View {
    let playback: PlaybackModel
    let focus: FocusState<PlayerFocus?>.Binding

    @Environment(\.motion) private var motion

    var body: some View {
        VStack(alignment: .trailing, spacing: 12) {
            if playback.isFailed {
                overlayButton(ActionLabel(title: "Try Again", systemImage: "arrow.clockwise"), .retry) {
                    playback.retry()
                }
            }

            if let skipPrompt = playback.skipPrompt {
                overlayButton(ActionLabel(verbatim: skipPrompt.title, systemImage: "forward.end.fill"), .skip) {
                    playback.skipActiveSegment()
                }
                .transition(.opacity)
            }

            if let upNext = playback.upNext, playback.isInCredits {
                UpNextTile(media: upNext, playback: playback) {
                    HStack(spacing: 10) {
                        Button {
                            playback.playUpNext()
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
                    playback.playUpNext()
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

            TitleArtwork(
                logoURL: media.logoURL,
                headline: media.headline,
                maxWidth: Theme.upNextTileWidth * 0.6,
                height: Theme.upNextLogoHeight
            ) {
                Text(media.headline)
                    .font(.title3.bold())
                    .lineLimit(2)
            }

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

            LinearGradient(
                stops: [.init(color: .clear, location: 0.2), .init(color: .black.opacity(0.9), location: 0.8)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}

private struct UpNextCompactCard: View {
    let media: CurrentMedia
    let playback: PlaybackModel

    @Environment(\.isFocused) private var isFocused
    @Environment(\.motion) private var motion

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

                CountdownRing(
                    seconds: playback.upNextCountdown,
                    progress: playback.upNextCountdownProgress,
                    size: Theme.upNextCompactRingSize,
                    style: .accent
                ) {
                    Image(systemName: "play.fill")
                        .font(.system(size: Theme.upNextCompactRingSize * 0.36, weight: .semibold))
                }
                .frame(width: Theme.upNextCompactThumbnailHeight, height: Theme.upNextCompactThumbnailHeight)
            }
            .padding(Theme.upNextCompactPadding)
        }
        .foregroundStyle(.white)
        .background(.ultraThinMaterial, in: .capsule)
        .overlay {
            Capsule().stroke(isFocused ? .white : .white.opacity(0.15), lineWidth: isFocused ? 4 : 1)
        }
        .scaleEffect(isFocused ? motion.compactFocusScale : 1)
        .shadow(color: .black.opacity(isFocused ? 0.6 : 0.4), radius: isFocused ? 20 : 12, y: isFocused ? 10 : 4)
        .animation(.motionFocusSnap, value: isFocused)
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

/// Caps ideal width measurement where `frame(maxWidth:)` still allows unconstrained expansion.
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

private struct CountdownRing<Content: View>: View {
    enum Style {
        case scrim
        case accent
    }

    let seconds: Int?
    let progress: Double?
    let size: CGFloat
    let style: Style
    @ViewBuilder let content: Content

    @Environment(\.motion) private var motion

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
                        .animation(motion.countdownArc, value: progress)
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

struct TrackMenuSections: View {
    let source: PlaybackSource
    let playback: PlaybackModel

    var body: some View {
        if source.audioTracks.count > 1 {
            Section("Audio") {
                ForEach(source.audioTracks, id: \.index) { track in
                    choice(track.title, isSelected: track.index == source.selectedAudioIndex) {
                        playback.selectAudioTrack(track.index)
                    }
                }
            }
        }

        if !source.subtitleTracks.isEmpty {
            Section("Subtitles") {
                choice(String(localized: "Off"), isSelected: source.selectedSubtitleIndex == nil) {
                    playback.selectSubtitleTrack(nil)
                }

                ForEach(source.subtitleTracks, id: \.index) { track in
                    choice(track.title, isSelected: track.index == source.selectedSubtitleIndex) {
                        playback.selectSubtitleTrack(track.index)
                    }
                }
            }
        }
    }

    // `Toggle` gets the native tvOS menu checkmark while keeping its Section header.
    private func choice(_ title: String, isSelected: Bool, select: @escaping () -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { isSelected }, set: { _ in select() }))
    }
}

struct TransportTitle: View {
    let media: CurrentMedia

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.transportSpacing) {
            TitleArtwork(
                logoURL: media.logoURL,
                headline: media.headline,
                maxWidth: Theme.transportLogoMaxWidth,
                height: Theme.transportLogoHeight
            ) {
                Text(media.headline)
                    .font(.title2.bold())
                    .lineLimit(1)
            }

            if let episodeLine = media.episodeLine {
                Text(episodeLine)
                    .font(Theme.episodeFont)
                    .lineLimit(1)
            }
        }
        .foregroundStyle(.white)
    }
}

struct TransportBar: View {
    nonisolated private static let space = "transportBar"

    let trickplay: TrickplayManifest?
    let driver: PlayerDriver
    let controls: PlayerControlsModel
    let trickplaySheets: TrickplaySheetCache<CGImage>

    @Environment(\.isFocused) private var isFocused
    @State private var trackFrame = CGRect.zero
    @State private var barWidth: CGFloat = 0

    var body: some View {
        let position = controls.scrubPosition ?? driver.currentTime
        let format = TimeFormat(duration: driver.duration)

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
        .animation(.motionFocusSnap, value: isFocused)
    }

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

struct TimeFormat {
    let duration: Double?

    func string(_ seconds: Double) -> String {
        let pattern: Duration.TimeFormatStyle.Pattern = (duration ?? 0) >= 3600 ? .hourMinuteSecond : .minuteSecond

        return Duration.seconds(max(0, seconds.isFinite ? seconds : 0)).formatted(.time(pattern: pattern))
    }
}
