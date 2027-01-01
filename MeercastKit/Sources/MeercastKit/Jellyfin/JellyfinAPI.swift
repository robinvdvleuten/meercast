import Foundation

#if canImport(UIKit)
    import UIKit
#endif

public func hasServerUrlScheme(_ serverUrl: String) -> Bool {
    let trimmed = serverUrl.trimmingCharacters(in: .whitespacesAndNewlines)

    return trimmed.range(of: "^[a-z][a-z0-9+.-]*://", options: [.regularExpression, .caseInsensitive]) != nil
}

public func normalizeServerUrl(_ serverUrl: String) throws -> String {
    var trimmedUrl = serverUrl.trimmingCharacters(in: .whitespacesAndNewlines)

    while trimmedUrl.hasSuffix("/") {
        trimmedUrl.removeLast()
    }

    guard !trimmedUrl.isEmpty else {
        throw MeercastError(localized: "Enter a Jellyfin server URL.")
    }

    let normalizedUrl = hasServerUrlScheme(trimmedUrl) ? trimmedUrl : "https://\(trimmedUrl)"

    guard
        var components = URLComponents(string: normalizedUrl),
        let scheme = components.scheme?.lowercased(),
        let host = components.host, !host.isEmpty
    else {
        throw MeercastError(localized: "Enter a valid Jellyfin server URL.")
    }

    guard ["http", "https"].contains(scheme) else {
        throw MeercastError(localized: "The Jellyfin server URL must start with http:// or https://.")
    }

    components.scheme = scheme
    components.host = host.lowercased()

    guard let url = components.url else {
        throw MeercastError(localized: "Enter a valid Jellyfin server URL.")
    }

    return url.absoluteString
}

public struct JellyfinAPI: Sendable {
    public static let clientName = "Meercast"
    public static let defaultDeviceName = clientName
    static let requestTimeout: TimeInterval = 15

    public let baseURL: URL
    public let deviceId: String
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

    /// Uses the device model rather than the user-assigned name, which requires an entitlement.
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

    func optionalURL(_ path: String, query: [URLQueryItem] = []) -> URL? {
        // Plain concatenation keeps a base path such as `/stable` intact.
        guard var components = URLComponents(string: baseURL.absoluteString + path) else {
            return nil
        }

        if !query.isEmpty {
            components.queryItems = query
        }

        return components.url
    }

    func url(_ path: String, query: [URLQueryItem] = []) throws -> URL {
        guard let url = optionalURL(path, query: query) else {
            throw MeercastError(localized: "Enter a valid Jellyfin server URL.")
        }

        return url
    }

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

    func bitrateTestData(size: Int) async throws -> Data {
        var query = Query()

        query.add("size", size)

        return try await send("GET", "/Playback/BitrateTest", query: query.items, body: nil, cachePolicy: .reloadIgnoringLocalCacheData)
    }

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
        var request = URLRequest(url: try url(path, query: query), cachePolicy: cachePolicy, timeoutInterval: Self.requestTimeout)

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

    private static let encoder = JSONEncoder()
}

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
