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
                    StatusRow(text: "Loading server and public users...")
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

    private func users(_ server: ServerSetupModel.ConnectedServer) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Jellyfin users")
                .font(.headline)
            Text([server.details.serverName ?? "Jellyfin server", server.details.version].compactMap(\.self).joined(separator: " · "))
                .font(.subheadline)
                .foregroundStyle(.secondary)

            if server.users.isEmpty {
                Text("No public users are available on this server.")
                    .foregroundStyle(.secondary)
            }

            ForEach(server.users) { user in
                userRow(user)
            }
        }
    }

    private func userRow(_ user: PublicUser) -> some View {
        let isSelected = setup.selectedUser?.id == user.id

        return Button {
            Task { await setup.select(user) }
        } label: {
            HStack(spacing: 14) {
                Text(avatarInitials(user.name))
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(avatarColor(user.name), in: .circle)

                VStack(alignment: .leading, spacing: 2) {
                    Text(user.name ?? "Unnamed user")
                        .font(.body.weight(.semibold))
                    Text(sessions.isSaved(user.id) ? "Saved session" : "Requires Quick Connect once")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                }
            }
            .padding(14)
            #if os(iOS)
                .background(Theme.surface, in: .rect(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(isSelected ? Color.accentColor : Theme.border))
            #endif
            .contentShape(.rect)
        }
        .rowButtonStyle()
        .disabled(setup.status != .serverReady)
        .focused($focus, equals: .user(user.id))
        .accessibilityLabel("Select \(user.name ?? "Jellyfin user")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func quickConnectPanel(_ quickConnect: QuickConnectSession) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Quick Connect code")
                .font(.headline)
            Text(quickConnect.code)
                .font(.system(size: 44, weight: .bold, design: .monospaced))
                .kerning(6)
                #if os(iOS)
                    .textSelection(.enabled)
                #endif
            Text("Authorize this code in Jellyfin for \(setup.selectedUser?.name ?? "the selected user").")
                .foregroundStyle(.secondary)
            StatusRow(text: "Waiting for authorization...")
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
