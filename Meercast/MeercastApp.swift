import MeercastKit
import SwiftUI

@main
struct MeercastApp: App {
    @State private var sessions: SessionModel
    // Held on the App so a recreated scene never replays the cold ident.
    @State private var ident: LaunchIdent

    init() {
        _sessions = State(initialValue: SessionModel())
        _ident = State(initialValue: .current(.cold))
        AppAudioSession.configureForPlayback()
    }

    var body: some Scene {
        WindowGroup {
            RootView(sessions: sessions, ident: $ident)
                .preferredColorScheme(.dark)
        }
    }
}

struct RootView: View {
    let sessions: SessionModel
    @Binding var ident: LaunchIdent

    @State private var backgroundedAt: ContinuousClock.Instant?
    @State private var playerIsUp = false
    @Environment(\.motion) private var motion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            if let session = sessions.session {
                PreviewView(sessions: sessions, session: session)
                    .id(ObjectIdentifier(session))
            } else {
                SetupView(sessions: sessions)
            }
        }
        // Cut without cross-fade so the outgoing screen cannot retain tvOS focus.
        .animation(nil, value: sessions.session.map(ObjectIdentifier.init))
        .disabled(!ident.allowsInput)
        .accessibilityHidden(!ident.allowsInput)
        .overlay {
            if ident.isVisible {
                LaunchIdentOverlay(ident: $ident)
            }
        }
        .onPreferenceChange(PlayerIsUpKey.self) { isUp in
            playerIsUp = isUp
        }
        .onChange(of: scenePhase) { _, phase in
            returned(to: phase)
        }
        .symbolEffectsRemoved(motion.reduceMotion)
    }

    /// Continuous clock keeps advancing while Apple TV sleeps.
    private func returned(to phase: ScenePhase) {
        if phase == .background {
            backgroundedAt = .now
            return
        }

        guard let backgroundedAt else {
            return
        }

        self.backgroundedAt = nil

        if ident.replaysOnReturn(after: .now - backgroundedAt, playerIsUp: playerIsUp) {
            ident = .current(.warm)
        }
    }
}
