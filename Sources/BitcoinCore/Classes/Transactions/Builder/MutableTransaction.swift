import Foundation

public class MutableTransaction {
    var transaction = Transaction(version: 2, lockTime: 0)
    var inputsToSign = [InputToSign]()
    var outputs = [Output]()

    public var recipientAddress: Address!
    public var recipientValue = 0
    var memo: String?
    var changeAddress: Address?
    var changeValue = 0

    private(set) var pluginData = [UInt8: Data]()

    private let sendLock = NSLock()
    private var sendClaimed = false

    var pluginDataOutputSize: Int {
        pluginData.count > 0 ? 1 + pluginData.reduce(into: 0) { $0 += 1 + $1.value.count } : 0 // OP_RETURN (PLUGIN_ID PLUGIN_DATA)
    }

    public init(outgoing: Bool = true) {
        transaction.status = .new
        transaction.isMine = true
        transaction.isOutgoing = outgoing
    }

    public func add(pluginData: Data, pluginId: UInt8) {
        self.pluginData[pluginId] = pluginData
    }

    func add(inputToSign: InputToSign) {
        inputsToSign.append(inputToSign)
    }

    /// False when a send of this transaction is in flight or has stored it.
    func claimSend() -> Bool {
        sendLock.lock()
        defer { sendLock.unlock() }

        guard !sendClaimed else {
            return false
        }

        sendClaimed = true
        return true
    }

    func releaseSend() {
        sendLock.lock()
        sendClaimed = false
        sendLock.unlock()
    }

    public func build() -> FullTransaction {
        FullTransaction(header: transaction, inputs: inputsToSign.map(\.input), outputs: outputs)
    }
}
