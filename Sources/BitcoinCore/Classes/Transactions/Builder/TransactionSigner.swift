import Foundation

class TransactionSigner {
    enum SignError: Error {
        case notSupportedScriptType
        case noRedeemScript
    }

    private let ecdsaInputSigner: IInputSigner
    private let schnorrInputSigner: IInputSigner
    private let inputSigner: ITransactionInputSigner

    init(ecdsaInputSigner: IInputSigner, schnorrInputSigner: IInputSigner, inputSigner: ITransactionInputSigner) {
        self.ecdsaInputSigner = ecdsaInputSigner
        self.schnorrInputSigner = schnorrInputSigner
        self.inputSigner = inputSigner
    }

    private func signatureScript(from sigScriptData: [Data]) -> Data {
        sigScriptData.reduce(Data()) {
            $0 + OpCode.push($1)
        }
    }

    private func inputSigner(for inputToSign: InputToSign) -> IInputSigner {
        inputToSign.previousOutput.scriptType == .p2tr ? schnorrInputSigner : ecdsaInputSigner
    }

    private func signingRequests(mutableTransaction: MutableTransaction) throws -> [InputSigningRequest] {
        try mutableTransaction.inputsToSign.enumerated().map { index, inputToSign in
            switch inputToSign.previousOutput.scriptType {
            case .p2pkh, .p2wpkh, .p2wpkhSh, .p2tr: ()
            case .p2sh:
                guard inputToSign.previousOutput.redeemScript != nil else {
                    throw SignError.noRedeemScript
                }
            default: throw SignError.notSupportedScriptType
            }

            return try inputSigner(for: inputToSign).signingRequest(
                transaction: mutableTransaction.transaction,
                inputsToSign: mutableTransaction.inputsToSign,
                outputs: mutableTransaction.outputs,
                index: index
            )
        }
    }

    /// Verifies every signature and changes no input, so a rejected set of signatures leaves the transaction unsigned.
    private func verifiedSigScriptData(signatures: [Data], requests: [InputSigningRequest], mutableTransaction: MutableTransaction) throws -> [[Data]] {
        guard signatures.count == requests.count else {
            throw BitcoinCore.SendError.invalidSignaturesCount(expected: requests.count, actual: signatures.count)
        }

        return try mutableTransaction.inputsToSign.enumerated().map { index, inputToSign in
            try inputSigner(for: inputToSign).sigScriptData(signature: signatures[index], request: requests[index], inputToSign: inputToSign, index: index)
        }
    }

    private func apply(sigScriptDataList: [[Data]], mutableTransaction: MutableTransaction) throws {
        for (index, inputToSign) in mutableTransaction.inputsToSign.enumerated() {
            let previousOutput = inputToSign.previousOutput
            var sigScriptData = sigScriptDataList[index]

            switch previousOutput.scriptType {
            case .p2pkh:
                inputToSign.input.signatureScript = signatureScript(from: sigScriptData)
            case .p2wpkh, .p2tr:
                mutableTransaction.transaction.segWit = true
                inputToSign.input.witnessData = sigScriptData
            case .p2wpkhSh:
                mutableTransaction.transaction.segWit = true
                inputToSign.input.witnessData = sigScriptData
                inputToSign.input.signatureScript = OpCode.push(OpCode.segWitOutputScript(inputToSign.previousOutputPublicKey.hashP2pkh, versionByte: 0))
            case .p2sh:
                guard let redeemScript = previousOutput.redeemScript else {
                    throw SignError.noRedeemScript
                }

                if let signatureScriptFunction = previousOutput.signatureScriptFunction {
                    // non-standard P2SH signature script
                    inputToSign.input.signatureScript = signatureScriptFunction(sigScriptData)
                } else {
                    // standard (signature, publicKey, redeemScript) signature script
                    sigScriptData.append(redeemScript)
                    inputToSign.input.signatureScript = signatureScript(from: sigScriptData)
                }
            default: throw SignError.notSupportedScriptType
            }
        }
    }
}

extension TransactionSigner: ITransactionSigner {
    func sign(mutableTransaction: MutableTransaction) throws {
        guard let inputSigner = inputSigner as? HDWalletInputSigner else {
            throw BitcoinCore.SendError.asyncSignerRequired
        }

        let requests = try signingRequests(mutableTransaction: mutableTransaction)
        let signatures = try inputSigner.signSynchronously(requests)

        let sigScriptDataList = try verifiedSigScriptData(signatures: signatures, requests: requests, mutableTransaction: mutableTransaction)
        try apply(sigScriptDataList: sigScriptDataList, mutableTransaction: mutableTransaction)
    }

    func sign(mutableTransaction: MutableTransaction) async throws {
        let requests = try signingRequests(mutableTransaction: mutableTransaction)

        // Cancellation is cooperative: a signer may still return signatures for a task that was cancelled while it worked.
        // A cancelled task gets no signed transaction, so nothing is stored or broadcast for it.
        try Task.checkCancellation()
        let signatures = try await inputSigner.sign(requests)
        try Task.checkCancellation()

        let sigScriptDataList = try verifiedSigScriptData(signatures: signatures, requests: requests, mutableTransaction: mutableTransaction)
        try Task.checkCancellation()

        try apply(sigScriptDataList: sigScriptDataList, mutableTransaction: mutableTransaction)
    }
}
