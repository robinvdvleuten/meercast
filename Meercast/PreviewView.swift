import MeercastKit
import SwiftUI

/// The single suggestion, presented as a hero: full-bleed show artwork with
/// title art, metadata, resume progress, and one primary action. Account
/// actions live in the avatar menu.
struct PreviewView: View {
    private enum Focus: Hashable {
        case play
    }

    let sessions: SessionModel

    @State private var preview: PreviewModel
    @State private var playingMedia: CurrentMedia?
    @FocusState private var focus: Focus?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    init(sessions: SessionModel, session: ActiveSession) {
        self.sessions = sessions
        _preview = State(initialValue: PreviewModel(session: session))
    }

    private var current: CurrentMedia? {
        preview.session.currentMedia
    }

    /// Full-bleed artwork with a leading column (TV, iPad, phone landscape)
    /// versus artwork on top with the details below (phone portrait).
    private var isWide: Bool {
        #if os(tvOS)
            true
        #else
            horizontalSizeClass == .regular || verticalSizeClass == .compact
        #endif
    }

    var body: some View {
        Group {
            if isWide {
                wideLayout
            } else {
                stackedLayout
            }
        }
        .background(Theme.background)
        .overlay(alignment: .top) { header }
        .defaultFocus($focus, .play)
        // While the suggestion loads, the avatar is the only focusable view
        // and takes focus; hand it to Play once there is something to play.
        .onChange(of: current != nil) { _, hasMedia in
            if hasMedia {
                focus = .play
            }
        }
        .task {
            await preview.loadIfNeeded()
        }
        .playerPresentation(media: $playingMedia, session: preview.session)
    }

    // MARK: Layouts

    private var wideLayout: some View {
        GeometryReader { geometry in
            ScrollView {
                details
                    .frame(maxWidth: Theme.heroColumnWidth, alignment: .leading)
                    .padding(.horizontal, Theme.heroInset)
                    .padding(.top, Theme.headerHeight)
                    .padding(.bottom, Theme.heroInset)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .bottomLeading)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background {
            ZStack {
                artwork

                LinearGradient(
                    stops: [
                        .init(color: Theme.background.opacity(0.95), location: 0),
                        .init(color: Theme.background.opacity(0.75), location: 0.35),
                        .init(color: .clear, location: 0.75),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )

                LinearGradient(
                    stops: [
                        .init(color: Theme.background.opacity(0.6), location: 0),
                        .init(color: .clear, location: 0.25),
                        .init(color: .clear, location: 0.6),
                        .init(color: Theme.background.opacity(0.9), location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .ignoresSafeArea()
        }
    }

    private var stackedLayout: some View {
        GeometryReader { geometry in
            let heroHeight = min(geometry.size.width * 1.15, geometry.size.height * 0.6)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    artwork
                        .frame(width: geometry.size.width, height: heroHeight + geometry.safeAreaInsets.top)
                        .clipped()
                        .overlay {
                            LinearGradient(
                                stops: [
                                    .init(color: Theme.background.opacity(0.55), location: 0),
                                    .init(color: .clear, location: 0.25),
                                    .init(color: .clear, location: 0.45),
                                    .init(color: Theme.background, location: 1),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        }
                        .padding(.top, -geometry.safeAreaInsets.top)

                    details
                        .padding(.horizontal, 20)
                        .padding(.top, -120)
                        .padding(.bottom, 32)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    @ViewBuilder
    private var artwork: some View {
        // Sized by its container and clipped, so the filled image never
        // widens the layout.
        Color.clear
            .overlay {
                if let backdropURL = current?.backdropURL {
                    ArtworkImage(url: backdropURL, contentMode: .fill)
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }

    // MARK: Header

    private var header: some View {
        HStack {
            Text("Meercast")
                .font(.headline.weight(.bold))
                .foregroundStyle(.white.opacity(0.9))

            Spacer()

            accountMenu
        }
        .padding(.horizontal, isWide ? Theme.heroInset : 20)
        .padding(.top, 8)
        #if os(tvOS)
            // The avatar sits far right of the buttons; a full-width focus
            // section lets "up" from any button reach it.
            .focusSection()
        #endif
    }

    private var accountMenu: some View {
        let user = preview.session.user

        return Menu {
            Section(user.name ?? "Signed in") {
                Button("Switch user", systemImage: "person.2") {
                    Log.info("preview.switch_user")
                    sessions.clearActiveSession()
                }

                Button("Change server", systemImage: "server.rack", role: .destructive) {
                    Log.info("preview.change_server")
                    sessions.clearAllSessions()
                }
            }
        } label: {
            // An icon-only Label keeps its title as the spoken name, which
            // tvOS applies to the focusable menu element.
            Label {
                Text("Account, \(user.name ?? "signed in")")
            } icon: {
                Text(avatarInitials(user.name))
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(width: Theme.avatarSize, height: Theme.avatarSize)
                    .background(avatarColor(user.name), in: .circle)
            }
            .labelStyle(.iconOnly)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
    }

    // MARK: Details

    private var details: some View {
        VStack(alignment: .leading, spacing: Theme.detailSpacing) {
            if let current {
                titleBlock(current)
                metadata(current)

                if let progress = current.progress, let remainingLabel = current.remainingLabel {
                    resumeProgress(progress, remainingLabel)
                }

                actions(current)

                if let overview = current.overview {
                    Text(overview)
                        .font(Theme.bodyFont)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(isWide ? 3 : 4)
                        .frame(maxWidth: Theme.overviewWidth, alignment: .leading)
                }
            } else if preview.isLoading {
                StatusRow(text: "Finding something to watch...")
            }

            if let loadError = preview.loadError {
                Text(loadError)
                    .foregroundStyle(Theme.danger)
            }
        }
    }

    /// Title art when the show has a logo; the series or item name otherwise.
    /// Episodes add an "S1 · E2 · Episode" line under it.
    @ViewBuilder
    private func titleBlock(_ current: CurrentMedia) -> some View {
        let headline = current.seriesName ?? current.title
        let episodeLine = [current.episodeLabel, current.seriesName == nil ? nil : current.title].compactMap(\.self).joined(separator: " · ")

        VStack(alignment: .leading, spacing: 8) {
            if let logoURL = current.logoURL {
                ArtworkImage(url: logoURL, contentMode: .fit) {
                    titleText(headline)
                }
                // A fixed-height box, so the layout does not shift when the
                // logo finishes loading.
                .frame(maxWidth: Theme.logoMaxWidth, alignment: .bottomLeading)
                .frame(height: Theme.logoMaxHeight, alignment: .bottomLeading)
                .accessibilityLabel(headline)
            } else {
                titleText(headline)
            }

            if !episodeLine.isEmpty {
                Text(episodeLine)
                    .font(Theme.episodeFont)
                    .foregroundStyle(.white)
            }
        }
        .shadow(color: .black.opacity(0.35), radius: 12)
    }

    private func titleText(_ text: String) -> some View {
        Text(text)
            .font(Theme.titleFont)
            .foregroundStyle(.white)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
    }

    private func metadata(_ current: CurrentMedia) -> some View {
        let parts = [current.productionYear.map(String.init), current.runtimeLabel].compactMap(\.self)

        return HStack(spacing: 10) {
            if !parts.isEmpty {
                Text(parts.joined(separator: " · "))
            }

            if let officialRating = current.officialRating {
                Text(officialRating)
                    .font(Theme.badgeFont)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.white.opacity(0.6)))
            }

            if let communityRating = current.communityRating {
                Label(communityRating.formatted(.number.precision(.fractionLength(1))), systemImage: "star.fill")
                    .labelStyle(.titleAndIcon)
            }
        }
        .font(Theme.metadataFont)
        .foregroundStyle(.white.opacity(0.8))
    }

    private func resumeProgress(_ progress: Double, _ remainingLabel: String) -> some View {
        HStack(spacing: 12) {
            ProgressView(value: progress)
                .progressViewStyle(.linear)
                .tint(.white)
                .frame(width: Theme.progressWidth)

            Text(remainingLabel)
                .font(Theme.metadataFont)
                .foregroundStyle(.white.opacity(0.8))
        }
        .accessibilityElement(children: .combine)
    }

    private func actions(_ current: CurrentMedia) -> some View {
        HStack(spacing: 14) {
            Button {
                Log.info("preview.play_pressed", ["itemId": current.itemId])
                playingMedia = current
            } label: {
                ActionLabel(title: current.resumePositionSeconds > 0 ? "Resume" : "Play", systemImage: "play.fill")
                    .frame(maxWidth: isWide ? nil : .infinity)
                    .padding(.horizontal, 12)
            }
            .primaryActionStyle()
            .focused($focus, equals: .play)

            Button {
                Task { await preview.shuffle() }
            } label: {
                ActionLabel(title: preview.isShuffling ? "Shuffling..." : "Shuffle", systemImage: "shuffle")
            }
            .secondaryActionStyle()
            .disabled(preview.isShuffling)
        }
        .controlSize(.large)
        .padding(.top, 4)
    }
}
