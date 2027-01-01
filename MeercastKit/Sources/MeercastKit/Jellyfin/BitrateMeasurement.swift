import Foundation

let maxPlaybackBitrate = 120_000_000
private let minPlaybackBitrate = 1_000_000
private let bitrateTestSteps: [(bytes: Int, nextAbove: Double)] = [(500_000, 5_000_000), (2_000_000, 25_000_000), (8_000_000, .infinity)]
private let bitrateTestHeadroom = 0.7
let bitrateMeasurementLifetime = Duration.seconds(600)

func isLocalNetworkHost(_ host: String?) -> Bool {
    guard var host = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !host.isEmpty else {
        return false
    }

    if host.hasPrefix("[") && host.hasSuffix("]") {
        host = String(host.dropFirst().dropLast())
    }

    if host == "localhost" || host == "::1" || host.hasSuffix(".local") {
        return true
    }

    if host.contains(":") {
        // IPv6 link-local (fe80::/10) or unique-local (fc00::/7).
        return host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd")
    }

    if !host.contains(".") {
        return true
    }

    let octets = host.split(separator: ".").compactMap { UInt8($0) }

    guard octets.count == 4 else {
        return false
    }

    return switch (octets[0], octets[1]) {
    case (10, _), (127, _), (169, 254), (192, 168): true
    case (172, 16...31): true
    default: false
    }
}

func measuredPlaybackBitrate(_ api: JellyfinAPI, now: @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }) async -> Int {
    if isLocalNetworkHost(api.baseURL.host()) {
        Log.info("jellyfin.bitrate_local_network", ["bitrate": maxPlaybackBitrate])
        return maxPlaybackBitrate
    }

    var measured: Double?

    for step in bitrateTestSteps {
        let started = now()

        guard let data = try? await api.bitrateTestData(size: step.bytes), !data.isEmpty else {
            break
        }

        let elapsed = started.duration(to: now()) / .seconds(1)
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
