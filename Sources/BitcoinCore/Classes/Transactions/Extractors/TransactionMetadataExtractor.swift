class TransactionMetadataExtractor {
    private let myOutputsCache: IOutputsCache
    private let storage: IOutputStorage

    init(storage: IOutputStorage) throws {
        myOutputsCache = try MyOutputsCache.instance(storage: storage)
        self.storage = storage
    }
}

extension TransactionMetadataExtractor: ITransactionExtractor {
    // Output values come from the network. All arithmetic on them is overflow-checked: if any sum or difference
    // overflows, the transaction can't be interpreted and `extract` returns before setting anything (`isMine` stays
    // false, so the processors ignore it). There is deliberately no coin-supply limit here: the kit is shared by coins
    // with different supplies.
    func extract(transaction: FullTransaction) throws {
        var myInputsTotalValue = 0
        var myOutputsTotalValue = 0
        var myChangeOutputsTotalValue = 0
        var outputsTotalValue = 0
        var allInputsMine = true

        for input in transaction.inputs {
            if let value = myOutputsCache.valueSpent(by: input) {
                guard let sum = Self.add(myInputsTotalValue, value) else { return }
                myInputsTotalValue = sum
            } else {
                allInputsMine = false
            }
        }

        for output in transaction.outputs {
            guard output.value > 0 else {
                continue
            }

            guard let sum = Self.add(outputsTotalValue, output.value) else { return }
            outputsTotalValue = sum

            if output.publicKeyPath != nil {
                guard let mySum = Self.add(myOutputsTotalValue, output.value) else { return }
                myOutputsTotalValue = mySum
                if output.changeOutput {
                    guard let changeSum = Self.add(myChangeOutputsTotalValue, output.value) else { return }
                    myChangeOutputsTotalValue = changeSum
                }
            }
        }

        guard myInputsTotalValue > 0 || myOutputsTotalValue > 0 else {
            return
        }

        guard var amount = Self.subtract(myOutputsTotalValue, myInputsTotalValue) else { return }
        var fee: Int? = nil

        if allInputsMine {
            guard let allMineFee = Self.subtract(myInputsTotalValue, outputsTotalValue),
                  let amountWithFee = Self.add(amount, allMineFee)
            else {
                return
            }
            fee = allMineFee
            amount = amountWithFee
        } else {
            var inputsTotalValue = 0
            var allInputsHaveValue = true
            for input in transaction.inputs {
                if let previousOutput = try storage.previousOutput(ofInput: input) {
                    guard let sum = Self.add(inputsTotalValue, previousOutput.value) else { return }
                    inputsTotalValue = sum
                } else {
                    allInputsHaveValue = false
                    break
                }
            }

            if allInputsHaveValue {
                guard let inputsFee = Self.subtract(inputsTotalValue, outputsTotalValue) else { return }
                fee = inputsFee
            }
        }

        let type: TransactionType
        let metaDataAmount: Int
        if amount > 0 {
            metaDataAmount = amount
            type = .incoming
        } else if amount < 0 {
            guard let absAmount = Self.magnitude(amount) else { return }
            metaDataAmount = absAmount
            type = .outgoing
        } else {
            guard let sentToSelf = Self.subtract(myOutputsTotalValue, myChangeOutputsTotalValue),
                  let absAmount = Self.magnitude(sentToSelf)
            else {
                return
            }
            metaDataAmount = absAmount
            type = .sentToSelf
        }

        transaction.header.isMine = true
        if myInputsTotalValue > 0 {
            transaction.header.isOutgoing = true
        }

        transaction.metaData.amount = metaDataAmount
        transaction.metaData.type = type
        transaction.metaData.fee = fee

        if myOutputsTotalValue > 0 {
            myOutputsCache.add(outputs: transaction.outputs)
        }
    }

    private static func add(_ lhs: Int, _ rhs: Int) -> Int? {
        let (result, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? nil : result
    }

    private static func subtract(_ lhs: Int, _ rhs: Int) -> Int? {
        let (result, overflow) = lhs.subtractingReportingOverflow(rhs)
        return overflow ? nil : result
    }

    /// `abs` that doesn't trap on `Int.min`.
    private static func magnitude(_ value: Int) -> Int? {
        value == Int.min ? nil : abs(value)
    }
}
