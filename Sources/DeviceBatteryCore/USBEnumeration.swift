import Foundation
import IOKit

/// Tracks IOKit object lifetime so tests can prove each handle is released once.
public protocol USBObjectLifetimeTracking: AnyObject {
    func didRetain(_ handle: UInt64)
    func didRelease(_ handle: UInt64)
    func didRead(_ handle: UInt64)
}

public enum NuPhyUSBMode: Equatable, Sendable {
    case normal     // 0x2620  2.4G dongle
    case wired      // 0x1030  wired
    case upgrader   // 0x1020  upgrader mode (danger)
}

public enum USBEnumeration {
    public static let vendorNuPhy = 0x19F5
    public static let pidDongle = 0x2620
    public static let pidWired = 0x1030
    public static let pidUpgrader = 0x1020

    /// Walk a matching iterator, reading and releasing the same immutable handle
    /// on every iteration. The iterator itself is released once.
    public static func collectProductIDs(
        iteratorNext: () -> io_object_t,
        readPID: (io_object_t) -> Int?,
        release: (io_object_t) -> Void,
        tracker: USBObjectLifetimeTracking? = nil
    ) -> Set<Int> {
        var pids = Set<Int>()
        while true {
            let current = iteratorNext()
            if current == 0 { break }
            tracker?.didRetain(UInt64(current))
            tracker?.didRead(UInt64(current))
            if let pid = readPID(current) {
                pids.insert(pid)
            }
            release(current)
            tracker?.didRelease(UInt64(current))
        }
        return pids
    }

    public static func mode(from pids: Set<Int>) -> NuPhyUSBMode? {
        if pids.contains(pidDongle) { return .normal }
        if pids.contains(pidWired) { return .wired }
        if pids.contains(pidUpgrader) { return .upgrader }
        return nil
    }

    public static func liveMode(tracker: USBObjectLifetimeTracking? = nil) -> NuPhyUSBMode? {
        var iterator: io_iterator_t = 0
        let matching = IOServiceMatching("IOUSBHostDevice")
        let kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
        guard kr == KERN_SUCCESS else { return nil }
        defer {
            IOObjectRelease(iterator)
            tracker?.didRelease(UInt64(iterator))
        }
        tracker?.didRetain(UInt64(iterator))

        let pids = collectProductIDs(
            iteratorNext: { IOIteratorNext(iterator) },
            readPID: { service in
                guard let vidNum = IORegistryEntryCreateCFProperty(
                    service, "idVendor" as CFString, kCFAllocatorDefault, 0
                )?.takeRetainedValue() as? NSNumber,
                      let pidNum = IORegistryEntryCreateCFProperty(
                    service, "idProduct" as CFString, kCFAllocatorDefault, 0
                )?.takeRetainedValue() as? NSNumber,
                      vidNum.intValue == vendorNuPhy else {
                    return nil
                }
                return pidNum.intValue
            },
            release: { IOObjectRelease($0) },
            tracker: tracker
        )
        return mode(from: pids)
    }
}
