import Foundation
import Observation

/// The trickplay sheets a player screen has loaded, in memory for as long as
/// the screen lives. Sheets are loaded on demand: only the one the scrub
/// needs is fetched, a load the scrub has moved away from is cancelled, and
/// the least recently used sheet is dropped beyond `capacity`. `Sheet` is
/// whatever the screen draws from (a decoded image); `load` fetches and
/// decodes one and runs off the main actor.
@MainActor
@Observable
public final class TrickplaySheetCache<Sheet: Sendable> {
    /// A decoded sheet of Jellyfin's default 10 × 10 thumbnails at 320 px is
    /// about 23 MB, so this keeps the current sheet and its neighbours.
    public static var defaultCapacity: Int { 3 }

    /// Loaded sheets, and the ones whose last load failed.
    private var sheets: [TrickplaySheet: Sheet] = [:]
    private var failed: Set<TrickplaySheet> = []

    private let capacity: Int
    private let load: @Sendable (TrickplaySheet) async throws -> Sheet
    /// Least recently used first.
    @ObservationIgnored private var usage: [TrickplaySheet] = []
    @ObservationIgnored private var loads: [TrickplaySheet: Task<Void, Never>] = [:]

    public init(capacity: Int = defaultCapacity, load: @escaping @Sendable (TrickplaySheet) async throws -> Sheet) {
        self.capacity = max(1, capacity)
        self.load = load
    }

    public func sheet(_ sheet: TrickplaySheet) -> Sheet? {
        sheets[sheet]
    }

    /// The last load of this sheet failed; asking for it again retries.
    public func hasFailed(_ sheet: TrickplaySheet) -> Bool {
        failed.contains(sheet)
    }

    /// The sheet the screen needs now, or `nil` when it needs none. Loads it
    /// if it is not here yet, and cancels every other load in flight.
    public func request(_ wanted: TrickplaySheet?) {
        for (sheet, task) in loads where sheet != wanted {
            task.cancel()
            loads[sheet] = nil
        }

        guard let wanted else {
            return
        }

        if sheets[wanted] != nil {
            markUsed(wanted)
            return
        }

        guard loads[wanted] == nil else {
            return
        }

        failed.remove(wanted)

        let load = load

        loads[wanted] = Task {
            do {
                let loaded = try await load(wanted)

                // A cancelled load was already removed from `loads`, and
                // another one may have taken its place.
                guard !Task.isCancelled else {
                    return
                }

                loads[wanted] = nil
                store(loaded, for: wanted)
            } catch {
                guard !Task.isCancelled else {
                    return
                }

                loads[wanted] = nil
                failed.insert(wanted)
                Log.info("play.trickplay_sheet_failed", ["error": error, "index": wanted.index, "itemId": wanted.itemId, "width": wanted.width])
            }
        }
    }

    private func store(_ sheet: Sheet, for key: TrickplaySheet) {
        sheets[key] = sheet
        markUsed(key)

        while usage.count > capacity {
            sheets[usage.removeFirst()] = nil
        }
    }

    private func markUsed(_ key: TrickplaySheet) {
        usage.removeAll { $0 == key }
        usage.append(key)
    }
}
