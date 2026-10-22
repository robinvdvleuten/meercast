import Foundation
import os

/// A user-facing failure whose message is safe to show as-is.
public struct MeercastError: LocalizedError, Equatable, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// A non-2xx response from the Jellyfin server.
public struct JellyfinHTTPError: Error, Equatable, Sendable {
    public let status: Int
}

/// Turns any error into a message that is safe to show and log.
public func errorMessage(_ error: any Error, fallback: String = "Unknown error") -> String {
    switch error {
    case let error as JellyfinHTTPError:
        switch error.status {
        case 401: "The Jellyfin session is no longer valid. Sign in again."
        case 403: "The Jellyfin server refused this request."
        case 404: "The Jellyfin server could not find the requested item."
        case 500...: "The Jellyfin server returned an error (\(error.status))."
        default: "The Jellyfin server rejected the request (\(error.status))."
        }
    case let error as MeercastError:
        error.message
    case let error as URLError:
        error.localizedDescription
    default:
        fallback
    }
}

/// Console-only structured logging. Details are redacted before they are
/// written: token/secret/payload/url-like keys are dropped entirely and
/// id-like keys are shortened, so no credential or full Jellyfin id leaks.
public enum Log {
    public typealias Details = KeyValuePairs<String, Any?>

    private static let logger = Logger(subsystem: "com.meercast", category: "app")

    /// Info logs fire on per-tick playback paths; keep them out of release
    /// builds.
    public static func info(_ event: String, _ details: Details = [:]) {
        #if DEBUG
            let line = format(event, details)
            logger.info("\(line, privacy: .public)")
        #endif
    }

    public static func warn(_ event: String, _ details: Details = [:]) {
        let line = format(event, details)
        logger.warning("\(line, privacy: .public)")
    }

    public static func error(_ event: String, _ details: Details = [:]) {
        let line = format(event, details)
        logger.error("\(line, privacy: .public)")
    }

    static func format(_ event: String, _ details: Details) -> String {
        let fields = details.map { key, value in "\(key)=\(sanitize(key: key, value: value))" }

        return ([event] + fields).joined(separator: " ")
    }

    static func sanitize(key: String, value: Any?) -> String {
        guard let value else {
            return "null"
        }

        if isSensitive(key) {
            return "[redacted]"
        }

        switch value {
        case let value as String:
            return isIdKey(key) ? (redactId(value) ?? "null") : value
        case let values as [String]:
            return "[" + values.map { sanitize(key: key, value: $0) }.joined(separator: ",") + "]"
        case let error as any Error:
            return errorMessage(error)
        case let value as Double:
            return value.formatted(.number.precision(.fractionLength(0...1)).grouping(.never))
        default:
            return String(describing: value)
        }
    }

    public static func redactId(_ id: String?) -> String? {
        guard let id, !id.isEmpty else {
            return nil
        }

        guard id.count > 6 else {
            return "[redacted]"
        }

        return "\(id.prefix(4))...\(id.suffix(2))"
    }

    private static func isSensitive(_ key: String) -> Bool {
        let key = key.lowercased()

        return ["token", "secret", "payload", "uri", "url"].contains { key.contains($0) }
    }

    private static func isIdKey(_ key: String) -> Bool {
        let key = key.lowercased()

        return key.hasSuffix("id") || key.hasSuffix("ids")
    }
}
