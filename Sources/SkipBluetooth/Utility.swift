// Copyright 2023–2026 Skip
#if !SKIP_BRIDGE
import Foundation

#if SKIP
import android.content.pm.PackageManager
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothProfile

// MARK: Globals
let CCCD = "00002902-0000-1000-8000-00805f9b34fb"

/// Checks if the given permission is granted
internal func hasPermission(_ permission: String) -> Bool {
    let context = ProcessInfo.processInfo.androidContext
    return context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
}

/// Handles the GATT callbacks of a single peripheral's connection, and forwards them to the
/// `CBCentralManagerDelegate` of the central manager and the `CBPeripheralDelegate` of the peripheral.
internal class BleGattCallback: BluetoothGattCallback {
    private let central: CBCentralManager
    private let characteristics = CharacteristicStore()

    private(set) var services: [CBService]?

    internal var peripheral: CBPeripheral?

    /// Restricts the services that are reported by the current service discovery.
    internal var serviceFilter: [CBUUID]?

    /// Whether the descriptor write that is in flight enables (or disables) notifications.
    internal var pendingNotifyEnabled = false

    /// Whether the characteristic write that is in flight is a write without response, which iOS does not report back.
    internal var pendingWriteWithoutResponse = false

    init(central: CBCentralManager) {
        self.central = central
    }

    /// Whether the service passes the filter of the current service discovery, if any
    private func isWanted(_ uuid: CBUUID) -> Bool {
        guard let filter = serviceFilter else {
            return true
        }
        for wanted in filter {
            if wanted == uuid {
                return true
            }
        }
        return false
    }

    private func error(_ status: Int, _ message: String) -> Error {
        return NSError(domain: "skip.bluetooth", code: status, userInfo: [NSLocalizedDescriptionKey: message])
    }

    // MARK: CBCentralManagerDelegate equivalent functions
    override func onConnectionStateChange(gatt: BluetoothGatt, status: Int, newState: Int) {
        guard let peripheral = peripheral else {
            logger.warning("GattCallback.onConnectionStateChange: Improper API usage -- peripheral must be set")
            gatt.close()
            return
        }

        logger.debug("GattCallback.onConnectionStateChange: status is \(status), new state is \(newState)")
        switch (newState) {
        case BluetoothProfile.STATE_CONNECTED:
            if status == BluetoothGatt.GATT_SUCCESS {
                peripheral.updateState(CBPeripheralState.connected)
                central.delegate?.centralManagerDidConnect(central, peripheral)
            } else {
                // A connection that is reported as connected but with an error status is not usable
                gatt.disconnect()
            }
        case BluetoothProfile.STATE_DISCONNECTED:
            let wasConnecting = peripheral.state == CBPeripheralState.connecting
            let wasRequested = peripheral.disconnectRequested
            let wasConnectedBefore = peripheral.state == CBPeripheralState.connected || peripheral.state == CBPeripheralState.disconnecting

            if peripheral.autoConnect && wasConnectedBefore && !wasRequested {
                // The system reconnects an `autoConnect` link by itself, but only while the `BluetoothGatt` stays open.
                // Whatever was queued or discovered belongs to the lost link, so drop it and wait for the reconnect.
                peripheral.operations.removeAll()
                peripheral.updateState(CBPeripheralState.connecting)
                services = nil
                characteristics.removeAll()
                let failure: Error? = status == BluetoothGatt.GATT_SUCCESS ? nil : error(status, "Peripheral disconnected. Status: \(status)")
                central.delegate?.centralManagerDidDisconnectPeripheral(central, peripheral, failure)
                return
            }

            // Release the connection: without closing the `BluetoothGatt` Android leaks it and
            // eventually refuses new connections. Whatever was queued can never complete now.
            peripheral.operations.removeAll()
            peripheral.updateState(CBPeripheralState.disconnected)
            peripheral.gatt = nil
            peripheral.disconnectRequested = false
            services = nil
            characteristics.removeAll()
            gatt.close()

            if wasConnecting && !wasRequested {
                let failure = error(status, "Central manager failed to connect. Status: \(status)")
                central.delegate?.centralManager(central, peripheral, failure)
            } else {
                // A disconnect that was asked for is not an error; a lost connection is
                let failure: Error? = (status == BluetoothGatt.GATT_SUCCESS || wasRequested) ? nil : error(status, "Peripheral disconnected. Status: \(status)")
                central.delegate?.centralManagerDidDisconnectPeripheral(central, peripheral, failure)
            }
        case BluetoothProfile.STATE_CONNECTING:
            peripheral.updateState(CBPeripheralState.connecting)
        case BluetoothProfile.STATE_DISCONNECTING:
            // Keep a failed attempt distinguishable from a lost link until STATE_DISCONNECTED.
            if peripheral.state == CBPeripheralState.connected {
                peripheral.updateState(CBPeripheralState.disconnecting)
            }
        default:
            break
        }
    }

    // MARK: CBPeripheralDelegate equivalent functions
    override func onMtuChanged(gatt: BluetoothGatt, mtu: Int, status: Int) {
        guard let peripheral = peripheral, peripheral.gatt === gatt else { return }
        // Even a failed exchange allows discovery with the current MTU.
        peripheral.operations.operationDidFinish(isMTU: true)
    }

    override func onServicesDiscovered(gatt: BluetoothGatt, status: Int) {
        guard let peripheral = peripheral else {
            logger.warning("BleGattCallback.onServicesDiscovered: Improper API usage -- peripheral must be set")
            return
        }

        if status == BluetoothGatt.GATT_SUCCESS {
            logger.debug("BleGattCallback.onServicesDiscovered: successfully discovered services")
            var discovered: [CBService] = []
            for service in gatt.services {
                let cbService = CBService(service, store: characteristics)
                if !isWanted(cbService.uuid) {
                    continue
                }
                discovered.append(cbService)
            }
            services = discovered
            peripheral.delegate?.peripheral(peripheral, nil)
        } else {
            logger.debug("BleGattCallback.onServicesDiscovered: failed to discover services")
            peripheral.delegate?.peripheral(peripheral, error(status, "Failed to discover services. Status: \(status)"))
        }
        peripheral.operations.operationDidFinish()
    }

    override func onCharacteristicRead(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray, status: Int) {
        guard let peripheral = peripheral else {
            logger.warning("BluetoothGattCallback.onCharacteristicsRead: Improper API usage -- peripheral must be set")
            return
        }

        let cbCharacteristic = characteristics.characteristic(for: characteristic)
        logger.debug("BluetoothGattCallback.onCharacteristicRead: Characteristic read \(characteristic.uuid)")

        if status == BluetoothGatt.GATT_SUCCESS {
            cbCharacteristic.setValue(Data(value))
            peripheral.delegate?.peripheralDidUpdateValueFor(peripheral, cbCharacteristic, nil)
        } else {
            peripheral.delegate?.peripheralDidUpdateValueFor(peripheral, cbCharacteristic, error(status, "Failed to read the characteristic. Status: \(status)"))
        }
        peripheral.operations.operationDidFinish()
    }

    override func onCharacteristicWrite(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, status: Int) {
        guard let peripheral = peripheral else {
            logger.warning("BluetoothGattCallback.onCharacteristicsWrite: Improper API usage -- peripheral must be set")
            return
        }

        let isWithoutResponse = pendingWriteWithoutResponse
        pendingWriteWithoutResponse = false

        // CoreBluetooth only reports the result of writes with a response
        if !isWithoutResponse {
            let cbCharacteristic = characteristics.characteristic(for: characteristic)
            if status == BluetoothGatt.GATT_SUCCESS {
                logger.debug("BluetoothGattCallback.onCharacteristicsWrite: Successfully wrote to peripheral")
                peripheral.delegate?.peripheralDidWriteValueFor(peripheral, cbCharacteristic, nil)
            } else {
                logger.error("BluetoothGattCallback.onCharacteristicsWrite: Failed to write to peripheral with status: \(status)")
                peripheral.delegate?.peripheralDidWriteValueFor(peripheral, cbCharacteristic, error(status, "Write to peripheral failed. Status: \(status)"))
            }
        }
        peripheral.operations.operationDidFinish()
    }

    override func onDescriptorWrite(gatt: BluetoothGatt, descriptor: BluetoothGattDescriptor, status: Int) {
        guard let peripheral = peripheral else {
            logger.warning("BluetoothGattCallback.onDescriptorWrite: Improper API usage -- peripheral must be set")
            return
        }

        if descriptor.uuid == java.util.UUID.fromString(CCCD) {
            let cbCharacteristic = characteristics.characteristic(for: descriptor.characteristic)
            if status == BluetoothGatt.GATT_SUCCESS {
                logger.debug("BluetoothGattCallback.onDescriptorWrite: Notification state changed")
                cbCharacteristic.setIsNotifying(to: pendingNotifyEnabled)
                peripheral.delegate?.peripheralDidUpdateNotificationStateFor(peripheral, cbCharacteristic, nil)
            } else {
                logger.debug("BluetoothGattCallback.onDescriptorWrite: Failed to write to peripheral")
                // The local subscription was already switched; put it back to what the peripheral has
                gatt.setCharacteristicNotification(descriptor.characteristic, cbCharacteristic.isNotifying)
                peripheral.delegate?.peripheralDidUpdateNotificationStateFor(peripheral, cbCharacteristic, error(status, "Failed to change the notification state. Status: \(status)"))
            }
        } else {
            logger.debug("BluetoothGattCallback.onDescriptorWrite: Descriptor changed \(descriptor.uuid)")
        }
        peripheral.operations.operationDidFinish()
    }

    override func onCharacteristicChanged(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray) {
        guard let peripheral = peripheral else {
            logger.warning("BluetoothGattCallback.onCharacteristicsChanged: Improper API usage -- peripheral must be set")
            return
        }

        let cbCharacteristic = characteristics.characteristic(for: characteristic)
        cbCharacteristic.setValue(Data(value))
        logger.debug("BluetoothGattCallback.onCharacteristicsChanged: Characteristic changed \(characteristic.uuid)")
        peripheral.delegate?.peripheralDidUpdateValueFor(peripheral, cbCharacteristic, nil)
    }
}

#endif
#endif
