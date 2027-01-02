// Copyright 2026 Skip
#if !SKIP_BRIDGE
import Foundation

/// Recover local names and 16-bit service lists when Android rejects an unrelated
/// field (for example a manufacturer field shorter than its two-byte company ID).
struct RecoveredAdvertisement {
    private(set) var name: String?
    private(set) var services: [UUID] = []

    init(_ bytes: Data) {
        var offset = 0
        while offset < bytes.count {
            let length = Int(bytes[offset])
            let end = offset + 1 + length
            guard length > 0, end <= bytes.count else { break }
            let type = Int(bytes[offset + 1])
            var index = offset + 2
            if type == 0x02 || type == 0x03 {
                while index + 1 < end {
                    let code = Int(bytes[index]) | (Int(bytes[index + 1]) << 8)
                    if let full = expandBluetoothUUIDString(String(format: "%04X", code)),
                       let uuid = UUID(uuidString: full), !services.contains(uuid) {
                        services.append(uuid)
                    }
                    index += 2
                }
            } else if type == 0x09 || (type == 0x08 && name == nil) {
                if let decoded = String(data: bytes.subdata(in: index..<end), encoding: .utf8), !decoded.isEmpty {
                    name = decoded
                }
            }
            offset = end
        }
    }
}
#endif
