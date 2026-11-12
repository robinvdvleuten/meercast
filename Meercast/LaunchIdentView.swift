import AVFoundation
import MeercastKit
import SwiftUI
import UIKit

/// The logo ident over the app at launch, cold or warm. The app underneath
/// restores its session and loads its first screen, or refreshes it,
/// meanwhile; `LaunchIdent` decides what
/// shows, this view plays the video and reports what happened. A tap on
/// iPhone and iPad, and Select, Play/Pause or Menu on the Siri Remote, skip
/// it.
struct LaunchIdentOverlay: View {
    @Binding var ident: LaunchIdent

    @State private var player = IdentPlayer()
    @FocusState private var isFocused: Bool
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        // One full-screen button: a tap, or Select on the Siri Remote, skips.
        // It keeps taps and tvOS focus until the app takes input (a press
        // while it fades out does nothing, and Menu still cannot leave the
        // app), then gives focus up to the screen's default focus.
        Button {
            end(.skipped)
        } label: {
            GeometryReader { proxy in
                ZStack {
                    // The launch screen, the video's first and last frames
                    // and the app share this colour, so aspect-fit
                    // letterboxing and the moment before the first frame are
                    // invisible.
                    Theme.background
                    IdentVideoLayer(player: player)
                        .opacity(ident.showsVideo ? 1 : 0)
                }
                .task {
                    await play(in: proxy.size)
                }
                .task {
                    try? await Task.sleep(for: .seconds(LaunchIdent.Deadline.firstFrame.delay))
                    deadlinePassed(.firstFrame)
                }
            }
            .ignoresSafeArea()
        }
        .buttonStyle(IdentButtonStyle())
        .disabled(ident.allowsInput)
        .opacity(ident.phase == .fadingOut ? 0 : 1)
        .accessibilityHidden(true)
        #if os(tvOS)
            // Holds focus while it covers the app, so the remote's buttons
            // reach it; Menu skips it instead of leaving the app.
            .focused($isFocused)
            .focusEffectDisabled()
            .onPlayPauseCommand {
                end(.skipped)
            }
            .onExitCommand {
                end(.skipped)
            }
        #endif
        .task(id: ident.phase == .playing) {
            guard ident.phase == .playing else {
                return
            }

            try? await Task.sleep(for: .seconds(LaunchIdent.Deadline.end.delay))
            deadlinePassed(.end)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                end(.backgrounded)
            }
        }
        // The ident is hidden from VoiceOver and Switch Control, which would
        // find nothing to navigate until it ends; turning either on ends it.
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.voiceOverStatusDidChangeNotification)) { _ in
            endForAssistiveTechnology()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.switchControlStatusDidChangeNotification)) { _ in
            endForAssistiveTechnology()
        }
        .onDisappear {
            player.stop()
        }
    }

    private func play(in size: CGSize) async {
        isFocused = true

        let framing = IdentFraming(width: size.width, height: size.height)
        let url = framing.resourceNames.lazy
            .compactMap { Bundle.main.url(forResource: $0, withExtension: IdentFraming.resourceExtension) }
            .first

        guard let url else {
            Log.error("ident.resource_missing", ["framing": framing.rawValue])
            end(.failed)
            return
        }

        Log.info("ident.started", ["launch": ident.launch.rawValue, "framing": framing.rawValue, "resource": url.deletingPathExtension().lastPathComponent])

        for await event in player.play(url) {
            switch event {
            case .firstFrame:
                Log.info("ident.first_frame")
                ident.didShowFirstFrame()
            case .ended:
                end(.ended)
            case .failed(let error):
                Log.error("ident.failed", ["error": error])
                end(.failed)
            }
        }
    }

    private func endForAssistiveTechnology() {
        if UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning {
            end(.assistiveTechnology)
        }
    }

    private func deadlinePassed(_ deadline: LaunchIdent.Deadline) {
        update { $0.deadlinePassed(deadline) }
    }

    private func end(_ reason: LaunchIdent.EndReason) {
        update { $0.end(reason) }
    }

    /// Applies `change`; when it ended the ident, fades the last frame out
    /// over the app and stops the player (fading its sound out when it was
    /// cut short), which hands the audio session back to playback and then
    /// lets the app take input. Without a fade that happens in this same
    /// update.
    private func update(_ change: (inout LaunchIdent) -> Bool) {
        var next = ident

        guard change(&next) else {
            return
        }

        if next.endReason == .stalled {
            Log.warn("ident.stalled", ["phase": "\(ident.phase)"])
        } else {
            Log.info("ident.ended", ["reason": next.endReason?.rawValue])
        }

        if next.phase == .fadingOut {
            withAnimation(.motionCrossFade) {
                ident = next
            } completion: {
                ident.didFadeOut()
            }
        } else {
            ident = next
        }

        player.finish(fadingAudio: next.fadesAudio) {
            Log.info("ident.input_allowed")
            ident.didHandBackAudio()
        }
    }
}

/// Plays one bundled video into a layer, with no controls, AirPlay route,
/// Picture in Picture, Now Playing info or remote commands: a bare `AVPlayer`
/// publishes none of them, and external playback is turned off.
@MainActor
final class IdentPlayer {
    enum Event: Sendable {
        case firstFrame
        case ended
        case failed((any Error)?)
    }

    fileprivate lazy var view = PlayerLayerView()

    private var player: AVPlayer?
    private var audioTrack: AVAssetTrack?
    private var finishing: Task<Void, Never>?
    private var events: AsyncStream<Event>.Continuation?
    private var observations: [NSKeyValueObservation] = []
    private var notificationObservers: [any NSObjectProtocol] = []
    private var ownsAudioSession = false

    /// Starts `url` and reports its first frame on screen, its end, or its
    /// failure, until `stop()`.
    func play(_ url: URL) -> AsyncStream<Event> {
        let (stream, events) = AsyncStream.makeStream(of: Event.self)
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)

        player.allowsExternalPlayback = false
        player.actionAtItemEnd = .pause
        self.player = player
        self.events = events
        view.playerLayer.player = player

        observations = [
            view.playerLayer.observe(\.isReadyForDisplay, options: [.new]) { layer, _ in
                if layer.isReadyForDisplay {
                    events.yield(.firstFrame)
                }
            },
            item.observe(\.status, options: [.new]) { item, _ in
                if item.status == .failed {
                    events.yield(.failed(item.error))
                }
            },
        ]
        notificationObservers = [
            NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { _ in
                events.yield(.ended)
            },
            NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) {
                notification in
                events.yield(.failed(notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? any Error))
            },
        ]

        // Mixes with other apps' audio and follows the Ring/Silent switch;
        // active before the player starts, so the player never activates a
        // session of another category.
        ownsAudioSession = true
        AppAudioSession.configureForIdent()
        player.play()

        Task { [weak self] in
            let track = try? await item.asset.loadTracks(withMediaType: .audio).first
            self?.audioTrack = track
        }

        return stream
    }

    /// Holds the current frame on screen for the picture's fade out, and
    /// gives the audio session back to playback. With `fadingAudio` the
    /// sound first ramps down to silence over `Motion.crossFade` instead of
    /// stopping mid-waveform, which clicks.
    ///
    /// `handedBack` runs once the session is set up for playback again: at
    /// once without a fade (or when nothing played), after the ramp with
    /// one. If the paused player still held the session it does not run;
    /// `stop()` forces the hand-back, and the app takes input once the
    /// ident is gone either way.
    ///
    /// A skip before the audio track has loaded (a few milliseconds) stops
    /// without a ramp; the sting is digital silence for its first 0.395 s,
    /// so that cannot click.
    func finish(fadingAudio: Bool, handedBack: @escaping @MainActor () -> Void) {
        guard finishing == nil else {
            return
        }

        guard let player else {
            handedBack()
            return
        }

        guard fadingAudio, let audioTrack, let item = player.currentItem else {
            player.pause()

            if releaseAudioSession() {
                handedBack()
            }

            return
        }

        let ramp = AVMutableAudioMixInputParameters(track: audioTrack)
        let duration = CMTime(seconds: Motion.crossFade, preferredTimescale: 600)

        ramp.setVolumeRamp(fromStartVolume: 1, toEndVolume: 0, timeRange: CMTimeRange(start: item.currentTime(), duration: duration))

        let mix = AVMutableAudioMix()
        mix.inputParameters = [ramp]
        item.audioMix = mix

        finishing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Motion.crossFade))

            guard let self else {
                return
            }

            self.player?.pause()

            if releaseAudioSession() {
                handedBack()
            }
        }
    }

    /// Tears the player down once a fading sound has finished, so leaving
    /// for the background does not cut it off either.
    func stop() {
        observations = []
        notificationObservers.forEach(NotificationCenter.default.removeObserver)
        notificationObservers = []
        events?.finish()
        events = nil

        let finishing = finishing

        Task {
            await finishing?.value
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            view.playerLayer.player = nil
            player = nil
            releaseAudioSession(force: true)
        }
    }

    /// The session goes back to playback once: on pause, or, if the paused
    /// player still held it, on `stop()` once the player let go.
    /// Returns whether the session is no longer the ident's.
    @discardableResult
    private func releaseAudioSession(force: Bool = false) -> Bool {
        if ownsAudioSession, AppAudioSession.endIdent(force: force) {
            ownsAudioSession = false
        }

        return !ownsAudioSession
    }
}

/// The ident as it is: no press highlight, and no focus lift on tvOS.
private struct IdentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
    }
}

private struct IdentVideoLayer: UIViewRepresentable {
    let player: IdentPlayer

    func makeUIView(context: Context) -> PlayerLayerView {
        player.view
    }

    func updateUIView(_ view: PlayerLayerView, context: Context) {}
}

final class PlayerLayerView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }

    // Swift cannot express `layerClass` to the type system.
    // swift-format-ignore: NeverForceUnwrap
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        playerLayer.videoGravity = .resizeAspect
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}
