import Foundation
import NIO

protocol PeerMessageHandlerDelegate: AnyObject {
    func onChannelActive()
    func onChannelInactive()
    func onChannelRead()
    func onMessageReceived(message: IMessage)
    func onErrorCaught(error: Error)
}

class PeerMessageHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private var bufferSize = 4096
    private var packets: Data = .init()
    // Set on the first parse error; all later input on this handler is dropped
    private var failed = false
    // Set when the channel becomes inactive; buffered messages are no longer delivered
    private var closed = false

    private let networkMessageParser: INetworkMessageParser

    weak var delegate: PeerMessageHandlerDelegate?

    init(networkMessageParser: INetworkMessageParser) {
        self.networkMessageParser = networkMessageParser
    }

    func channelActive(context _: ChannelHandlerContext) {
        delegate?.onChannelActive()
    }

    func channelInactive(context _: ChannelHandlerContext) {
        closed = true
        packets = Data()
        delegate?.onChannelInactive()
    }

    var bufferedBytesCount: Int {
        packets.count
    }

    var isFailed: Bool {
        failed
    }

    func channelRead(context _: ChannelHandlerContext, data: NIOAny) {
        delegate?.onChannelRead()

        var buffer = unwrapInboundIn(data)
        if let bytes = buffer.readData(length: buffer.readableBytes) {
            handle(bytes: bytes)
        }
    }

    func handle(bytes: Data) {
        guard !failed, !closed else {
            return // the stream can't be re-synchronized after malformed data, or the channel is closed
        }

        packets += bytes

        while !closed, packets.count >= NetworkMessage.minimumLength {
            let networkMessage: NetworkMessage

            do {
                guard let parsed = try networkMessageParser.parse(data: packets) else {
                    break // incomplete message, wait for more bytes
                }
                networkMessage = parsed
            } catch {
                // Malformed data from the peer: drop everything, ignore any further input and let the connection disconnect the peer.
                packets = Data()
                failed = true
                delegate?.onErrorCaught(error: error)
                return
            }

            packets = Data(packets.dropFirst(NetworkMessage.minimumLength + Int(networkMessage.length)))
            let message = networkMessage.message

            guard !(message is UnknownMessage) else {
                continue
            }

            delegate?.onMessageReceived(message: message)
        }
    }

    func errorCaught(context _: ChannelHandlerContext, error: Error) {
        delegate?.onErrorCaught(error: error)
    }
}
