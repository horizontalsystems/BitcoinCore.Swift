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
        let ip: String? = queue.sync {
            guard let ip = storage.leastScoreFastestPeerAddress(excludingIps: state.usedIps)?.ip else {
                return nil
            }

            state.add(usedIp: ip)
            return ip
        }

        guard let ip else {
            peerDiscovery.lookup(dnsSeeds: dnsSeeds)
            return nil
        }

        return ip
    }

    var hasFreshIps: Bool {
        let usedIps = queue.sync { state.usedIps }

        guard let peerAddress = storage.leastScoreFastestPeerAddress(excludingIps: usedIps) else {
            return false
        }

        return peerAddress.connectionTime == nil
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
                print("Failed: \(error)")
            }
        }
    }

    func add(ips: [String]) {
        let newAddresses = ips
            .filter { !storage.peerAddressExist(address: $0) }
            .map { PeerAddress(ip: $0, score: 0) }

        guard !newAddresses.isEmpty else {
            return
        }

        logger?.debug("Adding new addresses: \(newAddresses.count)")
        queue.sync {
            storage.save(peerAddresses: newAddresses)
        }

        delegate?.newIpsAdded()
    }

    func markConnected(peer: IPeer) {
        queue.sync {
            do {
                try storage.set(connectionTime: peer.connectionTime, toPeerAddress: peer.host)
            } catch {
                // a failed bookkeeping write must not stop the peer handshake
                print("Failed: \(error)")
            }
        }
    }
}
