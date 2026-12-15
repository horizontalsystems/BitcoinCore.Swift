import Foundation
import GRDB
import HsCryptoKit

public enum TransactionStatus: Int, DatabaseValueConvertible, Codable { case new, relayed, invalid }

extension TransactionStatus {
    /// Decodes the `status` column without trapping on NULL or an unknown raw value; both fall back to `.new`.
    static func decoded(row: Row) -> TransactionStatus {
        (row[Transaction.Columns.status] as Int?).flatMap { TransactionStatus(rawValue: $0) } ?? .new
    }
}

public class Transaction: Record {
    public var uid: String
    public var dataHash: Data
    public var version: Int
    public var lockTime: Int
    public var timestamp: Int
    public var order: Int
    public var blockHash: Data? = nil
    public var isMine: Bool = false
    public var isOutgoing: Bool = false
    public var status: TransactionStatus = .relayed
    public var segWit: Bool = false
    public var conflictingTxHash: Data? = nil
    public var transactionInfoJson: Data = .init()
    public var rawTransaction: String? = nil

    lazy var dUid: String = {
        Crypto.sha256(dataHash).hs.hexString
    }()

    public init(version: Int = 0, lockTime: Int = 0, timestamp: Int? = nil) {
        self.version = version
        self.lockTime = lockTime
        self.timestamp = timestamp ?? Int(Date().timeIntervalSince1970)
        order = 0
        dataHash = Data()
        uid = UUID().uuidString

        super.init()
    }

    override open class var databaseTableName: String {
        "transactions"
    }

    enum Columns: String, ColumnExpression, CaseIterable {
        case uid
        case dataHash
        case version
        case lockTime
        case timestamp
        case order
        case blockHash
        case isMine
        case isOutgoing
        case status
        case segWit
        case conflictingTxHash
        case transactionInfoJson
        case rawTransaction
    }

    required init(row: Row) throws {
        uid = row[Columns.uid]
        dataHash = row[Columns.dataHash]
        version = row[Columns.version]
        lockTime = row[Columns.lockTime]
        timestamp = row[Columns.timestamp]
        order = row[Columns.order]
        blockHash = row[Columns.blockHash]
        isMine = (row[Columns.isMine] as Bool?) ?? false
        isOutgoing = (row[Columns.isOutgoing] as Bool?) ?? false
        status = TransactionStatus.decoded(row: row)
        segWit = (row[Columns.segWit] as Bool?) ?? false
        conflictingTxHash = row[Columns.conflictingTxHash]
        transactionInfoJson = (row[Columns.transactionInfoJson] as Data?) ?? Data()
        rawTransaction = row[Columns.rawTransaction]

        try super.init(row: row)
    }

    override open func encode(to container: inout PersistenceContainer) throws {
        container[Columns.uid] = uid
        container[Columns.dataHash] = dataHash
        container[Columns.version] = version
        container[Columns.lockTime] = lockTime
        container[Columns.timestamp] = timestamp
        container[Columns.order] = order
        container[Columns.blockHash] = blockHash
        container[Columns.isMine] = isMine
        container[Columns.isOutgoing] = isOutgoing
        container[Columns.status] = status
        container[Columns.segWit] = segWit
        container[Columns.conflictingTxHash] = conflictingTxHash
        container[Columns.transactionInfoJson] = transactionInfoJson
        container[Columns.rawTransaction] = rawTransaction
    }
}
