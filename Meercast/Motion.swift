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
