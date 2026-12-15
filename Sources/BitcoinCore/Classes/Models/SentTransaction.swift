import Foundation
import GRDB
import QuartzCore

public class SentTransaction: Record {
    let dataHash: Data
    var lastSendTime: Double
    var retriesCount: Int
    var sendSuccess: Bool

    init(dataHash: Data, lastSendTime: Double, retriesCount: Int, sendSuccess: Bool) {
        self.dataHash = dataHash
        self.lastSendTime = lastSendTime
        self.retriesCount = retriesCount
        self.sendSuccess = sendSuccess

        super.init()
    }

    override open class var databaseTableName: String {
        "sentTransactions"
    }

    convenience init(dataHash: Data) {
        self.init(dataHash: dataHash, lastSendTime: CACurrentMediaTime(), retriesCount: 0, sendSuccess: false)
    }

    enum Columns: String, ColumnExpression {
        case dataHash
        case lastSendTime
        case retriesCount
        case sendSuccess
    }

    required init(row: Row) throws {
        dataHash = row[Columns.dataHash]
        lastSendTime = row[Columns.lastSendTime]
        retriesCount = row[Columns.retriesCount]
        // NULL in rows written before the `addSendSuccessToSentTransaction` migration
        sendSuccess = (row[Columns.sendSuccess] as Bool?) ?? false

        try super.init(row: row)
    }

    override open func encode(to container: inout PersistenceContainer) throws {
        container[Columns.dataHash] = dataHash
        container[Columns.lastSendTime] = lastSendTime
        container[Columns.retriesCount] = retriesCount
        container[Columns.sendSuccess] = sendSuccess
    }
}
