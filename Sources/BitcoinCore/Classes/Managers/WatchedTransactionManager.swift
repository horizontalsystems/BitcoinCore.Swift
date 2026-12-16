import Foundation
import HsToolKit

class WatchedTransactionManager {
    struct P2ShOutputFilter {
        let hash: Data
        let delegate: IWatchedTransactionDelegate
    }

    struct OutpointFilter {
        let transactionHash: Data
        let outputIndex: Int
        let delegate: IWatchedTransactionDelegate
    }

    private let lock = NSLock()
    private var p2ShOutputFilters = [P2ShOutputFilter]()
    private var outpointFilters = [OutpointFilter]()
    private let queue: DispatchQueue
    private let logger: Logger?
    weak var bloomFilterManager: IBloomFilterManager?

    init(queue: DispatchQueue = DispatchQueue(label: "io.horizontalsystems.bitcoin-core.watched-transactions-manager", qos: .background), logger: Logger? = nil) {
        self.queue = queue
        self.logger = logger
    }

    private var filtersSnapshot: ([P2ShOutputFilter], [OutpointFilter]) {
        lock.locked { (p2ShOutputFilters, outpointFilters) }
    }

    private func scan(transaction: FullTransaction) {
        let (p2ShOutputFilters, outpointFilters) = filtersSnapshot

        for filter in p2ShOutputFilters {
            for output in transaction.outputs {
                if output.scriptType == .p2sh, output.lockingScriptPayload == filter.hash {
                    filter.delegate.transactionReceived(transaction: transaction, outputIndex: output.index)
                    return
                }
            }
        }

        for filter in outpointFilters {
            for (index, input) in transaction.inputs.enumerated() {
                if input.previousOutputTxHash == filter.transactionHash, input.previousOutputIndex == filter.outputIndex {
                    filter.delegate.transactionReceived(transaction: transaction, inputIndex: index)
                    return
                }
            }
        }
    }
}

extension WatchedTransactionManager: IWatchedTransactionManager {
    func add(transactionFilter: BitcoinCore.TransactionFilter, delegatedTo delegate: IWatchedTransactionDelegate) {
        lock.locked {
            switch transactionFilter {
            case let .p2shOutput(scriptHash):
                p2ShOutputFilters.append(P2ShOutputFilter(hash: scriptHash, delegate: delegate))
            case let .outpoint(transactionHash, outputIndex):
                outpointFilters.append(OutpointFilter(transactionHash: transactionHash, outputIndex: outputIndex, delegate: delegate))
            }
        }

        do {
            try bloomFilterManager?.regenerateBloomFilter()
        } catch {
            // the filter is added; the next regeneration (new keys, new transactions) includes it
            logger?.storageError(error, context: ["WatchedTransactionManager", "add"])
        }
    }
}

extension WatchedTransactionManager: ITransactionListener {
    func onReceive(transaction: FullTransaction) {
        queue.async {
            self.scan(transaction: transaction)
        }
    }
}

extension WatchedTransactionManager: IBloomFilterProvider {
    func filterElements() -> [Data] {
        let (p2ShOutputFilters, outpointFilters) = filtersSnapshot
        var elements = [Data]()

        for filter in p2ShOutputFilters {
            elements.append(filter.hash)
        }

        for filter in outpointFilters {
            elements.append(filter.transactionHash + byteArrayLittleEndian(int: filter.outputIndex))
        }

        return elements
    }
}
