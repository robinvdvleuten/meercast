import Foundation

/// The app's motion values, tuned in one place: "subtle, felt not seen".
/// Durations are seconds, distances points, scales factors. The app target
/// turns them into SwiftUI animations and modifiers (`Meercast/Motion.swift`).
public enum Motion {
    /// Focus lifts, presses and small state changes.
    public static let quick: Double = 0.25
    /// Entrances, step changes and artwork fading in.
    public static let standard: Double = 0.35
    /// How much the springs overshoot; low enough to read as settling.
    public static let springBounce: Double = 0.12

    /// A suggestion swap: the old details fade out, then the new ones in.
    public static let swapOut: Double = 0.12
    public static let swapIn: Double = 0.2

    /// One backdrop dissolving into the next.
    public static let crossFade: Double = 0.6
    /// A progress bar filling to its value.
    public static let progressFill: Double = 0.6

    /// Delay between consecutive items of an entrance, and the item after
    /// which the delay stops growing, so a long list never waits.
    public static let staggerStep: Double = 0.05
    public static let staggerLimit = 6
    /// How far an entering item rises into place, and the opacity it starts
    /// from: never 0, so the tvOS focus engine treats an entering button as
    /// visible and can focus it in the same update that shows it.
    public static let entranceOffset: Double = 12
    public static let entranceStartOpacity: Double = 0.05

    /// A pressed card on iOS: slightly smaller and dimmer. A disabled one is
    /// dimmer still.
    public static let pressScale: Double = 0.97
    public static let pressOpacity: Double = 0.8
    public static let disabledOpacity: Double = 0.5
    /// A focused profile tile on tvOS, where the system draws no effect.
    public static let focusScale: Double = 1.1

    /// One leg of the hero backdrop's Ken Burns drift, its zoom, and the
    /// point it zooms towards (unit coordinates), which makes the zoom pan
    /// slightly up and to the right, away from the details column.
    public static let driftDuration: Double = 24
    public static let driftScale: Double = 1.06
    public static let driftAnchorX: Double = 0.7
    public static let driftAnchorY: Double = 0.35

    /// How far the phone hero's artwork moves per point scrolled.
    public static let parallaxFactor: Double = 0.3

    /// One sweep of the loading shimmer, and the opacity of its highlight.
    public static let shimmerDuration: Double = 1.4
    public static let shimmerHighlight: Double = 0.08

    /// The launch ident's length; it must match the bundled videos. It gets
    /// `identStartTimeout` to show its first frame and `identOverrun` past
    /// its length to end before it is cut off, so a stalled player never
    /// holds the app. It fades out over the app in `crossFade`.
    public static let identLength: Double = 2.8
    public static let identStartTimeout: Double = 1.0
    public static let identOverrun: Double = 0.5
}

/// Which motion a screen may use. With Reduce Motion on, movement (drift,
/// parallax, stagger, rise, shimmer, press and geometry matching) is dropped
/// and only fades remain.
public struct MotionPolicy: Equatable, Sendable {
    public var reduceMotion: Bool

    public init(reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
    }

    /// The backdrop's slow zoom and pan.
    public var drifts: Bool { !reduceMotion }

    /// The loading highlight sweeping across placeholders.
    public var shimmers: Bool { !reduceMotion }

    /// The logo ident at launch; with Reduce Motion the app opens directly.
    public var playsLaunchIdent: Bool { !reduceMotion }

    /// Views that move from one place to another across a state change.
    public var matchesGeometry: Bool { !reduceMotion }

    /// How far an entering item rises; it only fades with Reduce Motion.
    public var entranceOffset: Double { reduceMotion ? 0 : Motion.entranceOffset }

    /// The scale of a pressed card.
    public var pressScale: Double { reduceMotion ? 1 : Motion.pressScale }

    /// The scale of a focused profile tile; it keeps its ring and shadow
    /// with Reduce Motion but does not grow.
    public var focusScale: Double { reduceMotion ? 1 : Motion.focusScale }

    /// Whether a state change that moves views around (a setup step
    /// replacing another) animates; with Reduce Motion it applies at once.
    public var animatesLayout: Bool { !reduceMotion }

    /// The delay before the item at `index` enters, capped at
    /// `Motion.staggerLimit` steps. Everything enters together with Reduce
    /// Motion.
    public func entranceDelay(index: Int) -> Double {
        reduceMotion ? 0 : Double(min(max(index, 0), Motion.staggerLimit)) * Motion.staggerStep
    }

    /// How far down to move artwork that has scrolled `distance` points up,
    /// so it trails the content. Pulling past the top moves nothing.
    public func parallaxOffset(scrolled distance: Double) -> Double {
        reduceMotion ? 0 : max(distance, 0) * Motion.parallaxFactor
    }
}

/// Which backdrops a dissolving backdrop keeps on screen: the last one that
/// finished loading and fading in, and the newest one asked for, drawn in
/// that order. A request made before the previous one loaded replaces it,
/// so the loaded backdrop stays visible until a newer one covers it.
public struct BackdropLayers<ID: Hashable & Sendable>: Equatable, Sendable {
    /// The backdrop that has loaded and finished fading in.
    public private(set) var settled: ID?
    /// The newest backdrop asked for, still loading or fading in.
    public private(set) var pending: ID?

    public init() {}

    /// Bottom to top.
    public var layers: [ID] {
        [settled, pending].compactMap(\.self)
    }

    /// The backdrop to show changed. Asking for the settled one again drops
    /// the pending one, which has not covered anything yet; nil clears both.
    public mutating func request(_ id: ID?) {
        guard let id else {
            settled = nil
            pending = nil
            return
        }

        pending = id == settled ? nil : id
    }

    /// `id` finished loading and fading in. It covers the settled one, which
    /// can go; a backdrop that is no longer pending is ignored.
    public mutating func didSettle(_ id: ID) {
        guard id == pending else {
            return
        }

        settled = id
        pending = nil
    }
}
