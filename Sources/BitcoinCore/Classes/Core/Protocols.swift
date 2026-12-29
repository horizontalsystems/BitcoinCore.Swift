import BigInt
import Combine
import Foundation
import HsToolKit
import NIO

enum BlockValidatorType { case header, bits, legacy, testNet, EDA, DAA, DGW }

protocol IPublicKeyFetcher {
    func publicKeys(indices: Range<UInt32>, external: Bool) throws -> [PublicKey]
}

public protocol IDifficultyEncoder {
    func compactFrom(hash: Data) -> Int
    func decodeCompact(bits: Int) -> BigInt
    func encodeCompact(from bigInt: BigInt) -> Int
}

public protocol IBlockValidatorHelper {
    func previous(for block: Block, count: Int) throws -> Block?
    func previousWindow(for block: Block, count: Int) throws -> [Block]?
}

public protocol IBlockValidator: AnyObject {
    func validate(block: Block, previousBlock: Block) throws
}

public protocol IBlockChainedValidator: IBlockValidator {
    func isBlockValidatable(block: Block, previousBlock: Block) -> Bool
}

protocol IHDWallet {
    func publicKey(account: Int, index: Int, external: Bool) throws -> PublicKey
    func publicKeys(account: Int, indices: Range<UInt32>, external: Bool) throws -> [PublicKey]
}

protocol IPrivateHDWallet {
    func privateKeyData(account: Int, index: Int, external: Bool) throws -> Data
}

protocol IApiConfigProvider {
    var reachabilityHost: String { get }
    var apiUrl: String { get }
}

protocol IPeerAddressManager: AnyObject {
    var delegate: IPeerAddressManagerDelegate? { get set }
    var ip: String? { get }
    var hasFreshIps: Bool { get }
    func markSuccess(ip: String)
    func markFailed(ip: String)
    func add(ips: [String])
    func markConnected(peer: IPeer)
}

protocol IApiSyncStateManager: AnyObject {
    func restored() throws -> Bool
    func setRestored(_ value: Bool) throws
}

/// Where the API scan cutoff is kept, beside the restored flag. Internal, so `IStorage` stays as it is;
/// `GrdbStorage` (and so every kit's storage) conforms.
protocol IApiSyncCutoffStorage {
    var apiSyncCutoffHeight: Int? { get throws }
    func set(apiSyncCutoffHeight: Int) throws
}

public protocol IOutputStorage {
    func previousOutput(ofInput: Input) throws -> Output?
    func outputsWithPublicKeys() throws -> [OutputWithPublicKey]
}

public protocol IStorage: IOutputStorage {
    var initialRestored: Bool? { get throws }
    func set(initialRestored: Bool) throws

    func leastScoreFastestPeerAddress(excludingIps: [String]) throws -> PeerAddress?
    func peerAddressExist(address: String) throws -> Bool
    func save(peerAddresses: [PeerAddress]) throws
    func deletePeerAddress(byIp ip: String) throws
    func set(connectionTime: Double, toPeerAddress: String) throws

    var apiBlockHashesCount: Int { get throws }
    var blockchainBlockHashes: [BlockHash] { get throws }
    var lastBlockchainBlockHash: BlockHash? { get throws }
    func blockHashHeaderHashes(except: [Data]) throws -> [Data]
    var blockHashHeaderHashes: [Data] { get throws }
    var lastBlockHash: BlockHash? { get throws }
    var blockHashPublicKeys: [BlockHashPublicKey] { get throws }
    func blockHashesSortedBySequenceAndHeight(limit: Int) throws -> [BlockHash]
    func add(blockHashes: [BlockHash]) throws
    func add(blockHashPublicKeys: [BlockHashPublicKey]) throws
    func deleteBlockHash(byHash: Data) throws
    func deleteBlockchainBlockHashes() throws
    func deleteUselessBlocks(before: Int) throws
    func releaseMemory()

    var blocksCount: Int { get throws }
    var lastBlock: Block? { get throws }
    var downloadedTransactionsBestBlockHeight: Int { get throws }
    func blocksCount(headerHashes: [Data]) throws -> Int
    func update(block: Block) throws
    func save(block: Block) throws
    /// Inserts the blocks in one transaction: all or none are stored
    func save(blocks: [Block]) throws
    func blocks(heightGreaterThan: Int, sortedBy: Block.Columns, limit: Int) throws -> [Block]
    func blocks(from startHeight: Int, to endHeight: Int, ascending: Bool) throws -> [Block]
    func blocks(byHexes: [Data]) throws -> [Block]
    func blocks(heightGreaterThanOrEqualTo: Int, stale: Bool) throws -> [Block]
    func blocks(stale: Bool) throws -> [Block]
    func blockByHeightStalePrioritized(height: Int) throws -> Block?
    func block(byHeight: Int) throws -> Block?
    func block(byHash: Data) throws -> Block?
    func block(stale: Bool, sortedHeight: String) throws -> Block?
    func add(block: Block) throws
    func setBlockPartial(hash: Data) throws
    func delete(blocks: [Block]) throws
    func unstaleAllBlocks() throws
    func timestamps(from startHeight: Int, to endHeight: Int) throws -> [Int]

    func transactionExists(byHash: Data) throws -> Bool
    func fullTransaction(byHash hash: Data) throws -> FullTransaction?
    func transaction(byHash: Data) throws -> Transaction?
    func invalidTransaction(byHash: Data) throws -> InvalidTransaction?
    func validOrInvalidTransaction(byUid: String) throws -> Transaction?
    func incomingPendingTransactionHashes() throws -> [Data]
    func incomingPendingTransactionsExist() throws -> Bool
    func inputs(byHashes hashes: [Data]) throws -> [Input]
    func transactions(ofBlock: Block) throws -> [Transaction]
    func transactions(hashes: [Data]) throws -> [Transaction]
    func fullTransactions(from: [Transaction]) throws -> [FullTransaction]
    func descendantTransactionsFullInfo(of transactionHash: Data) throws -> [FullTransactionForInfo]
    func descendantTransactions(of transactionHash: Data) throws -> [Transaction]
    func newTransactions() throws -> [FullTransaction]
    func newTransaction(byHash: Data) throws -> Transaction?
    func relayedTransactionExists(byHash: Data) throws -> Bool
    func add(transaction: FullTransaction) throws
    /// Stores a transaction this wallet created, as one write. `commitCheck` runs once the write has begun and again right before it
    /// commits, and aborts it by throwing. With `checksInputs`, the write is refused with `BitcoinCore.SendError.inputsAlreadySpent`
    /// when another stored transaction spends the output an input spends, or that output or its transaction is no longer stored,
    /// or its transaction conflicts with another one.
    func add(createdTransaction: FullTransaction, checksInputs: Bool, commitCheck: () throws -> Void) throws
    func update(transaction: FullTransaction) throws
    func update(transaction: Transaction) throws
    func fullInfo(forTransactions: [TransactionWithBlock]) throws -> [FullTransactionForInfo]
    func validOrInvalidTransactionsFullInfo(fromTimestamp: Int?, fromOrder: Int?, descending: Bool, type: TransactionFilterType?, limit: Int?) throws -> [FullTransactionForInfo]
    func transactionFullInfo(byHash hash: Data) throws -> FullTransactionForInfo?
    func moveTransactionsTo(invalidTransactions: [InvalidTransaction]) throws
    func move(invalidTransaction: InvalidTransaction, toTransactions: FullTransaction) throws

    func unspentOutputs() throws -> [UnspentOutput]
    func inputs(transactionHash: Data) throws -> [Input]
    func outputs(transactionHash: Data) throws -> [Output]
    func outputsCount(transactionHash: Data) throws -> Int
    func inputsUsingOutputs(withTransactionHash: Data) throws -> [Input]
    func inputsUsing(previousOutputTxHash: Data, previousOutputIndex: Int) throws -> [Input]

    func sentTransaction(byHash: Data) throws -> SentTransaction?
    func update(sentTransaction: SentTransaction) throws
    func delete(sentTransaction: SentTransaction) throws
    func add(sentTransaction: SentTransaction) throws

    func publicKeys() throws -> [PublicKey]
    func publicKey(raw: Data) throws -> PublicKey?
    func publicKey(hashP2pkh: Data) throws -> PublicKey?
    func publicKey(hashP2wpkhWrappedInP2sh: Data) throws -> PublicKey?
    func publicKey(convertedForP2tr: Data) throws -> PublicKey?
    func add(publicKeys: [PublicKey]) throws
    func publicKeysWithUsedState() throws -> [PublicKeyWithUsedState]
    func publicKey(byPath: String) throws -> PublicKey?
}

public protocol IRestoreKeyConverter {
    func keysForApiRestore(publicKey: PublicKey) -> [String]
    func bloomFilterElements(publicKey: PublicKey) -> [Data]
}

public protocol IPublicKeyManager {
    func usedPublicKeys(change: Bool) throws -> [PublicKey]
    func changePublicKey() throws -> PublicKey
    func receivePublicKey() throws -> PublicKey
    func fillGap() throws
    func addKeys(keys: [PublicKey]) throws
    func gapShifts() throws -> Bool
    func publicKey(byPath: String) throws -> PublicKey
}

public protocol IBloomFilterManagerDelegate: AnyObject {
    func bloomFilterUpdated(bloomFilter: BloomFilter)
}

public protocol IBloomFilterManager: AnyObject {
    var delegate: IBloomFilterManagerDelegate? { get set }
    var bloomFilter: BloomFilter? { get }
    func regenerateBloomFilter() throws
}

public protocol IPeerGroup: AnyObject {
    var publisher: AnyPublisher<PeerGroupEvent, Never> { get }
    var started: Bool { get }

    func start()
    func stop()
    func refresh()
    func reconnectPeers()

    func isReady(peer: IPeer) -> Bool
}

protocol IPeerManager: AnyObject {
    var totalPeersCount: Int { get }
    var connected: [IPeer] { get }
    var sorted: [IPeer] { get }
    var readyPeers: [IPeer] { get }
    func add(peer: IPeer)
    func peerDisconnected(peer: IPeer)
    func disconnectAll()
}

public protocol IPeer: AnyObject {
    var delegate: PeerDelegate? { get set }
    var localBestBlockHeight: Int32 { get set }
    var announcedLastBlockHeight: Int32 { get }
    var subVersion: String { get }
    var host: String { get }
    var logName: String { get }
    var ready: Bool { get }
    var connected: Bool { get }
    var connectionTime: Double { get }
    var tasks: [PeerTask] { get }
    func connect()
    func disconnect(error: Error?)
    func add(task: PeerTask)
    func filterLoad(bloomFilter: BloomFilter)
    func sendMempoolMessage()
    func sendPing(nonce: UInt64)
    func equalTo(_ peer: IPeer?) -> Bool
}

public protocol PeerDelegate: AnyObject {
    func peerReady(_ peer: IPeer)
    func peerBusy(_ peer: IPeer)
    func peerDidConnect(_ peer: IPeer)
    func peerDidDisconnect(_ peer: IPeer, withError error: Error?)

    func peer(_ peer: IPeer, didCompleteTask task: PeerTask)
    func peer(_ peer: IPeer, didReceiveMessage message: IMessage)
}

public protocol IPeerTaskRequester: AnyObject {
    var protocolVersion: Int32 { get }
    func send(message: IMessage)
}

public protocol IPeerTaskDelegate: AnyObject {
    func handle(completedTask task: PeerTask)
    func handle(failedTask task: PeerTask, error: Error)
}

protocol IPeerConnection: AnyObject {
    var delegate: PeerConnectionDelegate? { get set }
    var host: String { get }
    var port: Int { get }
    var logName: String { get }
    func connect()
    func disconnect(error: Error?)
    func send(message: IMessage)
}

protocol IConnectionTimeoutManager: AnyObject {
    func reset()
    func timePeriodPassed(peer: IPeer)
}

public protocol IBlockSyncListener: AnyObject {
    func blocksSyncFinished()
    func currentBestBlockHeightUpdated(height: Int32, maxBlockHeight: Int32)
    func blockForceAdded()
}

public protocol IBlockHashFetcher {
    func fetch(heights: [Int]) async throws -> [Int: String]
}

protocol IPeerAddressManagerDelegate: AnyObject {
    func newIpsAdded()
}

protocol IPeerDiscovery {
    var peerAddressManager: IPeerAddressManager? { get set }
    func lookup(dnsSeeds: [String])
}

protocol IFactory {
    func block(withHeader header: BlockHeader, previousBlock: Block) -> Block
    func block(withHeader header: BlockHeader, height: Int) -> Block
    func blockHash(withHeaderHash headerHash: Data, height: Int, order: Int) -> BlockHash
    func peer(withHost host: String, eventLoopGroup: MultiThreadedEventLoopGroup, logger: Logger?) -> IPeer
    func transaction(version: Int, lockTime: Int) -> Transaction
    func inputToSign(withPreviousOutput: UnspentOutput, script: Data, sequence: Int) -> InputToSign
    func output(withIndex index: Int, address: Address, value: Int, publicKey: PublicKey?) -> Output
    func nullDataOutput(data: Data) -> Output
    func bloomFilter(withElements: [Data]) -> BloomFilter
}

public protocol IApiTransactionProvider {
    func transactions(addresses: [String], stopHeight: Int?) async throws -> [ApiTransactionItem]
}

protocol ISyncManager {
    func start()
    func stop()
}

protocol IApiSyncer {
    var listener: IApiSyncerListener? { get set }
    var willSync: Bool { get throws }
    func sync()
    func terminate()
}

public protocol IHasher {
    func hash(data: Data) -> Data
}

protocol IApiSyncerListener: AnyObject {
    func onSyncSuccess()
    func transactionsFound(count: Int)
    func onSyncFailed(error: Error)
}

protocol IPaymentAddressParser {
    func parse(paymentAddress: String) -> BitcoinPaymentData
}

public protocol IAddressConverter {
    func convert(address: String) throws -> Address
    func convert(lockingScriptPayload: Data, type: ScriptType) throws -> Address
    func convert(publicKey: PublicKey, type: ScriptType) throws -> Address
}

public protocol IScriptConverter {
    func decode(data: Data) throws -> Script
}

protocol IScriptExtractor: AnyObject {
    var type: ScriptType { get }
    func extract(from data: Data, converter: IScriptConverter) throws -> Data?
}

protocol IOutputsCache: AnyObject {
    func add(outputs: [Output])
    func valueSpent(by input: Input) -> Int?
    func clear()
}

protocol ITransactionInvalidator {
    func invalidate(transaction: Transaction) throws
}

protocol ITransactionConflictsResolver {
    func transactionsConflicting(withInblockTransaction transaction: FullTransaction) throws -> [Transaction]
    func transactionsConflicting(withPendingTransaction transaction: FullTransaction) throws -> [Transaction]
    func incomingPendingTransactionsConflicting(with transaction: FullTransaction) throws -> [Transaction]
    func isTransactionReplaced(transaction: FullTransaction) throws -> Bool
}

public protocol IBlockTransactionProcessor: AnyObject {
    var listener: IBlockchainDataListener? { get set }

    func processReceived(transactions: [FullTransaction], inBlock block: Block, skipCheckBloomFilter: Bool) throws
}

public protocol IPendingTransactionProcessor: AnyObject {
    var listener: IBlockchainDataListener? { get set }

    func processReceived(transactions: [FullTransaction], skipCheckBloomFilter: Bool) throws
    func processCreated(transaction: FullTransaction) throws
}

protocol ITransactionExtractor {
    func extract(transaction: FullTransaction) throws
}

protocol ITransactionLinker {
    func handle(transaction: FullTransaction)
}

public protocol ITransactionSyncer: AnyObject {
    func newTransactions() throws -> [FullTransaction]
    func handleRelayed(transactions: [FullTransaction])
    func handleInvalid(fullTransaction: FullTransaction)
    func shouldRequestTransaction(hash: Data) -> Bool
}

public protocol ITransactionCreator {
    func create(params: SendParameters) throws -> FullTransaction
    func create(from: UnspentOutput, params: SendParameters) throws -> FullTransaction
    func create(from mutableTransaction: MutableTransaction) throws -> FullTransaction
    func signedTransaction(params: SendParameters) throws -> FullTransaction
}

protocol IAsyncTransactionCreator {
    func create(params: SendParameters) async throws -> FullTransaction
    func create(from: UnspentOutput, params: SendParameters) async throws -> FullTransaction
    func create(from mutableTransaction: MutableTransaction) async throws -> FullTransaction
    func signedTransaction(params: SendParameters) async throws -> FullTransaction
}

protocol ITransactionBuilder {
    func buildTransaction(params: SendParameters) throws -> MutableTransaction
    func buildTransaction(from: UnspentOutput, params: SendParameters) throws -> MutableTransaction
}

protocol ITransactionFeeCalculator {
    func sendInfo(params: SendParameters) throws -> BitcoinSendInfo
}

protocol IBlockchain {
    var listener: IBlockchainDataListener? { get set }

    func connect(merkleBlock: MerkleBlock) throws -> Block
    func forceAdd(merkleBlock: MerkleBlock, height: Int) throws -> Block
    func handleFork() throws
    func deleteBlocks(blocks: [Block]) throws
}

public protocol IBlockchainDataListener: AnyObject {
    func onUpdate(updated: [Transaction], inserted: [Transaction], inBlock: Block?)
    func onDelete(transactionHashes: [String])
    func onInsert(block: Block)
}

protocol IInputSigner {
    func signingRequest(transaction: Transaction, inputsToSign: [InputToSign], outputs: [Output], index: Int) throws -> InputSigningRequest
    func sigScriptData(signature: Data, request: InputSigningRequest, inputToSign: InputToSign, index: Int) throws -> [Data]
}

public protocol ITransactionSizeCalculator {
    func transactionSize(previousOutputs: [Output], outputScriptTypes: [ScriptType], memo: String?) -> Int
    func transactionSize(previousOutputs: [Output], outputScriptTypes: [ScriptType], memo: String?, pluginDataOutputSize: Int) -> Int
    func outputSize(type: ScriptType) -> Int
    func inputSize(type: ScriptType) -> Int
    func witnessSize(type: ScriptType) -> Int
    func toBytes(fee: Int) -> Int
    func transactionSize(previousOutputs: [Output], outputs: [Output]) throws -> Int
}

public protocol IDustCalculator {
    func dust(type: ScriptType) -> Int
}

public protocol IUnspentOutputSelector {
    func allSpendable(filters: UtxoFilters) throws -> [UnspentOutput]
    func select(params: SendParameters, outputScriptType: ScriptType, changeType: ScriptType, pluginDataOutputSize: Int) throws -> SelectedUnspentOutputInfo
}

public protocol IUnspentOutputProvider {
    func spendableUtxo(filters: UtxoFilters) throws -> [UnspentOutput]
    func confirmedSpendableUtxo(filters: UtxoFilters) throws -> [UnspentOutput]
}

public protocol IBalanceProvider {
    var balanceInfo: BalanceInfo { get throws }
}

public protocol IBlockSyncer: AnyObject {
    var localDownloadedBestBlockHeight: Int32 { get throws }
    var localKnownBestBlockHeight: Int32 { get throws }
    func prepareForDownload()
    func downloadStarted()
    func downloadIterationCompleted()
    func downloadCompleted()
    func downloadFailed()
    func getBlockHashes(limit: Int) throws -> [BlockHash]
    func getBlockLocatorHashes(peerLastBlockHeight: Int32) throws -> [Data]
    func add(blockHashes: [Data]) throws
    func handle(merkleBlock: MerkleBlock, maxBlockHeight: Int32) throws
}

protocol ISyncManagerDelegate: AnyObject {
    func kitStateUpdated(state: BitcoinCore.KitState)
}

public protocol ITransactionInfo: AnyObject {
    init(uid: String, transactionHash: String, transactionIndex: Int, inputs: [TransactionInputInfo], outputs: [TransactionOutputInfo], amount: Int, type: TransactionType, fee: Int?, blockHeight: Int?, timestamp: Int, status: TransactionStatus, conflictingHash: String?, rbfEnabled: Bool)
}

public protocol ITransactionInfoConverter {
    var baseTransactionInfoConverter: IBaseTransactionInfoConverter! { get set }
    func transactionInfo(fromTransaction transactionForInfo: FullTransactionForInfo) -> TransactionInfo
}

protocol IDataProvider {
    var delegate: IDataProviderDelegate? { get set }

    var lastBlockInfo: BlockInfo? { get }
    var balance: BalanceInfo { get }
    func debugInfo(network: INetwork, scriptType: ScriptType, addressConverter: IAddressConverter) -> String
    func transactions(fromUid: String?, type: TransactionFilterType?, descending: Bool, limit: Int?) throws -> [TransactionInfo]
    func transaction(hash: String) throws -> TransactionInfo?
    func transactionInfo(from fullInfo: FullTransactionForInfo) -> TransactionInfo
    func rawTransaction(transactionHash: String) throws -> String?
}

protocol IDataProviderDelegate: AnyObject {
    func transactionsUpdated(inserted: [TransactionInfo], updated: [TransactionInfo])
    func transactionsDeleted(hashes: [String])
    func balanceUpdated(balance: BalanceInfo)
    func lastBlockInfoUpdated(lastBlockInfo: BlockInfo)
}

public protocol INetwork: AnyObject {
    var maxBlockSize: UInt32 { get }
    var maxPayloadSize: Int { get }
    var protocolVersion: Int32 { get }
    var bundleName: String { get }
    var pubKeyHash: UInt8 { get }
    var privateKey: UInt8 { get }
    var scriptHash: UInt8 { get }
    var bech32PrefixPattern: String { get }
    var xPubKey: UInt32 { get }
    var xPrivKey: UInt32 { get }
    var magic: UInt32 { get }
    var port: Int { get }
    var dnsSeeds: [String] { get }
    var dustRelayTxFee: Int { get }
    var bip44Checkpoint: Checkpoint { get throws }
    var lastCheckpoint: Checkpoint { get throws }
    var coinType: UInt32 { get }
    var sigHash: SigHashType { get }
    var syncableFromApi: Bool { get }
    var blockchairChainId: String { get }
}

protocol IMerkleBlockValidator: AnyObject {
    func set(merkleBranch: IMerkleBranch)
    func merkleBlock(from message: MerkleBlockMessage) throws -> MerkleBlock
}

public protocol IMerkleBranch: AnyObject {
    func calculateMerkleRoot(txCount: Int, hashes: [Data], flags: [UInt8]) throws -> (merkleRoot: Data, matchedHashes: [Data])
}

public protocol IMessage {
    var description: String { get }
}

protocol INetworkMessageParser {
    /// Returns nil when more bytes are needed; throws when the data is malformed.
    func parse(data: Data) throws -> NetworkMessage?
}

public protocol IMessageParser {
    var id: String { get }
    /// Throws on a truncated or malformed payload; `NetworkMessageParser` wraps the error in
    /// `BitcoinCoreErrors.NetworkMessageParsing.invalidPayload` and the peer gets disconnected.
    func parse(data: Data) throws -> IMessage
}

protocol IBlockHeaderParser {
    func parse(byteStream: ByteStream) throws -> BlockHeader
}

protocol INetworkMessageSerializer {
    func serialize(message: IMessage) throws -> Data
}

public protocol IMessageSerializer {
    var id: String { get }
    func serialize(message: IMessage) -> Data?
}

public protocol IInitialDownload: IPeerTaskHandler, IInventoryItemsHandler {
    var listener: IBlockSyncListener? { get set }
    var syncPeer: IPeer? { get }
    var hasSyncedPeer: Bool { get }
    var publisher: AnyPublisher<InitialDownloadEvent, Never> { get }
    var syncedPeers: [IPeer] { get }
    func isSynced(peer: IPeer) -> Bool
    func subscribeTo(publisher: AnyPublisher<PeerGroupEvent, Never>)
}

public protocol IInventoryItemsHandler: AnyObject {
    func handleInventoryItems(peer: IPeer, inventoryItems: [InventoryItem])
}

public protocol IPeerTaskHandler: AnyObject {
    func handleCompletedTask(peer: IPeer, task: PeerTask) -> Bool
}

protocol ITransactionSender {
    func verifyCanSend() throws
    func send(pendingTransaction: FullTransaction)
    func transactionsRelayed(transactions: [FullTransaction])
}

protocol ITransactionSendTimerDelegate: AnyObject {
    func timePassed()
}

protocol ITransactionSendTimer {
    var delegate: ITransactionSendTimerDelegate? { get set }
    func startIfNotRunning()
    func stop()
}

protocol IMerkleBlockHandler: AnyObject {
    func handle(merkleBlock: MerkleBlock) throws
}

// protocol ITransactionHandler: AnyObject {
//    func handle(transaction: FullTransaction, transactionHash: TransactionHash) throws
// }

protocol ITransactionListener: AnyObject {
    func onReceive(transaction: FullTransaction)
}

public protocol IWatchedTransactionDelegate {
    func transactionReceived(transaction: FullTransaction, outputIndex: Int)
    func transactionReceived(transaction: FullTransaction, inputIndex: Int)
}

protocol IWatchedTransactionManager {
    func add(transactionFilter: BitcoinCore.TransactionFilter, delegatedTo: IWatchedTransactionDelegate)
}

protocol IBloomFilterProvider: AnyObject {
    var bloomFilterManager: IBloomFilterManager? { set get }
    func filterElements() throws -> [Data]
}

protocol IIrregularOutputFinder {
    func hasIrregularOutput(outputs: [Output]) -> Bool
}

/// Marks the errors a plugin throws for plugin data it cannot parse, as opposed to unexpected (e.g. storage) errors.
public protocol IPluginDataError: Error {}

public protocol IPlugin: IRestoreKeyConverter {
    var id: UInt8 { get }
    var maxSpendLimit: Int? { get }
    func validate(address: Address) throws
    func processOutputs(mutableTransaction: MutableTransaction, pluginData: IPluginData, skipChecks: Bool) throws
    func processTransactionWithNullData(transaction: FullTransaction, nullDataChunks: inout IndexingIterator<[Chunk]>) throws
    func isSpendable(unspentOutput: UnspentOutput) throws -> Bool
    func inputSequenceNumber(output: Output) throws -> Int
    func parsePluginData(from: String, transactionTimestamp: Int) throws -> IPluginOutputData
    func incrementSequence(sequence: Int) -> Int
}

public extension IPlugin {
    func bloomFilterElements(publicKey _: PublicKey) -> [Data] { [] }
}

public protocol IPluginManager {
    func validate(address: Address, pluginData: [UInt8: IPluginData]) throws
    func maxSpendLimit(pluginData: [UInt8: IPluginData]) throws -> Int?
    func add(plugin: IPlugin)
    func processOutputs(mutableTransaction: MutableTransaction, pluginData: [UInt8: IPluginData], skipChecks: Bool) throws
    func processInputs(mutableTransaction: MutableTransaction) throws
    func processTransactionWithNullData(transaction: FullTransaction, nullDataOutput: Output) throws
    func isSpendable(unspentOutput: UnspentOutput) throws -> Bool
    func parsePluginData(fromPlugin: UInt8, pluginDataString: String, transactionTimestamp: Int) -> IPluginOutputData?
    func incrementedSequence(of: InputWithPreviousOutput) -> Int
}

public protocol IBlockMedianTimeHelper {
    var medianTimePast: Int? { get throws }
    func medianTimePast(block: Block) throws -> Int?
}

protocol IRecipientSetter {
    func setRecipient(to mutableTransaction: MutableTransaction, params: SendParameters, skipChecks: Bool) throws
}

protocol IOutputSetter {
    func setOutputs(to mutableTransaction: MutableTransaction, sortType: TransactionDataSortType)
}

protocol IInputSetter {
    @discardableResult func setInputs(to mutableTransaction: MutableTransaction, params: SendParameters) throws -> InputSetter.OutputInfo
    func setInputs(to mutableTransaction: MutableTransaction, fromUnspentOutput unspentOutput: UnspentOutput, params: SendParameters) throws
}

protocol ILockTimeSetter {
    func setLockTime(to mutableTransaction: MutableTransaction) throws
}

protocol ITransactionSigner {
    func sign(mutableTransaction: MutableTransaction) throws
    func sign(mutableTransaction: MutableTransaction) async throws
}

public protocol IPluginData {}

public protocol IPluginOutputData {}

protocol ITransactionDataSorterFactory {
    func sorter(for type: TransactionDataSortType) -> ITransactionDataSorter
}

protocol ITransactionDataSorter {
    func sort(outputs: [Output]) -> [Output]
    func sort(unspentOutputs: [UnspentOutput]) -> [UnspentOutput]
}

public extension IStorage {
    /// For a storage without a write of its own for this: the same checks, not atomic with the insert.
    func add(createdTransaction transaction: FullTransaction, checksInputs: Bool, commitCheck: () throws -> Void) throws {
        try commitCheck()

        if checksInputs {
            for input in transaction.inputs {
                guard try previousOutput(ofInput: input) != nil,
                      let fundingTransaction = try self.transaction(byHash: input.previousOutputTxHash), fundingTransaction.conflictingTxHash == nil,
                      try inputsUsing(previousOutputTxHash: input.previousOutputTxHash, previousOutputIndex: input.previousOutputIndex).isEmpty
                else {
                    throw BitcoinCore.SendError.inputsAlreadySpent
                }
            }
        }

        try commitCheck()
        try add(transaction: transaction)
    }
}
