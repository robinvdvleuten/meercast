import MeercastKit
import SwiftUI

extension EnvironmentValues {
    var motion: MotionPolicy {
        MotionPolicy(reduceMotion: accessibilityReduceMotion)
    }
}

extension Animation {
    static let motionFocusSnap = Animation.easeOut(duration: Motion.focusSnap)
    static let motionQuick = Animation.spring(duration: Motion.quick, bounce: Motion.springBounce)
    static let motionControlFade = Animation.easeInOut(duration: Motion.quick)
    static let motionStandard = Animation.spring(duration: Motion.standard, bounce: Motion.springBounce)
    static let motionFade = Animation.easeOut(duration: Motion.standard)
    static let motionCrossFade = Animation.easeInOut(duration: Motion.crossFade)
    static let motionFill = Animation.easeOut(duration: Motion.progressFill)
}

extension MotionPolicy {
    var layoutChange: Animation? {
        animatesLayout ? .motionStandard : nil
    }

    var progressFill: Animation? {
        reduceMotion ? nil : .motionFill
    }

    var countdownArc: Animation? {
        reduceMotion ? nil : .linear(duration: PlaybackModel.tickInterval / .seconds(1))
    }
}

extension View {
    func numericTextTransition(countsDown: Bool = false) -> some View {
        modifier(NumericTextTransition(countsDown: countsDown))
    }

    func interpolateTextTransition() -> some View {
        modifier(InterpolateTextTransition())
    }
}

private struct NumericTextTransition: ViewModifier {
    let countsDown: Bool

    @Environment(\.motion) private var motion

    func body(content: Content) -> some View {
        content.contentTransition(motion.reduceMotion ? .opacity : .numericText(countsDown: countsDown))
    }
}

private struct InterpolateTextTransition: ViewModifier {
    @Environment(\.motion) private var motion

    func body(content: Content) -> some View {
        content.contentTransition(motion.reduceMotion ? .opacity : .interpolate)
    }
}

extension AnyTransition {
    static var motionSwap: AnyTransition {
        .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: Motion.swapIn).delay(Motion.swapOut)),
            removal: .opacity.animation(.easeIn(duration: Motion.swapOut))
        )
    }

    static func motionMove(edge: Edge, _ motion: MotionPolicy) -> AnyTransition {
        motion.reduceMotion ? .opacity : .move(edge: edge).combined(with: .opacity)
    }
}

// MARK: Entrances and loading

extension EnvironmentValues {
    @Entry fileprivate var hasEntered = true
}

extension View {
    func entranceGroup(isReady: Bool = true) -> some View {
        modifier(EntranceGroup(isReady: isReady))
    }

    func entrance(index: Int) -> some View {
        modifier(Entrance(index: index))
    }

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

// MARK: Screen transitions

extension View {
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
