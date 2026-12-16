import Foundation

class PeerManager: IPeerManager {
    private let lock = NSLock()
    private var peers: [IPeer] = []

    private var peersSnapshot: [IPeer] {
        lock.locked { peers }
    }

    var totalPeersCount: Int {
        lock.locked { peers.count }
    }

    var connected: [IPeer] {
        peersSnapshot.filter(\.connected)
    }

    var sorted: [IPeer] {
        connected.sorted(by: { $0.connectionTime < $1.connectionTime })
    }

    var readyPeers: [IPeer] {
        peersSnapshot.filter { $0.connected && $0.ready }
    }

    func add(peer: IPeer) {
        lock.locked { peers.append(peer) }
    }

    func peerDisconnected(peer: IPeer) {
        lock.locked {
            if let index = peers.firstIndex(where: { $0.equalTo(peer) }) {
                peers.remove(at: index)
            }
        }
    }

    func disconnectAll() {
        for peer in peersSnapshot {
            peer.disconnect(error: nil)
        }
    }
}
