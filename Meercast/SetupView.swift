import MeercastKit
import SwiftUI

struct SetupView: View {
    private enum Focus: Hashable {
        case connect
        case cancel
        case user(String?)
    }

    let sessions: SessionModel

    @State private var setup: ServerSetupModel
    @State private var draftServerUrl = ""
    @FocusState private var focus: Focus?

    init(sessions: SessionModel) {
        self.sessions = sessions
        _setup = State(initialValue: ServerSetupModel(sessions: sessions))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Meercast")
                        .font(.largeTitle.bold())
                    Text("Connect to your Jellyfin server to start watching.")
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Jellyfin server")
                        .font(.headline)
                    serverField
                }

                if setup.status == .loadingServer {
                    StatusRow(text: "Loading server and profiles...")
                }

                if let server = setup.connectedServer {
                    users(server)
                }

                if setup.status == .quickConnectPending, let quickConnect = setup.quickConnect {
                    quickConnectPanel(quickConnect)
                }

                if let message = setup.message ?? sessions.restoreError {
                    Text(message)
                        .foregroundStyle(Theme.danger)
                }

                actions
            }
            .frame(maxWidth: Theme.contentMaxWidth, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 40)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.background)
        .defaultFocus($focus, .connect)
        .task {
            await setup.reconnectSavedServerIfNeeded()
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
            case .editingServer, .failed: focus = .connect
            case .loadingServer, .authenticated: break
            }
        }
    }

    /// The draft stays local to the field and is only committed on Connect,
    /// so typing never touches setup state.
    private var serverField: some View {
        TextField("Server URL", text: $draftServerUrl, prompt: Text(verbatim: "http://jellyfin.local:8096"))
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
            .disabled(!setup.canEditServer)
            .onSubmit(connect)
            .accessibilityLabel("Jellyfin server URL")
    }

    /// "Who's watching?": one profile per public user, with their photo.
    private func users(_ server: ServerSetupModel.ConnectedServer) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Who's watching?")
                    .font(.title2.bold())
                Text([server.details.serverName ?? "Jellyfin server", server.details.version].compactMap(\.self).joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if server.users.isEmpty {
                Text("No public users are available on this server.")
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: Theme.profileTileWidth), spacing: Theme.profileSpacing, alignment: .top)],
                alignment: .leading,
                spacing: Theme.profileSpacing
            ) {
                ForEach(server.users) { user in
                    profile(user, imageURL: server.api.userImageURL(userId: user.id, tag: user.primaryImageTag))
                }
            }
        }
    }

    private func profile(_ user: PublicUser, imageURL: URL?) -> some View {
        let isSelected = setup.selectedUser?.id == user.id
        let isSaved = sessions.isSaved(user.id)

        return Button {
            Task { await setup.select(user) }
        } label: {
            ProfileTile(name: user.name, imageURL: imageURL, isSaved: isSaved, isSelected: isSelected)
        }
        .profileButtonStyle()
        .disabled(setup.status != .serverReady)
        .focused($focus, equals: .user(user.id))
        .accessibilityLabel("Select \(user.name ?? "Jellyfin user")")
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

        @Environment(\.isFocused) private var isFocused

        var body: some View {
            VStack(spacing: 10) {
                UserAvatar(name: name, imageURL: imageURL, size: Theme.profileAvatarSize)
                    .overlay {
                        Circle().strokeBorder(ringColor, lineWidth: isFocused || isSelected ? 5 : 0)
                    }
                    .scaleEffect(isFocused ? 1.1 : 1)
                    .shadow(color: .black.opacity(isFocused ? 0.5 : 0), radius: 18, y: 10)

                VStack(spacing: 2) {
                    Text(name ?? "Unnamed user")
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
            .animation(.easeOut(duration: 0.15), value: isFocused)
        }

        private var ringColor: Color {
            isFocused ? .white : .accentColor
        }
    }

    private func quickConnectPanel(_ quickConnect: QuickConnectSession) -> some View {
        HStack(alignment: .top, spacing: 20) {
            if let user = setup.selectedUser {
                UserAvatar(
                    name: user.name,
                    imageURL: setup.connectedServer?.api.userImageURL(userId: user.id, tag: user.primaryImageTag),
                    size: Theme.quickConnectAvatarSize
                )
            }

            VStack(alignment: .leading, spacing: 12) {
                Text("Quick Connect code")
                    .font(.headline)
                Text(quickConnect.code)
                    .font(.system(size: 44, weight: .bold, design: .monospaced))
                    .kerning(6)
                    .foregroundStyle(Color.accentColor)
                    #if os(iOS)
                        .textSelection(.enabled)
                    #endif
                Text(
                    "On a signed-in Jellyfin app, open your profile, choose Quick Connect, and enter this code for \(setup.selectedUser?.name ?? "the selected user")."
                )
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                StatusRow(text: "Waiting for authorization...")
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: .rect(cornerRadius: 16))
    }

    private var actions: some View {
        HStack(spacing: 16) {
            if setup.canEditServer {
                Button("Connect", action: connect)
                    .buttonStyle(.borderedProminent)
                    .focused($focus, equals: .connect)
            }

            if setup.status == .quickConnectPending {
                Button("Cancel", action: setup.cancelQuickConnect)
                    .buttonStyle(.bordered)
                    .focused($focus, equals: .cancel)
            }

            if [.serverReady, .authenticated, .failed].contains(setup.status) {
                Button("Change server", action: setup.editServer)
                    .buttonStyle(.bordered)
            }
        }
        .controlSize(.large)
    }

    private func connect() {
        Task { await setup.connect(to: draftServerUrl) }
    }
}
