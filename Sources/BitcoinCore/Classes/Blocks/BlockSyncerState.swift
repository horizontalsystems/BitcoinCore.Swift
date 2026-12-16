import Foundation

/// Shared by BlockSyncer and TransactionSyncer: either can find the bloom filter stale.
class BlockSyncerState {
    private let lock = NSLock()
    private var _iterationHasPartialBlocks: Bool = false
    /// Bumped each time the flag is set, so a clear started earlier does not undo a newer set.
    private var partialGeneration = 0

    var iterationHasPartialBlocks: Bool {
        lock.locked { _iterationHasPartialBlocks }
    }

    /// The token to pass to `clearPartialBlocks(ifUnchangedSince:)`.
    var partialBlocksGeneration: Int {
        lock.locked { partialGeneration }
    }

    func iteration(hasPartialBlocks state: Bool) {
        lock.locked {
            _iterationHasPartialBlocks = state

            if state {
                partialGeneration += 1
            }
        }
    }

    /// Clears the flag only if nothing set it after `generation` was read.
    func clearPartialBlocks(ifUnchangedSince generation: Int) {
        lock.locked {
            if partialGeneration == generation {
                _iterationHasPartialBlocks = false
            }
        }
    }
}
