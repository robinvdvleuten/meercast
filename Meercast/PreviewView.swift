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
        .onChange(of: current != nil || preview.loadError != nil) { _, hasAction in
            if hasAction {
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
                } else if current == nil, preview.loadError == nil {
                    Theme.surface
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
                // Shuffle fades the old suggestion out before the new one
                // fades in. The actions keep their identity, so focus stays
                // on Shuffle.
                swapping(current) {
                    VStack(alignment: .leading, spacing: Theme.detailSpacing) {
                        titleBlock(current)
                        metadata(current)

                        if let progress = current.progress, let remainingLabel = current.remainingLabel {
                            resumeProgress(progress, remainingLabel)
                        }
                    }
                }

                actions(current)

                if let overview = current.overview {
                    swapping(current) {
                        Text(overview)
                            .font(Theme.bodyFont)
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(isWide ? 3 : 4)
                            .frame(maxWidth: Theme.overviewWidth, alignment: .leading)
                    }
                }

                if let loadError = preview.loadError {
                    Text(loadError)
                        .foregroundStyle(Theme.danger)
                }
            } else if let loadError = preview.loadError {
                errorState(loadError)
            } else {
                PreviewSkeleton()
            }
        }
        .animation(.default, value: current?.itemId)
    }

    private func swapping(_ current: CurrentMedia, @ViewBuilder content: () -> some View) -> some View {
        ZStack(alignment: .bottomLeading) {
            content()
                .id(current.itemId)
                .transition(
                    .asymmetric(
                        insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.12)),
                        removal: .opacity.animation(.easeIn(duration: 0.12))
                    )
                )
        }
    }

    /// The suggestion could not load: say why and offer the way out. A token
    /// the server rejects needs a fresh sign-in; anything else may pass.
    private func errorState(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.detailSpacing) {
            Label {
                Text(preview.requiresSignIn ? "Signed out" : "Couldn't find something to watch")
            } icon: {
                Image(systemName: preview.requiresSignIn ? "person.crop.circle.badge.exclamationmark" : "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.accentColor)
            }
            .font(.title2.bold())
            .foregroundStyle(.white)

            Text(message)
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

            // Never disabled while shuffling: disabling the focused button
            // would throw tvOS focus off it. The model ignores repeat presses.
            Button {
                Task { await preview.shuffle() }
            } label: {
                ActionLabel(title: "Shuffle", systemImage: "shuffle")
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
/// loads, pulsing unless Reduce Motion is on.
private struct PreviewSkeleton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.detailSpacing) {
            Text("Something to watch")
                .font(Theme.titleFont)
            Text("2024 · 45 min · TV-14")
                .font(Theme.metadataFont)

            HStack(spacing: 14) {
                placeholderButton("Resume")
                placeholderButton("Shuffle")
            }
            .padding(.top, 4)

            Text("A placeholder overview long enough to wrap onto a second and third line, roughly the size of a real one.")
                .font(Theme.bodyFont)
                .lineLimit(3)
                .frame(maxWidth: Theme.overviewWidth, alignment: .leading)
        }
        .foregroundStyle(.white)
        .redacted(reason: .placeholder)
        .phaseAnimator(reduceMotion ? [1] : [1, 0.45]) { content, opacity in
            content.opacity(opacity)
        } animation: { _ in
            .easeInOut(duration: 0.9)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Finding something to watch")
    }

    private func placeholderButton(_ title: String) -> some View {
        Label(title, systemImage: "play.fill")
            .font(.headline)
            .hidden()
            .padding(.horizontal, 28)
            .padding(.vertical, 14)
            .background(.white.opacity(0.16), in: .capsule)
    }
}
