import Foundation

public enum PlaybackTimeline {
    public struct SkipPrompt: Equatable, Sendable {
        public var title: String
        public var targetSeconds: Double

        public init(title: String, targetSeconds: Double) {
            self.title = title
            self.targetSeconds = targetSeconds
        }
    }

    public struct Snapshot: Equatable, Sendable {
        public var isNearEnd: Bool
        public var isInCredits: Bool
        public var upNextCountdown: Int?
        public var upNextCountdownProgress: Double?
        public var skipPrompt: SkipPrompt?
        public var shouldAdvanceFromCredits: Bool

        public static let empty = Snapshot(
            isNearEnd: false,
            isInCredits: false,
            upNextCountdown: nil,
            upNextCountdownProgress: nil,
            skipPrompt: nil,
            shouldAdvanceFromCredits: false
        )
    }

    public static let upNextRemainingSeconds = 30.0
    public static let creditsCountdownSeconds = 10.0
    /// Detected Jellyfin outro ends land within 5 s of the end or at least 15 s before it.
    public static let creditsEndToleranceSeconds = 10.0

    public static func evaluate(
        position: Double,
        duration: Double?,
        segments: [MediaSegment],
        hasNextMedia: Bool,
        isCreditsDismissed: Bool,
        isScrubbing: Bool
    ) -> Snapshot {
        guard position.isFinite else {
            return .empty
        }

        let remaining = duration.flatMap { $0.isFinite && $0 > 0 ? max(0, $0 - position) : nil }
        let credits = duration.flatMap { duration in
            segments.first { $0.kind == .outro && $0.endSeconds >= duration - creditsEndToleranceSeconds }
        }
        let creditsStart = credits?.startSeconds
        let isInCredits = creditsStart.map { position >= $0 } ?? false
        let isNearEnd =
            creditsStart == nil
            ? (remaining.map { $0 > 0 && $0 <= upNextRemainingSeconds } ?? false)
            : isInCredits
        let skipPrompt =
            segments
            .first { $0 != credits && position >= $0.startSeconds && position < $0.endSeconds - 1 }
            .map { segment in
                let title =
                    switch segment.kind {
                    case .intro: String(localized: "Skip Intro", bundle: .module)
                    case .recap: String(localized: "Skip Recap", bundle: .module)
                    case .outro: String(localized: "Skip Credits", bundle: .module)
                    }

                return SkipPrompt(title: title, targetSeconds: segment.endSeconds)
            }

        let showsUpNext = isNearEnd && !isCreditsDismissed && hasNextMedia

        guard showsUpNext, !isScrubbing else {
            return Snapshot(
                isNearEnd: isNearEnd,
                isInCredits: isInCredits,
                upNextCountdown: nil,
                upNextCountdownProgress: nil,
                skipPrompt: skipPrompt,
                shouldAdvanceFromCredits: false
            )
        }

        if isInCredits, let creditsStart {
            let secondsLeft = Int((creditsCountdownSeconds - (position - creditsStart)).rounded(.up))

            if secondsLeft <= 0 {
                return Snapshot(
                    isNearEnd: isNearEnd,
                    isInCredits: isInCredits,
                    upNextCountdown: nil,
                    upNextCountdownProgress: nil,
                    skipPrompt: skipPrompt,
                    shouldAdvanceFromCredits: true
                )
            }

            return Snapshot(
                isNearEnd: isNearEnd,
                isInCredits: isInCredits,
                upNextCountdown: secondsLeft,
                upNextCountdownProgress: min(1, Double(secondsLeft) / creditsCountdownSeconds),
                skipPrompt: skipPrompt,
                shouldAdvanceFromCredits: false
            )
        }

        let countdown = remaining.map { Int($0.rounded(.up)) }
        let progress = countdown.map { min(1, Double($0) / upNextRemainingSeconds) }

        return Snapshot(
            isNearEnd: isNearEnd,
            isInCredits: isInCredits,
            upNextCountdown: countdown,
            upNextCountdownProgress: progress,
            skipPrompt: skipPrompt,
            shouldAdvanceFromCredits: false
        )
    }
}
