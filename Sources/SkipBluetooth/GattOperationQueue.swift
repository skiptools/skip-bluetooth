// Copyright 2025–2026 Skip
#if !SKIP_BRIDGE
import Foundation

/// Runs asynchronous operations strictly one at a time, in the order they were enqueued.
///
/// Android only allows a single outstanding GATT operation (read, write, descriptor write, service discovery)
/// per connection: starting a second one before the callback for the first has arrived fails or is silently
/// dropped. `CoreBluetooth` hides that, so `CBPeripheral` funnels every operation through one of these queues.
final class GattOperationQueue {
    private struct Operation {
        let isMTU: Bool
        /// Starts the operation, returning `false` if the system refused to start it.
        let start: () -> Bool
        /// Called instead of waiting for a completion callback when `start` returned `false`.
        let didFailToStart: () -> Void
    }

    // Identify the in-flight operation without retaining its start closure.
    private final class InFlight {
        let isMTU: Bool
        init(isMTU: Bool) { self.isMTU = isMTU }
    }

    private let lock = NSLock()
    private var pending: [Operation] = []
    private var running: InFlight?
    private var requestedMTU = false
    private let scheduleMTUTimeout: (@escaping () -> Void) -> Void

    init(scheduleMTUTimeout: @escaping (@escaping () -> Void) -> Void = { finish in
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { finish() }
    }) {
        self.scheduleMTUTimeout = scheduleMTUTimeout
    }

    /// Enqueues an operation. It is started immediately when nothing else is in flight.
    func enqueue(isMTU: Bool = false, start: @escaping () -> Bool, didFailToStart: @escaping () -> Void) {
        lock.lock()
        pending.append(Operation(isMTU: isMTU, start: start, didFailToStart: didFailToStart))
        lock.unlock()
        startNext()
    }

    /// Retry on the next discovery if Android refused to start the exchange.
    func requestMTUIfNeeded(_ request: @escaping () -> Bool) {
        enqueue(isMTU: true, start: request, didFailToStart: { })
    }

    /// Ignore unsolicited MTU changes, including ones during a read or write.
    func operationDidFinish(isMTU: Bool = false) {
        finish(isMTU: isMTU, expected: nil)
    }

    private func finish(isMTU: Bool, expected: InFlight?) {
        lock.lock()
        guard let current = running, current.isMTU == isMTU, expected == nil || current === expected else {
            lock.unlock()
            return
        }
        // The callback may race the return from requestMtu.
        if isMTU { requestedMTU = true }
        running = nil
        lock.unlock()
        startNext()
    }

    /// Drops every queued operation and forgets the in-flight one, e.g. when the connection is lost.
    func removeAll() {
        lock.lock()
        pending.removeAll()
        requestedMTU = false
        running = nil
        lock.unlock()
    }

    private func startNext() {
        while true {
            lock.lock()
            if running != nil || pending.isEmpty {
                lock.unlock()
                return
            }
            let operation = pending.removeFirst()
            if operation.isMTU && requestedMTU {
                lock.unlock()
                continue
            }
            let current = InFlight(isMTU: operation.isMTU)
            running = current
            lock.unlock()

            let started = operation.start()
            lock.lock()
            guard running === current else {
                // A synchronous completion or disconnect already advanced the queue.
                lock.unlock()
                return
            }
            if started {
                if operation.isMTU { requestedMTU = true }
                lock.unlock()
                if operation.isMTU {
                    // Some stacks never call onMtuChanged. A stale timer must
                    // not release another operation, even after a reconnect.
                    scheduleMTUTimeout { [weak self] in
                        self?.finish(isMTU: true, expected: current)
                    }
                }
                return
            }
            running = nil
            lock.unlock()
            operation.didFailToStart()
        }
    }
}

#endif
