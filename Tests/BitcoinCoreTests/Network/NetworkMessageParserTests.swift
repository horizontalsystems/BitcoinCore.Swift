@testable import BitcoinCore
import XCTest

final class NetworkMessageParserTests: XCTestCase {
    private typealias TestData = NetworkMessageTestData

    // MARK: - Production regression

    /// A peer sent an 84-byte `version` payload whose byte 80 (the user agent length) is 0xF4.
    /// `ByteStream.read(VarString)` used to slice past the end of the data and trap.
    func testVersionPayloadWithOversizedUserAgentLengthThrowsInvalidPayload() throws {
        let payload = TestData.versionPrefix + Data([0xF4, 0x00, 0x00, 0x00])
        XCTAssertEqual(payload.count, 84)
        XCTAssertEqual(payload[80], 0xF4)

        let message = TestData.frame(command: "version", payload: payload)

        XCTAssertThrowsError(try TestData.parser().parse(data: message)) { error in
            guard case let BitcoinCoreErrors.NetworkMessageParsing.invalidPayload(command, underlyingError) = error else {
                return XCTFail("Unexpected error \(error)")
            }
            XCTAssertEqual(command, "version")
            guard case BitcoinCoreErrors.Deserialization.notEnoughData = underlyingError else {
                return XCTFail("Unexpected underlying error \(underlyingError)")
            }
        }
    }

    // MARK: - Valid messages

    func testValidMessagesParse() throws {
        let parser = TestData.parser()

        let version = try XCTUnwrap(parser.parse(data: TestData.frame(command: "version", payload: TestData.version)))
        let versionMessage = try XCTUnwrap(version.message as? VersionMessage)
        XCTAssertEqual(versionMessage.userAgent?.value, "/x/")
        XCTAssertEqual(versionMessage.startHeight, 800_000)
        XCTAssertEqual(versionMessage.relay, true)

        XCTAssertTrue(try XCTUnwrap(parser.parse(data: TestData.frame(command: "addr", payload: TestData.addr))).message is AddressMessage)
        XCTAssertTrue(try XCTUnwrap(parser.parse(data: TestData.frame(command: "inv", payload: TestData.inventory))).message is InventoryMessage)
        XCTAssertTrue(try XCTUnwrap(parser.parse(data: TestData.frame(command: "getdata", payload: TestData.inventory))).message is GetDataMessage)
        XCTAssertTrue(try XCTUnwrap(parser.parse(data: TestData.frame(command: "ping", payload: TestData.ping))).message is PingMessage)
        XCTAssertTrue(try XCTUnwrap(parser.parse(data: TestData.frame(command: "pong", payload: TestData.ping))).message is PongMessage)
        XCTAssertTrue(try XCTUnwrap(parser.parse(data: TestData.frame(command: "merkleblock", payload: TestData.merkleBlock))).message is MerkleBlockMessage)
        XCTAssertTrue(try XCTUnwrap(parser.parse(data: TestData.frame(command: "reject", payload: TestData.reject))).message is RejectMessage)
        XCTAssertTrue(try XCTUnwrap(parser.parse(data: TestData.frame(command: "tx", payload: TestData.transaction()))).message is TransactionMessage)
        XCTAssertTrue(try XCTUnwrap(parser.parse(data: TestData.frame(command: "verack", payload: Data()))).message is VerackMessage)
    }

    func testVersionPayloadWithNonAsciiUserAgentParses() throws {
        let payload = TestData.versionPrefix + Data([0x02, 0xFF, 0xFE]) + TestData.le(Int32(1))
        let message = try XCTUnwrap(TestData.parser().parse(data: TestData.frame(command: "version", payload: payload)))

        XCTAssertEqual((message.message as? VersionMessage)?.userAgent?.value, "\u{FFFD}\u{FFFD}")
    }

    // MARK: - Truncation

    func testTruncatedAddrThrows() {
        assertTruncationsThrow(parser: AddressMessageParser(), payload: TestData.addr, validPrefixLengths: [0])
    }

    func testTruncatedGetDataThrows() {
        assertTruncationsThrow(parser: GetDataMessageParser(), payload: TestData.inventory, validPrefixLengths: [0])
    }

    func testTruncatedInvThrows() {
        assertTruncationsThrow(parser: InventoryMessageParser(), payload: TestData.inventory, validPrefixLengths: [0])
    }

    func testTruncatedPingThrows() {
        assertTruncationsThrow(parser: PingMessageParser(), payload: TestData.ping, validPrefixLengths: [])
    }

    func testTruncatedPongThrows() {
        assertTruncationsThrow(parser: PongMessageParser(), payload: TestData.ping, validPrefixLengths: [])
    }

    func testTruncatedVersionThrows() {
        // 46: only version, services, timestamp and "your address" (older protocol versions)
        // 88: everything but the optional relay flag
        assertTruncationsThrow(parser: VersionMessageParser(), payload: TestData.version, validPrefixLengths: [46, 88])
    }

    func testTruncatedMerkleBlockThrows() {
        // 84: header + total transactions; the hash and flag counts read as 0 at the end of the data
        // 117: all hashes present; the flag count reads as 0 at the end of the data
        let parser = MerkleBlockMessageParser(blockHeaderParser: BlockHeaderParser(hasher: TestHasher()))
        assertTruncationsThrow(parser: parser, payload: TestData.merkleBlock, validPrefixLengths: [84, 117])
    }

    func testTruncatedRejectThrows() {
        // 4: message + ccode; the reason reads as an empty string at the end of the data
        // 8 ..< 40: the 32-byte data field is optional and skipped when incomplete
        assertTruncationsThrow(parser: RejectMessageParser(), payload: TestData.reject, validPrefixLengths: Set([4]).union(8 ..< 40))
    }

    func testTruncatedTransactionThrows() {
        assertTruncationsThrow(parser: TransactionMessageParser(), payload: TestData.transaction(), validPrefixLengths: [])
    }

    func testTruncatedPayloadThroughNetworkMessageParserThrowsInvalidPayload() {
        let payload = TestData.version.prefix(60)

        XCTAssertThrowsError(try TestData.parser().parse(data: TestData.frame(command: "version", payload: payload))) { error in
            guard case let BitcoinCoreErrors.NetworkMessageParsing.invalidPayload(command, _) = error else {
                return XCTFail("Unexpected error \(error)")
            }
            XCTAssertEqual(command, "version")
        }
    }

    // MARK: - Framing

    func testNonAsciiCommandDoesNotCrash() throws {
        let commandBytes = Data([0xFF, 0xFE, 0x80, 0xC3, 0x28, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        let message = TestData.frame(command: "", payload: TestData.ping, commandBytes: commandBytes)

        let parsed = try XCTUnwrap(TestData.parser().parse(data: message))
        XCTAssertTrue(parsed.message is UnknownMessage)
        XCTAssertEqual(parsed.length, 8)
    }

    func testWrongMagicThrows() {
        let message = TestData.frame(command: "ping", payload: TestData.ping, magic: 0x0102_0304)

        XCTAssertThrowsError(try TestData.parser().parse(data: message)) { error in
            guard case BitcoinCoreErrors.NetworkMessageParsing.wrongMagic = error else {
                return XCTFail("Unexpected error \(error)")
            }
        }
    }

    func testWrongChecksumThrows() {
        let message = TestData.frame(command: "ping", payload: TestData.ping, checksum: Data([0, 0, 0, 0]))

        XCTAssertThrowsError(try TestData.parser().parse(data: message)) { error in
            guard case BitcoinCoreErrors.NetworkMessageParsing.wrongChecksum = error else {
                return XCTFail("Unexpected error \(error)")
            }
        }
    }

    func testPayloadLargerThanMaximumThrows() {
        let length = UInt32(TestData.maxPayloadSize + 1)
        let header = TestData.frame(command: "tx", payload: Data(), length: length)
        XCTAssertEqual(header.count, NetworkMessage.minimumLength)

        XCTAssertThrowsError(try TestData.parser().parse(data: header)) { error in
            guard case let BitcoinCoreErrors.NetworkMessageParsing.payloadTooLarge(size) = error else {
                return XCTFail("Unexpected error \(error)")
            }
            XCTAssertEqual(size, Int(length))
        }
    }

    func testNetworkMaximumAboveCeilingIsClamped() {
        let parser = NetworkMessageParser(magic: TestData.magic, maxPayloadSize: Int.max)
        let length = UInt32(NetworkMessageParser.payloadSizeCeiling + 1)
        let header = TestData.frame(command: "tx", payload: Data(), length: length)

        XCTAssertThrowsError(try parser.parse(data: header)) { error in
            guard case let BitcoinCoreErrors.NetworkMessageParsing.payloadTooLarge(size) = error else {
                return XCTFail("Unexpected error \(error)")
            }
            XCTAssertEqual(size, Int(length))
        }
    }

    func testPartialMessageReturnsNil() throws {
        let message = TestData.frame(command: "version", payload: TestData.version)
        let parser = TestData.parser()

        XCTAssertNil(try parser.parse(data: message.dropLast()))
        XCTAssertNil(try parser.parse(data: message.prefix(NetworkMessage.minimumLength)))
        XCTAssertNil(try parser.parse(data: message.prefix(10)))
        XCTAssertNotNil(try parser.parse(data: message))
    }

    func testInvWithHugeCountThrows() {
        let payload = Data([0xFF] + [UInt8](repeating: 0xFF, count: 8))

        XCTAssertThrowsError(try InventoryMessageParser().parse(data: payload))
        XCTAssertThrowsError(try TestData.parser().parse(data: TestData.frame(command: "inv", payload: payload)))
    }

    func testCountsAboveLimitsThrow() {
        // 50_001 inventory items with enough data would still be rejected by the item cap
        let invPayload = Data([0xFE]) + TestData.le(UInt32(50001)) + Data(repeating: 0, count: 50001 * 36)
        XCTAssertThrowsError(try InventoryMessageParser().parse(data: invPayload))

        // More merkle hashes than transactions in the block
        let merklePayload = TestData.blockHeader + TestData.le(UInt32(1)) + Data([0x02]) + Data(repeating: 0, count: 64) + Data([0x00])
        let parser = MerkleBlockMessageParser(blockHeaderParser: BlockHeaderParser(hasher: TestHasher()))
        XCTAssertThrowsError(try parser.parse(data: merklePayload))
    }

    // MARK: - Parsers registered by kits

    private struct KitParserError: Error {}

    private final class ThrowingKitParser: IMessageParser {
        var id: String { "kitcmd" }

        func parse(data: Data) throws -> IMessage {
            guard data.count >= 2 else {
                throw KitParserError()
            }
            return UnknownMessage(data: data)
        }
    }

    func testKitParserErrorIsWrappedInInvalidPayload() throws {
        let parser = TestData.parser()
        parser.add(parser: ThrowingKitParser())

        XCTAssertNotNil(try parser.parse(data: TestData.frame(command: "kitcmd", payload: Data([0x01, 0x02]))))

        XCTAssertThrowsError(try parser.parse(data: TestData.frame(command: "kitcmd", payload: Data([0x01])))) { error in
            guard case let BitcoinCoreErrors.NetworkMessageParsing.invalidPayload(command, underlyingError) = error else {
                return XCTFail("Unexpected error \(error)")
            }
            XCTAssertEqual(command, "kitcmd")
            XCTAssertTrue(underlyingError is KitParserError)
        }
    }

    // MARK: - Helpers

    private func assertTruncationsThrow(parser: IMessageParser, payload: Data, validPrefixLengths: Set<Int>, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNoThrow(try parser.parse(data: payload), "full \(parser.id) payload must parse", file: file, line: line)

        for length in 0 ..< payload.count where !validPrefixLengths.contains(length) {
            XCTAssertThrowsError(try parser.parse(data: payload.prefix(length)), "\(parser.id) payload cut at \(length) bytes must throw", file: file, line: line)
        }

        for length in validPrefixLengths {
            XCTAssertNoThrow(try parser.parse(data: payload.prefix(length)), "\(parser.id) payload cut at \(length) bytes is valid", file: file, line: line)
        }
    }
}
