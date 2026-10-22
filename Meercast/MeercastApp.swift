import AVFoundation
import MeercastKit
import SwiftUI

@main
struct MeercastApp: App {
    @State private var sessions = SessionModel()

    init() {
        // `.playback` lets AirPlay continue while the app is backgrounded or
        // the device is locked. Local video still pauses on background: AVKit
        // pauses a player attached to a visible layer, and Picture in Picture
        // is disabled.
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        } catch {
            Log.error("app.audio_session_failed", ["error": error])
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView(sessions: sessions)
                .preferredColorScheme(.dark)
        }
    }
}

/// Routing is derived from session state: no active user means setup,
/// otherwise preview (which presents playback).
struct RootView: View {
    let sessions: SessionModel

    var body: some View {
        if let session = sessions.session {
            PreviewView(sessions: sessions, session: session)
                .id(ObjectIdentifier(session))
        } else {
            SetupView(sessions: sessions)
        }
    }
}
