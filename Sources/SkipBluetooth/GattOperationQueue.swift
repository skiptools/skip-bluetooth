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

    private let lock = NSLock()
    private var pending: [Operation] = []
    private var isRunning = false
    private var requestedMTU = false
    private var waitingForMTU = false

    init() {
    }

    /// Enqueues an operation. It is started immediately when nothing else is in flight.
    func enqueue(isMTU: Bool = false, start: @escaping () -> Bool, didFailToStart: @escaping () -> Void) {
        lock.lock()
        if isMTU {
            if requestedMTU {
                lock.unlock()
                return
            }
            requestedMTU = true
        }
        pending.append(Operation(isMTU: isMTU, start: start, didFailToStart: didFailToStart))
        lock.unlock()
        startNext()
    }

    /// Only the first discovery on a connection needs an MTU exchange.
    func requestMTUIfNeeded(_ request: @escaping () -> Bool) {
        enqueue(isMTU: true, start: request, didFailToStart: { })
    }

    /// Ignore unsolicited MTU changes, including ones during a read or write.
    func operationDidFinish(isMTU: Bool = false) {
        lock.lock()
        if waitingForMTU != isMTU {
            lock.unlock()
            return
        }
        waitingForMTU = false
        isRunning = false
        lock.unlock()
        startNext()
    }

    /// Drops every queued operation and forgets the in-flight one, e.g. when the connection is lost.
    func removeAll() {
        lock.lock()
        pending.removeAll()
        requestedMTU = false
        waitingForMTU = false
        isRunning = false
        lock.unlock()
    }

    private func startNext() {
        while true {
            lock.lock()
            if isRunning || pending.isEmpty {
                lock.unlock()
                return
            }
            let operation = pending.removeFirst()
            waitingForMTU = operation.isMTU
            isRunning = true
            lock.unlock()

            if operation.start() {
                return
            }

            lock.lock()
            waitingForMTU = false
            isRunning = false
            lock.unlock()
            operation.didFailToStart()
        }
    }
}

#endif
