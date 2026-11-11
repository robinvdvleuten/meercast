import Foundation
import os

/// A user-facing failure whose message is safe to show as-is.
public struct MeercastError: LocalizedError, Equatable, Sendable {
    public let message: String
    /// The same message in English, which is what logs carry.
    let logMessage: String

    /// A message that is already resolved; it is logged as it is shown.
    public init(_ message: String) {
        self.message = message
        logMessage = message
    }

    /// A message from the Kit's catalog, shown in the device's language and
    /// logged in English: catalog keys are the English text.
    init(localized resource: LocalizedStringResource) {
        message = String(localized: String.LocalizationValue(resource.key), bundle: .module)
        logMessage = resource.key
    }

    public var errorDescription: String? { message }
}

/// The library has no video tagged `meercast`: not a failure to fix by trying
/// again, but a first-launch state that needs the user to tag something.
public struct NoTaggedMediaError: Error, Equatable, Sendable {}

/// A non-2xx response from the Jellyfin server.
public struct JellyfinHTTPError: Error, Equatable, Sendable {
    public let status: Int
}

/// Turns any error into a message that is safe to show. Logs describe errors
/// with `Log.describe`, which stays in English.
public func errorMessage(_ error: any Error, fallback: String? = nil) -> String {
    switch error {
    case let error as JellyfinHTTPError:
        switch error.status {
        case 401: String(localized: "The Jellyfin session is no longer valid. Sign in again.", bundle: .module)
        case 403: String(localized: "The Jellyfin server refused this request.", bundle: .module)
        case 404: String(localized: "The Jellyfin server could not find the requested item.", bundle: .module)
        case 500...: String(localized: "The Jellyfin server returned an error (\(error.status)).", bundle: .module)
        default: String(localized: "The Jellyfin server rejected the request (\(error.status)).", bundle: .module)
        }
    case is NoTaggedMediaError:
        String(localized: "No meercast video found.", bundle: .module)
    case let error as MeercastError:
        error.message
    case let error as URLError where error.code == .appTransportSecurityRequiresSecureConnection:
        // `NSAllowsLocalNetworking` lets plain http through only for IP
        // addresses, `.local` names and single-word hostnames; the system's
        // own text for the rest does not say that.
        String(
            localized: "This server address needs https. Plain http only works for IP addresses, .local names and single-word hostnames.",
            bundle: .module)
    case let error as URLError:
        error.localizedDescription
    default:
        fallback ?? String(localized: "Unknown error", bundle: .module)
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
            return describe(error)
        case let value as Double:
            return value.formatted(.number.precision(.fractionLength(0...1)).grouping(.never))
        default:
            return String(describing: value)
        }
    }

    /// What a log line says about an error, always in English whatever the
    /// device's language: the failure's kind and code (an HTTP status, a
    /// Keychain status, a decoding path, an `NSError` domain and code such as
    /// a `URLError`'s), never its payload or the localized text shown to the
    /// user.
    static func describe(_ error: any Error) -> String {
        switch error {
        case let error as JellyfinHTTPError:
            return "HTTP \(error.status)"
        case let error as MeercastError:
            return error.logMessage
        case is NoTaggedMediaError:
            return "No tagged media"
        case let error as KeychainError:
            return error.description
        case let error as DecodingError:
            return describe(error)
        case is CancellationError:
            return "Cancelled"
        default:
            let error = error as NSError

            return "\(error.domain) error \(error.code)"
        }
    }

    private static func describe(_ error: DecodingError) -> String {
        func path(_ context: DecodingError.Context, _ key: (any CodingKey)? = nil) -> String {
            let keys = context.codingPath + (key.map { [$0] } ?? [])

            return keys.isEmpty ? "the top level" : keys.map(\.stringValue).joined(separator: ".")
        }

        return switch error {
        case .typeMismatch(_, let context): "Unexpected type at \(path(context))"
        case .valueNotFound(_, let context): "Missing value at \(path(context))"
        case .keyNotFound(let key, let context): "Missing key at \(path(context, key))"
        case .dataCorrupted(let context): "Corrupted data at \(path(context))"
        @unknown default: "Decoding failed"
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
