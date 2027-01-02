// Copyright 2025–2026 Skip
#if !SKIP_BRIDGE
import Foundation

#if SKIP

public let CBUUIDCharacteristicExtendedPropertiesString: String = "2900"
public let CBUUIDCharacteristicUserDescriptionString: String = "2901"
public let CBUUIDClientCharacteristicConfigurationString: String = "2902"
public let CBUUIDServerCharacteristicConfigurationString: String = "2903"
public let CBUUIDCharacteristicFormatString: String = "2904"
public let CBUUIDCharacteristicAggregateFormatString: String = "2905"
public let CBUUIDCharacteristicValidRangeString: String = "2906"

@available(*, unavailable)
public let CBUUIDL2CAPPSMCharacteristicString: String = "2A36"

open class CBUUID {
    private lazy var uuid: UUID

    @available(*, unavailable)
    open var data: Data { fatalError() }
    /// The string for the UUID. As on iOS, a UUID that is derived from the Bluetooth SIG base UUID
    /// is returned in its short 16-bit or 32-bit form (e.g. `"180D"`).
    open var uuidString: String {
        shortenBluetoothUUIDString(uuid.uuidString)
    }

    /// Creates a UUID from a 16-bit (`"180D"`), 32-bit (`"0000180D"`) or 128-bit UUID string.
    public init(string theString: String) {
        if let expanded = expandBluetoothUUIDString(theString), let uuid = UUID(uuidString: expanded) {
            self.uuid = uuid
        } else if let uuid = UUID(uuidString: theString) {
            self.uuid = uuid
        } else {
            self.uuid = UUID()
        }
    }

    @available(*, unavailable)
    public init(data theData: Data) { fatalError()}

    @available(*, unavailable)
    public init(cfuuid theUUID: Any) { fatalError() }

    public init(nsuuid: UUID) {
        self.uuid = nsuuid
    }
}

extension CBUUID: Equatable {
    public static func == (lhs: CBUUID, rhs: CBUUID) -> Bool {
        return lhs.uuidString == rhs.uuidString
    }
}

extension CBUUID: Hashable {
    public func hash(into hasher: inout Hasher) {
        hasher.combine(uuidString)
    }
}

extension CBUUID: KotlinConverting<java.util.UUID> {
    // SKIP @nooverride
    public override func kotlin(nocopy: Bool = false) -> java.util.UUID {
        return uuid.kotlin()
    }
}

#endif
#endif

