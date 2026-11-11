import Foundation

/// The cap when the connection cannot be measured, and the most any
/// measurement asks for.
private let maxPlaybackBitrate = 120_000_000
private let minPlaybackBitrate = 1_000_000
/// Each download only runs when the previous one came in above its threshold:
/// a small download on a fast link mostly measures latency.
private let bitrateTestSteps: [(bytes: Int, nextAbove: Double)] = [(500_000, 5_000_000), (2_000_000, 25_000_000), (8_000_000, .infinity)]
/// Headroom for the variance a short download does not show.
private let bitrateTestHeadroom = 0.7
/// Devices move between networks, so a measurement does not last for ever.
let bitrateMeasurementLifetime = Duration.seconds(600)

func measuredPlaybackBitrate(_ api: JellyfinAPI) async -> Int {
    var measured: Double?

    for step in bitrateTestSteps {
        let clock = ContinuousClock()
        let started = clock.now

        guard let data = try? await api.bitrateTestData(size: step.bytes), !data.isEmpty else {
            break
        }

        let elapsed = started.duration(to: clock.now) / .seconds(1)
        let bitsPerSecond = elapsed > 0 ? Double(data.count * 8) / elapsed : Double(maxPlaybackBitrate)

        measured = bitsPerSecond

        if bitsPerSecond < step.nextAbove {
            break
        }
    }

    guard let measured else {
        Log.info("jellyfin.bitrate_test_unavailable")
        return maxPlaybackBitrate
    }

    let bitrate = min(maxPlaybackBitrate, max(minPlaybackBitrate, Int(measured * bitrateTestHeadroom)))

    Log.info("jellyfin.bitrate_measured", ["bitrate": bitrate])

    return bitrate
}
