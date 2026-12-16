import Foundation

class MyOutputsCache {
    private let lock = NSLock()
    private var outputs = [Data: [Int: Int]]() // [TxHash: [OutputIndex: OutputValue]]
}

extension MyOutputsCache: IOutputsCache {
    func add(outputs: [Output]) {
        let myOutputs = outputs.filter { $0.publicKeyPath != nil }

        lock.locked {
            for output in myOutputs {
                self.outputs[output.transactionHash, default: [:]][output.index] = output.value
            }
        }
    }

    func valueSpent(by input: Input) -> Int? {
        lock.locked { outputs[input.previousOutputTxHash]?[input.previousOutputIndex] }
    }

    func clear() {
        lock.locked { outputs.removeAll() }
    }
}

extension MyOutputsCache {
    static func instance(storage: IOutputStorage) throws -> MyOutputsCache {
        let instance = MyOutputsCache()
        let outputs = try storage.outputsWithPublicKeys()
        instance.add(outputs: outputs.map(\.output))

        return instance
    }
}
