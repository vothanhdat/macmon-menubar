import Foundation
import IOKit
import IOKit.ps

/// Sensors macmon does not report: total disk throughput and operations, disk space, and battery
/// power. Uses public IOKit registry properties and volume attributes only; no root needed.
/// Not thread-safe: call from one queue.
final class SystemSensors {
    private var lastDisk: (read: UInt64, write: UInt64, readOps: UInt64, writeOps: UInt64, time: TimeInterval)?
    private var lastStorage: (used: Float, total: Float, time: TimeInterval)?
    private let battery: io_service_t

    init() {
        battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    }

    deinit { if battery != 0 { IOObjectRelease(battery) } }

    var hasBattery: Bool { battery != 0 }

    /// Disk read/write in MB/s, and read/write operations per second, since the previous call
    /// (summed over all block devices). Many small reads or writes show up as many operations
    /// even when the MB/s stay low.
    func readDisk(now: TimeInterval) -> (read: Float, write: Float, readOps: Float, writeOps: Float) {
        let none: (Float, Float, Float, Float) = (.nan, .nan, .nan, .nan)
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iter) == KERN_SUCCESS else {
            return none
        }
        defer { IOObjectRelease(iter) }
        var r: UInt64 = 0, w: UInt64 = 0, ro: UInt64 = 0, wo: UInt64 = 0
        var service = IOIteratorNext(iter)
        while service != 0 {
            if let stats = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] {
                func count(_ key: String) -> UInt64 { (stats[key] as? NSNumber)?.uint64Value ?? 0 }
                r &+= count("Bytes (Read)")
                w &+= count("Bytes (Write)")
                ro &+= count("Operations (Read)")
                wo &+= count("Operations (Write)")
            }
            IOObjectRelease(service)
            service = IOIteratorNext(iter)
        }
        defer { lastDisk = (r, w, ro, wo, now) }
        guard let last = lastDisk, now > last.time, r >= last.read, w >= last.write,
              ro >= last.readOps, wo >= last.writeOps else { return none }
        let dt = now - last.time
        let rate = { (a: UInt64, b: UInt64) in Float(Double(a - b) / dt) }
        return (rate(r, last.read) / 1e6, rate(w, last.write) / 1e6, rate(ro, last.readOps), rate(wo, last.writeOps))
    }

    /// Used and total space of the startup disk, in GB (10^9 bytes). Read every 30 seconds: asking
    /// macOS how much it could clear takes about 5 ms, and space changes slowly.
    func readStorage(now: TimeInterval) -> (used: Float, total: Float) {
        // abs: also when the clock was set back.
        if let last = lastStorage, abs(now - last.time) < 30 { return (last.used, last.total) }
        let s = Self.startupDisk()
        lastStorage = (s.used, s.total, now)
        return s
    }

    /// Free is what Finder and System Settings call available: it includes purgeable space, which
    /// macOS clears by itself when something needs it. `df` leaves that out and shows less.
    static func startupDisk() -> (used: Float, total: Float) {
        // A new URL each time: a URL keeps the values it has read.
        let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [
            .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        guard let v, let total = v.volumeTotalCapacity, total > 0, let free = v.volumeAvailableCapacity else { return (.nan, .nan) }
        // 0 when macOS can't say; then what is free right now.
        let available = max(Double(v.volumeAvailableCapacityForImportantUsage ?? 0), Double(free))
        return (Float(max(0, Double(total) - available) / 1e9), Float(Double(total) / 1e9))
    }

    /// Battery power (W, + charging / − discharging), level (%), whether external power is connected,
    /// and macOS's time estimate (see `Sample.batteryMinutes`).
    func readBattery() -> (watts: Float, pct: Float, onAC: Bool, minutes: Float)? {
        guard battery != 0 else { return nil }
        func num(_ key: String) -> NSNumber? {
            IORegistryEntryCreateCFProperty(battery, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber
        }
        let mV = num("Voltage")?.doubleValue ?? .nan
        // Stored as a 64-bit value that wraps for negative currents; int64Value restores the sign.
        let mA = (num("InstantAmperage") ?? num("Amperage"))?.int64Value ?? 0
        let pct = num("CurrentCapacity")?.floatValue ?? .nan
        let ac = num("ExternalConnected")?.boolValue ?? true
        return (Float(mV * Double(mA) / 1e6), pct, ac, Self.batteryMinutes())
    }

    /// The estimate macOS's battery menu and `pmset -g batt` show, from the power sources API:
    /// minutes to empty on battery, to full while charging, 0 on power and not charging, −1 while
    /// macOS works it out. NaN without an internal battery.
    static func batteryMinutes() -> Float {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return .nan }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            let onAC = d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            let charging = d[kIOPSIsChargingKey] as? Bool ?? false
            if onAC && !charging { return 0 }
            let m = (d[onAC ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? NSNumber)?.floatValue ?? -1
            return m > 0 ? m : -1
        }
        return .nan
    }
}
