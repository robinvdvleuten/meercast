import Foundation
import Synchronization
import Testing

@testable import MeercastKit

/// 320×180 thumbnails, 10 per row and 10 per column, one every 10 s; 250 of
/// them, so the third sheet holds only 50.
private func makeManifest(
    columns: Int = 10,
    rows: Int = 10,
    interval: Int = 10_000,
    count: Int = 250
) -> TrickplayManifest? {
    TrickplayManifest(
        itemId: "item-1",
        mediaSourceId: "source-1",
        width: 320,
        thumbnailWidth: 320,
        thumbnailHeight: 180,
        columns: columns,
        rows: rows,
        intervalMilliseconds: interval,
        thumbnailCount: count
    )
}

@Suite struct TrickplayManifestTests {
    @Test func mapsAPositionToItsSheetAndTile() throws {
        let manifest = try #require(makeManifest())

        // Thumbnail 123: second sheet, offset 23, row 2, column 3.
        #expect(manifest.tile(at: 1_234.5) == TrickplayManifest.Tile(sheetIndex: 1, x: 960, y: 360, width: 320, height: 180))
        // Just before the next thumbnail is still this one.
        #expect(manifest.tile(at: 19.999).x == 320)
        #expect(manifest.tile(at: 20).x == 640)
    }

    @Test func startsAtTheFirstThumbnail() throws {
        let manifest = try #require(makeManifest())
        let first = TrickplayManifest.Tile(sheetIndex: 0, x: 0, y: 0, width: 320, height: 180)

        #expect(manifest.tile(at: 0) == first)
        #expect(manifest.tile(at: -30) == first)
        #expect(manifest.tile(at: -.infinity) == first)
        #expect(manifest.tile(at: .nan) == first)
    }

    @Test func holdsTheLastThumbnailPastTheEnd() throws {
        let manifest = try #require(makeManifest())
        // Thumbnail 249: third sheet, offset 49, row 4, column 9.
        let last = TrickplayManifest.Tile(sheetIndex: 2, x: 2_880, y: 720, width: 320, height: 180)

        #expect(manifest.tile(at: 2_490) == last)
        #expect(manifest.tile(at: 100_000) == last)
        #expect(manifest.tile(at: 1e300) == last)
        #expect(manifest.tile(at: .infinity) == last)
    }

    @Test func readsAPartlyFilledLastSheetRowByRow() throws {
        // 3 × 2 sheets, 8 thumbnails: the second sheet has 2, on its first row.
        let manifest = try #require(makeManifest(columns: 3, rows: 2, interval: 1_000, count: 8))

        #expect(manifest.tile(at: 5) == TrickplayManifest.Tile(sheetIndex: 0, x: 640, y: 180, width: 320, height: 180))
        #expect(manifest.tile(at: 6) == TrickplayManifest.Tile(sheetIndex: 1, x: 0, y: 0, width: 320, height: 180))
        #expect(manifest.tile(at: 7) == TrickplayManifest.Tile(sheetIndex: 1, x: 320, y: 0, width: 320, height: 180))
        #expect(manifest.tile(at: 60) == manifest.tile(at: 7))
    }

    @Test func hasNoManifestForDegenerateValues() {
        #expect(makeManifest(interval: 0) == nil)
        #expect(makeManifest(columns: 0) == nil)
        #expect(makeManifest(rows: 0) == nil)
        #expect(makeManifest(count: 0) == nil)
        #expect(makeManifest(count: -1) == nil)
        #expect(
            TrickplayManifest(
                itemId: "item-1", mediaSourceId: "source-1", width: 320, thumbnailWidth: 0, thumbnailHeight: 180,
                columns: 10, rows: 10, intervalMilliseconds: 10_000, thumbnailCount: 1
            ) == nil
        )
    }

    @Test func namesTheSheetsItIsRequestedBy() throws {
        let manifest = try #require(makeManifest())

        #expect(manifest.sheet(2) == TrickplaySheet(itemId: "item-1", mediaSourceId: "source-1", width: 320, index: 2))
    }
}

private struct SheetLoadError: Error {}

private final class SheetLoader: Sendable {
    private let state = Mutex<(requested: [Int], finished: Set<Int>, held: Set<Int>, failing: Set<Int>)>(([], [], [], []))

    var requested: [Int] { state.withLock { $0.requested } }

    func isFinished(_ index: Int) -> Bool {
        state.withLock { $0.finished.contains(index) }
    }

    func hold(_ index: Int) {
        state.withLock { _ = $0.held.insert(index) }
    }

    func release(_ index: Int) {
        state.withLock { _ = $0.held.remove(index) }
    }

    func fail(_ index: Int, _ fails: Bool = true) {
        state.withLock { state in
            if fails {
                state.failing.insert(index)
            } else {
                state.failing.remove(index)
            }
        }
    }

    func load(_ sheet: TrickplaySheet) async throws -> String {
        state.withLock { $0.requested.append(sheet.index) }

        defer { state.withLock { _ = $0.finished.insert(sheet.index) } }

        while state.withLock({ $0.held.contains(sheet.index) }) {
            try await Task.sleep(for: .milliseconds(5))
        }

        if state.withLock({ $0.failing.contains(sheet.index) }) {
            throw SheetLoadError()
        }

        return "sheet-\(sheet.index)"
    }
}

@MainActor
@Suite struct TrickplaySheetCacheTests {
    private let loader = SheetLoader()

    private func sheet(_ index: Int) -> TrickplaySheet {
        TrickplaySheet(itemId: "item-1", mediaSourceId: "source-1", width: 320, index: index)
    }

    private func cache(capacity: Int = 3) -> TrickplaySheetCache<String> {
        TrickplaySheetCache(capacity: capacity) { [loader] in try await loader.load($0) }
    }

    @Test func loadsARequestedSheetOnce() async {
        let cache = cache()

        cache.request(sheet(0))
        #expect(cache.sheet(sheet(0)) == nil)
        await eventually { cache.sheet(sheet(0)) == "sheet-0" }

        cache.request(sheet(0))
        cache.request(sheet(0))
        #expect(loader.requested == [0])
    }

    @Test func cancelsALoadTheScrubMovedAwayFrom() async {
        let cache = cache()

        loader.hold(0)
        cache.request(sheet(0))
        await eventually { loader.requested == [0] }

        cache.request(sheet(1))
        await eventually { cache.sheet(sheet(1)) == "sheet-1" }
        loader.release(0)
        await eventually { loader.isFinished(0) }

        #expect(cache.sheet(sheet(0)) == nil)
        #expect(!cache.hasFailed(sheet(0)))
    }

    @Test func cancelsLoadsWhenNoSheetIsNeeded() async {
        let cache = cache()

        loader.hold(0)
        cache.request(sheet(0))
        await eventually { loader.requested == [0] }

        cache.request(nil)
        loader.release(0)
        await eventually { loader.isFinished(0) }

        #expect(cache.sheet(sheet(0)) == nil)
    }

    @Test func dropsTheLeastRecentlyUsedSheetBeyondItsCapacity() async {
        let cache = cache(capacity: 2)

        cache.request(sheet(0))
        await eventually { cache.sheet(sheet(0)) != nil }
        cache.request(sheet(1))
        await eventually { cache.sheet(sheet(1)) != nil }
        // Using sheet 0 again makes sheet 1 the one to drop.
        cache.request(sheet(0))
        cache.request(sheet(2))
        await eventually { cache.sheet(sheet(2)) != nil }

        #expect(cache.sheet(sheet(0)) == "sheet-0")
        #expect(cache.sheet(sheet(1)) == nil)
        #expect(loader.requested == [0, 1, 2])
    }

    @Test func remembersAFailureUntilTheSheetIsAskedForAgain() async {
        let cache = cache()

        loader.fail(0)
        cache.request(sheet(0))
        await eventually { cache.hasFailed(sheet(0)) }
        #expect(cache.sheet(sheet(0)) == nil)

        loader.fail(0, false)
        cache.request(nil)
        cache.request(sheet(0))
        #expect(!cache.hasFailed(sheet(0)))
        await eventually { cache.sheet(sheet(0)) == "sheet-0" }
        #expect(loader.requested == [0, 0])
    }
}
