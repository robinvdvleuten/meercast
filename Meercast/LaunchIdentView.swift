import AVFoundation
import MeercastKit
import SwiftUI
import UIKit

@MainActor
extension LaunchIdent {
    static var isAssistiveTechnologyRunning: Bool {
        UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning
    }

    static func current(_ launch: Launch) -> LaunchIdent {
        LaunchIdent(
            motion: MotionPolicy(reduceMotion: UIAccessibility.isReduceMotionEnabled),
            decodesHEVC: deviceDecodesHEVC(),
            assistiveTechnologyRunning: isAssistiveTechnologyRunning,
            launch: launch
        )
    }
}

struct LaunchIdentOverlay: View {
    @Binding var ident: LaunchIdent

    @State private var player = IdentPlayer()
    @FocusState private var isFocused: Bool
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Button {
            end(.skipped)
        } label: {
            ZStack {
                Theme.background
                IdentVideoLayer(player: player)
                    .opacity(ident.showsVideo ? 1 : 0)
            }
            .task {
                await play()
            }
            .task {
                try? await Task.sleep(for: .seconds(LaunchIdent.Deadline.firstFrame.delay))

                if !Task.isCancelled {
                    deadlinePassed(.firstFrame)
                }
            }
            .ignoresSafeArea()
        }
        .buttonStyle(SelfFocusedButtonStyle())
        .disabled(ident.allowsInput)
        .opacity(ident.phase == .fadingOut ? 0 : 1)
        .accessibilityHidden(true)
        .focused($isFocused)
        .focusEffectDisabled()
        .onPlayPauseCommand {
            end(.skipped)
        }
        .onExitCommand {
            end(.skipped)
        }
        .task(id: ident.phase == .playing) {
            guard ident.phase == .playing else {
                return
            }

            try? await Task.sleep(for: .seconds(LaunchIdent.Deadline.end.delay))

            if !Task.isCancelled {
                deadlinePassed(.end)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                end(.backgrounded)
            }
        }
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

    private func play() async {
        isFocused = true

        guard let videoURL = Bundle.main.url(forResource: "ident-landscape", withExtension: "mp4") else {
            Log.error("ident.resource_missing")
            end(.failed)
            return
        }

        let stingURL = Bundle.main.url(forResource: "ident-sting", withExtension: "m4a")

        Log.info("ident.started", ["launch": ident.launch.rawValue])

        for await event in player.play(videoURL: videoURL, stingURL: stingURL) {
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
        if LaunchIdent.isAssistiveTechnologyRunning {
            end(.assistiveTechnology)
        }
    }

    private func deadlinePassed(_ deadline: LaunchIdent.Deadline) {
        update { $0.deadlinePassed(deadline) }
    }

    private func end(_ reason: LaunchIdent.EndReason) {
        update { $0.end(reason) }
    }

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

/// Plays the muted ident video beside a separate `AVAudioPlayer` sting so
/// cut-short fades avoid `AVMutableAudioMix` volume-ramp races.
@MainActor
final class IdentPlayer {
    enum Event: Sendable {
        case firstFrame
        case ended
        case failed((any Error)?)
    }

    fileprivate lazy var view = PlayerLayerView()

    private var videoPlayer: AVPlayer?
    private var audioPlayer: AVAudioPlayer?
    private var finishing: Task<Void, Never>?
    private var events: AsyncStream<Event>.Continuation?
    private var observations: [NSKeyValueObservation] = []
    private var notificationObservers: [any NSObjectProtocol] = []
    private var ownsAudioSession = false

    func play(videoURL: URL, stingURL: URL?) -> AsyncStream<Event> {
        let (stream, events) = AsyncStream.makeStream(of: Event.self)
        let item = AVPlayerItem(url: videoURL)
        let videoPlayer = AVPlayer(playerItem: item)

        videoPlayer.isMuted = true
        videoPlayer.allowsExternalPlayback = false
        videoPlayer.actionAtItemEnd = .pause
        self.videoPlayer = videoPlayer
        self.events = events
        view.playerLayer.player = videoPlayer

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

        if let stingURL {
            do {
                let sting = try AVAudioPlayer(contentsOf: stingURL)

                sting.prepareToPlay()
                ownsAudioSession = true
                AppAudioSession.configureForIdent()
                sting.play()
                audioPlayer = sting
            } catch {
                Log.warn("ident.sting_failed", ["error": error])
            }
        }

        videoPlayer.play()

        return stream
    }

    func finish(fadingAudio: Bool, handedBack: @escaping @MainActor () -> Void) {
        guard finishing == nil else {
            return
        }

        videoPlayer?.pause()

        guard fadingAudio, let audioPlayer, audioPlayer.isPlaying else {
            audioPlayer?.stop()
            releaseAudioSession()
            handedBack()
            return
        }

        audioPlayer.setVolume(0, fadeDuration: Motion.crossFade)
        finishing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Motion.crossFade))

            guard let self else {
                return
            }

            self.audioPlayer?.stop()
            self.releaseAudioSession()
            handedBack()
        }
    }

    func stop() {
        observations = []
        notificationObservers.forEach(NotificationCenter.default.removeObserver)
        notificationObservers = []
        events?.finish()
        events = nil

        let finishing = finishing

        Task {
            await finishing?.value
            audioPlayer?.stop()
            audioPlayer = nil
            videoPlayer?.pause()
            videoPlayer?.replaceCurrentItem(with: nil)
            view.playerLayer.player = nil
            videoPlayer = nil
            releaseAudioSession(force: true)
        }
    }

    private func releaseAudioSession(force: Bool = false) {
        if ownsAudioSession, AppAudioSession.endIdent(force: force) {
            ownsAudioSession = false
        }
    }
}

private struct IdentVideoLayer: UIViewRepresentable {
    let player: IdentPlayer

    func makeUIView(context: Context) -> PlayerLayerView {
        player.view
    }

    func updateUIView(_ view: PlayerLayerView, context: Context) {}
}
