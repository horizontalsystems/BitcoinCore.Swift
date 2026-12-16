import Foundation
import HsToolKit

class PluginManager {
    enum PluginError: Error {
        case pluginNotFound
    }

    private let scriptConverter: IScriptConverter
    private var plugins = [UInt8: IPlugin]()

    private let logger: Logger?

    init(scriptConverter: IScriptConverter, logger: Logger? = nil) {
        self.scriptConverter = scriptConverter
        self.logger = logger
    }
}

extension PluginManager: IPluginManager {
    func validate(address: Address, pluginData: [UInt8: IPluginData]) throws {
        for (key, _) in pluginData {
            guard let plugin = plugins[key] else {
                throw PluginError.pluginNotFound
            }

            try plugin.validate(address: address)
        }
    }

    func maxSpendLimit(pluginData: [UInt8: IPluginData]) throws -> Int? {
        try pluginData.compactMap { key, _ in
            guard let plugin = plugins[key] else {
                throw PluginError.pluginNotFound
            }

            return plugin.maxSpendLimit
        }.min()
    }

    func add(plugin: IPlugin) {
        plugins[plugin.id] = plugin
    }

    func processOutputs(mutableTransaction: MutableTransaction, pluginData: [UInt8: IPluginData], skipChecks: Bool = false) throws {
        for (key, data) in pluginData {
            guard let plugin = plugins[key] else {
                throw PluginError.pluginNotFound
            }

            try plugin.processOutputs(mutableTransaction: mutableTransaction, pluginData: data, skipChecks: skipChecks)
        }
    }

    func processInputs(mutableTransaction: MutableTransaction) throws {
        for inputToSign in mutableTransaction.inputsToSign {
            guard let pluginId = inputToSign.previousOutput.pluginId else {
                continue
            }

            guard let plugin = plugins[pluginId] else {
                throw PluginError.pluginNotFound
            }

            inputToSign.input.sequence = try plugin.inputSequenceNumber(output: inputToSign.previousOutput)
        }
    }

    func processTransactionWithNullData(transaction: FullTransaction, nullDataOutput: Output) throws {
        guard let script = try? scriptConverter.decode(data: nullDataOutput.lockingScript) else {
            return
        }

        var iterator = script.chunks.makeIterator()

        // the first byte OP_RETURN
        _ = iterator.next()

        do {
            while let pluginId = iterator.next() {
                guard let plugin = plugins[pluginId.opCode] else {
                    break
                }

                try plugin.processTransactionWithNullData(transaction: transaction, nullDataChunks: &iterator)
            }
        } catch where SanitizedError.isStorageError(error) {
            // the output must not be saved half-recognised: the caller fails the transaction
            throw error
        } catch {
            // the OP_RETURN data is not valid plugin data (anyone can write it): the transaction is saved without it
            logger?.error(error)
        }
    }

    func isSpendable(unspentOutput: UnspentOutput) throws -> Bool {
        guard let pluginId = unspentOutput.output.pluginId else {
            return true
        }

        guard let plugin = plugins[pluginId] else {
            return false
        }

        // any error other than unparsable plugin data is rethrown: it fails closed, the caller cannot list spendable outputs
        do {
            return try plugin.isSpendable(unspentOutput: unspentOutput)
        } catch is IPluginDataError {
            // unchanged: plugin data that cannot be parsed
            return true
        }
    }

    public func parsePluginData(fromPlugin pluginId: UInt8, pluginDataString: String, transactionTimestamp: Int) -> IPluginOutputData? {
        guard let plugin = plugins[pluginId] else {
            return nil
        }

        return try? plugin.parsePluginData(from: pluginDataString, transactionTimestamp: transactionTimestamp)
    }

    public func incrementedSequence(of inputWithPreviousOutput: InputWithPreviousOutput) -> Int {
        guard let pluginId = inputWithPreviousOutput.previousOutput?.pluginId,
              let plugin = plugins[pluginId]
        else {
            return inputWithPreviousOutput.input.sequence + 1
        }

        return plugin.incrementSequence(sequence: inputWithPreviousOutput.input.sequence)
    }
}
