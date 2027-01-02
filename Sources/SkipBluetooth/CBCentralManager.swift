// Copyright 2023–2026 Skip
#if !SKIP_BRIDGE
import Foundation

#if SKIP
import androidx.__
import android.__
import android.content.IntentFilter
import android.content.Intent
import android.content.Context
import android.content.BroadcastReceiver
import android.Manifest
import android.app.__
import android.content.pm.__
import android.bluetooth.__
import android.bluetooth.le.__
import android.os.ParcelUuid

public enum CBConnectionEvent: Int, @unchecked Sendable {
    case peerDisconnected = 0
    case peerConnected = 1
}

open class CBCentralManager: CBManager {
    private let scanDelegate = BleScanCallback(central: self)

    private lazy var bondingReceiver: BondCallback! = BondCallback { device in
        reconnectBondedDevice(device)
    }

    /// Every peripheral seen by this manager, by Bluetooth address. A scan result for a known address
    /// returns the same `CBPeripheral` again, so delegates and state stay with the object the app holds on to.
    private let peripheralsLock = NSLock()
    private var knownPeripherals: [String: CBPeripheral] = [:]

    private var scanner: BluetoothLeScanner? {
        adapter?.getBluetoothLeScanner()
    }

    public var delegate: (any CBCentralManagerDelegate)? {
        didSet {
            delegate?.centralManagerDidUpdateState(self)
        }
    }

    /// Called when the system could not start or continue a scan, with one of the `ScanCallback.SCAN_FAILED_*` error codes.
    ///
    /// `CoreBluetooth` has no equivalent: a scan that fails there simply never reports peripherals.
    public var scanFailedHandler: ((Int) -> Void)?

    private var scanning = false

    public var isScanning: Bool { scanning }

    public convenience init() {
        super.init()

        stateChangedHandler = {
            delegate?.centralManagerDidUpdateState(self)
        }

        bondingReceiver = BondCallback { device in
            reconnectBondedDevice(device)
        }

        let filter = IntentFilter(BluetoothDevice.ACTION_BOND_STATE_CHANGED)
        let context = ProcessInfo.processInfo.androidContext
        context.registerReceiver(bondingReceiver, filter)
    }

    @available(*, unavailable)
    public convenience init(delegate: (any CBCentralManagerDelegate)?, queue: DispatchQueue?) { fatalError() }

    @available(*, unavailable)
    public init(delegate: (any CBCentralManagerDelegate)?, queue: DispatchQueue, options: [String : Any]? = nil) { fatalError() }

    open func scanForPeripherals(withServices serviceUUIDs: [CBUUID]?, options: [String : Any]? = nil) {
        guard hasPermission(android.Manifest.permission.BLUETOOTH_SCAN) else {
            logger.error("CBCentralManager.scanForPeripherals: Missing BLUETOOTH_SCAN permission.")
            return
        }
        guard let scanner = scanner else {
            logger.error("CBCentralManager.scanForPeripherals: Bluetooth is not available.")
            return
        }

        if scanning {
            scanner.stopScan(scanDelegate)
        }

        // `CALLBACK_TYPE_FIRST_MATCH` needs hardware offloaded filtering, which not every device has (the scan
        // then fails right away), so always ask for all matches and drop repeated results here if needed.
        let settings = ScanSettings.Builder()
            .setScanMode(ScanSettings.SCAN_MODE_BALANCED)
            .setCallbackType(ScanSettings.CALLBACK_TYPE_ALL_MATCHES)
            .build()

        // A filter has room for a single service UUID, so a scan for several services needs a filter for each
        let scanFilters = mutableListOf<ScanFilter>()
        for uuid in serviceUUIDs ?? [] {
            scanFilters.add(ScanFilter.Builder().setServiceUuid(ParcelUuid(uuid.kotlin())).build())
        }

        // SKIP NOWARN
        if let uuids = options?[CBCentralManagerScanOptionSolicitedServiceUUIDsKey] as? [CBUUID] {
            for uuid in uuids {
                scanFilters.add(ScanFilter.Builder().setServiceSolicitationUuid(ParcelUuid(uuid.kotlin())).build())
            }
        }

        var allowDuplicates = false
        if let isDuplicate = options?[CBCentralManagerScanOptionAllowDuplicatesKey] as? Bool {
            allowDuplicates = isDuplicate
        }
        scanDelegate.reset(allowDuplicates: allowDuplicates)

        scanning = true
        scanner.startScan(scanFilters, settings, scanDelegate)
        logger.info("CBCentralManager.scanForPeripherals: Starting Scan")
    }

    public func stopScan() {
        guard hasPermission(android.Manifest.permission.BLUETOOTH_SCAN) else {
            logger.error("CBCentralManager.stopScan: Missing BLUETOOTH_SCAN permission")
            return
        }

        logger.info("CentralManager.stopScan: Stopping Scan")
        scanning = false
        scanner?.stopScan(scanDelegate)
    }

    @available(*, unavailable)
    open class func supports(_ features: CBCentralManager.Feature) -> Bool { fatalError() }

    /// Returns the peripherals with the given identifiers that this manager has seen, e.g. in an earlier scan.
    ///
    /// Unlike on iOS, an identifier is only known to this manager once its peripheral was discovered by it.
    open func retrievePeripherals(withIdentifiers identifiers: [UUID]) -> [CBPeripheral] {
        peripheralsLock.lock()
        defer { peripheralsLock.unlock() }
        var result: [CBPeripheral] = []
        for peripheral in knownPeripherals.values {
            if identifiers.contains(peripheral.identifier) {
                result.append(peripheral)
            }
        }
        return result
    }

    /// Returns the connected peripherals that this manager has seen. The services are only compared for peripherals
    /// whose services have been discovered.
    open func retrieveConnectedPeripherals(withServices serviceUUIDs: [CBUUID]) -> [CBPeripheral] {
        peripheralsLock.lock()
        defer { peripheralsLock.unlock() }
        var result: [CBPeripheral] = []
        for peripheral in knownPeripherals.values {
            guard peripheral.state == CBPeripheralState.connected else {
                continue
            }
            guard let services = peripheral.services else {
                result.append(peripheral)
                continue
            }
            var hasService = false
            for service in services {
                if serviceUUIDs.contains(service.uuid) {
                    hasService = true
                }
            }
            if hasService {
                result.append(peripheral)
            }
        }
        return result
    }

    open func connect(_ peripheral: CBPeripheral, options: [String : Any]? = nil) {
        guard hasPermission(android.Manifest.permission.BLUETOOTH_CONNECT) else {
            logger.error("CBCentralManager.connect: Missing BLUETOOTH_CONNECT permission.")
            return
        }

        logger.log("CBCentralManager.connect: Connecting to \(peripheral.address)")
        peripheral.connect(context: context, autoConnect: CBCentralManager.isAutoConnectRequested(options))
    }

    /// Whether the connect options ask for the system to keep (re)connecting to the peripheral on its own.
    ///
    /// On Android this maps `CBConnectPeripheralOptionEnableAutoReconnect` to the `autoConnect` flag of
    /// `BluetoothDevice.connectGatt`, which lets the Bluetooth stack connect whenever the device becomes available.
    internal static func isAutoConnectRequested(_ options: [String : Any]?) -> Bool {
        return (options?[CBConnectPeripheralOptionEnableAutoReconnect] as? Bool) ?? false
    }

    /// Disconnects from the peripheral, or cancels a connection that is still being set up.
    /// The delegate is informed through `centralManagerDidDisconnectPeripheral` once the connection is closed.
    open func cancelPeripheralConnection(_ peripheral: CBPeripheral) {
        guard hasPermission(android.Manifest.permission.BLUETOOTH_CONNECT) else {
            logger.error("CBCentralManager.cancelPeripheralConnection: Missing BLUETOOTH_CONNECT permission.")
            return
        }

        peripheral.disconnect()
    }

    @available(*, unavailable)
    open func registerForConnectionEvents(options: [CBConnectionEventMatchingOption : Any]? = nil) { }

    // MARK: NATIVE ANDROID AUXILIARY LOGIC

    private class BleScanCallback: ScanCallback {
        private let central: CBCentralManager
        private let lock = NSLock()
        private var allowDuplicates = false
        private var reported: Set<String> = []

        init(central: CBCentralManager) {
            self.central = central
        }

        /// Starts over for a new scan.
        func reset(allowDuplicates: Bool) {
            lock.lock()
            self.allowDuplicates = allowDuplicates
            reported = []
            lock.unlock()
        }

        /// CoreBluetooth reports each peripheral once per scan unless duplicates were asked for
        private func shouldReport(_ address: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if allowDuplicates {
                return true
            }
            if reported.contains(address) {
                return false
            }
            reported.insert(address)
            return true
        }

        override func onScanResult(callbackType: Int, result: ScanResult) {
            super.onScanResult(callbackType, result)
            logger.debug("BleScanCallback.onScanResult: \(result.device.name) - \(result.device.address)")

            guard shouldReport(result.device.address) else {
                return
            }
            let peripheral = central.peripheral(for: result.device, name: result.scanRecord?.deviceName)
            central.delegate?.centralManager(central, peripheral, result.advertisementData, NSNumber(value: result.rssi))
        }

        override func onScanFailed(errorCode: Int) {
            super.onScanFailed(errorCode)
            logger.warning("BleScanCallback.onScanFailed: Scan failed with error: \(errorCode)")
            central.scanDidFail(errorCode)
        }
    }

    private class BondCallback: BroadcastReceiver {
        private let completion: (BluetoothDevice) -> Void
        init(completion: @escaping (BluetoothDevice) -> Void) {
            self.completion = completion
        }

        override func onReceive(context: Context?, intent: Intent?) {
            let action = intent?.action
            switch (action) {
            case BluetoothDevice.ACTION_BOND_STATE_CHANGED:
                let device = intent?.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE, BluetoothDevice.self.java)
                let bondState = intent?.getIntExtra(BluetoothDevice.EXTRA_BOND_STATE, BluetoothDevice.ERROR)
                switch (bondState) {
                case BluetoothDevice.BOND_BONDED:
                    guard let device = device else {
                        logger.error("BondCallback.onReceive: Device is nil")
                        return
                    }

                    logger.debug("StateChangedReceiver: Bonded with \(device?.name ?? "nil")")
                    completion(device)
                    break
                case BluetoothDevice.BOND_BONDING:
                    logger.debug("StateChangedReceiver: Bonding in progress.")
                    break
                case BluetoothDevice.BOND_NONE:
                    logger.debug("StateChangedReceiver: Bonding failed or broken")
                    break
                default:
                    break
                }
            }
        }
    }
}

// MARK: Private functions
extension CBCentralManager {
    /// The peripheral for `device`, which is the same object for every scan result of the same device.
    func peripheral(for device: BluetoothDevice, name: String?) -> CBPeripheral {
        peripheralsLock.lock()
        defer { peripheralsLock.unlock() }
        if let known = knownPeripherals[device.address] {
            known.updateName(name)
            return known
        }
        let created = CBPeripheral(device: device, name: name, central: self)
        knownPeripherals[device.address] = created
        return created
    }

    func scanDidFail(_ errorCode: Int) {
        scanning = false
        scanFailedHandler?(errorCode)
    }

    /// Android drops the connection when a device finishes bonding during connect, so connect again.
    func reconnectBondedDevice(_ device: BluetoothDevice) {
        peripheralsLock.lock()
        let known = knownPeripherals[device.address]
        peripheralsLock.unlock()
        guard let peripheral = known, peripheral.state == CBPeripheralState.disconnected, !peripheral.disconnectRequested else {
            return
        }
        logger.log("CBCentralManager: reconnecting bonded device")
        peripheral.connect(context: context)
    }
}

extension CBCentralManager {
    public struct Feature : OptionSet, @unchecked Sendable {
        public let rawValue: UInt

        public init(rawValue: UInt) {
            self.rawValue = rawValue
        }

        @available(*, unavailable)
        public static var extendedScanAndConnect: CBCentralManager.Feature { fatalError() }
    }
}

public protocol CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager)

    @available(*, unavailable)
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String : Any])
    
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String : Any], rssi RSSI: NSNumber)

    func centralManagerDidConnect(central: CBCentralManager, peripheral: CBPeripheral)

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?)
    func centralManagerDidDisconnectPeripheral(_ central: CBCentralManager, peripheral: CBPeripheral, error: (any Error)?)

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, timestamp: CFAbsoluteTime, isReconnecting: Bool, error: (any Error)?)
    func centralManager(_ central: CBCentralManager, connectionEventDidOccur event: CBConnectionEvent, for peripheral: CBPeripheral)

    @available(*, unavailable)
    func centralManagerDidUpdateANCSAuthorizationFor(central: CBCentralManager, peripheral: CBPeripheral)
}

extension CBCentralManagerDelegate {
    public func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String : Any], rssi RSSI: NSNumber) { return }
    @available(*, unavailable)
    public func centralManager(_ central: CBCentralManager, willRestoreState dict: [String : Any]) {}
    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, timestamp: CFAbsoluteTime, isReconnecting: Bool, error: (any Error)?) { return }
    public func centralManager(_ central: CBCentralManager, connectionEventDidOccur event: CBConnectionEvent, for peripheral: CBPeripheral) { return }
    public func centralManagerDidConnect(central: CBCentralManager, peripheral: CBPeripheral) { return }
    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) { return }
    @available(*, unavailable)
    public func centralManagerDidUpdateANCSAuthorizationFor(central: CBCentralManager, peripheral: CBPeripheral) { return }
    public func centralManagerDidDisconnectPeripheral(_ central: CBCentralManager, peripheral: CBPeripheral, error: (any Error)?) { }
}

#endif
#endif

