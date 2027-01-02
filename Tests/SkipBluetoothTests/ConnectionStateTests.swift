// Copyright 2026 Skip
#if SKIP
import XCTest
import android.bluetooth.BluetoothProfile
@testable import SkipBluetooth

final class ConnectionStateTests: XCTestCase {
    private class Delegate: CBCentralManagerDelegate {
        var failures = 0
        var disconnects = 0
        var lostLinks = 0

        func centralManagerDidUpdateState(_ central: CBCentralManager) {}

        func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
            failures += 1
        }

        func centralManagerDidDisconnectPeripheral(_ central: CBCentralManager, peripheral: CBPeripheral, error: (any Error)?) {
            disconnects += 1
            if error != nil { lostLinks += 1 }
        }
    }

    func testDisconnectingDuringConnectionReportsFailure() throws {
        try checkDisconnect(connected: false, requested: false)
    }

    func testDisconnectingAfterConnectionReportsLostLink() throws {
        try checkDisconnect(connected: true, requested: false)
    }

    func testCancellingConnectionReportsCleanDisconnect() throws {
        try checkDisconnect(connected: false, requested: true)
    }

    func testAutoConnectKeepsLostLinkOpenForReconnect() throws {
        guard isRobolectric else { return }
        let central = CBCentralManager()
        let delegate = Delegate()
        central.delegate = delegate
        let adapter = try XCTUnwrap(central.adapter)
        let device = adapter.getRemoteDevice("02:11:22:33:44:56")
        let peer = CBPeripheral(device: device, name: nil, central: central)
        peer.connect(context: central.context, autoConnect: true)
        let gatt = try XCTUnwrap(peer.gatt)
        peer.gattCallback.onConnectionStateChange(gatt, 0, BluetoothProfile.STATE_CONNECTED)
        XCTAssertEqual(CBPeripheralState.connected, peer.state)

        // The link is lost: the GATT object stays open so the system can reconnect it.
        peer.gattCallback.onConnectionStateChange(gatt, 8, BluetoothProfile.STATE_DISCONNECTED)
        XCTAssertEqual(CBPeripheralState.connecting, peer.state)
        XCTAssertNotNil(peer.gatt)
        XCTAssertEqual(1, delegate.lostLinks)

        // The system reconnects.
        peer.gattCallback.onConnectionStateChange(gatt, 0, BluetoothProfile.STATE_CONNECTED)
        XCTAssertEqual(CBPeripheralState.connected, peer.state)

        // A requested disconnect still releases the connection.
        peer.disconnectRequested = true
        peer.gattCallback.onConnectionStateChange(gatt, 0, BluetoothProfile.STATE_DISCONNECTED)
        XCTAssertEqual(CBPeripheralState.disconnected, peer.state)
        XCTAssertNil(peer.gatt)
    }

    private func checkDisconnect(connected: Bool, requested: Bool) throws {
        // Never attempt to connect to the synthetic address on a real device.
        guard isRobolectric else { return }
        let central = CBCentralManager()
        let delegate = Delegate()
        central.delegate = delegate
        let adapter = try XCTUnwrap(central.adapter)
        let device = adapter.getRemoteDevice("02:11:22:33:44:55")
        let peer = CBPeripheral(device: device, name: nil, central: central)
        peer.connect(context: central.context)
        let gatt = try XCTUnwrap(peer.gatt)
        if connected {
            peer.gattCallback.onConnectionStateChange(gatt, 0, BluetoothProfile.STATE_CONNECTED)
        }
        peer.disconnectRequested = requested
        peer.gattCallback.onConnectionStateChange(gatt, 133, BluetoothProfile.STATE_DISCONNECTING)
        XCTAssertEqual(connected ? CBPeripheralState.disconnecting : CBPeripheralState.connecting, peer.state)
        peer.gattCallback.onConnectionStateChange(gatt, 133, BluetoothProfile.STATE_DISCONNECTED)
        XCTAssertEqual(CBPeripheralState.disconnected, peer.state)
        XCTAssertEqual(connected || requested ? 0 : 1, delegate.failures)
        XCTAssertEqual(connected || requested ? 1 : 0, delegate.disconnects)
        XCTAssertEqual(connected ? 1 : 0, delegate.lostLinks)
    }
}
#endif
