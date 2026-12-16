class LockTimeSetter {
    private let storage: IStorage

    init(storage: IStorage) {
        self.storage = storage
    }
}

extension LockTimeSetter: ILockTimeSetter {
    func setLockTime(to mutableTransaction: MutableTransaction) throws {
        mutableTransaction.transaction.lockTime = try storage.lastBlock?.height ?? 0
    }
}
