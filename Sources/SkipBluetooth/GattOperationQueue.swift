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
        /// Starts the operation, returning `false` if the system refused to start it.
        let start: () -> Bool
        /// Called instead of waiting for a completion callback when `start` returned `false`.
        let didFailToStart: () -> Void
    }

    private let lock = NSLock()
    private var pending: [Operation] = []
    private var isRunning = false

    init() {
    }

    /// Enqueues an operation. It is started immediately when nothing else is in flight.
    func enqueue(start: @escaping () -> Bool, didFailToStart: @escaping () -> Void) {
        lock.lock()
        pending.append(Operation(start: start, didFailToStart: didFailToStart))
        lock.unlock()
        startNext()
    }

    /// Marks the in-flight operation as finished (from its completion callback) and starts the next one.
    func operationDidFinish() {
        lock.lock()
        isRunning = false
        lock.unlock()
        startNext()
    }

    /// Drops every queued operation and forgets the in-flight one, e.g. when the connection is lost.
    func removeAll() {
        lock.lock()
        pending.removeAll()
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
            isRunning = true
            lock.unlock()

            if operation.start() {
                return
            }

            lock.lock()
            isRunning = false
            lock.unlock()
            operation.didFailToStart()
        }
    }
}

#endif
