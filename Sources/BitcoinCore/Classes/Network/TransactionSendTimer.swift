import Foundation

class TransactionSendTimer {
    let interval: TimeInterval

    weak var delegate: ITransactionSendTimerDelegate?

    // `started` is set synchronously, so two quick calls cannot start two run loops. `generation` lets a block scheduled by an
    // earlier start notice that `stop()` (and maybe a new start) happened before it ran.
    private let lock = NSLock()
    private var started = false
    private var generation = 0
    private var runLoop: RunLoop?
    private var timer: Timer?

    init(interval: TimeInterval) {
        self.interval = interval
    }

    deinit {
        // the run loop thread no longer keeps this object alive, so stop it when the object goes away
        stop()
    }
}

extension TransactionSendTimer: ITransactionSendTimer {
    func startIfNotRunning() {
        let startGeneration = lock.locked { () -> Int? in
            guard !started else {
                return nil
            }

            started = true
            generation += 1
            return generation
        }

        guard let startGeneration else {
            return
        }

        DispatchQueue.global(qos: .background).async { [weak self] in
            guard let interval = self?.interval else {
                return
            }

            let timer = Timer(timeInterval: interval, repeats: true, block: { [weak self] _ in self?.delegate?.timePassed() })

            guard self?.install(timer: timer, startGeneration: startGeneration) ?? false else {
                return
            }

            RunLoop.current.add(timer, forMode: .common)
            RunLoop.current.run()
        }
    }

    /// Stores the run loop and timer if no `stop()` (or newer start) happened since `startGeneration`; called on the timer's thread
    private func install(timer: Timer, startGeneration: Int) -> Bool {
        lock.locked { () -> Bool in
            guard started, generation == startGeneration else {
                return false
            }

            runLoop = .current
            self.timer = timer
            return true
        }
    }

    func stop() {
        let (runLoop, timer) = lock.locked { () -> (RunLoop?, Timer?) in
            started = false
            let current = (self.runLoop, self.timer)
            self.runLoop = nil
            self.timer = nil
            return current
        }

        timer?.invalidate()

        if let runLoop {
            CFRunLoopStop(runLoop.getCFRunLoop())
        }
    }
}
