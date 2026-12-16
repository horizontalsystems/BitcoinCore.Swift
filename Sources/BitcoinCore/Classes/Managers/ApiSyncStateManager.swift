public class ApiSyncStateManager {
    private let storage: IStorage
    private let restoreFromApi: Bool

    public init(storage: IStorage, restoreFromApi: Bool) {
        self.storage = storage
        self.restoreFromApi = restoreFromApi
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
}
