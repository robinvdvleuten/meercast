import MeercastKit
import SwiftUI

/// Onboarding in steps: pick a server (typed, recent, or found on the
/// network), pick a profile, and approve this device with Quick Connect.
struct SetupView: View {
    private enum Focus: Hashable {
        case connect
        case cancel
        case retry
        case user(String?)
    }

    let sessions: SessionModel

    @State private var setup: ServerSetupModel
    @State private var draftServerUrl = ""
    @FocusState private var focus: Focus?
    @Namespace private var artwork
    @Environment(\.motion) private var motion

    init(sessions: SessionModel) {
        self.sessions = sessions
        _setup = State(initialValue: ServerSetupModel(sessions: sessions))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.setupSpacing) {
                header

                if let server = setup.connectedServer {
                    serverSummary(server)

                    if setup.status == .quickConnectPending, let quickConnect = setup.quickConnect {
                        quickConnectPanel(quickConnect)
                    } else if setup.status != .failed {
                        users(server)
                    }
                } else {
                    serverStep
                }

                if let message = setup.message ?? sessions.restoreError {
                    Text(message)
                        .foregroundStyle(Theme.danger)
                }

                if setup.status == .failed, setup.connectedServer != nil {
                    Button(action: retry) {
                        ActionLabel(title: "Try Again", systemImage: "arrow.clockwise")
                    }
                    .primaryActionStyle()
                    .controlSize(.large)
                    .focused($focus, equals: .retry)
                }
            }
            .frame(maxWidth: Theme.contentMaxWidth, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 40)
            .frame(maxWidth: .infinity)
            // Each step settles into the next: the server collapses into its
            // summary, the profiles give way to Quick Connect, and the chosen
            // profile's photo moves into the panel.
            .animation(motion.layoutChange, value: setup.status)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.background)
        // Also where focus goes when the focused profile disappears (for the
        // Quick Connect panel, say), so it never falls to Change Server.
        .defaultFocus($focus, preferredFocus)
        .task {
            await setup.reconnectSavedServerIfNeeded()
        }
        .task(id: setup.canEditServer) {
            if setup.canEditServer, setup.connectedServer == nil {
                await setup.discoverServers()
            }
        }
        .onDisappear {
            setup.stopPolling()
        }
        .onChange(of: setup.serverUrl, initial: true) { _, serverUrl in
            draftServerUrl = serverUrl
        }
        .onChange(of: setup.status) { _, status in
            switch status {
            case .serverReady: focus = .user(setup.connectedServer?.users.first?.id)
            case .quickConnectPending: focus = .cancel
            case .failed: focus = setup.connectedServer == nil ? .connect : .retry
            case .editingServer: focus = .connect
            case .loadingServer, .authenticated: break
            }
        }
    }

    private var preferredFocus: Focus {
        switch setup.status {
        case .serverReady: .user(setup.connectedServer?.users.first?.id)
        case .quickConnectPending: .cancel
        case .failed where setup.connectedServer != nil: .retry
        case .editingServer, .loadingServer, .failed, .authenticated: .connect
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text("Meercast")
            } icon: {
                BrandMark(height: Theme.setupMarkHeight, relativeTo: .largeTitle)
            }
            .font(.largeTitle.bold())

            Text(subtitle)
                .foregroundStyle(.secondary)
        }
    }

    private var subtitle: LocalizedStringKey {
        switch setup.status {
        case .quickConnectPending: "Approve this device to finish signing in."
        case .serverReady, .authenticated: "Choose your profile to start watching."
        case .editingServer, .loadingServer, .failed:
            setup.connectedServer == nil ? "Connect to your Jellyfin server to start watching." : "Something went wrong signing in."
        }
    }

    // MARK: Server

    private var serverStep: some View {
        VStack(alignment: .leading, spacing: Theme.setupSpacing) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Jellyfin server")
                    .font(.headline)
                ServerAddressField(draft: $draftServerUrl, isEnabled: setup.canEditServer, onSubmit: connect)

                if setup.status == .loadingServer {
                    StatusRow(text: "Connecting...")
                } else {
                    Button(action: connect) {
                        ActionLabel(title: "Connect", systemImage: "arrow.right.circle.fill")
                    }
                    .primaryActionStyle()
                    .controlSize(.large)
                    .disabled(!setup.canEditServer)
                    .focused($focus, equals: .connect)
                }
            }

            if setup.canEditServer {
                recentServers

                // Without the multicast entitlement the search cannot even be
                // sent; offering it would only ever say "nothing found".
                if setup.isDiscoveryAvailable {
                    discoveredServers
                }
            }
        }
    }

    @ViewBuilder
    private var recentServers: some View {
        if !sessions.recentServers.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Recent")
                    .font(.headline)

                ForEach(Array(sessions.recentServers.enumerated()), id: \.element.id) { index, server in
                    ServerChoice(name: server.name, address: server.url, systemImage: "clock.arrow.circlepath") {
                        connect(to: server.url)
                    }
                    .entrance(index: index)
                }
            }
            .entranceGroup()
        }
    }

    private var discoveredServers: some View {
        let recentUrls = Set(sessions.recentServers.map { $0.url.lowercased() })
        let servers = setup.discoveredServers.filter { server in
            !recentUrls.contains((try? normalizeServerUrl(server.address))?.lowercased() ?? server.address)
        }

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Text("On your network")
                    .font(.headline)

                Spacer(minLength: 0)

                if setup.isDiscovering {
                    ProgressView()
                        .accessibilityLabel("Searching")
                } else {
                    Button {
                        Task { await setup.discoverServers() }
                    } label: {
                        ActionLabel(title: "Search Again", systemImage: "arrow.clockwise")
                    }
                    .secondaryActionStyle()
                    .controlSize(.small)
                }
            }

            if servers.isEmpty, !setup.isDiscovering {
                Text(
                    setup.discoveredServers.isEmpty
                        ? "No servers found. Make sure this device is on the same network, or enter the address above."
                        : "No other servers found."
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            ForEach(Array(servers.enumerated()), id: \.element.id) { index, server in
                ServerChoice(name: server.name, address: server.address, systemImage: "wifi") {
                    connect(to: server.address)
                }
                .entrance(index: index)
            }
        }
        // Discovery fills the list in later; stagger the servers when the
        // first ones arrive, not when the empty list appears.
        .entranceGroup(isReady: !servers.isEmpty)
    }

    /// The chosen server, collapsed once it is connected.
    private func serverSummary(_ server: ServerSetupModel.ConnectedServer) -> some View {
        HStack(spacing: 16) {
            Image(systemName: "server.rack")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(server.details.serverName ?? String(localized: "Jellyfin server"))
                    .font(.headline)
                Text(
                    [server.api.baseURL.host() ?? server.serverUrl, server.details.version.map { "Jellyfin \($0)" }].compactMap(\.self).joined(separator: " · ")
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .accessibilityElement(children: .combine)

            Spacer(minLength: 0)

            Button(action: setup.editServer) {
                ActionLabel(title: "Change Server", systemImage: "arrow.left.arrow.right")
            }
            .secondaryActionStyle()
            #if os(iOS)
                .controlSize(.small)
            #endif
            .fixedSize()
        }
        .padding(16)
        .background(Theme.surface, in: .rect(cornerRadius: 16))
    }

    // MARK: Profiles

    /// "Who's watching?": one profile per public user, with their photo.
    private func users(_ server: ServerSetupModel.ConnectedServer) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Who's watching?")
                .font(.title2.bold())

            if server.users.isEmpty {
                Text("No public users are available on this server.")
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: Theme.profileTileWidth), spacing: Theme.profileSpacing, alignment: .top)],
                alignment: .leading,
                spacing: Theme.profileSpacing
            ) {
                ForEach(Array(server.users.enumerated()), id: \.element.id) { index, user in
                    profile(user, imageURL: server.api.userImageURL(userId: user.id, tag: user.primaryImageTag))
                        .entrance(index: index)
                }
            }
            .entranceGroup(isReady: !server.users.isEmpty)
        }
    }

    private func profile(_ user: PublicUser, imageURL: URL?) -> some View {
        let isSelected = setup.selectedUser?.id == user.id
        let isSaved = sessions.isSaved(user.id)

        return Button {
            Task { await setup.select(user) }
        } label: {
            ProfileTile(name: user.name, imageURL: imageURL, isSaved: isSaved, isSelected: isSelected, userId: user.id, namespace: artwork)
        }
        .profileButtonStyle()
        .disabled(setup.status != .serverReady)
        .focused($focus, equals: .user(user.id))
        .accessibilityLabel("Select \(user.name ?? String(localized: "Jellyfin user"))")
        .accessibilityHint(isSaved ? "Saved session" : "Requires Quick Connect once")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// A profile: photo, name, and whether it needs Quick Connect. On tvOS
    /// the tile lifts with a white ring while focused.
    private struct ProfileTile: View {
        let name: String?
        let imageURL: URL?
        let isSaved: Bool
        let isSelected: Bool
        let userId: String?
        let namespace: Namespace.ID

        @Environment(\.isFocused) private var isFocused
        @Environment(\.motion) private var motion

        var body: some View {
            VStack(spacing: 10) {
                UserAvatar(name: name, imageURL: imageURL, size: Theme.profileAvatarSize)
                    .matchedArtwork(id: userId, in: namespace)
                    .overlay {
                        Circle().strokeBorder(ringColor, lineWidth: isFocused || isSelected ? 5 : 0)
                    }
                    .scaleEffect(isFocused ? motion.focusScale : 1)
                    .shadow(color: .black.opacity(isFocused ? 0.5 : 0), radius: 18, y: 10)

                VStack(spacing: 2) {
                    Text(name ?? String(localized: "Unnamed user"))
                        .font(.headline)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                    Text(isSaved ? "Saved" : "Quick Connect")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .foregroundStyle(isFocused ? .white : .primary)
            }
            .frame(width: Theme.profileTileWidth)
            .contentShape(.rect)
            .animation(.motionQuick, value: isFocused)
        }

        private var ringColor: Color {
            isFocused ? .white : .accentColor
        }
    }

    // MARK: Quick Connect

    private func quickConnectPanel(_ quickConnect: QuickConnectSession) -> some View {
        let name = setup.selectedUser?.name ?? "the selected user"

        return VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 16) {
                if let user = setup.selectedUser {
                    UserAvatar(
                        name: user.name,
                        imageURL: setup.connectedServer?.api.userImageURL(userId: user.id, tag: user.primaryImageTag),
                        size: Theme.quickConnectAvatarSize
                    )
                    .matchedArtwork(id: user.id, in: artwork)
                }

                Text("Sign in as \(name)")
                    .font(.title2.bold())
                    .fixedSize(horizontal: false, vertical: true)
            }

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 40) {
                    quickConnectCode(quickConnect)
                    quickConnectSteps(name: name)
                }

                VStack(alignment: .leading, spacing: 24) {
                    quickConnectCode(quickConnect)
                    quickConnectSteps(name: name)
                }
            }

            HStack(spacing: 16) {
                StatusRow(text: "Waiting for approval...")

                Spacer(minLength: 0)

                Button(action: setup.cancelQuickConnect) {
                    ActionLabel(title: "Cancel", systemImage: "xmark")
                }
                .secondaryActionStyle()
                .focused($focus, equals: .cancel)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: .rect(cornerRadius: 20))
    }

    private func quickConnectCode(_ quickConnect: QuickConnectSession) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Your code")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(quickConnect.code)
                .font(.system(size: Theme.quickConnectCodeSize, weight: .bold, design: .monospaced))
                .kerning(Theme.quickConnectCodeSize / 8)
                .foregroundStyle(Color.accentColor)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .accessibilityLabel(quickConnect.code.map(String.init).joined(separator: " "))
                #if os(iOS)
                    .textSelection(.enabled)
                #endif

            if let expiresAt = setup.quickConnectExpiresAt {
                QuickConnectCountdown(expiresAt: expiresAt)
            }
        }
        .fixedSize()
    }

    private func quickConnectSteps(name: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            QuickConnectStep(number: 1, text: "Open Jellyfin on a phone, computer, or TV signed in as \(name).")
            QuickConnectStep(number: 2, text: "Go to your profile settings and choose Quick Connect.")
            QuickConnectStep(number: 3, text: "Enter the code and select Authorize.")
        }
    }

    // MARK: Actions

    private func connect() {
        connect(to: draftServerUrl)
    }

    private func connect(to serverUrl: String) {
        draftServerUrl = serverUrl
        Task { await setup.connect(to: serverUrl) }
    }

    /// After a failed sign-in, reconnects to the same server for a fresh
    /// profile list.
    private func retry() {
        connect(to: setup.serverUrl)
    }
}

/// The server URL field and its live hint. The draft is read only here, so
/// typing redraws the field and hint, not the whole setup screen.
private struct ServerAddressField: View {
    @Binding var draft: String
    let isEnabled: Bool
    let onSubmit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Server URL", text: $draft, prompt: Text(verbatim: "192.168.1.10:8096"))
                .textContentType(.URL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                #if os(iOS)
                    .keyboardType(.URL)
                    .padding(14)
                    .background(Theme.surface, in: .rect(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border))
                #endif
                .submitLabel(.go)
                .disabled(!isEnabled)
                .onSubmit(onSubmit)
                .accessibilityLabel("Jellyfin server URL")

            hint
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var hint: some View {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.isEmpty {
            Text("The address you use to open Jellyfin in a browser, like 192.168.1.10:8096 or jellyfin.example.com.")
                .foregroundStyle(.secondary)
        } else {
            switch Result(catching: { try normalizeServerUrl(trimmed) }) {
            case .success(let url):
                let addedScheme = !trimmed.contains("://")

                Text(addedScheme ? "Connects to \(url). Type http:// first if your server doesn't use HTTPS." : "Connects to \(url).")
                    .foregroundStyle(.secondary)
            case .failure(let error):
                Text(errorMessage(error, fallback: String(localized: "Enter a valid Jellyfin server URL.")))
                    .foregroundStyle(Theme.danger)
            }
        }
    }
}

/// A server to connect to with one press: a recent one or one found on the
/// local network.
private struct ServerChoice: View {
    let name: String?
    let address: String
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: systemImage)
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: Theme.serverChoicePadding * 2)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(name ?? address)
                        .font(.headline)
                        .foregroundStyle(.primary)

                    if name != nil {
                        Text(address)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Theme.serverChoicePadding)
            .padding(.vertical, Theme.serverChoicePadding * 0.75)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: .rect(cornerRadius: 12))
            .contentShape(.rect)
        }
        #if os(tvOS)
            .buttonStyle(.card)
        #else
            .buttonStyle(PressableButtonStyle())
        #endif
        .accessibilityLabel(name.map { "\($0), \(address)" } ?? address)
    }
}

private struct QuickConnectStep: View {
    let number: Int
    let text: LocalizedStringKey

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)")
                .font(.subheadline.weight(.bold))
                .frame(width: Theme.stepBadgeSize, height: Theme.stepBadgeSize)
                .background(Theme.border, in: .circle)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// "Code expires in 4:32", ticking every second.
private struct QuickConnectCountdown: View {
    let expiresAt: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = max(0, Int(expiresAt.timeIntervalSince(context.date).rounded(.up)))

            Text("Code expires in \(Duration.seconds(remaining).formatted(.time(pattern: .minuteSecond)))")
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .numericTextTransition(countsDown: true)
                .animation(.motionQuick, value: remaining)
        }
    }
}
