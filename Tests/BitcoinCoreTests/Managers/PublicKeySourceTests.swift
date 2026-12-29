@testable import BitcoinCore
import HdWalletKit
import XCTest

final class PublicKeySourceTests: XCTestCase {
    private let seed = Data(repeating: 0x5A, count: 64)
    private let gapLimit = 20
    private var directory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()

        directory = FileManager.default.temporaryDirectory.appendingPathComponent("PublicKeySourceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        directory = nil

        try super.tearDownWithError()
    }

    private func storage(_ name: String) throws -> GrdbStorage {
        try GrdbStorage(databaseFilePath: directory.appendingPathComponent("\(name).sqlite").path)
    }

    private func wallet(purpose: Purpose = .bip44) -> HDWallet {
        HDWallet(seed: seed, coinType: 0, xPrivKey: 0x0488_ADE4, purpose: purpose)
    }

    private func accountPublicKey(_ account: Int, purpose: Purpose = .bip44) throws -> HDPublicKey {
        try wallet(purpose: purpose).privateKey(account: account).publicKey()
    }

    private func manager(storage: IStorage, hdWallet: IHDWallet, bloomFilterManager: BloomFilterManagerSpy? = nil) -> PublicKeyManager {
        let manager = PublicKeyManager.instance(storage: storage, hdWallet: hdWallet, gapLimit: gapLimit, restoreKeyConverter: RestoreKeyConverterChain())
        manager.bloomFilterManager = bloomFilterManager
        return manager
    }

    private func rows(_ storage: IStorage) throws -> [String] {
        try storage.publicKeys()
            .map { "\($0.path)|\($0.account)|\($0.index)|\($0.external)|\($0.raw.hs.hex)|\($0.hashP2pkh.hs.hex)|\($0.hashP2wpkhWrappedInP2sh.hs.hex)|\($0.convertedForP2tr.hs.hex)" }
            .sorted()
    }

    /// The source is asked on a queue of the kit's own, after the call that missed the key has returned.
    private func waitForRequests(_ source: PublicKeySourceStub, count: Int, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = DispatchTime.now() + .seconds(5)
        while source.requested.count < count, DispatchTime.now() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTAssertEqual(source.requested.count, count, file: file, line: line)
    }

    private func markUsed(_ storage: IStorage, path: String) throws {
        let blockHash = Data(path.utf8).prefix(32) + Data(repeating: 0, count: max(0, 32 - path.utf8.count))

        try storage.add(blockHashes: [BlockHash(headerHash: blockHash, height: 1, order: 0)])
        try storage.add(blockHashPublicKeys: [BlockHashPublicKey(blockHash: blockHash, publicKeyPath: path)])
    }

    func testStoresTheSameKeysAsTheSeedWallet() throws {
        for purpose: Purpose in [.bip44, .bip49, .bip84, .bip86] {
            let seedStorage = try storage("seed-\(purpose)")
            let sourceStorage = try storage("source-\(purpose)")
            let source = PublicKeySourceStub(keys: [0: try accountPublicKey(0, purpose: purpose)])

            _ = manager(storage: seedStorage, hdWallet: wallet(purpose: purpose))
            _ = manager(storage: sourceStorage, hdWallet: SourcedPublicWallet(source: source))

            let seedRows = try rows(seedStorage)
            XCTAssertEqual(seedRows.count, gapLimit * 2)
            XCTAssertEqual(try rows(sourceStorage), seedRows)
            XCTAssertTrue(source.requested.isEmpty)
        }
    }

    func testKitOpenedFromTheSourceKeepsTheKeysOfTheSeedKit() throws {
        let storage = try storage("existing")
        let seedManager = manager(storage: storage, hdWallet: wallet())
        try markUsed(storage, path: "0/0/4")
        try seedManager.fillGap()
        try markUsed(storage, path: "1/1/2")
        try seedManager.fillGap()
        let seedRows = try rows(storage)

        // the same database, now opened without the seed
        let source = PublicKeySourceStub(keys: [0: try accountPublicKey(0), 1: try accountPublicKey(1), 2: try accountPublicKey(2)])
        let sourceManager = manager(storage: storage, hdWallet: SourcedPublicWallet(source: source))

        XCTAssertEqual(try rows(storage), seedRows)
        XCTAssertEqual(try sourceManager.receivePublicKey().path, try seedManager.receivePublicKey().path)
        XCTAssertEqual(try sourceManager.changePublicKey().path, try seedManager.changePublicKey().path)
        XCTAssertEqual(try sourceManager.publicKey(byPath: "2/0/77").raw, try seedManager.publicKey(byPath: "2/0/77").raw)
    }

    func testMissingAccountIsRequestedAndFilledOncePublicKeysAreUpdated() throws {
        let seedStorage = try storage("seed")
        let sourceStorage = try storage("source")
        let source = PublicKeySourceStub(keys: [0: try accountPublicKey(0)])
        let bloomFilterManager = BloomFilterManagerSpy()

        let seedManager = manager(storage: seedStorage, hdWallet: wallet())
        let sourceManager = manager(storage: sourceStorage, hdWallet: SourcedPublicWallet(source: source), bloomFilterManager: bloomFilterManager)

        // account 0 gets used, so account 1 must be watched too
        try markUsed(seedStorage, path: "0/0/0")
        try markUsed(sourceStorage, path: "0/0/0")
        try seedManager.fillGap()

        XCTAssertThrowsError(try sourceManager.fillGap()) { error in
            guard case let BitcoinCore.PublicKeySourceError.accountPublicKeyNotAvailable(account) = error else {
                return XCTFail("unexpected error \(error)")
            }
            XCTAssertEqual(account, 1)
        }

        waitForRequests(source, count: 1)
        XCTAssertEqual(source.requested, [1])
        // the gap of the known account is filled and its keys are watched
        XCTAssertEqual(try rows(sourceStorage), try rows(seedStorage).filter { $0.hasPrefix("0/") })
        XCTAssertEqual(try rows(sourceStorage).count, gapLimit * 2 + 1)
        XCTAssertEqual(bloomFilterManager.regenerations, 1)

        // a retry asks again, and rebuilds the filter as any gap fill does: the caller may be there for an expired filter
        XCTAssertThrowsError(try sourceManager.fillGap())
        waitForRequests(source, count: 2)
        XCTAssertEqual(bloomFilterManager.regenerations, 2)

        // the app obtained the key and called `publicKeysUpdated()`, which fills the gap again
        source.set(key: try accountPublicKey(1), account: 1)
        try sourceManager.fillGap()

        XCTAssertEqual(try rows(sourceStorage), try rows(seedStorage))
        XCTAssertEqual(try rows(sourceStorage).count, gapLimit * 4 + 1)
        XCTAssertEqual(source.requested, [1, 1])
        XCTAssertEqual(bloomFilterManager.regenerations, 3)
    }

    /// A wallet opened again with every known key stored and the look-ahead account key still missing has no filter yet.
    func testMissingAccountDoesNotLeaveTheKnownKeysWithoutABloomFilter() throws {
        let sourceStorage = try storage("source")
        let source = PublicKeySourceStub(keys: [0: try accountPublicKey(0)])

        _ = manager(storage: sourceStorage, hdWallet: SourcedPublicWallet(source: source))
        try markUsed(sourceStorage, path: "0/0/0")
        XCTAssertThrowsError(try manager(storage: sourceStorage, hdWallet: SourcedPublicWallet(source: source)).fillGap())
        let storedRows = try rows(sourceStorage)

        let bloomFilterManager = BloomFilterManagerSpy()
        let reopened = manager(storage: sourceStorage, hdWallet: SourcedPublicWallet(source: source), bloomFilterManager: bloomFilterManager)

        XCTAssertThrowsError(try reopened.fillGap())
        XCTAssertEqual(try rows(sourceStorage), storedRows)
        XCTAssertEqual(bloomFilterManager.regenerations, 1)
    }

    /// The source hands over the account key of another wallet for an account whose keys are already stored.
    func testAccountIsNotExtendedWithTheKeyOfAnotherWallet() throws {
        let sourceStorage = try storage("source")
        let ownKey = try accountPublicKey(0)
        let foreignKey = try HDWallet(seed: Data(repeating: 0x3C, count: 64), coinType: 0, xPrivKey: 0x0488_ADE4, purpose: .bip44).privateKey(account: 0).publicKey()

        _ = manager(storage: sourceStorage, hdWallet: SourcedPublicWallet(source: PublicKeySourceStub(keys: [0: ownKey, 1: try accountPublicKey(1)])))
        let storedRows = try rows(sourceStorage)

        // a used key makes the gap shorter than the limit, so the account has to be extended
        try markUsed(sourceStorage, path: "0/0/0")
        let substituted = PublicKeyManager(storage: sourceStorage, hdWallet: SourcedPublicWallet(source: PublicKeySourceStub(keys: [0: foreignKey, 1: foreignKey])), gapLimit: gapLimit, restoreKeyConverter: RestoreKeyConverterChain())

        XCTAssertThrowsError(try substituted.fillGap()) { error in
            XCTAssertEqual(error as? BitcoinCore.PublicKeySourceError, .invalidAccountPublicKey(account: 0))
        }
        XCTAssertEqual(try rows(sourceStorage), storedRows)

        // the wallet the keys came from extends it
        let own = PublicKeyManager(storage: sourceStorage, hdWallet: SourcedPublicWallet(source: PublicKeySourceStub(keys: [0: ownKey, 1: try accountPublicKey(1)])), gapLimit: gapLimit, restoreKeyConverter: RestoreKeyConverterChain())
        try own.fillGap()
        XCTAssertGreaterThan(try rows(sourceStorage).count, storedRows.count)
    }

    /// The address scan writes the keys it derived; keys of another wallet must not replace the stored rows of the same paths.
    func testScannedKeysOfAnotherWalletDoNotReplaceStoredKeys() throws {
        let sourceStorage = try storage("source")
        let manager = manager(storage: sourceStorage, hdWallet: wallet())
        let storedRows = try rows(sourceStorage)
        let foreignWallet = HDWallet(seed: Data(repeating: 0x3C, count: 64), coinType: 0, xPrivKey: 0x0488_ADE4, purpose: .bip44)

        // the batch reaches past the stored keys: its new paths are not written either
        let foreignKeys: [PublicKey] = try foreignWallet.publicKeys(account: 0, indices: 0 ..< UInt32(gapLimit + 5), external: true)

        XCTAssertThrowsError(try manager.addKeys(keys: foreignKeys)) { error in
            XCTAssertEqual(error as? BitcoinCore.PublicKeySourceError, .invalidAccountPublicKey(account: 0))
        }
        XCTAssertEqual(try rows(sourceStorage), storedRows)

        // the same wallet writes the paths again and adds new ones
        let ownKeys: [PublicKey] = try wallet().publicKeys(account: 0, indices: 0 ..< UInt32(gapLimit + 5), external: true)
        try manager.addKeys(keys: ownKeys)
        XCTAssertEqual(try rows(sourceStorage).count, storedRows.count + 5)
    }

    /// The source changes its answer between two lookups: no key of the other wallet is stored, whichever lookup the change falls on.
    func testSourceThatChangesItsAnswerNeverExtendsAnAccountWithForeignKeys() throws {
        let ownKeys = [0: try accountPublicKey(0), 1: try accountPublicKey(1)]
        let foreignWallet = HDWallet(seed: Data(repeating: 0x3C, count: 64), coinType: 0, xPrivKey: 0x0488_ADE4, purpose: .bip44)
        let foreignKeys = [0: try foreignWallet.privateKey(account: 0).publicKey(), 1: try foreignWallet.privateKey(account: 1).publicKey()]

        let seedStorage = try storage("seed")
        _ = manager(storage: seedStorage, hdWallet: wallet())
        try markUsed(seedStorage, path: "0/0/0")
        try manager(storage: seedStorage, hdWallet: wallet()).fillGap()
        let ownRows = Set(try rows(seedStorage))

        for afterLookups in 0 ..< 6 {
            let sourceStorage = try storage("source-\(afterLookups)")
            _ = manager(storage: sourceStorage, hdWallet: SourcedPublicWallet(source: PublicKeySourceStub(keys: ownKeys)))
            try markUsed(sourceStorage, path: "0/0/0")

            let source = PublicKeySourceStub(keys: ownKeys)
            source.substitution = (afterLookups, foreignKeys)
            let substituted = PublicKeyManager(storage: sourceStorage, hdWallet: SourcedPublicWallet(source: source), gapLimit: gapLimit, restoreKeyConverter: RestoreKeyConverterChain())

            // extending account 0 fails on the lookup that returns the other wallet's key; account 1 has no stored keys to compare with
            try? substituted.fillGap()

            let foreignAccountZeroRows = try rows(sourceStorage).filter { $0.hasPrefix("0/") && !ownRows.contains($0) }
            XCTAssertTrue(foreignAccountZeroRows.isEmpty, "substitution after \(afterLookups) lookups")
        }
    }

    func testSourceThatAnswersARequestAtOnceDoesNotDeadlock() throws {
        let seedStorage = try storage("seed")
        let sourceStorage = try storage("source")
        let source = PublicKeySourceStub(keys: [0: try accountPublicKey(0)])
        let seedManager = manager(storage: seedStorage, hdWallet: wallet())
        let sourceManager = manager(storage: sourceStorage, hdWallet: SourcedPublicWallet(source: source))
        let nextKey = try accountPublicKey(1)
        let filled = expectation(description: "gap filled from the request")

        // what an app with the key at hand does: store it and report it from inside the request
        source.onRequest = { [weak source] account in
            source?.set(key: nextKey, account: account)
            try? sourceManager.fillGap()
            filled.fulfill()
        }

        try markUsed(seedStorage, path: "0/0/0")
        try markUsed(sourceStorage, path: "0/0/0")
        try seedManager.fillGap()
        XCTAssertThrowsError(try sourceManager.fillGap())

        wait(for: [filled], timeout: 5)
        XCTAssertEqual(try rows(sourceStorage), try rows(seedStorage))
    }

    func testAccountDiscoveryUsesTheSource() throws {
        let source = PublicKeySourceStub(keys: [0: try accountPublicKey(0), 1: try accountPublicKey(1)])
        let fetcher = MultiAccountPublicKeyFetcher(hdWallet: SourcedPublicWallet(source: source))
        let seedFetcher = MultiAccountPublicKeyFetcher(hdWallet: wallet())

        for _ in 0 ..< 2 {
            XCTAssertEqual(try fetcher.publicKeys(indices: 0 ..< 5, external: true).map(\.raw), try seedFetcher.publicKeys(indices: 0 ..< 5, external: true).map(\.raw))
            XCTAssertEqual(try fetcher.publicKeys(indices: 3 ..< 6, external: false).map(\.path), try seedFetcher.publicKeys(indices: 3 ..< 6, external: false).map(\.path))
            fetcher.increaseAccount()
            seedFetcher.increaseAccount()
        }

        XCTAssertThrowsError(try fetcher.publicKeys(indices: 0 ..< 5, external: true))
        waitForRequests(source, count: 1)
        XCTAssertEqual(source.requested, [2])
    }

    func testKeyOfAnotherLevelIsRefused() throws {
        let chainLevelKey = try HDWatchAccountWallet(publicKey: accountPublicKey(0)).publicKey(index: 0, chain: .external)
        let source = PublicKeySourceStub(keys: [0: chainLevelKey])

        XCTAssertThrowsError(try SourcedPublicWallet(source: source).publicKeys(account: 0, indices: 0 ..< 1, external: true)) { error in
            guard case BitcoinCore.PublicKeySourceError.invalidAccountPublicKey = error else {
                return XCTFail("unexpected error \(error)")
            }
        }
        XCTAssertTrue(source.requested.isEmpty)
    }
}

private final class PublicKeySourceStub: IHDPublicKeySource, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [Int: HDPublicKey]
    private var _requested = [Int]()
    var onRequest: ((Int) -> Void)?

    init(keys: [Int: HDPublicKey]) {
        self.keys = keys
    }

    var requested: [Int] {
        lock.lock()
        defer { lock.unlock() }
        return _requested
    }

    func set(key: HDPublicKey, account: Int) {
        lock.lock()
        defer { lock.unlock() }
        keys[account] = key
    }

    /// Replaces the stored keys after this many lookups, when set.
    var substitution: (afterLookups: Int, keys: [Int: HDPublicKey])?
    private var lookups = 0

    func accountPublicKey(account: Int) -> HDPublicKey? {
        lock.lock()
        defer { lock.unlock() }

        lookups += 1
        if let substitution, lookups > substitution.afterLookups {
            return substitution.keys[account]
        }

        return keys[account]
    }

    func requestAccountPublicKey(account: Int) {
        lock.lock()
        _requested.append(account)
        lock.unlock()

        onRequest?(account)
    }
}

private final class BloomFilterManagerSpy: IBloomFilterManager {
    var delegate: IBloomFilterManagerDelegate?
    var bloomFilter: BloomFilter?
    private(set) var regenerations = 0

    func regenerateBloomFilter() throws {
        regenerations += 1
        bloomFilter = BloomFilter(elements: [Data([UInt8(regenerations)])])
    }
}
