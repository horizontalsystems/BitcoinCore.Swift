class UnspentOutputProvider {
    let storage: IStorage
    let pluginManager: IPluginManager
    let confirmationsThreshold: Int

    // Confirmed incoming and all outgoing unspent outputs
    private var allUtxo: [UnspentOutput] {
        get throws {
            let lastBlockHeight = try storage.lastBlock?.height ?? 0

            return try storage.unspentOutputs()
                .filter { unspentOutput in
                    // If a transaction is an outgoing transaction, then it can be used
                    // even if it's not included in a block yet
                    if unspentOutput.transaction.isOutgoing {
                        return true
                    }

                    // If a transaction is an incoming transaction, then it can be used
                    // only if it's included in a block and has enough number of confirmations
                    guard let blockHeight = unspentOutput.blockHeight else {
                        return false
                    }

                    return blockHeight <= lastBlockHeight - confirmationsThreshold + 1
                }
        }
    }

    private func unspendableTimeLockedUtxo() throws -> [UnspentOutput] {
        try allUtxo.filter { try !pluginManager.isSpendable(unspentOutput: $0) }
    }

    private func unspendableNotRelayedUtxo() throws -> [UnspentOutput] {
        try allUtxo.filter { $0.transaction.status != .relayed }
    }

    init(storage: IStorage, pluginManager: IPluginManager, confirmationsThreshold: Int) {
        self.storage = storage
        self.pluginManager = pluginManager
        self.confirmationsThreshold = confirmationsThreshold
    }
}

extension UnspentOutputProvider: IUnspentOutputProvider {
    func spendableUtxo(filters: UtxoFilters) throws -> [UnspentOutput] {
        try allUtxo.filter { utxo in
            guard try pluginManager.isSpendable(unspentOutput: utxo), utxo.transaction.status == .relayed else {
                return false
            }

            if let scriptTypes = filters.scriptTypes, !scriptTypes.contains(utxo.output.scriptType) {
                return false
            }

            if let outputsCount = filters.maxOutputsCountForInputs,
               try storage.outputsCount(transactionHash: utxo.transaction.dataHash) > outputsCount
            {
                return false
            }

            return true
        }
    }

    // Only confirmed spendable outputs
    func confirmedSpendableUtxo(filters: UtxoFilters) throws -> [UnspentOutput] {
        let lastBlockHeight = try storage.lastBlock?.height ?? 0

        return try spendableUtxo(filters: filters)
            .filter { unspentOutput in
                guard let blockHeight = unspentOutput.blockHeight else {
                    return false
                }

                return blockHeight <= lastBlockHeight - confirmationsThreshold + 1
            }
    }
}

extension UnspentOutputProvider: IBalanceProvider {
    var balanceInfo: BalanceInfo {
        get throws {
            // saturating: identical to `reduce(0, +)` unless stored outputs hold invalid values
            let spendable = try spendableUtxo(filters: UtxoFilters()).map(\.output.value).saturatingSum()
            let unspendableTimeLocked = try unspendableTimeLockedUtxo().map(\.output.value).saturatingSum()
            let unspendableNotRelayed = try unspendableNotRelayedUtxo().map(\.output.value).saturatingSum()

            return BalanceInfo(spendable: spendable, unspendableTimeLocked: unspendableTimeLocked, unspendableNotRelayed: unspendableNotRelayed)
        }
    }
}
