import Foundation
import Synchronization

@testable import MeercastKit

/// A fake Jellyfin server at the HTTP boundary. Each instance owns a unique
/// host, so suites can run in parallel through one shared `URLSession`.
/// Unrouted requests fail with status 599 and are recorded in `unhandled`.
final class MockJellyfin: Sendable {
    struct Request: Sendable {
        var method: String
        var path: String
        var query: [String: [String]]
        var headers: [String: String]
        var body: Data?
        var timeoutInterval: TimeInterval = 0

        func value(_ name: String) -> String? {
            query[name]?.first
        }

        func values(_ name: String) -> [String] {
            query[name] ?? []
        }

        var json: [String: Any] {
            body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        }
    }

    struct Response: Sendable {
        var status = 200
        var body: Data?
        /// Fails at the connection level instead of answering.
        var failure: URLError.Code?

        static func json(_ object: Any, status: Int = 200) -> Response {
            Response(status: status, body: try! JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed]))
        }

        static let noContent = Response(status: 204)

        static func failing(_ code: URLError.Code) -> Response {
            Response(failure: code)
        }
    }

    typealias Handler = @Sendable (Request) -> Response

    static let urlSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral

        configuration.protocolClasses = [MockURLProtocol.self]

        return URLSession(configuration: configuration)
    }()

    private static let registry = Mutex<[String: MockJellyfin]>([:])

    let host = "jellyfin-\(UUID().uuidString.lowercased()).test"
    private let state = Mutex<(routes: [String: Handler], requests: [Request], unhandled: [String])>(([:], [], []))

    var serverUrl: String { "https://\(host)" }

    init() {
        Self.registry.withLock { $0[host] = self }
    }

    deinit {
        Self.registry.withLock { $0[host] = nil }
    }

    func api(accessToken: String? = nil) -> JellyfinAPI {
        try! JellyfinAPI(serverUrl: serverUrl, deviceId: "device-id", accessToken: accessToken, urlSession: Self.urlSession)
    }

    func client(userId: String = "user-1", decodesHEVC: Bool = true) -> JellyfinClient {
        JellyfinClient(api: api(accessToken: "access-token"), userId: userId, decodesHEVC: decodesHEVC)
    }

    func on(_ method: String, _ path: String, _ handler: @escaping Handler) {
        state.withLock { $0.routes["\(method) \(path)"] = handler }
    }

    func on(_ method: String, _ path: String, json: Any) {
        let response = Response.json(json)

        on(method, path) { _ in response }
    }

    var requests: [Request] { state.withLock { $0.requests } }
    var unhandled: [String] { state.withLock { $0.unhandled } }

    func requests(_ method: String, _ path: String) -> [Request] {
        requests.filter { $0.method == method && $0.path == path }
    }

    static func handle(_ urlRequest: URLRequest) -> Response {
        guard let url = urlRequest.url, let host = url.host(), let server = registry.withLock({ $0[host] }) else {
            return Response(status: 599)
        }

        return server.handle(urlRequest, url)
    }

    private func handle(_ urlRequest: URLRequest, _ url: URL) -> Response {
        var query: [String: [String]] = [:]

        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            query[item.name, default: []].append(item.value ?? "")
        }

        let request = Request(
            method: urlRequest.httpMethod ?? "GET",
            path: url.path(),
            query: query,
            headers: urlRequest.allHTTPHeaderFields ?? [:],
            body: urlRequest.httpBody ?? urlRequest.httpBodyStream.map(readAll),
            timeoutInterval: urlRequest.timeoutInterval
        )
        let key = "\(request.method) \(request.path)"
        let handler = state.withLock { state in
            state.requests.append(request)

            if state.routes[key] == nil {
                state.unhandled.append(key)
            }

            return state.routes[key]
        }

        return handler?(request) ?? Response(status: 599)
    }
}

private func readAll(_ stream: InputStream) -> Data {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)

    stream.open()
    defer { stream.close() }

    while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)

        guard count > 0 else {
            break
        }

        data.append(buffer, count: count)
    }

    return data
}

final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    /// Every session's custom protocols share one loader thread, so handlers
    /// run off it: a handler that holds its response back (to order events
    /// in a test) must not stall other suites' requests.
    override func startLoading() {
        DispatchQueue.global().async { [self] in
            let response = MockJellyfin.handle(request)

            if let failure = response.failure {
                client?.urlProtocol(self, didFailWithError: URLError(failure))
                return
            }

            let httpResponse = HTTPURLResponse(url: request.url!, statusCode: response.status, httpVersion: "HTTP/1.1", headerFields: nil)!

            client?.urlProtocol(self, didReceive: httpResponse, cacheStoragePolicy: .notAllowed)

            if let body = response.body {
                client?.urlProtocol(self, didLoad: body)
            }

            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

/// In-memory `SecureStorage` with optional failure injection.
final class MemorySecureStorage: SecureStorage {
    private let state = Mutex<(values: [String: Data], failWrites: Bool, failReads: Bool)>(([:], false, false))

    var failWrites: Bool {
        get { state.withLock { $0.failWrites } }
        set { state.withLock { $0.failWrites = newValue } }
    }

    var failReads: Bool {
        get { state.withLock { $0.failReads } }
        set { state.withLock { $0.failReads = newValue } }
    }

    func data(forKey key: String) throws -> Data? {
        try state.withLock { state in
            if state.failReads {
                throw KeychainError(status: -25308)
            }

            return state.values[key]
        }
    }

    func setData(_ data: Data, forKey key: String) throws {
        try state.withLock { state in
            if state.failWrites {
                throw KeychainError(status: -25308)
            }

            state.values[key] = data
        }
    }

    func removeData(forKey key: String) throws {
        state.withLock { _ = $0.values.removeValue(forKey: key) }
    }

    func json(_ key: String) -> [String: Any]? {
        state.withLock { $0.values[key] }.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    func setJSON(_ object: Any, forKey key: String) {
        state.withLock { $0.values[key] = try! JSONSerialization.data(withJSONObject: object) }
    }

    func setRaw(_ string: String, forKey key: String) {
        state.withLock { $0.values[key] = Data(string.utf8) }
    }
}

/// A fresh, isolated `UserDefaults` suite per test.
func makeDefaults() -> UserDefaults {
    let name = "meercast-tests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!

    defaults.removePersistentDomain(forName: name)

    return defaults
}

/// Builds a Jellyfin `BaseItemDto` JSON fixture in wire (PascalCase) shape.
func item(
    _ id: String,
    name: String? = nil,
    type: String = "Episode",
    series: String? = nil,
    seriesName: String? = nil,
    season: Int? = nil,
    episode: Int? = nil,
    premiere: String? = nil,
    tags: [String]? = ["meercast"],
    ticks: Int? = nil,
    played: Bool? = nil,
    lastPlayed: String? = nil,
    runTimeTicks: Int? = nil,
    extra: [String: Any] = [:]
) -> [String: Any] {
    var json: [String: Any] = ["Id": id, "Name": name ?? id, "Type": type]
    var userData: [String: Any] = [:]

    json["SeriesId"] = series
    json["SeriesName"] = seriesName
    json["ParentIndexNumber"] = season
    json["IndexNumber"] = episode
    json["PremiereDate"] = premiere
    json["Tags"] = tags
    json["RunTimeTicks"] = runTimeTicks
    userData["PlaybackPositionTicks"] = ticks
    userData["Played"] = played
    userData["LastPlayedDate"] = lastPlayed

    if !userData.isEmpty {
        json["UserData"] = userData
    }

    return json.merging(extra) { _, extra in extra }
}

func items(_ items: [[String: Any]]) -> [String: Any] {
    ["Items": items, "TotalRecordCount": items.count]
}
