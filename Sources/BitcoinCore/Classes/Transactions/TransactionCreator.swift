import Foundation
import HsToolKit

class TransactionCreator {
    enum CreationError: Error {
        case transactionAlreadyExists
    }

    private let transactionBuilder: ITransactionBuilder
    private let transactionProcessor: IPendingTransactionProcessor
    private let transactionSender: ITransactionSender
    private let transactionSigner: ITransactionSigner
    private let bloomFilterManager: IBloomFilterManager
    private let logger: Logger

    init(transactionBuilder: ITransactionBuilder, transactionProcessor: IPendingTransactionProcessor, transactionSender: ITransactionSender, transactionSigner: ITransactionSigner, bloomFilterManager: IBloomFilterManager, logger: Logger) {
        self.transactionBuilder = transactionBuilder
        self.transactionProcessor = transactionProcessor
        self.transactionSender = transactionSender
        self.transactionSigner = transactionSigner
        self.bloomFilterManager = bloomFilterManager
        self.logger = logger
    }

    private func processAndSend(transaction: FullTransaction) throws {
        try transactionSender.verifyCanSend()

        do {
            try transactionProcessor.processCreated(transaction: transaction)
        } catch _ as BloomFilterManager.BloomFilterExpired {
            logger.debug("Forcing bloom filter regeneration", context: ["Send", transaction.uid], save: true)

            // the transaction is already stored: a failed regeneration must not fail the send
            do {
                try bloomFilterManager.regenerateBloomFilter()
            } catch {
                logger.storageError(error, context: ["Send", "regenerateBloomFilter"])
            }
        }

        transactionSender.send(pendingTransaction: transaction)
    }
}

extension TransactionCreator: ITransactionCreator {
    func create(params: SendParameters) throws -> FullTransaction {
        let mutableTransaction = try transactionBuilder.buildTransaction(params: params)

        return try create(from: mutableTransaction)
    }

    func create(from unspentOutput: UnspentOutput, params: SendParameters) throws -> FullTransaction {
        let mutableTransaction = try transactionBuilder.buildTransaction(from: unspentOutput, params: params)

        return try create(from: mutableTransaction)
    }

    func create(from mutableTransaction: MutableTransaction) throws -> FullTransaction {
        // a prepared transaction is sent once, as in the async variant
        guard mutableTransaction.claimSend() else {
            throw CreationError.transactionAlreadyExists
        }

        do {
            try transactionSigner.sign(mutableTransaction: mutableTransaction)
            let fullTransaction = mutableTransaction.build()

            logger.debug("Sending", context: ["Send", fullTransaction.uid], save: true)
            try processAndSend(transaction: fullTransaction)
            return fullTransaction
        } catch {
            // nothing was stored: the same prepared transaction can be sent again
            mutableTransaction.releaseSend()
            throw error
        }
    }

    func signedTransaction(params: SendParameters) throws -> FullTransaction {
        let mutableTransaction = try transactionBuilder.buildTransaction(params: params)
        try transactionSigner.sign(mutableTransaction: mutableTransaction)
        let fullTransaction = mutableTransaction.build()

        return fullTransaction
    }
}

extension TransactionCreator: IAsyncTransactionCreator {
    func create(params: SendParameters) async throws -> FullTransaction {
        let mutableTransaction = try transactionBuilder.buildTransaction(params: params)

        return try await signAndSend(mutableTransaction, spendsUnspentOutputs: true)
    }

    func create(from unspentOutput: UnspentOutput, params: SendParameters) async throws -> FullTransaction {
        let mutableTransaction = try transactionBuilder.buildTransaction(from: unspentOutput, params: params)

        return try await signAndSend(mutableTransaction, spendsUnspentOutputs: true)
    }

    /// The replacement path: the prepared transaction spends outputs that the replaced transaction spends too.
    func create(from mutableTransaction: MutableTransaction) async throws -> FullTransaction {
        // Signing changes the prepared transaction in place, and a signer may sign differently each time: a second send of the
        // same object, during or after the first, would change a transaction that is being stored or is already queued.
        guard mutableTransaction.claimSend() else {
            throw CreationError.transactionAlreadyExists
        }

        do {
            return try await signAndSend(mutableTransaction, spendsUnspentOutputs: false)
        } catch {
            // nothing was stored: the same prepared transaction can be sent again
            mutableTransaction.releaseSend()
            throw error
        }
    }

    private func signAndSend(_ mutableTransaction: MutableTransaction, spendsUnspentOutputs: Bool) async throws -> FullTransaction {
        // checked before the signer is asked, so a signature is not requested for a transaction that cannot be sent
        try transactionSender.verifyCanSend()

        try await transactionSigner.sign(mutableTransaction: mutableTransaction)
        let fullTransaction = mutableTransaction.build()

        logger.debug("Sending", context: ["Send", fullTransaction.uid], save: true)

        // The inputs were unspent when the transaction was built, and the signer may have taken long. The write that stores the
        // transaction checks them again and honours a cancellation; once it commits, the send is committed.
        try PendingTransactionProcessor.$commitChecks.withValue(.init(checksInputs: spendsUnspentOutputs)) {
            try processAndSend(transaction: fullTransaction)
        }
        return fullTransaction
    }

    func signedTransaction(params: SendParameters) async throws -> FullTransaction {
        let mutableTransaction = try transactionBuilder.buildTransaction(params: params)
        try await transactionSigner.sign(mutableTransaction: mutableTransaction)

        return mutableTransaction.build()
    }
}
