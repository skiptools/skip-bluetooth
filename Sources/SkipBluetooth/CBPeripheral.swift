// Copyright 2025–2026 Skip
#if !SKIP_BRIDGE
import Foundation

#if SKIP
import android.bluetooth.le.__
import android.bluetooth.__
import android.content.Context

public enum CBPeripheralState : Int, @unchecked Sendable {
    case disconnected = 0
    case connecting = 1
    case connected = 2
    case disconnecting = 3
}

public enum CBCharacteristicWriteType : Int, @unchecked Sendable {
    case withResponse = 2
    case withoutResponse = 1
}

extension ScanResult {
    internal var advertisementData: [String: Any] {
        parseAdvertisementData()
    }

    /// Maps the `ScanResult` to `advertisementData` expected from a scan response
    ///
    /// - Note: Some fields are not available in the `ScanResult` object
    ///         - `kCBAdvDataOverflowServiceUUIDs`
    ///         - `kCBAdvDataSolicitedServiceUUIDs`
    ///
    /// - Returns: The `advertisementData`
    private func parseAdvertisementData() -> [String: Any] {
        let advertisementData: [String: Any] = [:]

        if let deviceName = scanRecord?.deviceName {
            advertisementData[CBAdvertisementDataLocalNameKey] = deviceName
        }

        if let txPowerLevel = scanRecord?.txPowerLevel,
           txPowerLevel != Int.MIN_VALUE {
            advertisementData[CBAdvertisementDataTxPowerLevelKey] = txPowerLevel
        }

        if let uuids = scanRecord?.serviceUuids {
            advertisementData[CBAdvertisementDataServiceUUIDsKey] = uuids.map { $0.uuid }
        }

        // A malformed field can make Android discard even valid fields in the
        // same record. Only fill in missing values, keeping the native UUID type.
        if (advertisementData[CBAdvertisementDataServiceUUIDsKey] == nil
            || advertisementData[CBAdvertisementDataLocalNameKey] == nil),
           let raw = scanRecord?.bytes {
            let recovered = RecoveredAdvertisement(Data(platformValue: raw))
            if advertisementData[CBAdvertisementDataServiceUUIDsKey] == nil, !recovered.services.isEmpty {
                advertisementData[CBAdvertisementDataServiceUUIDsKey] = recovered.services.map { $0.kotlin() }
            }
            if advertisementData[CBAdvertisementDataLocalNameKey] == nil, let name = recovered.name {
                advertisementData[CBAdvertisementDataLocalNameKey] = name
            }
        }

        advertisementData[CBAdvertisementDataIsConnectable] = isConnectable

        // Service data: ScanRecord provides Map<ParcelUuid, ByteArray>; CoreBluetooth
        // exposes [CBUUID: Data]. The key is only set when data is present, matching
        // iOS where the key is absent rather than holding an empty dictionary.
        if let serviceData = scanRecord?.serviceData, !serviceData.isEmpty() {
            var converted: [CBUUID: Data] = [:]
            for entry in serviceData.entries {
                converted[CBUUID(nsuuid: UUID(platformValue: entry.key.uuid))] = Data(platformValue: entry.value)
            }
            advertisementData[CBAdvertisementDataServiceDataKey] = converted
        }

        // Manufacturer data: ScanRecord provides SparseArray<company ID, payload>,
        // while CoreBluetooth exposes a single Data of the 2-byte little-endian
        // company ID followed by the payload. SparseArray sorts by key, so
        // when several IDs are present we use the lowest company ID.
        if let manufacturerData = scanRecord?.manufacturerSpecificData, manufacturerData.size() > 0 {
            let companyId = manufacturerData.keyAt(0)
            let payload = manufacturerData.valueAt(0)
            var bytes: [UInt8] = []
            bytes.append(UInt8(companyId & 0xFF))
            bytes.append(UInt8((companyId >> 8) & 0xFF))
            for b in payload {
                bytes.append(UInt8(Int(b) & 0xFF))
            }
            advertisementData[CBAdvertisementDataManufacturerDataKey] = Data(bytes)
        }

        return advertisementData
    }
}

open class CBPeripheral: CBPeer {
    private var _name: String?
    private var _address: String?

    /// Receives the GATT callbacks of this peripheral's connection.
    internal let gattCallback: BleGattCallback

    /// Android allows a single outstanding GATT operation per connection, so they are executed one at a time.
    internal let operations = GattOperationQueue()

    internal let device: BluetoothDevice?

    /// The GATT connection, which exists from `connect` until the connection is closed again.
    internal var gatt: BluetoothGatt? = nil

    /// True from `cancelPeripheralConnection` until the connection is closed, to tell a requested disconnect from a lost one.
    internal var disconnectRequested = false

    /// True when the connection was made with `autoConnect`, so the system reconnects it after the link is lost.
    internal var autoConnect = false

    internal init(device: BluetoothDevice, name: String?, central: CBCentralManager) {
        gattCallback = BleGattCallback(central: central)
        super.init(macAddress: device.address)
        self._name = name ?? device.name
        self._address = device.address
        self.device = device
        gattCallback.peripheral = self
    }

    /// The delegate can be set at any time, including before the peripheral is connected.
    open var delegate: (any CBPeripheralDelegate)?

    open var name: String? { _name }
    open var address: String? { _address }
    open private(set) var state: CBPeripheralState = CBPeripheralState.disconnected

    open var services: [CBService]? {
        gattCallback.services
    }

    internal func updateName(_ name: String?) {
        if let name = name {
            _name = name
        }
    }

    internal func updateState(_ state: CBPeripheralState) {
        self.state = state
    }

    /// Starts the GATT connection. Does nothing when the peripheral is already connecting or connected.
    internal func connect(context: Context, autoConnect: Bool = false) {
        guard state == CBPeripheralState.disconnected else {
            logger.debug("CBPeripheral.connect: Already connecting or connected")
            return
        }
        disconnectRequested = false
        self.autoConnect = autoConnect
        state = CBPeripheralState.connecting
        gatt = device?.connectGatt(context, autoConnect, gattCallback, BluetoothDevice.TRANSPORT_LE)
    }

    /// Requests a disconnect. The connection is closed, and the delegate informed, once the system reports it.
    internal func disconnect() {
        guard let gatt = gatt else {
            return
        }
        disconnectRequested = true
        gatt.disconnect()
    }

    @available(*, unavailable)
    open var canSendWriteWithoutResponse: Bool { fatalError() }

    @available(*, unavailable)
    open var ancsAuthorized: Bool { fatalError() }

    @available(*, unavailable)
    open func readRSSI() {}

    open func discoverServices(_ serviceUUIDs: [CBUUID]?) {
        guard hasPermission(android.Manifest.permission.BLUETOOTH_CONNECT) else {
            logger.error("CBPeripheral.discoverServices: Missing BLUETOOTH_CONNECT permission.")
            return
        }

        // The default ATT MTU (23) truncates larger notifications. Serialize
        // negotiation with discovery, continuing at the default MTU on refusal.
        operations.requestMTUIfNeeded {
            return self.gatt?.requestMtu(517) ?? false
        }
        logger.debug("CBPeripheral.discoverServices: discovering services...")
        operations.enqueue(start: {
            self.gattCallback.serviceFilter = serviceUUIDs
            return self.gatt?.discoverServices() ?? false
        }, didFailToStart: {
            self.delegate?.peripheral(self, self.operationError("Failed to start service discovery"))
        })
    }

    @available(*, unavailable)
    open func discoverIncludedServices(_ includedServiceUUIDs: [CBUUID]?, for service: CBService) {}

    open func discoverCharacteristics(_ characteristicUUIDs: [CBUUID]?, for service: CBService) {
        service.setCharacteristicFilter(characteristicUUIDs)
        delegate?.peripheralDidDiscoverCharacteristicsFor(self, service, nil)
    }

    open func readValue(for characteristic: CBCharacteristic) {
        operations.enqueue(start: {
            return self.gatt?.readCharacteristic(characteristic.kotlin()) ?? false
        }, didFailToStart: {
            self.delegate?.peripheralDidUpdateValueFor(self, characteristic, self.operationError("Failed to start reading the characteristic"))
        })
    }

    @available(*, unavailable)
    open func maximumWriteValueLength(for type: CBCharacteristicWriteType) -> Int { fatalError() }

    open func writeValue(_ data: Data, for characteristic: CBCharacteristic, type: CBCharacteristicWriteType) {
        logger.debug("CBPeripheral.writeValue: Writing \(data.count) bytes to \(characteristic.uuid.uuidString) with type \(type)")
        operations.enqueue(start: {
            self.gattCallback.pendingWriteWithoutResponse = (type == CBCharacteristicWriteType.withoutResponse)
            let status = self.gatt?.writeCharacteristic(characteristic.kotlin(), data.kotlin(), type.rawValue) ?? -1
            return status == BluetoothStatusCodes.SUCCESS
        }, didFailToStart: {
            self.gattCallback.pendingWriteWithoutResponse = false
            self.delegate?.peripheralDidWriteValueFor(self, characteristic, self.operationError("Failed to start writing the characteristic"))
        })
    }

    open func setNotifyValue(_ enabled: Bool, for characteristic: CBCharacteristic) {
        guard let gatt = gatt else {
            logger.error("CBPeripheral.setNotifyValue: Not connected.")
            return
        }

        guard gatt.setCharacteristicNotification(characteristic.kotlin(), enabled) else {
            logger.warning("CBPeripheral.setNotifyValue: Failed to setup characteristic subscription")
            delegate?.peripheralDidUpdateNotificationStateFor(self, characteristic, operationError("Failed to set up the characteristic subscription"))
            return
        }

        guard let descriptor = characteristic.kotlin().getDescriptor(java.util.UUID.fromString(CCCD)) else {
            logger.warning("CBPeripheral.setNotifyValue: Failed to find notification descriptor")
            delegate?.peripheralDidUpdateNotificationStateFor(self, characteristic, operationError("The characteristic has no client configuration descriptor"))
            return
        }

        // Like CoreBluetooth, prefer notifications and fall back to indications for characteristics that only support those.
        let properties = characteristic.kotlin().properties
        let useNotification = (properties & BluetoothGattCharacteristic.PROPERTY_NOTIFY) != 0
        let value: ByteArray
        if !enabled {
            value = BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE
        } else if useNotification {
            value = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
        } else {
            value = BluetoothGattDescriptor.ENABLE_INDICATION_VALUE
        }

        operations.enqueue(start: {
            self.gattCallback.pendingNotifyEnabled = enabled
            let status = self.gatt?.writeDescriptor(descriptor, value) ?? -1
            return status == BluetoothStatusCodes.SUCCESS
        }, didFailToStart: {
            self.delegate?.peripheralDidUpdateNotificationStateFor(self, characteristic, self.operationError("Failed to start writing the client configuration descriptor"))
        })
    }

    @available(*, unavailable)
    open func discoverDescriptors(for characteristic: CBCharacteristic) {}

    @available(*, unavailable)
    open func readValue(for descriptor: CBDescriptor) {}
    @available(*, unavailable)
    open func writeValue(_ data: Data, for descriptor: CBDescriptor) {}

    @available(*, unavailable)
    open func openL2CAPChannel(_ PSM: CBL2CAPPSM) {}

    private func operationError(_ message: String) -> Error {
        return NSError(domain: "skip.bluetooth", code: -1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

public protocol CBPeripheralDelegate {
    func peripheralDidUpdateName(_ peripheral: CBPeripheral)
    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService])

    @available(*, unavailable)
    func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: (any Error)?)
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?)

    @available(*, unavailable)
    func peripheralDidDiscoverIncludedServicesFor(_ peripheral: CBPeripheral, didDiscoverIncludedServicesFor service: CBService, error: (any Error)?)
    func peripheralDidDiscoverCharacteristicsFor(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?)
    func peripheralDidUpdateValueFor(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?)
    func peripheralDidUpdateNotificationStateFor(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: (any Error)?)

    @available(*, unavailable)
    func peripheralDidDiscoverDescriptorsFor(_ peripheral: CBPeripheral, didDiscoverDescriptorsFor characteristic: CBCharacteristic, error: (any Error)?)
    @available(*, unavailable)
    func peripheralDidUpdateValueFor(_ peripheral: CBPeripheral, didUpdateValueFor descriptor: CBDescriptor, error: (any Error)?)

    func peripheralDidWriteValueFor(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: (any Error)?)

    @available(*, unavailable)
    func peripheralDidWriteValueFor(_ peripheral: CBPeripheral, didWriteValueFor descriptor: CBDescriptor, error: (any Error)?)

    @available(*, unavailable)
    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral)

    @available(*, unavailable)
    func peripheral(_ peripheral: CBPeripheral, didOpen channel: CBL2CAPChannel?, error: (any Error)?)
}

extension CBPeripheralDelegate {
    public func peripheralDidUpdateName(_ peripheral: CBPeripheral) {}
    public func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {}
    @available(*, unavailable)
    public func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: (any Error)?) {}
    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {}

    public func peripheralDidWriteValueFor(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: (any Error)?) {}
    public func peripheralDidWriteValueFor(_ peripheral: CBPeripheral, didWriteValueFor descriptor: CBDescriptor, error: (any Error)?) {}
    public func peripheral(_ peripheral: CBPeripheral, didWriteValueFor descriptor: CBDescriptor, error: (any Error)?) {}
    @available(*, unavailable)
    public func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {}
    @available(*, unavailable)
    public func peripheral(_ peripheral: CBPeripheral, didOpen channel: CBL2CAPChannel?, error: (any Error)?) {}
    @available(*, unavailable)
    public func peripheralDidDiscoverIncludedServicesFor(_ peripheral: CBPeripheral, didDiscoverIncludedServicesFor service: CBService, error: (any Error)?) {}
    public func peripheralDidDiscoverCharacteristicsFor(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {}
    @available(*, unavailable)
    public func peripheralDidDiscoverDescriptorsFor(_ peripheral: CBPeripheral, didDiscoverDescriptorsFor characteristic: CBCharacteristic, error: (any Error)?) {}
    public func peripheralDidUpdateNotificationStateFor(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: (any Error)?) {}
    public func peripheralDidUpdateValueFor(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?) {}
    @available(*, unavailable)
    public func peripheralDidUpdateValueFor(_ peripheral: CBPeripheral, didUpdateValueFor descriptor: CBDescriptor, error: (any Error)?) {}
}

#endif
#endif

