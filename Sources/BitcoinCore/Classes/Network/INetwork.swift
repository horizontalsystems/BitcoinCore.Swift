import Foundation

public extension INetwork {
    var protocolVersion: Int32 { 70015 }
    var maxBlockSize: UInt32 { 1_000_000 }
    /// Upper bound for a single P2P message payload; larger declared lengths are rejected and the peer is disconnected.
    /// Bitcoin Core's `MAX_PROTOCOL_MESSAGE_LENGTH`.
    var maxPayloadSize: Int { 4_000_000 }
    var serviceFullNode: UInt64 { 1 }

    var bip44Checkpoint: Checkpoint {
        get throws {
            try Checkpoint(bundleName: bundleName, network: String(describing: type(of: self)), blockType: .bip44)
        }
    }

    var lastCheckpoint: Checkpoint {
        get throws {
            try Checkpoint(bundleName: bundleName, network: String(describing: type(of: self)), blockType: .last)
        }
    }
}
