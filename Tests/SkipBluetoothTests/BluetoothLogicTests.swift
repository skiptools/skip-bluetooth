// Copyright 2025–2026 Skip
import XCTest
import Foundation
#if !SKIP
import CoreBluetooth
#endif
@testable import SkipBluetooth

final class BluetoothLogicTests: XCTestCase {
    // MARK: UUIDs

    func testShortUUIDIsExpandedIntoBaseUUID() throws {
        XCTAssertEqual("0000180D-0000-1000-8000-00805F9B34FB", expandBluetoothUUIDString("180D"))
        XCTAssertEqual("0000180D-0000-1000-8000-00805F9B34FB", expandBluetoothUUIDString("180d"))
    }

    func testIntermediateUUIDIsExpandedIntoBaseUUID() throws {
        XCTAssertEqual("12345678-0000-1000-8000-00805F9B34FB", expandBluetoothUUIDString("12345678"))
    }

    func testInvalidShortUUIDIsNotExpanded() throws {
        XCTAssertNil(expandBluetoothUUIDString(""))
        XCTAssertNil(expandBluetoothUUIDString("180"))
        XCTAssertNil(expandBluetoothUUIDString("18000"))
        XCTAssertNil(expandBluetoothUUIDString("180G"))
        XCTAssertNil(expandBluetoothUUIDString("0000180D-0000-1000-8000-00805F9B34FB"))
    }

    func testBaseUUIDIsShortened() throws {
        XCTAssertEqual("180D", shortenBluetoothUUIDString("0000180D-0000-1000-8000-00805F9B34FB"))
        XCTAssertEqual("180D", shortenBluetoothUUIDString("0000180d-0000-1000-8000-00805f9b34fb"))
        XCTAssertEqual("12345678", shortenBluetoothUUIDString("12345678-0000-1000-8000-00805F9B34FB"))
    }

    func testCustomUUIDIsNotShortened() throws {
        XCTAssertEqual("CE060030-43E5-11E4-916C-0800200C9A66", shortenBluetoothUUIDString("ce060030-43e5-11e4-916c-0800200c9a66"))
    }

    func testCBUUIDFromShortString() throws {
        let heartRate = CBUUID(string: "180D")
        XCTAssertEqual("180D", heartRate.uuidString)
        XCTAssertEqual(heartRate, CBUUID(string: "0000180D-0000-1000-8000-00805F9B34FB"))
        XCTAssertEqual(heartRate, CBUUID(string: "180D"))
        XCTAssertNotEqual(heartRate, CBUUID(string: "180F"))
    }

    func testServiceDataLookupWithEquivalentUUID() {
        let full = CBUUID(string: "0000180D-0000-1000-8000-00805F9B34FB")
        let payload = Data([UInt8(42)])
        let serviceData = [full: payload]
        XCTAssertEqual(payload, serviceData[CBUUID(string: "180D")])
        XCTAssertNil(serviceData[CBUUID(string: "180F")])
    }

    func testCBUUIDFromFullString() throws {
        let custom = CBUUID(string: "CE060030-43E5-11E4-916C-0800200C9A66")
        XCTAssertEqual("CE060030-43E5-11E4-916C-0800200C9A66", custom.uuidString)
    }

    // MARK: Advertisement recovery

    private func packet(_ bytes: [Int]) -> Data {
        let values: [UInt8] = bytes.map { UInt8($0) }
        return Data(values)
    }

    func testRecoverFieldsAcrossMalformedManufacturerData() {
        let raw = packet([4, 9, 65, 66, 67, 2, 255, 0, 5, 3, 238, 0, 13, 24, 2, 8, 88])
        let recovered = RecoveredAdvertisement(raw)
        XCTAssertEqual("ABC", recovered.name)
        XCTAssertEqual(2, recovered.services.count)
        XCTAssertEqual("000000EE-0000-1000-8000-00805F9B34FB", recovered.services.first?.uuidString.uppercased())
        XCTAssertEqual("0000180D-0000-1000-8000-00805F9B34FB", recovered.services.last?.uuidString.uppercased())
    }

    func testRepeatedServicesAcrossAdvertisementAndScanResponseKeepFirstSeenOrder() {
        let raw = packet([5, 2, 238, 0, 13, 24, 7, 3, 13, 24, 15, 24, 238, 0])
        let services = RecoveredAdvertisement(raw).services
        XCTAssertEqual(["00EE", "180D", "180F"], services.map { shortenBluetoothUUIDString($0.uuidString) })
    }

    func testIgnoreTruncationPaddingAndIncompleteUUIDs() {
        XCTAssertNil(RecoveredAdvertisement(packet([5, 9, 65])).name)
        XCTAssertNil(RecoveredAdvertisement(packet([0, 2, 9, 65])).name)
        XCTAssertTrue(RecoveredAdvertisement(packet([2, 2, 255])).services.isEmpty)
        XCTAssertEqual("A", RecoveredAdvertisement(packet([2, 8, 65, 255])).name)
    }

    // MARK: Operation queue

    func testQueueStartsFirstOperationImmediately() throws {
        let queue = GattOperationQueue()
        var started: [Int] = []
        queue.enqueue(start: { started.append(1); return true }, didFailToStart: { })
        XCTAssertEqual([1], started)
    }

    func testQueueWaitsForCompletionBeforeStartingNext() throws {
        let queue = GattOperationQueue()
        var started: [Int] = []
        queue.enqueue(start: { started.append(1); return true }, didFailToStart: { })
        queue.enqueue(start: { started.append(2); return true }, didFailToStart: { })
        queue.enqueue(start: { started.append(3); return true }, didFailToStart: { })
        XCTAssertEqual([1], started)

        queue.operationDidFinish()
        XCTAssertEqual([1, 2], started)

        queue.operationDidFinish()
        XCTAssertEqual([1, 2, 3], started)

        // nothing is left to start
        queue.operationDidFinish()
        XCTAssertEqual([1, 2, 3], started)
    }

    func testQueueSkipsOperationsThatFailToStart() throws {
        let queue = GattOperationQueue()
        var started: [Int] = []
        var failed: [Int] = []
        queue.enqueue(start: { started.append(1); return true }, didFailToStart: { failed.append(1) })
        queue.enqueue(start: { started.append(2); return false }, didFailToStart: { failed.append(2) })
        queue.enqueue(start: { started.append(3); return true }, didFailToStart: { failed.append(3) })

        queue.operationDidFinish()
        // The second one was refused, so the third one runs without waiting for a callback of the second
        XCTAssertEqual([1, 2, 3], started)
        XCTAssertEqual([2], failed)
    }

    func testQueueOperationThatFailsToStartDoesNotBlockLaterOperations() throws {
        let queue = GattOperationQueue()
        var started: [Int] = []
        queue.enqueue(start: { started.append(1); return false }, didFailToStart: { })
        queue.enqueue(start: { started.append(2); return true }, didFailToStart: { })
        XCTAssertEqual([1, 2], started)
    }

    func testQueueRemoveAllDropsPendingOperationsAndAllowsNewOnes() throws {
        let queue = GattOperationQueue()
        var started: [Int] = []
        queue.enqueue(start: { started.append(1); return true }, didFailToStart: { })
        queue.enqueue(start: { started.append(2); return true }, didFailToStart: { })
        queue.removeAll()
        queue.operationDidFinish()
        XCTAssertEqual([1], started)

        // after a reconnect the queue works again
        queue.enqueue(start: { started.append(3); return true }, didFailToStart: { })
        XCTAssertEqual([1, 3], started)
    }

    func testMTUExchangeOnlyReleasesItsOwnOperation() {
        let queue = GattOperationQueue()
        var started: [Int] = []
        queue.enqueue(start: { started.append(1); return true }, didFailToStart: { })
        queue.requestMTUIfNeeded { started.append(2); return true }
        queue.enqueue(start: { started.append(3); return true }, didFailToStart: { })
        queue.requestMTUIfNeeded { started.append(4); return true }
        queue.enqueue(start: { started.append(5); return true }, didFailToStart: { })
        queue.operationDidFinish(isMTU: true)
        XCTAssertEqual([1], started)
        queue.operationDidFinish()
        XCTAssertEqual([1, 2], started)
        queue.operationDidFinish(isMTU: true)
        queue.operationDidFinish(isMTU: true)
        XCTAssertEqual([1, 2, 3], started)
        queue.operationDidFinish()
        XCTAssertEqual([1, 2, 3, 5], started)
    }

    func testMTURefusalAndReconnect() {
        let queue = GattOperationQueue()
        var started: [Int] = []
        queue.requestMTUIfNeeded { started.append(1); return false }
        queue.enqueue(start: { started.append(2); return true }, didFailToStart: { })
        queue.enqueue(start: { started.append(3); return true }, didFailToStart: { })
        queue.operationDidFinish(isMTU: true)
        XCTAssertEqual([1, 2], started)
        queue.removeAll()
        queue.requestMTUIfNeeded { started.append(4); return true }
        XCTAssertEqual([1, 2, 4], started)
    }

    func testRefusedMTUCanBeRetriedByQueuedDiscovery() {
        var timers: [() -> Void] = []
        let queue = GattOperationQueue(scheduleMTUTimeout: { timers.append($0) })
        var started: [Int] = []
        queue.enqueue(start: { true }, didFailToStart: { })
        queue.requestMTUIfNeeded { started.append(1); return false }
        queue.enqueue(start: { started.append(2); return true }, didFailToStart: { })
        queue.requestMTUIfNeeded { started.append(3); return true }
        queue.operationDidFinish()
        XCTAssertEqual([1, 2], started)
        XCTAssertTrue(timers.isEmpty)
        queue.operationDidFinish()
        XCTAssertEqual([1, 2, 3], started)
        XCTAssertEqual(1, timers.count)
    }

    func testMissingMTUCallbackReleasesDiscoveryAndLateCallbackDoesNotFinishIt() throws {
        var timers: [() -> Void] = []
        let queue = GattOperationQueue(scheduleMTUTimeout: { timers.append($0) })
        var started: [Int] = []
        queue.requestMTUIfNeeded { true }
        queue.enqueue(start: { started.append(1); return true }, didFailToStart: { })
        queue.requestMTUIfNeeded { started.append(2); return true }
        queue.enqueue(start: { started.append(3); return true }, didFailToStart: { })
        XCTAssertTrue(started.isEmpty)
        let timeout = try XCTUnwrap(timers.first)
        timeout()
        XCTAssertEqual([1], started)
        queue.operationDidFinish(isMTU: true)
        XCTAssertEqual([1], started)
        queue.operationDidFinish()
        XCTAssertEqual([1, 3], started)
    }

    func testOldMTUTimeoutCannotReleaseNewConnection() throws {
        var timers: [() -> Void] = []
        let queue = GattOperationQueue(scheduleMTUTimeout: { timers.append($0) })
        var discovered = false
        queue.requestMTUIfNeeded { true }
        let previousTimeout = try XCTUnwrap(timers.first)
        queue.removeAll()
        queue.requestMTUIfNeeded { true }
        queue.enqueue(start: { discovered = true; return true }, didFailToStart: { })
        previousTimeout()
        XCTAssertFalse(discovered)
        queue.operationDidFinish(isMTU: true)
        XCTAssertTrue(discovered)
    }
}
