import CoreGraphics
import ImageIO
import SwiftUI

struct UndecodableImageError: Error {}

/// Decodes compressed image bytes eagerly off the main actor using ImageIO so
/// rendering (or cropping trickplay tiles) never stalls the UI thread.
func decodedCGImage(_ data: Data) async throws -> CGImage {
    guard
        let source = CGImageSourceCreateWithData(data as CFData, nil),
        let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    else {
        throw UndecodableImageError()
    }

    return image
}

/// Shared off-main-actor image loader and decoded bitmap cache for remote
/// Jellyfin artwork (backdrops, logos, thumbnails, avatars). Uses its own
/// dedicated `URLSession` and `URLCache` instead of mutating `URLCache.shared`,
/// deduplicates concurrent loads for the same URL, and supports prefetching.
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

    /// Synchronous decoded cache lookup so already-loaded artwork renders on
    /// the first frame with zero placeholder flash.
    func cachedImage(for url: URL) -> CGImage? {
        decodedCache.image(for: url)
    }

    /// Loads and eagerly decodes `url`, coalescing concurrent callers.
    func image(for url: URL) async throws -> CGImage {
        if let cached = decodedCache.image(for: url) {
            return cached
        }

        let task = await inFlight.task(for: url) { [session, decodedCache] in
            let (data, response) = try await session.data(from: url)

            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw URLError(.badServerResponse)
            }

            let decoded = try await decodedCGImage(data)

            decodedCache.insert(decoded, for: url)
            return decoded
        }

        return try await task.value
    }

    /// Best-effort prefetch for upcoming artwork (such as Up Next tiles).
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

    func task(for url: URL, create: @escaping @Sendable () async throws -> CGImage) -> Task<CGImage, any Error> {
        if let existing = tasks[url] {
            return existing
        }

        let task = Task {
            defer { Task { self.remove(url) } }
            return try await create()
        }

        tasks[url] = task
        return task
    }

    private func remove(_ url: URL) {
        tasks[url] = nil
    }
}

extension EnvironmentValues {
    @Entry var imageLoader = ImageLoader.shared
}
