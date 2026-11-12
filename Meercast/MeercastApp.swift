import AVFoundation
import MeercastKit
import SwiftUI
import UIKit

@main
struct MeercastApp: App {
    @State private var sessions: SessionModel
    /// Held here, so a recreated scene does not play it again; `RootView`
    /// replays it on a warm launch.
    @State private var ident: LaunchIdent

    init() {
        // AsyncImage and Jellyfin calls share `URLSession.shared`; install the
        // larger artwork cache before anything creates that session.
        URLCache.shared = URLCache(memoryCapacity: 64 * 1024 * 1024, diskCapacity: 512 * 1024 * 1024)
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

extension LaunchIdent {
    /// The ident for `launch` as this device and its accessibility settings
    /// allow it now.
    static func current(_ launch: Launch) -> LaunchIdent {
        LaunchIdent(
            motion: MotionPolicy(reduceMotion: UIAccessibility.isReduceMotionEnabled),
            decodesHEVC: deviceDecodesHEVC(),
            assistiveTechnologyRunning: UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning,
            launch: launch
        )
    }
}

/// The app's audio session: set up for playback, except while the launch
/// ident plays.
enum AppAudioSession {
    /// `.playback` lets AirPlay continue while the app is backgrounded or
    /// the device is locked. Local video still pauses on background: AVKit
    /// pauses a player attached to a visible layer, and Picture in Picture
    /// is disabled.
    static func configureForPlayback() {
        setCategory(.playback, mode: .moviePlayback)
    }

    /// `.ambient` follows the Ring/Silent switch and mixes with, never
    /// interrupts or ducks, audio another app is playing. Activated here, so
    /// the ident's player starts in it.
    static func configureForIdent() {
        setCategory(.ambient, mode: .default)

        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            Log.warn("app.audio_session_activation_failed", ["error": error])
        }

        logCategory("ident")
    }

    /// Back to playback after the ident. The session is deactivated first,
    /// so moving to a category that does not mix never interrupts audio
    /// another app is playing. While a player still holds the session that
    /// fails, and the ident's category stays unless `force`. Returns whether
    /// the session is set up for playback again.
    static func endIdent(force: Bool) -> Bool {
        do {
            try AVAudioSession.sharedInstance().setActive(false)
        } catch {
            Log.warn("app.audio_session_busy", ["error": error, "force": force])

            guard force else {
                return false
            }
        }

        configureForPlayback()
        logCategory("playback")
        return true
    }

    private static func logCategory(_ stage: String) {
        let session = AVAudioSession.sharedInstance()

        Log.info(
            "app.audio_session",
            ["stage": stage, "category": session.category.rawValue, "mode": session.mode.rawValue, "otherAudio": session.isOtherAudioPlaying])
    }

    private static func setCategory(_ category: AVAudioSession.Category, mode: AVAudioSession.Mode) {
        do {
            try AVAudioSession.sharedInstance().setCategory(category, mode: mode)
        } catch {
            Log.error("app.audio_session_failed", ["error": error, "category": category.rawValue])
        }
    }
}

/// Routing is derived from session state: no active user means setup,
/// otherwise preview (which presents playback). The launch ident covers both
/// while the session restores and the first screen loads, and again on a
/// warm launch while the preview refreshes its suggestion.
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
                    .transition(.opacity)
            } else {
                SetupView(sessions: sessions)
                    .transition(.opacity)
            }
        }
        .animation(screenChange, value: sessions.session.map(ObjectIdentifier.init))
        // Under the ident the screen loads but takes no input or focus
        // until the ident has handed the audio session back to playback, so
        // nothing plays under its session; focus then lands on the screen's
        // default focus.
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
        // SF Symbol effects bounce and wiggle; Reduce Motion turns them off
        // for every screen at once.
        .symbolEffectsRemoved(motion.reduceMotion)
    }

    /// Replays the ident on a warm launch, as early as the scene leaves the
    /// background (inactive, before active), so it covers the screen from the
    /// start while the preview refreshes its suggestion underneath. The
    /// continuous clock keeps counting while the device sleeps.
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
