import MeercastKit
import SwiftUI

struct PreviewView: View {
    private enum Focus: Hashable {
        case play
    }

    let sessions: SessionModel

    @State private var preview: PreviewModel
    @State private var playingMedia: CurrentMedia?
    @FocusState private var focus: Focus?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    init(sessions: SessionModel, session: ActiveSession) {
        self.sessions = sessions
        _preview = State(initialValue: PreviewModel(session: session))
    }

    private var current: CurrentMedia? {
        preview.session.currentMedia
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            Text("Meercast")
                .font(.largeTitle.bold())

            Spacer(minLength: 0)

            card

            actions
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background { backdrop }
        .defaultFocus($focus, .play)
        .task {
            await preview.loadIfNeeded()
        }
        .fullScreenCover(item: $playingMedia) { media in
            PlayerView(session: preview.session, media: media)
        }
    }

    private var backdrop: some View {
        ZStack {
            Theme.background

            if let backdropURL = current?.backdropURL {
                AsyncImage(url: backdropURL) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.clear
                }
                .accessibilityLabel("Show backdrop")

                LinearGradient(
                    colors: [Theme.background.opacity(0.35), Theme.background.opacity(0.95)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private var card: some View {
        let layout =
            horizontalSizeClass == .compact
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16)) : AnyLayout(HStackLayout(alignment: .center, spacing: 28))

        VStack(alignment: .leading, spacing: 16) {
            if preview.isLoading {
                StatusRow(text: "Loading meercast video...")
            }

            if let loadError = preview.loadError {
                Text(loadError)
                    .foregroundStyle(Theme.danger)
            }

            if let current {
                layout {
                    if let thumbnailURL = current.thumbnailURL {
                        AsyncImage(url: thumbnailURL) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Theme.surface
                        }
                        .frame(width: thumbnailWidth, height: thumbnailWidth * 9 / 16)
                        .clipShape(.rect(cornerRadius: 12))
                        .accessibilityLabel("\(current.title) thumbnail")
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        if let seriesName = current.seriesName {
                            Text(seriesName.uppercased())
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }

                        Text(current.title)
                            .font(.title2.bold())

                        if let runtimeLabel = current.runtimeLabel {
                            Text(runtimeLabel)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: Theme.contentMaxWidth, alignment: .leading)
    }

    private var thumbnailWidth: CGFloat {
        #if os(tvOS)
            360
        #else
            horizontalSizeClass == .compact ? 220 : 280
        #endif
    }

    private var actions: some View {
        let layout = horizontalSizeClass == .compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 16))

        return layout {
            if let current {
                Button(current.resumePositionSeconds > 0 ? "Resume" : "Play", systemImage: "play.fill") {
                    playingMedia = current
                }
                .buttonStyle(.borderedProminent)
                .focused($focus, equals: .play)

                Button(preview.isShuffling ? "Shuffling..." : "Shuffle", systemImage: "shuffle") {
                    Task { await preview.shuffle() }
                }
                .buttonStyle(.bordered)
                .disabled(preview.isShuffling)
            }

            Button("Switch user", systemImage: "person.2") {
                Log.info("preview.switch_user")
                sessions.clearActiveSession()
            }
            .buttonStyle(.bordered)

            Button("Change server", systemImage: "server.rack") {
                Log.info("preview.change_server")
                sessions.clearAllSessions()
            }
            .buttonStyle(.bordered)
        }
        .controlSize(.large)
    }
}
