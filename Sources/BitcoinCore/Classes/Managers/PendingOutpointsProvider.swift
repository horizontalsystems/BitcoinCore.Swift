import Foundation

class PendingOutpointsProvider {
    private let storage: IStorage

    weak var bloomFilterManager: IBloomFilterManager?

    init(storage: IStorage) {
        self.storage = storage
    }
}

extension PendingOutpointsProvider: IBloomFilterProvider {
    func filterElements() throws -> [Data] {
        let hashes = try storage.incomingPendingTransactionHashes()

        return try storage.inputs(byHashes: hashes).map {
            $0.previousOutputTxHash + byteArrayLittleEndian(int: $0.previousOutputIndex)
        }
    }
}
