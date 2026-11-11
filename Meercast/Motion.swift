import MeercastKit
import SwiftUI

// SwiftUI animations and modifiers built from `Motion` and `MotionPolicy` in
// MeercastKit. Views use these instead of literal durations, and Reduce
// Motion is resolved here rather than in every view.

extension EnvironmentValues {
    /// The motion this screen may use, following Reduce Motion.
    var motion: MotionPolicy {
        MotionPolicy(reduceMotion: accessibilityReduceMotion)
    }
}

extension Animation {
    /// Focus lifts, presses and small state changes.
    static let motionQuick = Animation.spring(duration: Motion.quick, bounce: Motion.springBounce)
    /// Entrances and step changes.
    static let motionStandard = Animation.spring(duration: Motion.standard, bounce: Motion.springBounce)
    /// Artwork and text fading in.
    static let motionFade = Animation.easeOut(duration: Motion.standard)
    /// One backdrop dissolving into the next.
    static let motionCrossFade = Animation.easeInOut(duration: Motion.crossFade)
    /// A progress bar filling to its value.
    static let motionFill = Animation.easeOut(duration: Motion.progressFill)
}

extension MotionPolicy {
    /// The animation for a state change that moves views around, or none
    /// with Reduce Motion.
    var layoutChange: Animation? {
        animatesLayout ? .motionStandard : nil
    }
}

extension View {
    /// Rolls changing digits, or cross-fades them with Reduce Motion.
    func numericTextTransition(countsDown: Bool = false) -> some View {
        modifier(NumericTextTransition(countsDown: countsDown))
    }
}

private struct NumericTextTransition: ViewModifier {
    let countsDown: Bool

    @Environment(\.motion) private var motion

    func body(content: Content) -> some View {
        content.contentTransition(motion.reduceMotion ? .opacity : .numericText(countsDown: countsDown))
    }
}

extension AnyTransition {
    /// Slides in from `edge` while fading, or only fades with Reduce Motion.
    static func motionMove(edge: Edge, _ motion: MotionPolicy) -> AnyTransition {
        motion.reduceMotion ? .opacity : .move(edge: edge).combined(with: .opacity)
    }
}

// MARK: Backdrop

extension View {
    /// A slow Ken Burns drift: zooms in towards the upper right over
    /// `Motion.driftDuration` and back, for as long as the view is in the
    /// hierarchy. Nothing moves with Reduce Motion.
    ///
    /// The drift is never stopped and restarted, because changing the phases
    /// mid-drift can snap the zoom where the user sees it (Control Center,
    /// the app switcher, an alert, the player's presentation sliding over).
    /// It costs nothing while hidden: a backgrounded app does not render, and
    /// a full-screen presentation such as the player removes the presenting
    /// screen's views from the window until it is dismissed.
    func kenBurns() -> some View {
        modifier(KenBurns())
    }

    /// Reports how far this scroll view has scrolled from its resting
    /// position to `tracker`, for artwork that trails it.
    func tracksParallax(_ tracker: ParallaxTracker) -> some View {
        onScrollGeometryChange(for: Double.self) { geometry in
            max(geometry.contentOffset.y + geometry.contentInsets.top, 0)
        } action: { _, scrolled in
            tracker.scrolled = scrolled
        }
    }

    /// Moves artwork pinned behind a scroll view up with what `tracker`
    /// scrolled, a little slower than the content (`Motion.parallaxFactor`),
    /// so it trails it. With Reduce Motion it moves with the content. While
    /// not `isActive` it stays where it is.
    func parallax(_ tracker: ParallaxTracker, isActive: Bool) -> some View {
        modifier(Parallax(tracker: tracker, isActive: isActive))
    }
}

/// The scroll distance from a scroll view to the artwork that trails it. Only
/// the artwork reads it, so scrolling redraws the artwork's offset and not the
/// screen.
@MainActor
@Observable
final class ParallaxTracker {
    fileprivate var scrolled: Double = 0

    /// Back to rest, for a scroll view that was replaced or no longer tracks.
    func reset() {
        scrolled = 0
    }
}

private struct KenBurns: ViewModifier {
    @Environment(\.motion) private var motion

    func body(content: Content) -> some View {
        content.phaseAnimator(motion.drifts ? [false, true] : [false]) { content, drifted in
            content.scaleEffect(drifted ? Motion.driftScale : 1, anchor: UnitPoint(x: Motion.driftAnchorX, y: Motion.driftAnchorY))
        } animation: { _ in
            .easeInOut(duration: Motion.driftDuration)
        }
    }
}

private struct Parallax: ViewModifier {
    let tracker: ParallaxTracker
    let isActive: Bool

    @Environment(\.motion) private var motion

    func body(content: Content) -> some View {
        content.offset(y: isActive ? motion.parallaxOffset(scrolled: tracker.scrolled) - tracker.scrolled : 0)
    }
}

/// A full-bleed backdrop that dissolves into the next one. The last backdrop
/// that finished fading in stays underneath until a newer one has loaded and
/// faded in over it; which ones are kept is `BackdropLayers`.
struct BackdropImage: View {
    let url: URL?

    @State private var backdrops = BackdropLayers<URL>()

    var body: some View {
        ZStack {
            ForEach(backdrops.layers, id: \.self) { url in
                ArtworkImage(url: url, contentMode: .fill, fadeIn: .motionCrossFade, onLoad: { settle(url) }) {
                    Theme.background
                }
            }
        }
        .onChange(of: url, initial: true) { _, url in
            backdrops.request(url)
        }
    }

    /// Settles `url` once its dissolve is over, so the backdrop underneath is
    /// not removed while it still shows through.
    private func settle(_ url: URL) {
        Task {
            try? await Task.sleep(for: .seconds(Motion.crossFade))
            backdrops.didSettle(url)
        }
    }
}

// MARK: Entrances, presses and loading

extension EnvironmentValues {
    /// Whether the enclosing `entranceGroup` has appeared. Views outside a
    /// group are already in place.
    @Entry var hasEntered = true
}

extension View {
    /// Marks the container whose `entrance(index:)` children enter together,
    /// staggered, the first time it appears with `isReady` true (pass whether
    /// the list has items, so a list that fills in later still staggers). A
    /// child created later (a lazy grid cell scrolled back into view, an item
    /// added afterwards) finds the group entered and shows in place, so
    /// nothing replays on scroll.
    func entranceGroup(isReady: Bool = true) -> some View {
        modifier(EntranceGroup(isReady: isReady))
    }

    /// Fades this view in and lets it rise `Motion.entranceOffset` into
    /// place when its `entranceGroup` first appears, `index` steps after the
    /// first. With Reduce Motion everything fades in together.
    func entrance(index: Int) -> some View {
        modifier(Entrance(index: index))
    }

    /// Sweeps a soft highlight across this view's shapes while `isActive`,
    /// for placeholders. Static with Reduce Motion.
    func shimmer(isActive: Bool) -> some View {
        modifier(Shimmer(isActive: isActive))
    }
}

private struct EntranceGroup: ViewModifier {
    let isReady: Bool

    @State private var hasEntered = false

    func body(content: Content) -> some View {
        content
            .environment(\.hasEntered, hasEntered)
            .onAppear {
                if isReady {
                    hasEntered = true
                }
            }
            .onChange(of: isReady) { _, isReady in
                if isReady {
                    hasEntered = true
                }
            }
    }
}

private struct Entrance: ViewModifier {
    let index: Int

    @Environment(\.hasEntered) private var hasEntered
    @Environment(\.motion) private var motion

    func body(content: Content) -> some View {
        // Opacity and offset only, so the layout is final from the first
        // frame; the opacity never reaches 0, so a button can take focus in
        // the update that shows it.
        content
            .opacity(hasEntered ? 1 : Motion.entranceStartOpacity)
            .offset(y: hasEntered ? 0 : motion.entranceOffset)
            .animation(.motionStandard.delay(motion.entranceDelay(index: index)), value: hasEntered)
    }
}

private struct Shimmer: ViewModifier {
    let isActive: Bool

    @Environment(\.motion) private var motion

    func body(content: Content) -> some View {
        // Only the highlight is masked to the content's shapes; the content
        // itself draws unchanged, and nothing is added while inactive.
        content
            .overlay {
                if isActive, motion.shimmers {
                    GeometryReader { proxy in
                        let width = proxy.size.width

                        LinearGradient(
                            colors: [.clear, .white.opacity(Motion.shimmerHighlight), .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .keyframeAnimator(initialValue: -1.0) { band, position in
                            band.offset(x: position * width)
                        } keyframes: { _ in
                            LinearKeyframe(1.0, duration: Motion.shimmerDuration)
                        }
                    }
                    .mask { content }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
    }
}

/// Card feedback on iOS for plain buttons: the label shrinks and dims
/// slightly while pressed and springs back on release, and is dimmed while
/// disabled. With Reduce Motion it only dims. tvOS cards use their system
/// focus effect instead.
struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PressableLabel(label: configuration.label, isPressed: configuration.isPressed)
    }
}

private struct PressableLabel: View {
    let label: ButtonStyleConfiguration.Label
    let isPressed: Bool

    @Environment(\.motion) private var motion
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        label
            .scaleEffect(isPressed ? motion.pressScale : 1)
            .opacity(isEnabled ? (isPressed ? Motion.pressOpacity : 1) : Motion.disabledOpacity)
            .animation(.motionQuick, value: isPressed)
    }
}

// MARK: Screen transitions

extension View {
    /// Moves this artwork from where it was to where it is when a state
    /// change replaces one view showing `id` with another, as SwiftUI's
    /// `matchedGeometryEffect` does. A nil `id`, or Reduce Motion, leaves the
    /// views to their own transitions.
    func matchedArtwork(id: AnyHashable?, in namespace: Namespace.ID) -> some View {
        modifier(MatchedArtwork(id: id, namespace: namespace))
    }
}

private struct MatchedArtwork: ViewModifier {
    let id: AnyHashable?
    let namespace: Namespace.ID

    @Environment(\.motion) private var motion

    func body(content: Content) -> some View {
        if let id, motion.matchesGeometry {
            content.matchedGeometryEffect(id: id, in: namespace)
        } else {
            content
        }
    }
}
