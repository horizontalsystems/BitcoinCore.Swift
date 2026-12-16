import Foundation

class BloomFilterManager {
    class BloomFilterExpired: Error {}

    // Guards `providers`, `_bloomFilter` and the generation counters. Regeneration runs on the processor queue, the user's thread and
    // `WatchedTransactionManager.add`; the filter is read on event loops.
    private let lock = NSLock()
    private var providers = [IBloomFilterProvider]()
    private var _bloomFilter: BloomFilter?
    private var lastStartedGeneration = 0
    private var storedGeneration = 0

    // Delivers `bloomFilterUpdated` in order (synchronously); each block sends the filter stored when it runs, so the last one delivered is the newest
    private let deliveryQueue = DispatchQueue(label: "io.horizontalsystems.bitcoin-core.bloom-filter-manager", qos: .userInitiated)
    private let factory: IFactory
    weak var delegate: IBloomFilterManagerDelegate?

    var bloomFilter: BloomFilter? {
        lock.locked { _bloomFilter }
    }

    init(factory: IFactory) {
        self.factory = factory
    }
}

extension BloomFilterManager: IBloomFilterManager {
    func add(provider: IBloomFilterProvider) {
        provider.bloomFilterManager = self
        lock.locked { providers.append(provider) }
    }

    func regenerateBloomFilter() throws {
        // Providers are asked outside the lock (they read storage or take their own locks)
        let (providers, generation) = lock.locked { () -> ([IBloomFilterProvider], Int) in
            lastStartedGeneration += 1
            return (self.providers, lastStartedGeneration)
        }

        var elements = [Data]()

        for provider in providers {
            try elements.append(contentsOf: provider.filterElements())
        }

        guard !elements.isEmpty else {
            return
        }

        let newBloomFilter = factory.bloomFilter(withElements: elements)

        // A regeneration that started earlier but finishes later must not replace a newer filter
        let stored = lock.locked { () -> Bool in
            guard generation > storedGeneration else {
                return false
            }

            storedGeneration = generation
            _bloomFilter = newBloomFilter
            return true
        }

        guard stored else {
            return
        }

        // Synchronous, so the filterload is queued to the peers before regenerateBloomFilter() returns. No caller holds a lock
        // or runs on deliveryQueue, and the delegate only sends to peers, so this cannot re-enter.
        deliveryQueue.sync {
            // the filter stored now, which may be newer than the one this regeneration built
            guard let currentBloomFilter = bloomFilter else {
                return
            }

            delegate?.bloomFilterUpdated(bloomFilter: currentBloomFilter)
        }
    }
}
