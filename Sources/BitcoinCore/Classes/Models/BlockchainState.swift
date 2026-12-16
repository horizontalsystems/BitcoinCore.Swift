import GRDB

class BlockchainState: Record {
    private static let primaryKey = "primaryKey"

    private let primaryKey: String = BlockchainState.primaryKey

    var initialRestored: Bool?
    /// The height the last fully completed API scan stopped at; the next scan stops there
    var apiSyncCutoffHeight: Int?

    override class var databaseTableName: String {
        "blockchainStates"
    }

    override init() {
        super.init()
    }

    enum Columns: String, ColumnExpression {
        case primaryKey
        case initialRestored
        case apiSyncCutoffHeight
    }

    required init(row: Row) throws {
        initialRestored = row[Columns.initialRestored]
        apiSyncCutoffHeight = row[Columns.apiSyncCutoffHeight]

        try super.init(row: row)
    }

    override func encode(to container: inout PersistenceContainer) throws {
        container[Columns.primaryKey] = primaryKey
        container[Columns.initialRestored] = initialRestored
        container[Columns.apiSyncCutoffHeight] = apiSyncCutoffHeight
    }
}
