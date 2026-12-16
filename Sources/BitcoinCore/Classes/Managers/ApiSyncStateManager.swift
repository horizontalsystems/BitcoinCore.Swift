public class ApiSyncStateManager {
    private let storage: IStorage
    private let restoreFromApi: Bool

    public init(storage: IStorage, restoreFromApi: Bool) {
        self.storage = storage
        self.restoreFromApi = restoreFromApi
    }

    /// The height an API scan stops at: the cutoff stored by the last fully completed scan, so a retry after a failure
    /// rescans what the failed attempt may have missed. Without a stored cutoff, the scan covers everything.
    static func scanStopHeight(storedCutoff: Int?) -> Int {
        storedCutoff ?? 0
    }

    /// The cutoff to store after a completed scan: it never moves below one already stored.
    static func nextCutoff(existing: Int?, new: Int) -> Int {
        max(existing ?? 0, new)
    }
}

extension ApiSyncStateManager: IApiSyncStateManager {
    func restored() throws -> Bool {
        guard restoreFromApi else {
            return true
        }

        return try storage.initialRestored ?? false
    }

    func setRestored(_ value: Bool) throws {
        try storage.set(initialRestored: value)
    }

    func scanStopHeight() throws -> Int {
        let storedCutoff = try (storage as? IApiSyncCutoffStorage)?.apiSyncCutoffHeight
        return Self.scanStopHeight(storedCutoff: storedCutoff)
    }

    /// Called only after a whole scan succeeded, with the best downloaded height read before the scan started:
    /// the next scan stops there, so anything that arrived during this scan is scanned again.
    func setScanCompleted(cutoffHeight: Int) throws {
        guard let cutoffStorage = storage as? IApiSyncCutoffStorage else {
            return
        }

        let existing = try cutoffStorage.apiSyncCutoffHeight
        try cutoffStorage.set(apiSyncCutoffHeight: Self.nextCutoff(existing: existing, new: cutoffHeight))
    }
}
