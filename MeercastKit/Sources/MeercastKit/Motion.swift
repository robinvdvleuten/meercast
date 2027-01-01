import Foundation

public enum Motion {
    public static let focusSnap: Double = 0.15
    public static let quick: Double = 0.25
    public static let standard: Double = 0.35
    public static let springBounce: Double = 0.12

    public static let swapOut: Double = 0.12
    public static let swapIn: Double = 0.2

    public static let crossFade: Double = 0.6
    public static let progressFill: Double = 0.6

    public static let staggerStep: Double = 0.05
    public static let staggerLimit = 6
    public static let entranceOffset: Double = 12
    /// Non-zero so the tvOS focus engine treats an entering button as focusable on frame 1.
    public static let entranceStartOpacity: Double = 0.05

    public static let focusScale: Double = 1.1
    public static let compactFocusScale: Double = 1.08

    public static let shimmerDuration: Double = 1.4
    public static let shimmerHighlight: Double = 0.08

    /// Must match the bundled `ident-landscape.mp4` duration.
    public static let identLength: Double = 2.8
    public static let identStartTimeout: Double = 1.0
    public static let identOverrun: Double = 0.5
}

public struct MotionPolicy: Equatable, Sendable {
    public var reduceMotion: Bool

    public init(reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
    }

    public var shimmers: Bool { !reduceMotion }
    public var playsLaunchIdent: Bool { !reduceMotion }
    public var matchesGeometry: Bool { !reduceMotion }
    public var entranceOffset: Double { reduceMotion ? 0 : Motion.entranceOffset }
    public var focusScale: Double { reduceMotion ? 1 : Motion.focusScale }
    public var compactFocusScale: Double { reduceMotion ? 1 : Motion.compactFocusScale }
    public var animatesLayout: Bool { !reduceMotion }

    public func entranceDelay(index: Int) -> Double {
        reduceMotion ? 0 : Double(min(max(index, 0), Motion.staggerLimit)) * Motion.staggerStep
    }
}

public struct BackdropLayers<ID: Hashable & Sendable>: Equatable, Sendable {
    public private(set) var settled: ID?
    public private(set) var pending: ID?

    public init() {}

    public var layers: [ID] {
        [settled, pending].compactMap(\.self)
    }

    public mutating func request(_ id: ID?) {
        guard let id else {
            settled = nil
            pending = nil
            return
        }

        pending = id == settled ? nil : id
    }

    public mutating func didSettle(_ id: ID) {
        guard id == pending else {
            return
        }

        settled = id
        pending = nil
    }
}
