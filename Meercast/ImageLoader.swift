import CoreGraphics
import ImageIO
import SwiftUI

struct UndecodableImageError: Error {}

func decodedCGImage(_ data: Data) async throws -> CGImage {
    guard
        let source = CGImageSourceCreateWithData(data as CFData, nil),
        let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    else {
        throw UndecodableImageError()
    }

    return image
}

final class ImageLoader: Sendable {
    static let shared = ImageLoader()

    private let session: URLSession
    private let decodedCache: DecodedImageCache
    private let inFlight = InFlightLoads()

    init() {
        let configuration = URLSessionConfiguration.default

        configuration.urlCache = URLCache(memoryCapacity: 64 * 1024 * 1024, diskCapacity: 512 * 1024 * 1024)
        configuration.requestCachePolicy = .useProtocolCachePolicy
        session = URLSession(configuration: configuration)
        decodedCache = DecodedImageCache(totalCostLimit: 64 * 1024 * 1024)
    }

    func cachedImage(for url: URL) -> CGImage? {
        decodedCache.image(for: url)
    }

    func image(for url: URL) async throws -> CGImage {
        if let cached = decodedCache.image(for: url) {
            return cached
        }

        return try await inFlight.load(for: url) { [session, decodedCache] in
            let (data, response) = try await session.data(from: url)

            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw URLError(.badServerResponse)
            }

            let decoded = try await decodedCGImage(data)

            decodedCache.insert(decoded, for: url)
            return decoded
        }
    }

    func prefetch(_ urls: [URL]) {
        for url in urls where decodedCache.image(for: url) == nil {
            Task(priority: .utility) { [self] in
                _ = try? await self.image(for: url)
            }
        }
    }
}

private final class DecodedImageCache: @unchecked Sendable {
    private let cache = NSCache<NSURL, CGImage>()

    init(totalCostLimit: Int) {
        cache.totalCostLimit = totalCostLimit
    }

    func image(for url: URL) -> CGImage? {
        cache.object(forKey: url as NSURL)
    }

    func insert(_ image: CGImage, for url: URL) {
        let cost = image.bytesPerRow * image.height

        cache.setObject(image, forKey: url as NSURL, cost: cost)
    }
}

private actor InFlightLoads {
    private var tasks: [URL: Task<CGImage, any Error>] = [:]

    func load(for url: URL, create: @escaping @Sendable () async throws -> CGImage) async throws -> CGImage {
        if let existing = tasks[url] {
            return try await existing.value
        }

        let task = Task { try await create() }

        tasks[url] = task

        defer {
            if tasks[url] == task {
                tasks[url] = nil
            }
        }

        return try await task.value
    }
}

extension EnvironmentValues {
    @Entry var imageLoader = ImageLoader.shared
}
