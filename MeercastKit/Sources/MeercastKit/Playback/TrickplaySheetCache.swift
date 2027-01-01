import Foundation
import Observation

@MainActor
@Observable
public final class TrickplaySheetCache<Sheet: Sendable> {
    /// A decoded 10 × 10 sheet at 320 px is ~23 MB.
    public static var defaultCapacity: Int { 3 }

    private var sheets: [TrickplaySheet: Sheet] = [:]
    private var failed: Set<TrickplaySheet> = []

    private let capacity: Int
    private let load: @Sendable (TrickplaySheet) async throws -> Sheet
    @ObservationIgnored private var usage: [TrickplaySheet] = []
    @ObservationIgnored private var loads: [TrickplaySheet: Task<Void, Never>] = [:]

    public init(capacity: Int = defaultCapacity, load: @escaping @Sendable (TrickplaySheet) async throws -> Sheet) {
        self.capacity = max(1, capacity)
        self.load = load
    }

    public func sheet(_ sheet: TrickplaySheet) -> Sheet? {
        sheets[sheet]
    }

    public func hasFailed(_ sheet: TrickplaySheet) -> Bool {
        failed.contains(sheet)
    }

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
