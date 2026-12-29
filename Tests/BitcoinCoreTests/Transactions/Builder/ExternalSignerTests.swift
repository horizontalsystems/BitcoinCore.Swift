@testable import BitcoinCore
import HdWalletKit
import HsCryptoKit
import HsToolKit
import secp256k1
import XCTest

final class ExternalSignerTests: XCTestCase {
    private let seed = Data(repeating: 0x5A, count: 64)
    private let otherSeed = Data(repeating: 0xA5, count: 64)

    private func wallet(seed: Data? = nil) -> HDWallet {
        HDWallet(seed: seed ?? self.seed, coinType: 0, xPrivKey: 0x0488_ADE4, purpose: .bip44)
    }

    private func transactionSigner(inputSigner: ITransactionInputSigner, network: INetwork = SignerTestNetwork()) -> TransactionSigner {
        TransactionSigner(ecdsaInputSigner: EcdsaInputSigner(network: network), schnorrInputSigner: SchnorrInputSigner(), inputSigner: inputSigner)
    }

    private func mutableTransaction(_ scriptTypes: [ScriptType]) throws -> MutableTransaction {
        let wallet = wallet()
        let mutableTransaction = MutableTransaction()

        for (position, scriptType) in scriptTypes.enumerated() {
            let publicKey: PublicKey = try wallet.publicKey(account: position % 2, index: position + 3, external: position % 2 == 0)
            let lockingScript: Data
            var redeemScript: Data?

            switch scriptType {
            case .p2pkh: lockingScript = OpCode.p2pkhStart + OpCode.push(publicKey.hashP2pkh) + OpCode.p2pkhFinish
            case .p2wpkh: lockingScript = OpCode.segWitOutputScript(publicKey.hashP2pkh, versionByte: 0)
            case .p2wpkhSh: lockingScript = Data([OpCode.hash160]) + OpCode.push(publicKey.hashP2wpkhWrappedInP2sh) + Data([OpCode.equal])
            case .p2tr: lockingScript = OpCode.segWitOutputScript(publicKey.convertedForP2tr, versionByte: 1)
            case .p2sh:
                let script = OpCode.p2pkhStart + OpCode.push(publicKey.hashP2pkh) + OpCode.p2pkhFinish
                redeemScript = script
                lockingScript = Data([OpCode.hash160]) + OpCode.push(Crypto.ripeMd160Sha256(script)) + Data([OpCode.equal])
            default: throw TestError.unsupported
            }

            let previousOutput = Output(
                withValue: 100_000 + position, index: position, lockingScript: lockingScript,
                transactionHash: Data(repeating: UInt8(position + 1), count: 32), type: scriptType, redeemScript: redeemScript, publicKey: publicKey
            )
            let input = Input(withPreviousOutputTxHash: previousOutput.transactionHash, previousOutputIndex: position, script: Data(), sequence: 0)

            mutableTransaction.add(inputToSign: InputToSign(input: input, previousOutput: previousOutput, previousOutputPublicKey: publicKey))
        }

        let recipient: PublicKey = try wallet.publicKey(account: 0, index: 100, external: true)
        mutableTransaction.outputs = [
            Output(withValue: 60000, index: 0, lockingScript: OpCode.p2pkhStart + OpCode.push(recipient.hashP2pkh) + OpCode.p2pkhFinish, type: .p2pkh),
            Output(withValue: 30000, index: 1, lockingScript: OpCode.segWitOutputScript(recipient.hashP2pkh, versionByte: 0), type: .p2wpkh),
        ]

        return mutableTransaction
    }

    /// In an async function the compiler picks the async overload; this is the deprecated synchronous entry point.
    private func signSynchronously(_ mutableTransaction: MutableTransaction, signer: TransactionSigner) throws {
        try signer.sign(mutableTransaction: mutableTransaction)
    }

    private func serialized(_ mutableTransaction: MutableTransaction) -> Data {
        TransactionSerializer.serialize(transaction: mutableTransaction.build())
    }

    /// The signing code of 4.0.1 (`TransactionSigner`, `EcdsaInputSigner`, `SchnorrInputSigner`), kept as the reference the new path must reproduce byte for byte.
    private func signLikeVersion401(_ mutableTransaction: MutableTransaction, network: INetwork) throws {
        let hdWallet = wallet()

        func push(_ list: [Data]) -> Data {
            list.reduce(Data()) { $0 + OpCode.push($1) }
        }

        for (index, inputToSign) in mutableTransaction.inputsToSign.enumerated() {
            let previousOutput = inputToSign.previousOutput
            let pubKey = inputToSign.previousOutputPublicKey
            let privateKey = try hdWallet.privateKeyData(account: pubKey.account, index: pubKey.index, external: pubKey.external)

            if previousOutput.scriptType == .p2tr {
                let serializedTransaction = try TransactionSerializer.serializedForTaprootSignature(
                    transaction: mutableTransaction.transaction, inputsToSign: mutableTransaction.inputsToSign, outputs: mutableTransaction.outputs, inputIndex: index
                )
                let signatureHash = try SchnorrHelper.hashTweak(data: serializedTransaction, tag: "TapSighash")
                let signature = try SchnorrHelper.sign(data: signatureHash, privateKey: privateKey, publicKey: pubKey.raw)

                mutableTransaction.transaction.segWit = true
                inputToSign.input.witnessData = [signature]
                continue
            }

            let witness = previousOutput.scriptType == .p2wpkh || previousOutput.scriptType == .p2wpkhSh
            var serializedTransaction = try TransactionSerializer.serializedForSignature(
                transaction: mutableTransaction.transaction, inputsToSign: mutableTransaction.inputsToSign, outputs: mutableTransaction.outputs,
                inputIndex: index, forked: witness || network.sigHash.forked
            )
            serializedTransaction += withUnsafeBytes(of: UInt32(network.sigHash.value).littleEndian) { Data($0) }
            let signatureHash = Crypto.doubleSha256(serializedTransaction)
            let signature = try Crypto.sign(data: signatureHash, privateKey: privateKey) + Data([network.sigHash.value])
            var sigScriptData = [signature, pubKey.raw]

            switch previousOutput.scriptType {
            case .p2pkh:
                inputToSign.input.signatureScript = push(sigScriptData)
            case .p2wpkh:
                mutableTransaction.transaction.segWit = true
                inputToSign.input.witnessData = sigScriptData
            case .p2wpkhSh:
                mutableTransaction.transaction.segWit = true
                inputToSign.input.witnessData = sigScriptData
                inputToSign.input.signatureScript = OpCode.push(OpCode.segWitOutputScript(pubKey.hashP2pkh, versionByte: 0))
            case .p2sh:
                sigScriptData.append(try XCTUnwrap(previousOutput.redeemScript))
                inputToSign.input.signatureScript = push(sigScriptData)
            default: throw TestError.unsupported
            }
        }
    }

    private let cases: [[ScriptType]] = [
        [.p2pkh], [.p2wpkh], [.p2wpkhSh], [.p2tr], [.p2sh],
        [.p2pkh, .p2pkh, .p2pkh],
        [.p2tr, .p2tr],
        [.p2pkh, .p2wpkh, .p2wpkhSh, .p2tr, .p2sh],
    ]

    private func assertIdentical(network: INetwork, scriptTypes: [ScriptType], file: StaticString = #filePath, line: UInt = #line) async throws {
        let reference = try mutableTransaction(scriptTypes)
        try signLikeVersion401(reference, network: network)
        let expected = serialized(reference)

        let seedSigned = try mutableTransaction(scriptTypes)
        try signSynchronously(seedSigned, signer: transactionSigner(inputSigner: HDWalletInputSigner(hdWallet: wallet()), network: network))
        XCTAssertEqual(serialized(seedSigned).hs.hex, expected.hs.hex, "seed path, \(scriptTypes)", file: file, line: line)

        let seedSignedAsync = try mutableTransaction(scriptTypes)
        try await transactionSigner(inputSigner: HDWalletInputSigner(hdWallet: wallet()), network: network).sign(mutableTransaction: seedSignedAsync)
        XCTAssertEqual(serialized(seedSignedAsync).hs.hex, expected.hs.hex, "seed path (async), \(scriptTypes)", file: file, line: line)

        let externalSigner = KeyBackedSigner(wallet: wallet())
        let externallySigned = try mutableTransaction(scriptTypes)
        try await transactionSigner(inputSigner: externalSigner, network: network).sign(mutableTransaction: externallySigned)
        XCTAssertEqual(serialized(externallySigned).hs.hex, expected.hs.hex, "external signer, \(scriptTypes)", file: file, line: line)

        // one call for the whole transaction, a request per input, in input order
        XCTAssertEqual(externalSigner.calls.count, 1, file: file, line: line)
        XCTAssertEqual(externalSigner.calls.first?.count, scriptTypes.count, file: file, line: line)
        for (index, request) in (externalSigner.calls.first ?? []).enumerated() {
            let publicKey = externallySigned.inputsToSign[index].previousOutputPublicKey
            XCTAssertEqual(request.publicKey, publicKey.raw, file: file, line: line)
            XCTAssertEqual(request.account, publicKey.account, file: file, line: line)
            XCTAssertEqual(request.index, publicKey.index, file: file, line: line)
            XCTAssertEqual(request.external, publicKey.external, file: file, line: line)
            XCTAssertEqual(request.digest.count, 32, file: file, line: line)
            XCTAssertEqual(request.scheme == .schnorrTaprootKeyPath, scriptTypes[index] == .p2tr, file: file, line: line)
        }
    }

    func testSeedAndExternalSignerMatchVersion401() async throws {
        for scriptTypes in cases {
            try await assertIdentical(network: SignerTestNetwork(), scriptTypes: scriptTypes)
        }
    }

    func testSeedAndExternalSignerMatchVersion401WithForkedSigHash() async throws {
        for scriptTypes: [ScriptType] in [[.p2pkh], [.p2sh], [.p2pkh, .p2pkh]] {
            try await assertIdentical(network: SignerTestNetwork(sigHash: .bitcoinCashAll), scriptTypes: scriptTypes)
        }
    }

    func testTaprootWitnessIsValidForOutputKey() async throws {
        let signer = KeyBackedSigner(wallet: wallet())
        let transaction = try mutableTransaction([.p2tr, .p2wpkh])
        try await transactionSigner(inputSigner: signer).sign(mutableTransaction: transaction)

        let request = try XCTUnwrap(signer.calls.first?.first)
        let witness = transaction.inputsToSign[0].input.witnessData

        XCTAssertEqual(witness.count, 1)
        XCTAssertEqual(witness.first?.count, 64)
        XCTAssertTrue(InputSignatureValidator.isValidTaprootKeyPathSignature(try XCTUnwrap(witness.first), digest: request.digest, publicKey: request.publicKey))
        XCTAssertTrue(transaction.transaction.segWit)
    }

    private func assertRejected(
        _ scriptTypes: [ScriptType], expected: BitcoinCore.SendError, file: StaticString = #filePath, line: UInt = #line,
        tamper: @escaping ([InputSigningRequest], [Data]) throws -> [Data]
    ) async throws {
        let honest = KeyBackedSigner(wallet: wallet())
        let signer = ClosureSigner { requests in try tamper(requests, honest.signSynchronously(requests)) }
        let transaction = try mutableTransaction(scriptTypes)

        do {
            try await transactionSigner(inputSigner: signer).sign(mutableTransaction: transaction)
            XCTFail("expected \(expected)", file: file, line: line)
        } catch let error as BitcoinCore.SendError {
            XCTAssertEqual(error, expected, file: file, line: line)
        }

        // a rejected set of signatures leaves every input unsigned
        for inputToSign in transaction.inputsToSign {
            XCTAssertTrue(inputToSign.input.signatureScript.isEmpty, file: file, line: line)
            XCTAssertTrue(inputToSign.input.witnessData.isEmpty, file: file, line: line)
        }
        XCTAssertFalse(transaction.transaction.segWit, file: file, line: line)
    }

    func testSignatureOfAnotherKeyIsRejected() async throws {
        let stranger = KeyBackedSigner(wallet: wallet(seed: otherSeed), checksPublicKey: false)

        for scriptType: ScriptType in [.p2pkh, .p2wpkh, .p2wpkhSh, .p2tr, .p2sh] {
            try await assertRejected([.p2pkh, scriptType], expected: .invalidSignature(inputIndex: 1)) { requests, signatures in
                try [signatures[0], stranger.signSynchronously([requests[1]])[0]]
            }
        }
    }

    func testSignatureOfAnotherDigestIsRejected() async throws {
        let honest = KeyBackedSigner(wallet: wallet())

        for scriptType: ScriptType in [.p2pkh, .p2wpkh, .p2tr] {
            try await assertRejected([scriptType], expected: .invalidSignature(inputIndex: 0)) { requests, _ in
                // the right key, a digest that differs in one bit
                let request = requests[0]
                var digest = request.digest
                digest[31] ^= 0x01

                return try honest.signSynchronously([InputSigningRequest(
                    publicKey: request.publicKey, account: request.account, index: request.index, external: request.external, digest: digest, scheme: request.scheme
                )])
            }
        }
    }

    func testSignaturesReturnedAfterCancellationAreNotUsed() async throws {
        let honest = KeyBackedSigner(wallet: wallet())
        let processor = ProcessorStub()
        let sender = SenderStub()
        // the task is cancelled while the signer works, and the signer still returns valid signatures
        let signer = ClosureSigner { requests in
            withUnsafeCurrentTask { $0?.cancel() }
            return try honest.signSynchronously(requests)
        }
        let transaction = try mutableTransaction([.p2pkh, .p2tr])
        let creator = creator(inputSigner: signer, transaction: transaction, processor: processor, sender: sender)

        let task = Task { try await creator.create(params: SendParameters()) }
        let result = await task.result

        guard case let .failure(error) = result else {
            return XCTFail("expected a cancellation")
        }
        XCTAssertTrue(error is CancellationError)
        XCTAssertTrue(processor.created.isEmpty)
        XCTAssertTrue(sender.sent.isEmpty)
        XCTAssertTrue(transaction.inputsToSign.allSatisfy { $0.input.signatureScript.isEmpty && $0.input.witnessData.isEmpty })
    }

    func testCancelledTaskDoesNotAskTheSigner() async throws {
        let signer = KeyBackedSigner(wallet: wallet())
        let transaction = try mutableTransaction([.p2pkh])
        let transactionSigner = transactionSigner(inputSigner: signer)

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await transactionSigner.sign(mutableTransaction: transaction)
        }
        let result = await task.result

        guard case let .failure(error) = result else {
            return XCTFail("expected a cancellation")
        }
        XCTAssertTrue(error is CancellationError)
        XCTAssertTrue(signer.calls.isEmpty)
    }

    func testSendParametersCopyIsIndependent() {
        let params = SendParameters(
            address: "first", value: 1000, feeRate: 5, sortType: .bip69, senderPay: false, rbfEnabled: false, memo: "memo",
            unspentOutputs: [], utxoFilters: UtxoFilters(scriptTypes: [.p2wpkh], maxOutputsCountForInputs: 3), changeToFirstInput: true
        )
        params.maxOutputsCountForInputs = 7

        let copy = params.copy()
        copy.address = "second"

        XCTAssertEqual(params.address, "first")
        XCTAssertEqual(copy.value, 1000)
        XCTAssertEqual(copy.feeRate, 5)
        XCTAssertEqual(copy.sortType, .bip69)
        XCTAssertFalse(copy.senderPay)
        XCTAssertFalse(copy.rbfEnabled)
        XCTAssertEqual(copy.memo, "memo")
        XCTAssertEqual(copy.unspentOutputs?.count, 0)
        XCTAssertEqual(copy.utxoFilters.scriptTypes, [.p2wpkh])
        XCTAssertEqual(copy.utxoFilters.maxOutputsCountForInputs, 3)
        XCTAssertEqual(copy.maxOutputsCountForInputs, 7)
        XCTAssertTrue(copy.changeToFirstInput)
    }

    func testHighSSignatureIsRejected() async throws {
        try await assertRejected([.p2wpkh], expected: .invalidSignature(inputIndex: 0)) { requests, signatures in
            let highS = signatures[0].prefix(32) + Self.negated(s: signatures[0].suffix(32))

            // it is the same signature in its other, non-canonical form: still valid for the key, and refused only for its high s
            let publicKey = try XCTUnwrap(Crypto.ellipticPublicKey(signature: highS + Data([0]), of: requests[0].digest, compressed: true))
            let otherPublicKey = try XCTUnwrap(Crypto.ellipticPublicKey(signature: highS + Data([1]), of: requests[0].digest, compressed: true))
            XCTAssertTrue([publicKey, otherPublicKey].contains(requests[0].publicKey))

            return [highS]
        }
    }

    func testMalformedSignaturesAreRejected() async throws {
        for scriptType: ScriptType in [.p2pkh, .p2tr] {
            try await assertRejected([scriptType], expected: .invalidSignature(inputIndex: 0)) { _, signatures in [signatures[0].prefix(63)] }
            try await assertRejected([scriptType], expected: .invalidSignature(inputIndex: 0)) { _, signatures in [signatures[0] + Data([1])] }
            try await assertRejected([scriptType], expected: .invalidSignature(inputIndex: 0)) { _, _ in [Data(repeating: 0, count: 64)] }
            try await assertRejected([scriptType], expected: .invalidSignature(inputIndex: 0)) { _, _ in [Data()] }
        }
    }

    func testTaprootSignatureOfTheUntweakedKeyIsRejected() async throws {
        let hdWallet = wallet()

        try await assertRejected([.p2tr], expected: .invalidSignature(inputIndex: 0)) { requests, _ in
            let request = requests[0]
            let privateKey = try hdWallet.privateKeyData(account: request.account, index: request.index, external: request.external)
            let signature = try Self.schnorrSignature(digest: request.digest, privateKey: privateKey)

            // a valid BIP340 signature, but of the internal key: the output key is the tweaked one
            XCTAssertTrue(Self.isValidSchnorrSignature(signature, digest: request.digest, xOnlyPublicKey: request.publicKey.dropFirst()))

            return [signature]
        }
    }

    func testEcdsaSignatureForTaprootInputIsRejected() async throws {
        let hdWallet = wallet()

        try await assertRejected([.p2tr], expected: .invalidSignature(inputIndex: 0)) { requests, _ in
            let request = requests[0]
            let privateKey = try hdWallet.privateKeyData(account: request.account, index: request.index, external: request.external)

            // an ECDSA signature where a Schnorr one is expected
            return try [Crypto.sign(data: request.digest, privateKey: privateKey, compact: true)]
        }
    }

    func testWrongSignatureCountIsRejected() async throws {
        try await assertRejected([.p2pkh, .p2wpkh], expected: .invalidSignaturesCount(expected: 2, actual: 1)) { _, signatures in [signatures[0]] }
        try await assertRejected([.p2pkh, .p2wpkh], expected: .invalidSignaturesCount(expected: 2, actual: 3)) { _, signatures in signatures + [signatures[0]] }
        try await assertRejected([.p2pkh], expected: .invalidSignaturesCount(expected: 1, actual: 0)) { _, _ in [] }
    }

    func testSignerErrorIsRethrownUnchanged() async throws {
        let transaction = try mutableTransaction([.p2pkh])

        do {
            try await transactionSigner(inputSigner: ClosureSigner { _ in throw TestError.signerFailed }).sign(mutableTransaction: transaction)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? TestError, .signerFailed)
        }

        do {
            try await transactionSigner(inputSigner: ClosureSigner { _ in throw CancellationError() }).sign(mutableTransaction: transaction)
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testSynchronousSignRequiresTheSeedSigner() throws {
        let signer = KeyBackedSigner(wallet: wallet())
        let transaction = try mutableTransaction([.p2pkh])

        XCTAssertThrowsError(try transactionSigner(inputSigner: signer).sign(mutableTransaction: transaction)) { error in
            guard case BitcoinCore.SendError.asyncSignerRequired = error else {
                return XCTFail("unexpected error \(error)")
            }
        }
        XCTAssertTrue(signer.calls.isEmpty)
    }

    // MARK: - TransactionCreator

    private func creator(inputSigner: ITransactionInputSigner, transaction: MutableTransaction, processor: ProcessorStub, sender: SenderStub) -> TransactionCreator {
        TransactionCreator(
            transactionBuilder: BuilderStub(transaction: transaction), transactionProcessor: processor, transactionSender: sender,
            transactionSigner: transactionSigner(inputSigner: inputSigner), bloomFilterManager: BloomFilterManagerStub(), logger: Logger(minLogLevel: .error)
        )
    }

    /// The write that stores an async send checks its inputs again, except for a replacement; a synchronous send asks nothing.
    func testCreatorAsksForCommitChecksOnAsyncSendsOnly() async throws {
        let unspentOutput = try UnspentOutput(output: mutableTransaction([.p2pkh]).inputsToSign[0].previousOutput, publicKey: wallet().publicKey(account: 0, index: 3, external: true), transaction: Transaction())
        let sends: [(String, PendingTransactionProcessor.CommitChecks?, (TransactionCreator, MutableTransaction) async throws -> FullTransaction)] = [
            ("send", .init(checksInputs: true), { creator, _ in try await creator.create(params: SendParameters()) }),
            ("redeem", .init(checksInputs: true), { creator, _ in try await creator.create(from: unspentOutput, params: SendParameters()) }),
            ("replacement", .init(checksInputs: false), { creator, transaction in try await creator.create(from: transaction) }),
            ("synchronous", nil, { creator, transaction in try self.sendSynchronously(transaction, with: creator) }),
        ]

        for (name, expected, send) in sends {
            let processor = ProcessorStub()
            let transaction = try mutableTransaction([.p2pkh])
            let creator = creator(inputSigner: HDWalletInputSigner(hdWallet: wallet()), transaction: transaction, processor: processor, sender: SenderStub())

            _ = try await send(creator, transaction)

            XCTAssertEqual(processor.commitChecks.count, 1, name)
            XCTAssertEqual(processor.commitChecks.first, .some(expected), name)
        }

        XCTAssertNil(PendingTransactionProcessor.commitChecks)
    }

    /// A replacement spends what the replaced transaction spends, and its prepared transaction is sent once.
    func testCreatorSendsAPreparedReplacementOnce() async throws {
        let processor = ProcessorStub()
        let sender = SenderStub()
        let transaction = try mutableTransaction([.p2pkh])
        var fails = true
        let honest = KeyBackedSigner(wallet: wallet())
        let signer = ClosureSigner { requests in
            if fails {
                throw TestError.signerFailed
            }
            return try honest.signSynchronously(requests)
        }
        let creator = creator(inputSigner: signer, transaction: transaction, processor: processor, sender: sender)

        // a failed send stores nothing, so the same prepared transaction can be sent again
        do {
            _ = try await creator.create(from: transaction)
            XCTFail("expected the signer's error")
        } catch let error as TestError {
            XCTAssertEqual(error, .signerFailed)
        }

        fails = false
        let sent = try await creator.create(from: transaction)
        let serialized = TransactionSerializer.serialize(transaction: sent)

        do {
            _ = try await creator.create(from: transaction)
            XCTFail("expected transactionAlreadyExists")
        } catch let error as TransactionCreator.CreationError {
            XCTAssertEqual(error, .transactionAlreadyExists)
        }

        XCTAssertEqual(processor.created.count, 1)
        XCTAssertEqual(sender.sent.count, 1)
        XCTAssertEqual(TransactionSerializer.serialize(transaction: sent), serialized)
    }

    func testSynchronousCreatorSendsAPreparedReplacementOnce() throws {
        let processor = ProcessorStub()
        let sender = SenderStub()
        let transaction = try mutableTransaction([.p2pkh])
        let creator = creator(inputSigner: HDWalletInputSigner(hdWallet: wallet()), transaction: transaction, processor: processor, sender: sender)

        _ = try sendSynchronously(transaction, with: creator)

        XCTAssertThrowsError(try sendSynchronously(transaction, with: creator)) { error in
            XCTAssertEqual(error as? TransactionCreator.CreationError, .transactionAlreadyExists)
        }
        XCTAssertEqual(processor.created.count, 1)
        XCTAssertEqual(sender.sent.count, 1)
    }

    private func sendSynchronously(_ transaction: MutableTransaction, with creator: TransactionCreator) throws -> FullTransaction {
        try creator.create(from: transaction)
    }

    func testCreatorSendsExternallySignedTransaction() async throws {
        let reference = try mutableTransaction([.p2pkh, .p2wpkh])
        try signLikeVersion401(reference, network: SignerTestNetwork())

        for viaReplacement in [false, true] {
            let processor = ProcessorStub()
            let sender = SenderStub()
            let transaction = try mutableTransaction([.p2pkh, .p2wpkh])
            let creator = creator(inputSigner: KeyBackedSigner(wallet: wallet()), transaction: transaction, processor: processor, sender: sender)

            // `send(replacementTransaction:)` hands the prepared, unsigned transaction to `create(from:)`
            let sent = viaReplacement ? try await creator.create(from: transaction) : try await creator.create(params: SendParameters())

            XCTAssertEqual(TransactionSerializer.serialize(transaction: sent), serialized(reference))
            XCTAssertEqual(processor.created.count, 1)
            XCTAssertEqual(sender.sent.count, 1)
        }
    }

    func testCreatorSignsWithoutSending() async throws {
        let reference = try mutableTransaction([.p2tr])
        try signLikeVersion401(reference, network: SignerTestNetwork())

        let processor = ProcessorStub()
        let sender = SenderStub()
        let creator = try creator(inputSigner: KeyBackedSigner(wallet: wallet()), transaction: mutableTransaction([.p2tr]), processor: processor, sender: sender)

        let signed = try await creator.signedTransaction(params: SendParameters())

        XCTAssertEqual(TransactionSerializer.serialize(transaction: signed), serialized(reference))
        XCTAssertTrue(processor.created.isEmpty)
        XCTAssertTrue(sender.sent.isEmpty)
    }

    func testCreatorStoresAndSendsNothingWhenSigningFails() async throws {
        let stranger = KeyBackedSigner(wallet: wallet(seed: otherSeed), checksPublicKey: false)
        let signers: [ITransactionInputSigner] = [
            stranger,
            ClosureSigner { _ in [] },
            ClosureSigner { _ in throw CancellationError() },
        ]

        for signer in signers {
            let processor = ProcessorStub()
            let sender = SenderStub()
            let creator = try creator(inputSigner: signer, transaction: mutableTransaction([.p2pkh]), processor: processor, sender: sender)

            do {
                _ = try await creator.create(params: SendParameters())
                XCTFail("expected an error")
            } catch {}

            XCTAssertTrue(processor.created.isEmpty)
            XCTAssertTrue(sender.sent.isEmpty)
        }
    }

    func testCreatorDoesNotAskTheSignerWhenItCannotSend() async throws {
        let signer = KeyBackedSigner(wallet: wallet())
        let sender = SenderStub()
        sender.canSend = false
        let creator = try creator(inputSigner: signer, transaction: mutableTransaction([.p2pkh]), processor: ProcessorStub(), sender: sender)

        do {
            _ = try await creator.create(params: SendParameters())
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error is BitcoinCoreErrors.TransactionSendError)
        }

        XCTAssertTrue(signer.calls.isEmpty)
    }

    func testSynchronousCreatorThrowsWithExternalSigner() throws {
        let processor = ProcessorStub()
        let sender = SenderStub()
        let signer = KeyBackedSigner(wallet: wallet())
        let transaction = try mutableTransaction([.p2pkh])
        let creator = creator(inputSigner: signer, transaction: transaction, processor: processor, sender: sender)
        let synchronous: ITransactionCreator = creator

        let calls: [() throws -> FullTransaction] = [
            { try synchronous.create(params: SendParameters()) },
            { try synchronous.create(from: transaction) },
            { try synchronous.signedTransaction(params: SendParameters()) },
        ]

        for call in calls {
            XCTAssertThrowsError(try call()) { error in
                guard case BitcoinCore.SendError.asyncSignerRequired = error else {
                    return XCTFail("unexpected error \(error)")
                }
            }
        }

        XCTAssertTrue(signer.calls.isEmpty)
        XCTAssertTrue(processor.created.isEmpty)
        XCTAssertTrue(sender.sent.isEmpty)
    }

    func testSynchronousCreatorStillSendsWithSeed() throws {
        let reference = try mutableTransaction([.p2pkh, .p2tr])
        try signLikeVersion401(reference, network: SignerTestNetwork())

        let processor = ProcessorStub()
        let sender = SenderStub()
        let creator = try creator(inputSigner: HDWalletInputSigner(hdWallet: wallet()), transaction: mutableTransaction([.p2pkh, .p2tr]), processor: processor, sender: sender)
        let synchronous: ITransactionCreator = creator

        let sent = try synchronous.create(params: SendParameters())

        XCTAssertEqual(TransactionSerializer.serialize(transaction: sent), serialized(reference))
        XCTAssertEqual(processor.created.count, 1)
        XCTAssertEqual(sender.sent.count, 1)
    }

    // MARK: - Helpers

    /// A BIP340 signature made with `privateKey` as it is, without the Taproot tweak.
    private static func schnorrSignature(digest: Data, privateKey: Data) throws -> Data {
        let context = secp256k1.Context.raw
        var keypair = secp256k1_keypair()
        var signature = [UInt8](repeating: 0, count: 64)

        guard secp256k1_keypair_create(context, &keypair, [UInt8](privateKey)) == 1,
              secp256k1_schnorrsig_sign32(context, &signature, [UInt8](digest), &keypair, nil) == 1
        else {
            throw TestError.signerFailed
        }

        return Data(signature)
    }

    private static func isValidSchnorrSignature(_ signature: Data, digest: Data, xOnlyPublicKey: Data) -> Bool {
        let context = secp256k1.Context.raw
        var publicKey = secp256k1_xonly_pubkey()

        guard secp256k1_xonly_pubkey_parse(context, &publicKey, [UInt8](xOnlyPublicKey)) == 1 else {
            return false
        }

        return secp256k1_schnorrsig_verify(context, [UInt8](signature), [UInt8](digest), digest.count, &publicKey) == 1
    }

    /// `n - s` for the order `n` of secp256k1.
    private static func negated(s: Data) -> Data {
        let order: [UInt8] = [
            0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFE,
            0xBA, 0xAE, 0xDC, 0xE6, 0xAF, 0x48, 0xA0, 0x3B, 0xBF, 0xD2, 0x5E, 0x8C, 0xD0, 0x36, 0x41, 0x41,
        ]
        let s = [UInt8](s)
        var result = [UInt8](repeating: 0, count: 32)
        var borrow = 0

        for i in (0 ..< 32).reversed() {
            var difference = Int(order[i]) - Int(s[i]) - borrow
            borrow = difference < 0 ? 1 : 0
            if difference < 0 {
                difference += 256
            }
            result[i] = UInt8(difference)
        }

        return Data(result)
    }
}

private enum TestError: Error, Equatable {
    case unsupported
    case signerFailed
    case wrongPublicKey
}

/// What the app's signer does: finds the private key by the position in the request and signs the digest.
private final class KeyBackedSigner: ITransactionInputSigner, @unchecked Sendable {
    private let wallet: HDWallet
    private let checksPublicKey: Bool
    private(set) var calls = [[InputSigningRequest]]()

    init(wallet: HDWallet, checksPublicKey: Bool = true) {
        self.wallet = wallet
        self.checksPublicKey = checksPublicKey
    }

    func signSynchronously(_ requests: [InputSigningRequest]) throws -> [Data] {
        try requests.map { request in
            let privateKey = try wallet.privateKeyData(account: request.account, index: request.index, external: request.external)

            if checksPublicKey, Crypto.publicKey(privateKey: privateKey, compressed: true) != request.publicKey {
                throw TestError.wrongPublicKey
            }

            switch request.scheme {
            case .ecdsa: return try Crypto.sign(data: request.digest, privateKey: privateKey, compact: true)
            case .schnorrTaprootKeyPath:
                return try SchnorrHelper.sign(data: request.digest, privateKey: privateKey, publicKey: Crypto.publicKey(privateKey: privateKey, compressed: true))
            }
        }
    }

    func sign(_ requests: [InputSigningRequest]) async throws -> [Data] {
        calls.append(requests)
        return try signSynchronously(requests)
    }
}

private final class ClosureSigner: ITransactionInputSigner, @unchecked Sendable {
    private let handler: ([InputSigningRequest]) throws -> [Data]

    init(handler: @escaping ([InputSigningRequest]) throws -> [Data]) {
        self.handler = handler
    }

    func sign(_ requests: [InputSigningRequest]) async throws -> [Data] {
        try handler(requests)
    }
}

private final class SignerTestNetwork: INetwork {
    let sigHash: SigHashType

    init(sigHash: SigHashType = .bitcoinAll) {
        self.sigHash = sigHash
    }

    let bundleName = "Bitcoin"
    let pubKeyHash: UInt8 = 0x00
    let privateKey: UInt8 = 0x80
    let scriptHash: UInt8 = 0x05
    let bech32PrefixPattern = "bc"
    let xPubKey: UInt32 = 0x0488_B21E
    let xPrivKey: UInt32 = 0x0488_ADE4
    let magic: UInt32 = 0xF9BE_B4D9
    let port = 8333
    let dnsSeeds = [String]()
    let dustRelayTxFee = 3000
    let coinType: UInt32 = 0
    let syncableFromApi = true
    let blockchairChainId = "bitcoin"
}

private final class BuilderStub: ITransactionBuilder {
    private let transaction: MutableTransaction

    init(transaction: MutableTransaction) {
        self.transaction = transaction
    }

    func buildTransaction(params _: SendParameters) throws -> MutableTransaction {
        transaction
    }

    func buildTransaction(from _: UnspentOutput, params _: SendParameters) throws -> MutableTransaction {
        transaction
    }
}

private final class ProcessorStub: IPendingTransactionProcessor {
    var listener: IBlockchainDataListener?
    private(set) var created = [FullTransaction]()
    private(set) var commitChecks = [PendingTransactionProcessor.CommitChecks?]()

    func processReceived(transactions _: [FullTransaction], skipCheckBloomFilter _: Bool) throws {}

    func processCreated(transaction: FullTransaction) throws {
        created.append(transaction)
        commitChecks.append(PendingTransactionProcessor.commitChecks)
    }
}

private final class SenderStub: ITransactionSender {
    var canSend = true
    private(set) var sent = [FullTransaction]()

    func verifyCanSend() throws {
        if !canSend {
            throw BitcoinCoreErrors.TransactionSendError.peersNotSynced
        }
    }

    func send(pendingTransaction: FullTransaction) {
        sent.append(pendingTransaction)
    }

    func transactionsRelayed(transactions _: [FullTransaction]) {}
}

private final class BloomFilterManagerStub: IBloomFilterManager {
    var delegate: IBloomFilterManagerDelegate?
    var bloomFilter: BloomFilter?

    func regenerateBloomFilter() throws {}
}
