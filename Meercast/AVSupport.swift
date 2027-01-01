import AVFoundation
import MeercastKit
import UIKit

enum AppAudioSession {
    static func configureForPlayback() {
        setCategory(.playback, mode: .moviePlayback)
    }

    /// `.ambient` mixes with, never interrupts or ducks, audio another app is playing.
    static func configureForIdent() {
        setCategory(.ambient, mode: .default)

        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            Log.warn("app.audio_session_activation_failed", ["error": error])
        }

        logCategory("ident")
    }

    /// Deactivates before switching to `.playback` so moving to a non-mixing
    /// category never interrupts another app's audio. Returns whether the
    /// session is configured for playback again.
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
            ["stage": stage, "category": session.category.rawValue, "mode": session.mode.rawValue, "otherAudio": session.isOtherAudioPlaying]
        )
    }

    private static func setCategory(_ category: AVAudioSession.Category, mode: AVAudioSession.Mode) {
        do {
            try AVAudioSession.sharedInstance().setCategory(category, mode: mode)
        } catch {
            Log.error("app.audio_session_failed", ["error": error, "category": category.rawValue])
        }
    }
}

final class PlayerLayerView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }

    // Swift cannot express `layerClass` to the type system.
    // swift-format-ignore: NeverForceUnwrap
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    init(backgroundColor: UIColor = .clear, allowsInteraction: Bool = false) {
        super.init(frame: .zero)
        self.backgroundColor = backgroundColor
        isUserInteractionEnabled = allowsInteraction
        playerLayer.videoGravity = .resizeAspect
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}
