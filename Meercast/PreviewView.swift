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
    @State private var refreshTask: Task<Void, Never>?
    @State private var heroScroll = ParallaxTracker()
    @FocusState private var focus: Focus?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    init(sessions: SessionModel, session: ActiveSession) {
        self.sessions = sessions
        _preview = State(initialValue: PreviewModel(session: session))
    }

    private var current: CurrentMedia? {
        preview.session.currentMedia
    }

    /// The hero is on screen: the app is active and no player covers it.
    /// The backdrop only drifts while it is.
    private var isHeroVisible: Bool {
        scenePhase == .active && playingMedia == nil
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
        hero
            .background { backdrop }
            .background(Theme.background)
            .overlay(alignment: .top) { header }
            .defaultFocus($focus, .play)
            // While the suggestion loads, the avatar is the only focusable view
            // and takes focus; hand it to Play once there is something to play.
            .onChange(of: current != nil || preview.loadError != nil) { _, hasAction in
                if hasAction {
                    focus = .play
                }
            }
            .task {
                await preview.loadIfNeeded()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, playingMedia == nil {
                    refreshTask = Task { await preview.refreshIfStale() }
                }
            }
            // Playback owns the suggestion from here; a late refresh must not
            // swap it underneath the player.
            .onChange(of: playingMedia) { _, media in
                if media != nil {
                    refreshTask?.cancel()
                }
            }
            // The wide layout does not trail its scroll; start the phone
            // layout from rest after a rotation.
            .onChange(of: isWide) {
                heroScroll.reset()
            }
            .playerPresentation(media: $playingMedia, session: preview.session) {
                preview.playbackRequiresSignIn()
            }
    }

    // MARK: Layouts

    /// The artwork's height below the status bar in the phone portrait
    /// layout, where it sits above the details.
    private func stackedArtworkHeight(in size: CGSize) -> CGFloat {
        min(size.width * 1.15, size.height * 0.6)
    }

    /// The details over the artwork. Both layouts share one scroll view and
    /// one `details`, so a rotation or a multitasking resize lays them out
    /// again instead of recreating them (which would replay their entrance).
    /// Wide (TV, iPad, phone landscape): a leading column at the bottom of
    /// the screen. Phone portrait: below the artwork, overlapping its faded
    /// bottom.
    private var hero: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear
                        .frame(height: isWide ? 0 : stackedArtworkHeight(in: geometry.size))

                    details
                        .frame(maxWidth: isWide ? Theme.heroColumnWidth : nil, alignment: .leading)
                        .padding(.horizontal, isWide ? Theme.heroInset : 20)
                        .padding(.bottom, isWide ? Theme.heroInset : 32)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        #if os(tvOS)
                            // The buttons sit far left of the avatar; a full-width
                            // focus section lets "down" from the avatar reach them.
                            .focusSection()
                        #endif
                        .padding(.top, isWide ? Theme.headerHeight : -120)
                }
                .frame(maxWidth: .infinity, minHeight: isWide ? geometry.size.height : 0, alignment: .bottomLeading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .tracksParallax(heroScroll)
        }
    }

    /// The backdrop behind the hero, one view for both layouts so a rotation
    /// keeps its image and drift: full screen behind the wide layout, the top
    /// of the screen on phone portrait, where it scrolls up with the details
    /// a little slower than them (parallax).
    private var backdrop: some View {
        GeometryReader { geometry in
            artwork
                .frame(height: isWide ? nil : stackedArtworkHeight(in: geometry.size) + geometry.safeAreaInsets.top)
                .overlay { scrim }
                .parallax(heroScroll, isActive: !isWide)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .ignoresSafeArea()
        }
    }

    @ViewBuilder
    private var scrim: some View {
        if isWide {
            ZStack {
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
        } else {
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
    }

    @ViewBuilder
    private var artwork: some View {
        // Sized by its container and clipped, so the filled image never
        // widens the layout.
        Color.clear
            .overlay {
                if current == nil, preview.loadError == nil {
                    Theme.surface
                        .shimmer(isActive: isHeroVisible)
                } else {
                    BackdropImage(url: current?.backdropURL)
                        .kenBurns(isActive: isHeroVisible)
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }

    // MARK: Header

    private var header: some View {
        HStack {
            Label {
                Text("Meercast")
            } icon: {
                BrandMark(height: Theme.headerMarkHeight, relativeTo: .headline)
            }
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
            Section(user.name ?? String(localized: "Signed in")) {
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
                Text("Account, \(user.name ?? String(localized: "signed in"))")
            } icon: {
                UserAvatar(name: user.name, imageURL: preview.session.userImageURL, size: Theme.avatarSize)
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
                content(current)
            } else if let loadError = preview.loadError {
                errorState(loadError)
            } else {
                PreviewSkeleton()
            }
        }
        .animation(.default, value: current?.itemId)
    }

    /// The suggestion's details. They enter staggered when the first
    /// suggestion arrives; a Shuffle only swaps their contents.
    private func content(_ current: CurrentMedia) -> some View {
        VStack(alignment: .leading, spacing: Theme.detailSpacing) {
            // Shuffle fades the old suggestion out before the new one
            // fades in. The actions keep their identity, so focus stays
            // on Shuffle.
            swapping(current) {
                VStack(alignment: .leading, spacing: Theme.detailSpacing) {
                    titleBlock(current)
                    MediaMetadataLine(media: current)
                        .font(Theme.metadataFont)

                    if let progress = current.progress, let remainingLabel = current.remainingLabel {
                        ResumeProgressRow(progress: progress, remainingLabel: remainingLabel)
                            .font(Theme.metadataFont)
                    }
                }
            }
            .entrance(index: 0)

            actions(current)
                .entrance(index: 1)

            if let overview = current.overview {
                swapping(current) {
                    Text(overview)
                        .font(Theme.bodyFont)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(isWide ? 3 : 4)
                        .frame(maxWidth: Theme.overviewWidth, alignment: .leading)
                }
                .entrance(index: 2)
            }

            if let loadError = preview.loadError {
                Text(loadError)
                    .foregroundStyle(Theme.danger)
            }
        }
        .entranceGroup()
    }

    private func swapping(_ current: CurrentMedia, @ViewBuilder content: () -> some View) -> some View {
        ZStack(alignment: .bottomLeading) {
            content()
                .id(current.itemId)
                .transition(
                    .asymmetric(
                        insertion: .opacity.animation(.easeOut(duration: Motion.swapIn).delay(Motion.swapOut)),
                        removal: .opacity.animation(.easeIn(duration: Motion.swapOut))
                    )
                )
        }
    }

    private var errorTitle: LocalizedStringKey {
        if preview.requiresSignIn {
            "Signed out"
        } else if preview.isLibraryEmpty {
            "Nothing to watch yet"
        } else {
            "Couldn't find something to watch"
        }
    }

    private var errorSymbol: String {
        if preview.requiresSignIn {
            "person.crop.circle.badge.exclamationmark"
        } else if preview.isLibraryEmpty {
            "tag"
        } else {
            "exclamationmark.triangle.fill"
        }
    }

    /// The suggestion could not load: say why and offer the way out. A token
    /// the server rejects needs a fresh sign-in; an empty library needs
    /// something tagged first; anything else may pass.
    private func errorState(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.detailSpacing) {
            Label {
                Text(errorTitle)
            } icon: {
                Image(systemName: errorSymbol)
                    .foregroundStyle(Color.accentColor)
                    .contentTransition(.symbolEffect(.replace))
            }
            .font(.title2.bold())
            .foregroundStyle(.white)

            Group {
                if preview.isLibraryEmpty {
                    Text("Meercast plays the videos and series tagged “meercast”. In Jellyfin, open an item, choose Edit metadata, and add the tag under Tags.")
                } else {
                    Text(message)
                }
            }
            .foregroundStyle(.white.opacity(0.75))
            .frame(maxWidth: Theme.overviewWidth, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 14) {
                if preview.requiresSignIn {
                    Button {
                        Log.info("preview.sign_in_again")
                        sessions.forgetActiveUser()
                    } label: {
                        ActionLabel(title: "Sign In Again", systemImage: "person.badge.key.fill")
                    }
                    .primaryActionStyle()
                    .focused($focus, equals: .play)
                } else {
                    Button {
                        Task { await preview.loadIfNeeded() }
                    } label: {
                        ActionLabel(title: "Try Again", systemImage: "arrow.clockwise")
                    }
                    .primaryActionStyle()
                    .focused($focus, equals: .play)
                }

                Button {
                    Log.info("preview.switch_user")
                    sessions.clearActiveSession()
                } label: {
                    ActionLabel(title: "Switch User", systemImage: "person.2")
                }
                .secondaryActionStyle()
            }
            .controlSize(.large)
            .padding(.top, 4)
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

    private func actions(_ current: CurrentMedia) -> some View {
        HStack(spacing: 14) {
            Button {
                Log.info("preview.play_pressed", ["itemId": current.itemId])
                playingMedia = current
            } label: {
                // A new suggestion gives the play symbol a small bounce, and
                // "Play" and "Resume" morph into each other.
                ActionLabel(title: current.resumePositionSeconds > 0 ? "Resume" : "Play", systemImage: "play.fill")
                    .contentTransition(.interpolate)
                    .symbolEffect(.bounce, value: current.itemId)
                    .frame(maxWidth: isWide ? nil : .infinity)
                    .padding(.horizontal, 12)
            }
            .primaryActionStyle()
            .focused($focus, equals: .play)

            // Never disabled while shuffling: disabling the focused button
            // would throw tvOS focus off it. The model ignores repeat presses.
            Button {
                Task { await preview.shuffle() }
            } label: {
                // The symbol bounces as it returns with the new pick.
                ActionLabel(title: "Shuffle", systemImage: "shuffle")
                    .symbolEffect(.bounce, value: preview.isShuffling)
                    .opacity(preview.isShuffling ? 0 : 1)
                    .overlay {
                        if preview.isShuffling {
                            ProgressView()
                        }
                    }
            }
            .secondaryActionStyle()
            .accessibilityLabel(preview.isShuffling ? "Shuffling" : "Shuffle")
        }
        .controlSize(.large)
        .padding(.top, 4)
    }
}

/// Placeholder shapes in the hero's layout while the first suggestion
/// loads, shimmering unless Reduce Motion is on.
private struct PreviewSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.detailSpacing) {
            Text("Something to watch")
                .font(Theme.titleFont)
            Text(verbatim: "2024 · 45 min · TV-14")
                .font(Theme.metadataFont)

            HStack(spacing: 14) {
                placeholderButton("Resume")
                placeholderButton("Shuffle")
            }
            .padding(.top, 4)

            Text(verbatim: "A placeholder overview long enough to wrap onto a second and third line, roughly the size of a real one.")
                .font(Theme.bodyFont)
                .lineLimit(3)
                .frame(maxWidth: Theme.overviewWidth, alignment: .leading)
        }
        .foregroundStyle(.white)
        .redacted(reason: .placeholder)
        .shimmer(isActive: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Finding something to watch")
    }

    private func placeholderButton(_ title: LocalizedStringKey) -> some View {
        Label(title, systemImage: "play.fill")
            .font(.headline)
            .hidden()
            .padding(.horizontal, 28)
            .padding(.vertical, 14)
            .background(.white.opacity(0.16), in: .capsule)
    }
}
