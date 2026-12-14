@testable import BitcoinCore
import XCTest

final class PeerMessageHandlerTests: XCTestCase {
    private typealias TestData = NetworkMessageTestData

    private final class FakeDelegate: PeerMessageHandlerDelegate {
        var receivedMessages = [IMessage]()
        var caughtErrors = [Error]()

        func onChannelActive() {}
        func onChannelInactive() {}

        func onChannelRead() {}

        func onMessageReceived(message: IMessage) {
            receivedMessages.append(message)
        }

        func onErrorCaught(error: Error) {
            caughtErrors.append(error)
        }
    }

    func testMalformedPayloadReportsErrorOnceAndDropsBufferedBytes() {
        let delegate = FakeDelegate()
        let handler = PeerMessageHandler(networkMessageParser: TestData.parser())
        handler.delegate = delegate

        // The production payload followed by a valid message in the same TCP read
        let malformed = TestData.frame(command: "version", payload: TestData.versionPrefix + Data([0xF4, 0x00, 0x00, 0x00]))
        let valid = TestData.frame(command: "ping", payload: TestData.ping)

        handler.handle(bytes: malformed + valid)

        XCTAssertEqual(delegate.caughtErrors.count, 1)
        guard case BitcoinCoreErrors.NetworkMessageParsing.invalidPayload = delegate.caughtErrors[0] else {
            return XCTFail("Unexpected error \(delegate.caughtErrors[0])")
        }
        XCTAssertTrue(delegate.receivedMessages.isEmpty)
        XCTAssertEqual(handler.bufferedBytesCount, 0)
    }

    func testFailedHandlerDropsAllFurtherInput() {
        let delegate = FakeDelegate()
        let handler = PeerMessageHandler(networkMessageParser: TestData.parser())
        handler.delegate = delegate

        let malformed = TestData.frame(command: "version", payload: TestData.versionPrefix + Data([0xF4, 0x00, 0x00, 0x00]))
        handler.handle(bytes: malformed)
        XCTAssertEqual(delegate.caughtErrors.count, 1)
        XCTAssertTrue(handler.isFailed)

        // further garbage, another malformed message and a valid message on the same handler
        handler.handle(bytes: Data(repeating: 0xEE, count: 40))
        handler.handle(bytes: malformed)
        handler.handle(bytes: TestData.frame(command: "ping", payload: TestData.ping))

        XCTAssertEqual(delegate.caughtErrors.count, 1)
        XCTAssertTrue(delegate.receivedMessages.isEmpty)
        XCTAssertEqual(handler.bufferedBytesCount, 0)
    }

    func testFreshHandlerParsesValidMessageAfterFailure() {
        let failedDelegate = FakeDelegate()
        let failedHandler = PeerMessageHandler(networkMessageParser: TestData.parser())
        failedHandler.delegate = failedDelegate
        failedHandler.handle(bytes: TestData.frame(command: "ping", payload: TestData.ping, magic: 0xDEAD_BEEF))
        XCTAssertEqual(failedDelegate.caughtErrors.count, 1)

        // A new connection gets a new handler
        let delegate = FakeDelegate()
        let handler = PeerMessageHandler(networkMessageParser: TestData.parser())
        handler.delegate = delegate

        handler.handle(bytes: TestData.frame(command: "ping", payload: TestData.ping))

        XCTAssertTrue(delegate.caughtErrors.isEmpty)
        XCTAssertEqual(delegate.receivedMessages.count, 1)
        XCTAssertEqual((delegate.receivedMessages.first as? PingMessage)?.nonce, 0x0102_0304_0506_0708)
        XCTAssertEqual(handler.bufferedBytesCount, 0)
    }

    func testMessageSplitAcrossReadsIsBufferedUntilComplete() {
        let delegate = FakeDelegate()
        let handler = PeerMessageHandler(networkMessageParser: TestData.parser())
        handler.delegate = delegate

        let message = TestData.frame(command: "version", payload: TestData.version)
        handler.handle(bytes: message.prefix(30))

        XCTAssertTrue(delegate.caughtErrors.isEmpty)
        XCTAssertTrue(delegate.receivedMessages.isEmpty)
        XCTAssertEqual(handler.bufferedBytesCount, 30)

        handler.handle(bytes: message.dropFirst(30))

        XCTAssertTrue(delegate.caughtErrors.isEmpty)
        XCTAssertEqual(delegate.receivedMessages.count, 1)
        XCTAssertTrue(delegate.receivedMessages.first is VersionMessage)
        XCTAssertEqual(handler.bufferedBytesCount, 0)
    }

    func testUnknownMessagesAreSkippedAndFollowingMessagesDelivered() {
        let delegate = FakeDelegate()
        let handler = PeerMessageHandler(networkMessageParser: TestData.parser())
        handler.delegate = delegate

        let unknown = TestData.frame(command: "sendcmpct", payload: Data([0x00, 0x01]))
        let ping = TestData.frame(command: "ping", payload: TestData.ping)

        handler.handle(bytes: unknown + ping)

        XCTAssertTrue(delegate.caughtErrors.isEmpty)
        XCTAssertEqual(delegate.receivedMessages.count, 1)
        XCTAssertTrue(delegate.receivedMessages.first is PingMessage)
    }
}
