import AVFoundation
import MeercastKit
import SwiftUI

@main
struct MeercastApp: App {
    @State private var sessions: SessionModel

    init() {
        // AsyncImage and Jellyfin calls share `URLSession.shared`; install the
        // larger artwork cache before anything creates that session.
        URLCache.shared = URLCache(memoryCapacity: 64 * 1024 * 1024, diskCapacity: 512 * 1024 * 1024)
        _sessions = State(initialValue: SessionModel())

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

    @Environment(\.motion) private var motion

    var body: some View {
        ZStack {
            if let session = sessions.session {
                PreviewView(sessions: sessions, session: session)
                    .id(ObjectIdentifier(session))
                    .transition(.opacity)
            } else {
                SetupView(sessions: sessions)
                    .transition(.opacity)
            }
        }
        .animation(screenChange, value: sessions.session.map(ObjectIdentifier.init))
        // SF Symbol effects bounce and wiggle; Reduce Motion turns them off
        // for every screen at once.
        .symbolEffectsRemoved(motion.reduceMotion)
    }

    /// Signing in, switching user and changing server cross-fade between the
    /// screens on iPhone and iPad. tvOS cuts: during a cross-fade the
    /// outgoing screen's buttons are still on screen and could keep or take
    /// focus from the screen replacing it.
    private var screenChange: Animation? {
        #if os(tvOS)
            nil
        #else
            .motionStandard
        #endif
    }
}
