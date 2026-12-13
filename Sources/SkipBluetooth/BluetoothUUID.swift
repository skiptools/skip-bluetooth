// Copyright 2025–2026 Skip
#if !SKIP_BRIDGE
import Foundation

/// The suffix shared by every UUID that is derived from the Bluetooth SIG base UUID (`0000xxxx-0000-1000-8000-00805F9B34FB`).
let bluetoothBaseUUIDSuffix = "-0000-1000-8000-00805F9B34FB"

/// Expands a 16-bit (`"180D"`) or 32-bit (`"0000180D"`) Bluetooth UUID string into the full 128-bit form
/// by inserting it into the Bluetooth SIG base UUID, which is what `CBUUID(string:)` does on iOS.
///
/// - Returns: The upper-cased 128-bit string, or `nil` when the string is not a 16-bit or 32-bit hexadecimal UUID.
func expandBluetoothUUIDString(_ string: String) -> String? {
    let length = string.count
    guard length == 4 || length == 8 else {
        return nil
    }
    let digits = string.uppercased()
    for character in digits {
        if !"0123456789ABCDEF".contains(String(character)) {
            return nil
        }
    }
    if length == 4 {
        return "0000" + digits + bluetoothBaseUUIDSuffix
    } else {
        return digits + bluetoothBaseUUIDSuffix
    }
}

/// Shortens a 128-bit UUID string that is derived from the Bluetooth SIG base UUID to its 16-bit or 32-bit form,
/// which is what `CBUUID.uuidString` returns on iOS. Any other UUID is returned unchanged (upper-cased).
func shortenBluetoothUUIDString(_ string: String) -> String {
    let full = string.uppercased()
    guard full.count == 36 && full.hasSuffix(bluetoothBaseUUIDSuffix) else {
        return full
    }
    let head = String(full.prefix(8))
    if head.hasPrefix("0000") {
        return String(head.suffix(4))
    }
    return head
}

#endif
