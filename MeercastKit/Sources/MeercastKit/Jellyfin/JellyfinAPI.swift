import Foundation

#if canImport(UIKit)
    import UIKit
#endif

/// Validates a user-entered server URL. A scheme-less host defaults to
/// `https://`, like most Jellyfin clients; anything that is not an http(s)
/// URL with a host is rejected before any network call.
public func normalizeServerUrl(_ serverUrl: String) throws -> String {
    var trimmedUrl = serverUrl.trimmingCharacters(in: .whitespacesAndNewlines)

    while trimmedUrl.hasSuffix("/") {
        trimmedUrl.removeLast()
    }

    guard !trimmedUrl.isEmpty else {
        throw MeercastError(localized: "Enter a Jellyfin server URL.")
    }

    let hasScheme = trimmedUrl.range(of: "^[a-z][a-z0-9+.-]*://", options: [.regularExpression, .caseInsensitive]) != nil
    let normalizedUrl = hasScheme ? trimmedUrl : "https://\(trimmedUrl)"

    guard
        let url = URL(string: normalizedUrl, encodingInvalidCharacters: false),
        let host = url.host(), !host.isEmpty
    else {
        throw MeercastError(localized: "Enter a valid Jellyfin server URL.")
    }

    guard ["http", "https"].contains(url.scheme?.lowercased()) else {
        throw MeercastError(localized: "The Jellyfin server URL must start with http:// or https://.")
    }

    return normalizedUrl
}

/// The HTTP transport for one Jellyfin server: base URL, the stable app
/// device identity, and an optional access token. Immutable; derive a
/// token-bearing copy with `withAccessToken(_:)`.
public struct JellyfinAPI: Sendable {
    public static let clientName = "Meercast"
    /// The `Device` sent when the caller does not describe the device.
    public static let defaultDeviceName = clientName
    /// How long an API request may sit idle before failing, so an unreachable
    /// server is reported quickly. Media streams go through `AVPlayer` and do
    /// not use this.
    static let requestTimeout: TimeInterval = 15

    public let baseURL: URL
    public let deviceId: String
    /// What the server's device list shows for this install.
    public let deviceName: String
    let accessToken: String?
    let urlSession: URLSession

    public init(
        serverUrl: String,
        deviceId: String,
        deviceName: String = JellyfinAPI.defaultDeviceName,
        accessToken: String? = nil,
        urlSession: URLSession = .shared
    ) throws {
        guard let baseURL = URL(string: try normalizeServerUrl(serverUrl)) else {
            throw MeercastError(localized: "Enter a valid Jellyfin server URL.")
        }

        self.baseURL = baseURL
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.accessToken = accessToken
        self.urlSession = urlSession
    }

    private init(baseURL: URL, deviceId: String, deviceName: String, accessToken: String?, urlSession: URLSession) {
        self.baseURL = baseURL
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.accessToken = accessToken
        self.urlSession = urlSession
    }

    /// "Meercast on Apple TV", "Meercast on iPhone" or "Meercast on iPad", so
    /// the server's device list tells installs apart. The model, not the name
    /// the user gave the device: that needs an entitlement. `UIDevice` is main
    /// actor isolated, so resolve this once and pass the string on. macOS only
    /// exists for tests and keeps the client name.
    @MainActor
    public static func currentDeviceName() -> String {
        #if canImport(UIKit)
            "\(clientName) on \(UIDevice.current.model)"
        #else
            defaultDeviceName
        #endif
    }

    public func withAccessToken(_ accessToken: String?) -> JellyfinAPI {
        JellyfinAPI(baseURL: baseURL, deviceId: deviceId, deviceName: deviceName, accessToken: accessToken, urlSession: urlSession)
    }

    /// The `MediaBrowser` authorization header Jellyfin expects on every
    /// request, including unauthenticated ones (it identifies the device).
    var authorizationHeader: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"

        return [
            "MediaBrowser Client=\"\(encodeComponent(Self.clientName))\"",
            "Device=\"\(encodeComponent(deviceName))\"",
            "DeviceId=\"\(encodeComponent(deviceId))\"",
            "Version=\"\(encodeComponent(version))\"",
            "Token=\"\(encodeComponent(accessToken ?? ""))\"",
        ].joined(separator: ", ")
    }

    func url(_ path: String, query: [URLQueryItem] = []) -> URL {
        // Plain concatenation keeps a base path such as `/stable` intact.
        var components = URLComponents(string: baseURL.absoluteString + path)!

        if !query.isEmpty {
            components.queryItems = query
        }

        return components.url!
    }

    /// Resolves a server-relative URL (such as a transcoding URL) against
    /// the base URL, keeping any base path.
    func absoluteURL(_ relativeOrAbsolute: String) -> URL? {
        if let url = URL(string: relativeOrAbsolute), url.scheme != nil {
            return url
        }

        let path = relativeOrAbsolute.hasPrefix("/") ? relativeOrAbsolute : "/\(relativeOrAbsolute)"

        return URL(string: baseURL.absoluteString + path)
    }

    func get<Response: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> Response {
        try decode(await send("GET", path, query: query, body: nil))
    }

    func post<Response: Decodable>(
        _ path: String,
        query: [URLQueryItem] = [],
        body: (any Encodable)? = nil
    ) async throws -> Response {
        try decode(await send("POST", path, query: query, body: body))
    }

    func post(_ path: String, query: [URLQueryItem] = [], body: (any Encodable)? = nil) async throws {
        _ = try await send("POST", path, query: query, body: body)
    }

    /// Downloads `size` bytes of throwaway data, never from a cache, to
    /// measure the connection to the server.
    func bitrateTestData(size: Int) async throws -> Data {
        var query = Query()

        query.add("size", size)

        return try await send("GET", "/Playback/BitrateTest", query: query.items, body: nil, cachePolicy: .reloadIgnoringLocalCacheData)
    }

    /// An image the API serves (such as a trickplay sheet), as raw bytes,
    /// authenticated like every other call.
    func imageData(_ path: String, query: [URLQueryItem] = []) async throws -> Data {
        try await send("GET", path, query: query, body: nil, accept: "image/*")
    }

    private func send(
        _ method: String,
        _ path: String,
        query: [URLQueryItem],
        body: (any Encodable)?,
        accept: String = "application/json",
        cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy
    ) async throws -> Data {
        var request = URLRequest(url: url(path, query: query), cachePolicy: cachePolicy, timeoutInterval: Self.requestTimeout)

        request.httpMethod = method
        request.setValue(authorizationHeader, forHTTPHeaderField: "Authorization")
        request.setValue(accept, forHTTPHeaderField: "Accept")

        if let body {
            request.httpBody = try Self.encoder.encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let (data, response) = try await urlSession.data(for: request)

        if let response = response as? HTTPURLResponse, !(200..<300).contains(response.statusCode) {
            throw JellyfinHTTPError(status: response.statusCode)
        }

        return data
    }

    private func decode<Response: Decodable>(_ data: Data) throws -> Response {
        try JSONDecoder().decode(Response.self, from: data)
    }

    /// Request bodies use camelCase Swift properties; Jellyfin expects
    /// PascalCase. Bodies contain no dictionaries, so converting every key
    /// is safe.
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()

        encoder.keyEncodingStrategy = .custom { codingPath in
            let key = codingPath.last!.stringValue

            return PascalCaseKey(stringValue: key.prefix(1).uppercased() + key.dropFirst())
        }

        return encoder
    }()
}

private struct PascalCaseKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }

    init(stringValue: String) {
        self.stringValue = stringValue
    }

    init?(intValue: Int) {
        nil
    }
}

/// `encodeURIComponent`-equivalent escaping for authorization header values.
private func encodeComponent(_ value: String) -> String {
    var allowed = CharacterSet.alphanumerics

    allowed.insert(charactersIn: "-_.!~*'()")

    return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
}

/// Builds Jellyfin query items. Arrays are sent as repeated parameters,
/// which Jellyfin's comma-delimited array binder accepts.
struct Query {
    var items: [URLQueryItem] = []

    mutating func add(_ name: String, _ value: String?) {
        if let value {
            items.append(URLQueryItem(name: name, value: value))
        }
    }

    mutating func add(_ name: String, _ value: Bool?) {
        add(name, value.map { $0 ? "true" : "false" })
    }

    mutating func add(_ name: String, _ value: Int?) {
        add(name, value.map(String.init))
    }

    mutating func add(_ name: String, _ values: [String]) {
        for value in values {
            add(name, value)
        }
    }
}
