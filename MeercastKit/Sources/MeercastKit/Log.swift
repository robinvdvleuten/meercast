import Foundation
import os

protocol LogDescribableError: Error {
    var logDescription: String { get }
}

public struct MeercastError: LocalizedError, Equatable, Sendable, LogDescribableError {
    public let message: String
    let logMessage: String

    init(_ message: String) {
        self.message = message
        logMessage = message
    }

    init(localized resource: LocalizedStringResource) {
        message = String(localized: String.LocalizationValue(resource.key), bundle: .module)
        logMessage = resource.key
    }

    public var errorDescription: String? { message }
    var logDescription: String { logMessage }
}

public struct NoTaggedMediaError: Error, Equatable, Sendable, LogDescribableError {
    var logDescription: String { "No tagged media" }
}

public struct JellyfinHTTPError: Error, Equatable, Sendable, LogDescribableError {
    public let status: Int

    public var isUnauthorized: Bool { status == 401 }
    var logDescription: String { "HTTP \(status)" }
}

extension Error {
    var isUnauthorized: Bool {
        (self as? JellyfinHTTPError)?.isUnauthorized == true
    }
}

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
        // `NSAllowsLocalNetworking` only allows plain HTTP for IPs, `.local`
        // names, and single-label hostnames; the OS error text does not explain this.
        String(
            localized: "This server address needs https. Plain http only works for IP addresses, .local names and single-word hostnames.",
            bundle: .module)
    case let error as URLError:
        error.localizedDescription
    default:
        fallback ?? String(localized: "Unknown error", bundle: .module)
    }
}

public enum Log {
    public typealias Details = KeyValuePairs<String, Any?>

    private static let logger = Logger(subsystem: "com.meercast", category: "app")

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

    static func describe(_ error: any Error) -> String {
        switch error {
        case let error as any LogDescribableError:
            return error.logDescription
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

    static func redactId(_ id: String?) -> String? {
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
