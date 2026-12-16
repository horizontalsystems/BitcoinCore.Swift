import Foundation
import HsToolKit

class PeerAddressManager {
    weak var delegate: IPeerAddressManagerDelegate?

    private let storage: IStorage
    private let dnsSeeds: [String]
    private var peerDiscovery: IPeerDiscovery
    private let state: PeerAddressManagerState
    private let logger: Logger?
    private let queue = DispatchQueue(label: "io.horizontalsystems.bitcoin-core.peer-address-manager", qos: .background)

    init(storage: IStorage, dnsSeeds: [String], peerDiscovery: IPeerDiscovery, state: PeerAddressManagerState = PeerAddressManagerState(), logger: Logger? = nil) {
        self.storage = storage
        self.dnsSeeds = dnsSeeds
        self.peerDiscovery = peerDiscovery
        self.state = state
        self.logger = logger
    }
}

extension PeerAddressManager: IPeerAddressManager {
    var ip: String? {
        // pick and reserve the address in one step, so two callers cannot get the same ip
        let result: Result<String?, Error> = queue.sync {
            Result {
                guard let ip = try storage.leastScoreFastestPeerAddress(excludingIps: state.usedIps)?.ip else {
                    return nil
                }

                state.add(usedIp: ip)
                return ip
            }
        }

        let ip: String?
        switch result {
        case let .success(value):
            ip = value
        case let .failure(error):
            // no new peer this round; a DNS lookup would only lead to another failing write
            logger?.storageError(error, context: ["PeerAddressManager", "ip"])
            return nil
        }

        guard let ip else {
            peerDiscovery.lookup(dnsSeeds: dnsSeeds)
            return nil
        }

        return ip
    }

    var hasFreshIps: Bool {
        let usedIps = queue.sync { state.usedIps }

        do {
            guard let peerAddress = try storage.leastScoreFastestPeerAddress(excludingIps: usedIps) else {
                return false
            }

            return peerAddress.connectionTime == nil
        } catch {
            logger?.storageError(error, context: ["PeerAddressManager", "hasFreshIps"])
            return false
        }
    }

    func markSuccess(ip: String) {
        queue.sync {
            state.remove(usedIp: ip)
        }
    }

    func markFailed(ip: String) {
        queue.sync {
            state.remove(usedIp: ip)
            do {
                try storage.deletePeerAddress(byIp: ip)
            } catch {
                logger?.storageError(error, context: ["PeerAddressManager", "markFailed"])
            }
        }
    }

    func add(ips: [String]) {
        let newAddresses: [PeerAddress]

        do {
            newAddresses = try ips
                .filter { try !storage.peerAddressExist(address: $0) }
                .map { PeerAddress(ip: $0, score: 0) }

            guard !newAddresses.isEmpty else {
                return
            }

            logger?.debug("Adding new addresses: \(newAddresses.count)")
            try queue.sync {
                try storage.save(peerAddresses: newAddresses)
            }
        } catch {
            // the batch is skipped; the next DNS lookup offers the addresses again
            logger?.storageError(error, context: ["PeerAddressManager", "add"])
            return
        }

        delegate?.newIpsAdded()
    }

    func markConnected(peer: IPeer) {
        queue.sync {
            do {
                try storage.set(connectionTime: peer.connectionTime, toPeerAddress: peer.host)
            } catch {
                // a failed bookkeeping write must not stop the peer handshake
                logger?.storageError(error, context: ["PeerAddressManager", "markConnected"])
            }
        }
    }
}
