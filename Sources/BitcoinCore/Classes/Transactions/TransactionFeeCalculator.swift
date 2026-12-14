class TransactionFeeCalculator {
    private let recipientSetter: IRecipientSetter
    private let inputSetter: IInputSetter
    private let changeScriptType: ScriptType

    init(recipientSetter: IRecipientSetter, inputSetter: IInputSetter, changeScriptType: ScriptType) {
        self.recipientSetter = recipientSetter
        self.inputSetter = inputSetter
        self.changeScriptType = changeScriptType
    }
}

extension TransactionFeeCalculator: ITransactionFeeCalculator {
    func sendInfo(params: SendParameters) throws -> BitcoinSendInfo {
        let mutableTransaction = MutableTransaction()

        try recipientSetter.setRecipient(to: mutableTransaction, params: params, skipChecks: true)
        let outputInfo = try inputSetter.setInputs(to: mutableTransaction, params: params)

        let inputsTotalValue = try mutableTransaction.inputsToSign.map(\.previousOutput.value).checkedSum()
        let outputsTotalValue = try mutableTransaction.recipientValue.checkedAdding(mutableTransaction.changeValue)
        let fee = try inputsTotalValue.checkedSubtracting(outputsTotalValue)

        return BitcoinSendInfo(
            unspentOutputs: outputInfo.unspentOutputs,
            fee: fee,
            changeValue: outputInfo.changeInfo?.value,
            changeAddress: outputInfo.changeInfo?.address
        )
    }
}
