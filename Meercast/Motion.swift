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
    /// `Motion.driftDuration` and back, for as long as `isActive`. Pass false
    /// when the view is covered or the app is not active, so nothing animates
    /// out of sight. Nothing moves with Reduce Motion.
    func kenBurns(isActive: Bool) -> some View {
        modifier(KenBurns(isActive: isActive))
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

    /// Moves this artwork down by a fraction of what `tracker` scrolled, so it
    /// trails the content. Apply it inside the artwork's clip.
    func parallax(_ tracker: ParallaxTracker) -> some View {
        modifier(Parallax(tracker: tracker))
    }
}

/// The scroll distance from a scroll view to the artwork that trails it. Only
/// the artwork reads it, so scrolling redraws the artwork's offset and not the
/// screen.
@MainActor
@Observable
final class ParallaxTracker {
    fileprivate var scrolled: Double = 0
}

private struct KenBurns: ViewModifier {
    let isActive: Bool

    @Environment(\.motion) private var motion

    func body(content: Content) -> some View {
        content.phaseAnimator(isActive && motion.drifts ? [false, true] : [false]) { content, drifted in
            content.scaleEffect(drifted ? Motion.driftScale : 1, anchor: UnitPoint(x: Motion.driftAnchorX, y: Motion.driftAnchorY))
        } animation: { _ in
            .easeInOut(duration: Motion.driftDuration)
        }
    }
}

private struct Parallax: ViewModifier {
    let tracker: ParallaxTracker

    @Environment(\.motion) private var motion

    func body(content: Content) -> some View {
        content.offset(y: motion.parallaxOffset(scrolled: tracker.scrolled))
    }
}

/// A full-bleed backdrop that dissolves into the next one: the previous image
/// stays underneath until the new one has loaded and faded in over it, so a
/// change never dips to black. At most two images are kept.
struct BackdropImage: View {
    let url: URL?

    @State private var layers: [URL] = []

    var body: some View {
        ZStack {
            ForEach(layers, id: \.self) { url in
                ArtworkImage(url: url, contentMode: .fill, fadeIn: .motionCrossFade) {
                    Theme.background
                }
            }
        }
        .onChange(of: url, initial: true) { _, url in
            guard let url else {
                layers = []
                return
            }

            layers.removeAll { $0 == url }
            layers = Array((layers + [url]).suffix(2))
        }
    }
}
