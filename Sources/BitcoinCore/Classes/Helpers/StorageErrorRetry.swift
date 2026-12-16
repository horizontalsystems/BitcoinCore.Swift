import Foundation

/// Schedules a delayed retry after a local storage error, doubling the delay while the error persists,
/// so a lasting failure (e.g. a full disk) does not spin.
/// Not thread-safe: every call must be made on `queue`, the queue the retry action runs on.
class StorageErrorRetry {
    private static let initialDelay: TimeInterval = 2
    private static let maxDelay: TimeInterval = 120

    private let queue: DispatchQueue
    private var consecutiveFailures = 0
    private var retryScheduled = false

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    func reset() {
        consecutiveFailures = 0
    }

    func schedule(_ action: @escaping () -> Void) {
        consecutiveFailures += 1

        guard !retryScheduled else {
            return
        }

        retryScheduled = true

        let exponent = Double(min(consecutiveFailures - 1, 10))
        let delay = min(Self.initialDelay * pow(2, exponent), Self.maxDelay)

        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else {
                return
            }

            retryScheduled = false
            action()
        }
    }
}
