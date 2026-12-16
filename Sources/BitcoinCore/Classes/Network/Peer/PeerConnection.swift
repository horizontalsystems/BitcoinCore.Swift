import Foundation
import HdWalletKit
import HsToolKit
import NIO
import NIOFoundationCompat

class PeerConnection: NSObject {
    enum PeerConnectionError: Error {
        case connectionClosedWithUnknownError
        case connectionClosedByPeer
    }

    let host: String
    let port: Int

    weak var delegate: PeerConnectionDelegate?

    private let networkMessageParser: INetworkMessageParser
    private let networkMessageSerializer: INetworkMessageSerializer
    private let logger: Logger?
    private let group: MultiThreadedEventLoopGroup

    // `channel` and `waitingForDisconnect` are read and written from event loops and the callers' queues; every access goes through `lock`
    private let lock = NSLock()
    private var channel: Channel?
    private var waitingForDisconnect: Bool = false

    private var isDisconnecting: Bool {
        lock.locked { waitingForDisconnect }
    }

    private let interval = TimeAmount.seconds(1)

    var logName: String {
        let index = Int(host.hash.magnitude % UInt(WordList.english.count))
        return "[\(WordList.english[index])]".uppercased()
    }

    private var bootstrap: ClientBootstrap {
        ClientBootstrap(group: group)
            .channelOption(ChannelOptions.socket(SocketOptionLevel(SOL_SOCKET), SO_REUSEADDR), value: 1)
            .channelInitializer { [weak self] channel in
                self?.initializeChannel(channel: channel) ?? channel.eventLoop.makeSucceededVoidFuture()
            }
    }

    init(host: String, port: Int, networkMessageParser: INetworkMessageParser, networkMessageSerializer: INetworkMessageSerializer,
         eventLoopGroup: MultiThreadedEventLoopGroup, logger: Logger? = nil)
    {
        self.host = host
        self.port = port
        self.networkMessageParser = networkMessageParser
        self.networkMessageSerializer = networkMessageSerializer
        group = eventLoopGroup
        self.logger = logger
    }

    deinit {
        disconnect()
    }

    private func log(_ message: @autoclosure () -> Any, level: Logger.Level = .debug) {
        logger?.log(level: level, message: message(), context: [logName])
    }

    private func initializeChannel(channel: Channel) -> EventLoopFuture<Void> {
        let handler = PeerMessageHandler(networkMessageParser: networkMessageParser)
        handler.delegate = self

        return channel.pipeline.addHandler(handler)
    }

    private func onConnected(channel: Channel) {
        // The check and the store are one critical section, so a concurrent `disconnect` either sees this channel and closes it,
        // or has already set the flag and the channel is closed here
        let accepted = lock.locked { () -> Bool in
            guard !waitingForDisconnect else {
                return false
            }

            self.channel = channel
            return true
        }

        // `disconnect` was called while connecting: release the socket instead of keeping a channel nobody owns
        guard accepted else {
            channel.close(promise: nil)
            return
        }

        channel.eventLoop.scheduleRepeatedTask(initialDelay: .zero, delay: interval, notifying: nil) { [weak self] task in
            guard !(self?.isDisconnecting ?? true) else {
                task.cancel()
                return
            }

            self?.delegate?.connectionTimePeriodPassed()
        }
    }

    private func onConnectFailure(error: Error) {
        disconnect(error: error)
    }
}

extension PeerConnection: IPeerConnection {
    func connect() {
        let connectFuture = bootstrap.connect(host: host, port: port)

        connectFuture.whenSuccess { [weak self] channel in
            guard let self else {
                channel.close(promise: nil)
                return
            }
            self.onConnected(channel: channel)
        }

        connectFuture.whenFailure { [weak self] error in
            self?.onConnectFailure(error: error)
        }
    }

    func disconnect(error: Error? = nil) {
        // Set the flag and take the channel in one critical section, so only one caller proceeds and the delegate is told once.
        // Set before closing: on the event loop `close` runs inline and `channelInactive` calls back into `onChannelInactive`,
        // which must see the flag and not disconnect a second time
        let (proceed, channel) = lock.locked { () -> (Bool, Channel?) in
            guard !waitingForDisconnect else {
                return (false, nil)
            }

            waitingForDisconnect = true
            let channel = self.channel
            self.channel = nil
            return (true, channel)
        }

        guard proceed else {
            return
        }

        // `close` and the delegate run outside the lock
        channel?.close(promise: nil)
        delegate?.connectionDidDisconnect(withError: error)
    }

    func send(message: IMessage) {
        log("-> \(type(of: message)): \(message.description)")
        do {
            let data = try networkMessageSerializer.serialize(message: message)
            guard !data.isEmpty, let channel = lock.locked({ self.channel }) else {
                return
            }

            var buffer = channel.allocator.buffer(capacity: data.count)
            buffer.writeBytes(data)

            _ = channel.writeAndFlush(buffer)
        } catch {
            log("Connection can't send message \(message) with error \(error)", level: .error) // todo catch error when try send message not registered in serializers
        }
    }
}

extension PeerConnection: PeerMessageHandlerDelegate {
    func onChannelActive() {
        delegate?.connectionReadyForWrite()
    }

    func onChannelInactive() {
        if !isDisconnecting {
            disconnect(error: PeerConnectionError.connectionClosedWithUnknownError)
        }
    }

    func onChannelRead() {
        guard !isDisconnecting else {
            return
        }
        delegate?.connectionAlive()
    }

    func onMessageReceived(message: IMessage) {
        // Messages still buffered in the handler are dropped once the peer is disconnected
        guard !isDisconnecting else {
            return
        }
        log("<- \(type(of: message)): \(message.description)")
        delegate?.connection(didReceiveMessage: message)
    }

    func onErrorCaught(error: Error) {
        log("Error received: \(error)")
        disconnect(error: error)
    }
}

protocol PeerConnectionDelegate: AnyObject {
    func connectionAlive()
    func connectionTimePeriodPassed()
    func connectionReadyForWrite()
    func connectionDidDisconnect(withError error: Error?)
    func connection(didReceiveMessage message: IMessage)
}
