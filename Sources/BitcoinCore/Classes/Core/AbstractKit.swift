import Foundation

open class AbstractKit {
    public var bitcoinCore: BitcoinCore
    public var network: INetwork

    public init(bitcoinCore: BitcoinCore, network: INetwork) {
        self.bitcoinCore = bitcoinCore
        self.network = network
    }

    public var watchAccount: Bool {
        bitcoinCore.watchAccount
    }

    open func start() {
        bitcoinCore.start()
    }

    open func stop() {
        bitcoinCore.stop()
    }

    open var lastBlockInfo: BlockInfo? {
        bitcoinCore.lastBlockInfo
    }

    open var balance: BalanceInfo {
        bitcoinCore.balance
    }

    open var syncState: BitcoinCore.KitState {
        bitcoinCore.syncState
    }

    open func transactions(fromUid: String? = nil, type: TransactionFilterType?, descending: Bool, limit: Int? = nil) throws -> [TransactionInfo] {
        try bitcoinCore.transactions(fromUid: fromUid, type: type, descending: descending, limit: limit)
    }

    open func transaction(hash: String) throws -> TransactionInfo? {
        try bitcoinCore.transaction(hash: hash)
    }

    @available(*, deprecated, message: "Use the async variant. This one throws BitcoinCore.SendError.asyncSignerRequired when the kit was built with an external input signer.")
    open func send(params: SendParameters) throws -> FullTransaction {
        try bitcoinCore.send(params: params)
    }

    open func send(params: SendParameters) async throws -> FullTransaction {
        try await bitcoinCore.send(params: params)
    }

    @available(*, deprecated, message: "Use the async variant. This one throws BitcoinCore.SendError.asyncSignerRequired when the kit was built with an external input signer.")
    public func send(to hash: Data, scriptType: ScriptType, params: SendParameters) throws -> FullTransaction {
        params.address = try bitcoinCore.address(fromHash: hash, scriptType: scriptType).stringValue

        return try bitcoinCore.send(params: params)
    }

    public func send(to hash: Data, scriptType: ScriptType, params: SendParameters) async throws -> FullTransaction {
        // The address goes into a copy: overlapping sends that share one `SendParameters` must not see each other's recipient
        let params = params.copy()
        params.address = try bitcoinCore.address(fromHash: hash, scriptType: scriptType).stringValue

        return try await bitcoinCore.send(params: params)
    }

    @available(*, deprecated, message: "Use the async variant. This one throws BitcoinCore.SendError.asyncSignerRequired when the kit was built with an external input signer.")
    public func redeem(from unspentOutput: UnspentOutput, params: SendParameters) throws -> FullTransaction {
        try bitcoinCore.redeem(from: unspentOutput, params: params)
    }

    public func redeem(from unspentOutput: UnspentOutput, params: SendParameters) async throws -> FullTransaction {
        try await bitcoinCore.redeem(from: unspentOutput, params: params)
    }

    @available(*, deprecated, message: "Use the async variant. This one throws BitcoinCore.SendError.asyncSignerRequired when the kit was built with an external input signer.")
    open func signedTransaction(params: SendParameters) throws -> FullTransaction {
        try bitcoinCore.signedTransaction(params: params)
    }

    open func signedTransaction(params: SendParameters) async throws -> FullTransaction {
        try await bitcoinCore.signedTransaction(params: params)
    }

    open func validate(address: String, pluginData: [UInt8: IPluginData] = [:]) throws {
        try bitcoinCore.validate(address: address, pluginData: pluginData)
    }

    open func parse(paymentAddress: String) -> BitcoinPaymentData {
        bitcoinCore.parse(paymentAddress: paymentAddress)
    }

    open func sendInfo(params: SendParameters) throws -> BitcoinSendInfo {
        if params.address == nil {
            let publicKey = try bitcoinCore.changePublicKey()
            params.address = try bitcoinCore.address(from: publicKey).stringValue
        }

        return try bitcoinCore.sendInfo(params: params)
    }

    open func maxSpendableValue(params: SendParameters) throws -> Int {
        if params.address == nil {
            let publicKey = try bitcoinCore.changePublicKey()
            params.address = try bitcoinCore.address(from: publicKey).stringValue
        }

        return try bitcoinCore.maxSpendableValue(params: params)
    }

    open func maxSpendLimit(pluginData: [UInt8: IPluginData]) throws -> Int? {
        try bitcoinCore.maxSpendLimit(pluginData: pluginData)
    }

    open func minSpendableValue(params: SendParameters) throws -> Int {
        try bitcoinCore.minSpendableValue(params: params)
    }

    open func unspentOutputs(filters: UtxoFilters) throws -> [UnspentOutputInfo] {
        try bitcoinCore.unspentOutputs(filters: filters).map(\.info)
    }

    open func receiveAddress() -> String {
        bitcoinCore.receiveAddress()
    }

    open func usedAddresses(change: Bool) throws -> [UsedAddress] {
        try bitcoinCore.usedAddresses(change: change)
    }

    open func changePublicKey() throws -> PublicKey {
        try bitcoinCore.changePublicKey()
    }

    open func receivePublicKey() throws -> PublicKey {
        try bitcoinCore.receivePublicKey()
    }

    public func publicKey(byPath path: String) throws -> PublicKey {
        try bitcoinCore.publicKey(byPath: path)
    }

    open func watch(transaction: BitcoinCore.TransactionFilter, delegate: IWatchedTransactionDelegate) {
        bitcoinCore.watch(transaction: transaction, delegate: delegate)
    }

    open var debugInfo: String {
        bitcoinCore.debugInfo(network: network)
    }

    open var statusInfo: [(String, Any)] {
        bitcoinCore.statusInfo
    }

    public func rawTransaction(transactionHash: String) throws -> String? {
        try bitcoinCore.rawTransaction(transactionHash: transactionHash)
    }

    public func speedUpTransaction(transactionHash: String, minFee: Int) throws -> ReplacementTransaction {
        try bitcoinCore.replacementTransaction(transactionHash: transactionHash, minFee: minFee, type: .speedUp)
    }

    public func cancelTransaction(transactionHash: String, minFee: Int) throws -> ReplacementTransaction {
        let publicKey = try bitcoinCore.receivePublicKey()
        return try bitcoinCore.replacementTransaction(transactionHash: transactionHash, minFee: minFee, type: .cancel(address: bitcoinCore.address(from: publicKey), publicKey: publicKey))
    }

    @available(*, deprecated, message: "Use the async variant. This one throws BitcoinCore.SendError.asyncSignerRequired when the kit was built with an external input signer.")
    public func send(replacementTransaction: ReplacementTransaction) throws -> FullTransaction {
        try bitcoinCore.send(replacementTransaction: replacementTransaction)
    }

    public func send(replacementTransaction: ReplacementTransaction) async throws -> FullTransaction {
        try await bitcoinCore.send(replacementTransaction: replacementTransaction)
    }

    /// Call after the `IHDPublicKeySource` of this kit learns an account public key it did not have.
    public func publicKeysUpdated() {
        bitcoinCore.publicKeysUpdated()
    }

    public func speedUpTransactionInfo(transactionHash: String) -> (originalTransactionSize: Int, feeRange: Range<Int>)? {
        bitcoinCore.replacmentTransactionInfo(transactionHash: transactionHash, type: .speedUp)
    }

    public func cancelTransactionInfo(transactionHash: String) -> (originalTransactionSize: Int, feeRange: Range<Int>)? {
        do {
            let receivePublicKey = try bitcoinCore.receivePublicKey()
            let address = try bitcoinCore.address(from: receivePublicKey)
            return bitcoinCore.replacmentTransactionInfo(transactionHash: transactionHash, type: .cancel(address: address, publicKey: receivePublicKey))
        } catch {
            bitcoinCore.logger?.errorSavedIfStorage(error, context: ["AbstractKit", "cancelTransactionInfo"])
            return nil
        }
    }
}
