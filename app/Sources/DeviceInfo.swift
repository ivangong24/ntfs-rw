// How a drive is attached (USB speed, Thunderbolt, PCIe link), read from the
// I/O Registry. Used to tell when the port or cable, not the drive, is the limit.

import Foundation
import IOKit

struct DriveLink: Equatable {
    var text: String            // "USB 3.2 Gen 2 (10 Gb/s)", "Thunderbolt · PCIe ×4, 8 GT/s"
    var slow: Bool              // USB 2.0 or slower
}

enum DeviceInfo {
    private static func number(_ entry: io_registry_entry_t, _ key: String) -> Int? {
        guard let v = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() else { return nil }
        if let n = v as? NSNumber { return n.intValue }
        if let d = v as? Data, !d.isEmpty {         // PCI properties are little-endian bytes
            return d.prefix(4).enumerated().reduce(0) { $0 | (Int($1.element) << (8 * $1.offset)) }
        }
        return nil
    }

    static func link(bsd: String) -> DriveLink? {
        guard let match = IOBSDNameMatching(kIOMainPortDefault, 0, bsd) else { return nil }
        var entry = IOServiceGetMatchingService(kIOMainPortDefault, match)
        guard entry != 0 else { return nil }
        var usb: Int?
        var thunderbolt = false
        var pcie: String?
        while entry != 0 {
            let cls = (IOObjectCopyClass(entry)?.takeRetainedValue() as String?) ?? ""
            if usb == nil, cls.contains("USB"), let s = number(entry, "Device Speed") ?? number(entry, "USBSpeed") { usb = s }
            if cls.contains("Thunderbolt") { thunderbolt = true }
            if pcie == nil, let status = number(entry, "IOPCIExpressLinkStatus") {
                let gen = status & 0xF, width = (status >> 4) & 0x3F
                let rate = [1: "2.5", 2: "5", 3: "8", 4: "16", 5: "32", 6: "64"][gen]
                if width > 0, let rate { pcie = "PCIe ×\(width), \(rate) GT/s" }
            }
            var parent: io_registry_entry_t = 0
            let kr = IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent)
            IOObjectRelease(entry)
            entry = kr == KERN_SUCCESS ? parent : 0
        }
        if let usb {
            let names = [0: "USB 1.1 (1.5 Mb/s)", 1: "USB 1.1 (12 Mb/s)", 2: "USB 2.0 (480 Mb/s)",
                         3: "USB 3 (5 Gb/s)", 4: "USB 3.1 (10 Gb/s)", 5: "USB 3.2 (20 Gb/s)"]
            return DriveLink(text: names[usb] ?? "USB", slow: usb <= 2)
        }
        if thunderbolt { return DriveLink(text: ["Thunderbolt / USB4", pcie].compactMap { $0 }.joined(separator: " · "), slow: false) }
        if let pcie { return DriveLink(text: pcie, slow: false) }
        return nil
    }
}
