import AVKit
import MeercastKit
import SwiftUI

struct PlayerView: View {
    @State private var playback: PlaybackModel
    @State private var driver = PlayerDriver()
    @Environment(\.dismiss) private var dismiss

    init(session: ActiveSession, media: CurrentMedia) {
        _playback = State(initialValue: PlaybackModel(session: session, media: media))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            PlayerViewController(player: driver.player, upNext: playback.upNext) {
                driver.playUpNext()
            }
            .ignoresSafeArea()
            .accessibilityLabel("Playing \(playback.media.title)")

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

            #if os(iOS)
                touchOverlay
            #endif
        }
        .onAppear {
            driver.attach(playback)
            playback.start()
        }
        .onDisappear {
            driver.detach()
        }
        .onChange(of: playback.source) { _, source in
            driver.load(source)
        }
    }

    #if os(iOS)
        /// Touch devices get an explicit close button and an Up Next tile;
        /// on tvOS the Menu button dismisses and Up Next is a contextual
        /// action of the native transport bar.
        private var touchOverlay: some View {
            VStack {
                HStack {
                    Button("Close", systemImage: "xmark") {
                        dismiss()
                    }
                    .labelStyle(.iconOnly)
                    .font(.title3.weight(.semibold))
                    .padding(12)
                    .background(.ultraThinMaterial, in: .circle)

                    Spacer()
                }

                Spacer()

                if let upNext = playback.upNext {
                    HStack {
                        Spacer()
                        UpNextTile(media: upNext) {
                            driver.playUpNext()
                        }
                    }
                    .padding(.bottom, 64)
                }
            }
            .padding()
        }
    #endif
}

#if os(iOS)
    private struct UpNextTile: View {
        let media: CurrentMedia
        let action: () -> Void

        var body: some View {
            Button(action: action) {
                HStack(spacing: 12) {
                    if let thumbnailURL = media.thumbnailURL {
                        AsyncImage(url: thumbnailURL) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Theme.surface
                        }
                        .frame(width: 96, height: 54)
                        .clipShape(.rect(cornerRadius: 8))
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Up Next")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(media.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                    }

                    Image(systemName: "play.fill")
                }
                .padding(10)
                .frame(maxWidth: 360)
                .background(.ultraThinMaterial, in: .rect(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Play next: \(media.title)")
        }
    }
#endif

/// The native player UI around the driver's single persistent `AVPlayer`.
private struct PlayerViewController: UIViewControllerRepresentable {
    let player: AVPlayer
    let upNext: CurrentMedia?
    let playUpNext: () -> Void

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()

        controller.player = player
        #if os(iOS)
            controller.allowsPictureInPicturePlayback = false
            controller.updatesNowPlayingInfoCenter = false
            controller.entersFullScreenWhenPlaybackBegins = false
        #endif

        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        #if os(tvOS)
            controller.contextualActions =
                upNext.map { media in
                    [
                        UIAction(title: "Up Next: \(media.title)", image: UIImage(systemName: "play.fill")) { _ in
                            playUpNext()
                        }
                    ]
                } ?? []
        #endif
    }
}
