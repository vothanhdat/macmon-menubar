import Foundation

/// One merged reading (macmon + native sensors). `.nan` means "not available".
struct Sample {
    var time: TimeInterval = Date().timeIntervalSince1970
    var cpu: Float = .nan          // % of all cores busy (active residency)
    var ecpu: Float = .nan         // % efficiency cluster
    var pcpu: Float = .nan         // % performance cluster
    var gpu: Float = .nan          // % (frequency-weighted, as macmon reports)
    var ramUsedGB: Float = .nan
    var ramTotalGB: Float = .nan
    var swapUsedGB: Float = .nan
    var memPressure: Int = 0       // 0 normal, 1 warn, 2 critical
    var cpuPower: Float = .nan     // W
    var gpuPower: Float = .nan
    var anePower: Float = .nan
    var sysPower: Float = .nan     // whole machine
    var batteryW: Float = .nan     // + charging, − discharging
    var batteryPct: Float = .nan
    /// macOS's estimate, as its battery menu shows it: minutes to empty on battery, to full while
    /// charging; 0 on power and not charging (full, or charging on hold); −1 while macOS is still
    /// working it out (a minute or so after plugging in or out). Not kept in history.
    var batteryMinutes: Float = .nan
    /// What the battery holds when full, in Wh (`Battery.capacityWh`), for the app's own estimate
    /// (`BatteryEstimate`). Not kept in history: it changes over months.
    var batteryWh: Float = .nan
    var onAC: Bool = true
    var cpuTemp: Float = .nan      // °C
    var gpuTemp: Float = .nan
    var fan0: Float = .nan         // rpm
    var fan1: Float = .nan
    var fanMax: Float = .nan
    var fanCount: Int = 0
    var diskRead: Float = .nan     // MB/s
    var diskWrite: Float = .nan
    var diskReadOps: Float = .nan  // operations per second
    var diskWriteOps: Float = .nan
    var netIn: Float = .nan        // MB/s over Ethernet and Wi-Fi (needs macmon 0.12)
    var netOut: Float = .nan
    var storageUsedGB: Float = .nan // startup disk, in GB of 10^9 bytes, as macOS shows storage
    var storageTotalGB: Float = .nan

    /// What macOS calls available: includes what it clears by itself when space is needed.
    var storageFreeGB: Float { storageTotalGB - storageUsedGB }
    var ramPct: Float { ramTotalGB > 0 ? ramUsedGB / ramTotalGB * 100 : .nan }

    func value(_ s: Series) -> Float {
        switch s {
        case .cpu: return cpu
        case .ecpu: return ecpu
        case .pcpu: return pcpu
        case .gpu: return gpu
        case .ram: return ramUsedGB
        case .swap: return swapUsedGB
        case .cpuPower: return cpuPower
        case .gpuPower: return gpuPower
        case .anePower: return anePower
        case .sysPower: return sysPower
        case .batteryW: return batteryW
        case .batteryPct: return batteryPct
        case .cpuTemp: return cpuTemp
        case .gpuTemp: return gpuTemp
        case .fan0: return fan0
        case .fan1: return fan1
        case .diskRead: return diskRead
        case .diskWrite: return diskWrite
        case .diskReadOps: return diskReadOps
        case .diskWriteOps: return diskWriteOps
        case .netIn: return netIn
        case .netOut: return netOut
        case .storageUsed: return storageUsedGB
        }
    }
}

extension Sample {
    /// The reading by name (each series' `csvName`, and a few more), leaving out what isn't
    /// available. Shared with your other Macs (OtherMacs.swift).
    var values: [String: Float] {
        var v: [String: Float] = [:]
        for s in Series.allCases where value(s).isFinite { v[s.csvName] = value(s) }
        if ramTotalGB.isFinite { v["ram_total_gb"] = ramTotalGB }
        if fanMax.isFinite { v["fan_max_rpm"] = fanMax }
        if storageTotalGB.isFinite { v["storage_total_gb"] = storageTotalGB }
        if batteryMinutes.isFinite { v["battery_min"] = batteryMinutes }
        if batteryWh.isFinite { v["battery_wh"] = batteryWh }
        v["mem_pressure"] = Float(memPressure)
        v["fan_count"] = Float(fanCount)
        v["on_ac"] = onAC ? 1 : 0
        return v
    }

    init(values v: [String: Float], time: TimeInterval) {
        self.init()
        self.time = time
        for s in Series.allCases { self[keyPath: s.keyPath] = v[s.csvName] ?? .nan }
        ramTotalGB = v["ram_total_gb"] ?? .nan
        fanMax = v["fan_max_rpm"] ?? .nan
        storageTotalGB = v["storage_total_gb"] ?? .nan
        batteryMinutes = v["battery_min"] ?? .nan
        batteryWh = v["battery_wh"] ?? .nan
        memPressure = Int(v["mem_pressure"] ?? 0)
        fanCount = Int(v["fan_count"] ?? 0)
        onAC = (v["on_ac"] ?? 1) != 0
    }
}

/// Series kept in history. Order is part of the history file format: append only.
enum Series: Int, CaseIterable {
    case cpu, ecpu, pcpu, gpu, ram, swap, cpuPower, gpuPower, anePower, sysPower
    case batteryW, batteryPct, cpuTemp, gpuTemp, fan0, fan1, diskRead, diskWrite
    case diskReadOps, diskWriteOps
    case netIn, netOut
    case storageUsed

    /// Where `Sample` keeps it; `Sample.value(_:)` reads the same field (a switch is quicker there).
    var keyPath: WritableKeyPath<Sample, Float> {
        switch self {
        case .cpu: return \.cpu
        case .ecpu: return \.ecpu
        case .pcpu: return \.pcpu
        case .gpu: return \.gpu
        case .ram: return \.ramUsedGB
        case .swap: return \.swapUsedGB
        case .cpuPower: return \.cpuPower
        case .gpuPower: return \.gpuPower
        case .anePower: return \.anePower
        case .sysPower: return \.sysPower
        case .batteryW: return \.batteryW
        case .batteryPct: return \.batteryPct
        case .cpuTemp: return \.cpuTemp
        case .gpuTemp: return \.gpuTemp
        case .fan0: return \.fan0
        case .fan1: return \.fan1
        case .diskRead: return \.diskRead
        case .diskWrite: return \.diskWrite
        case .diskReadOps: return \.diskReadOps
        case .diskWriteOps: return \.diskWriteOps
        case .netIn: return \.netIn
        case .netOut: return \.netOut
        case .storageUsed: return \.storageUsedGB
        }
    }

    var csvName: String {
        switch self {
        case .cpu: return "cpu_pct"
        case .ecpu: return "ecpu_pct"
        case .pcpu: return "pcpu_pct"
        case .gpu: return "gpu_pct"
        case .ram: return "ram_gb"
        case .swap: return "swap_gb"
        case .cpuPower: return "cpu_w"
        case .gpuPower: return "gpu_w"
        case .anePower: return "ane_w"
        case .sysPower: return "system_w"
        case .batteryW: return "battery_w"
        case .batteryPct: return "battery_pct"
        case .cpuTemp: return "cpu_temp_c"
        case .gpuTemp: return "gpu_temp_c"
        case .fan0: return "fan0_rpm"
        case .fan1: return "fan1_rpm"
        case .diskRead: return "disk_read_mbs"
        case .diskWrite: return "disk_write_mbs"
        case .diskReadOps: return "disk_read_ops"
        case .diskWriteOps: return "disk_write_ops"
        case .netIn: return "net_in_mbs"
        case .netOut: return "net_out_mbs"
        case .storageUsed: return "storage_used_gb"
        }
    }
}

enum Level: Int { case normal, warn, critical }

/// Metrics that can be placed in the menu bar.
enum BarMetric: String, CaseIterable {
    case cpu, gpu, ram, ramGB, swap, power, cpuPower, gpuPower, battery, batteryPct, cpuTemp, gpuTemp, fan, disk, diskOps, net
    case storageUsed, storageFree

    var title: String {
        switch self {
        case .cpu: return "CPU usage"
        case .gpu: return "GPU usage"
        case .ram: return "RAM used (%)"
        case .ramGB: return "RAM used (GB)"
        case .swap: return "Swap used"
        case .power: return "System power"
        case .cpuPower: return "CPU power"
        case .gpuPower: return "GPU power"
        case .battery: return "Battery charge/discharge"
        case .batteryPct: return "Battery level"
        case .cpuTemp: return "CPU temperature"
        case .gpuTemp: return "GPU temperature"
        case .fan: return "Fan speed"
        case .disk: return "Disk read + write"
        case .diskOps: return "Disk operations"
        case .net: return "Network down + up"
        case .storageUsed: return "Storage used"
        case .storageFree: return "Storage free"
        }
    }

    var symbol: String {
        switch self {
        case .cpu: return "cpu"
        case .gpu: return "display"
        case .ram, .ramGB: return "memorychip"
        case .swap: return "arrow.left.arrow.right"
        case .power: return "bolt.fill"
        case .cpuPower, .gpuPower: return "bolt"
        case .battery, .batteryPct: return "battery.75"
        case .cpuTemp, .gpuTemp: return "thermometer.medium"
        case .fan: return "fanblades"
        case .disk: return "internaldrive"
        case .diskOps: return "internaldrive.fill"
        case .net: return "network"
        case .storageUsed: return "chart.pie.fill"
        case .storageFree: return "chart.pie"
        }
    }

    /// Widest text this metric can show; fixes the column width so the bar never jitters.
    var widthTemplate: String {
        switch self {
        case .cpu, .gpu, .ram, .batteryPct: return "100%"
        case .ramGB, .swap: return "8.8G"
        case .power, .cpuPower, .gpuPower: return "8.8W"
        case .battery: return "−8.8W"
        case .cpuTemp, .gpuTemp: return "100°"
        case .fan: return "8.8k"
        case .disk: return "888M"
        case .diskOps: return "888k"
        case .net: return "888K"
        case .storageUsed, .storageFree: return "888G"
        }
    }

    func text(_ s: Sample) -> String {
        switch self {
        case .cpu: return Fmt.pct(s.cpu)
        case .gpu: return Fmt.pct(s.gpu)
        case .ram: return Fmt.pct(s.ramPct)
        case .ramGB: return Fmt.gb(s.ramUsedGB)
        case .swap: return Fmt.gb(s.swapUsedGB)
        case .power: return Fmt.watts(s.sysPower)
        case .cpuPower: return Fmt.watts(s.cpuPower)
        case .gpuPower: return Fmt.watts(s.gpuPower)
        case .battery: return Fmt.signedWatts(s.batteryW)
        case .batteryPct: return Fmt.pct(s.batteryPct)
        case .cpuTemp: return Fmt.temp(s.cpuTemp)
        case .gpuTemp: return Fmt.temp(s.gpuTemp)
        case .fan: return Fmt.rpmShort(Self.fanValue(s))
        case .disk: return Fmt.mbShort(s.diskRead + s.diskWrite)
        case .diskOps: return Fmt.ops(s.diskReadOps + s.diskWriteOps)
        case .net: return Fmt.netShort(s.netIn + s.netOut)
        case .storageUsed: return Fmt.storage(s.storageUsedGB)
        case .storageFree: return Fmt.storage(s.storageFreeGB)
        }
    }

    func level(_ s: Sample, _ t: Thresholds) -> Level {
        switch self {
        case .cpu: return s.cpu >= t.cpu ? .critical : .normal
        case .gpu: return s.gpu >= t.gpu ? .critical : .normal
        case .ram, .ramGB:
            if s.ramPct >= t.ram || s.memPressure >= 2 { return .critical }
            return s.memPressure == 1 ? .warn : .normal
        case .cpuTemp, .gpuTemp:
            let v = self == .cpuTemp ? s.cpuTemp : s.gpuTemp
            if v >= t.temp { return .critical }
            return v >= t.temp - 10 ? .warn : .normal
        case .battery, .batteryPct:
            return (!s.onAC && s.batteryPct <= 10) ? .critical : .normal
        default: return .normal
        }
    }

    /// The number behind `text(_:)`, used to decide whether a change is worth redrawing.
    func value(_ s: Sample) -> Float {
        switch self {
        case .cpu: return s.cpu
        case .gpu: return s.gpu
        case .ram: return s.ramPct
        case .ramGB: return s.ramUsedGB
        case .swap: return s.swapUsedGB
        case .power: return s.sysPower
        case .cpuPower: return s.cpuPower
        case .gpuPower: return s.gpuPower
        case .battery: return s.batteryW
        case .batteryPct: return s.batteryPct
        case .cpuTemp: return s.cpuTemp
        case .gpuTemp: return s.gpuTemp
        case .fan: return Self.fanValue(s)
        case .disk: return s.diskRead + s.diskWrite
        case .diskOps: return s.diskReadOps + s.diskWriteOps
        case .net: return s.netIn + s.netOut
        case .storageUsed: return s.storageUsedGB
        case .storageFree: return s.storageFreeGB
        }
    }

    /// Smallest change from the shown value that is worth a menu bar redraw ("steady" mode).
    func step(from shown: Float) -> Float {
        let a = abs(shown)
        switch self {
        case .cpu, .gpu: return 3
        case .ram, .batteryPct: return 1
        case .ramGB, .swap: return 0.1
        case .cpuTemp, .gpuTemp: return 2
        case .power, .cpuPower, .gpuPower, .battery: return max(0.5, a * 0.15)
        case .fan: return max(100, a * 0.1)
        case .disk: return max(1, a * 0.25)
        case .diskOps: return max(100, a * 0.25)
        case .net: return max(0.02, a * 0.25)
        case .storageUsed, .storageFree: return a < 10 ? 0.1 : 1
        }
    }

    static func fanValue(_ s: Sample) -> Float {
        let a = s.fan0.isFinite ? s.fan0 : 0, b = s.fan1.isFinite ? s.fan1 : 0
        return s.fan0.isFinite || s.fan1.isFinite ? max(a, b) : .nan
    }
}

struct Thresholds {
    var cpu: Float
    var gpu: Float
    var ram: Float
    var temp: Float
}

enum Fmt {
    static let dash = "–"
    static func pct(_ v: Float) -> String { v.isFinite ? "\(Int(v.rounded()))%" : dash }
    static func temp(_ v: Float) -> String { v.isFinite ? "\(Int(v.rounded()))°" : dash }
    static func watts(_ v: Float) -> String {
        guard v.isFinite else { return dash }
        return v < 9.95 ? String(format: "%.1fW", v) : String(format: "%.0fW", v)
    }
    static func signedWatts(_ v: Float) -> String {
        guard v.isFinite else { return dash }
        let sign = v < -0.05 ? "−" : (v > 0.05 ? "+" : "")
        let a = abs(v)
        return sign + (a < 9.95 ? String(format: "%.1fW", a) : String(format: "%.0fW", a))
    }
    /// The battery's time now, in words: macOS's estimate (`Sample.batteryMinutes`) when it has
    /// one ("3h 05m left", "48m to full", "full"); otherwise the app's own `estimate` (charging on
    /// hold, the minute macOS is still working it out, another Mac that doesn't send macOS's);
    /// otherwise "calculating" or "not charging"; nil when there is nothing to say.
    static func batteryTime(_ s: Sample, estimate: String? = nil) -> String? {
        let m = s.batteryMinutes
        if m > 0 { return duration(m) + (s.onAC ? " to full" : " left") }
        if m == 0, s.onAC, s.batteryPct >= 99.5 { return "full" }
        if let estimate { return estimate }
        if m < 0 { return "calculating" }
        return m == 0 && s.onAC ? "not charging" : nil
    }
    /// "45m", "7h 05m".
    static func duration(_ minutes: Float) -> String {
        let t = Int(minutes.rounded())
        return t < 60 ? "\(t)m" : String(format: "%dh %02dm", t / 60, t % 60)
    }
    static func gb(_ v: Float) -> String {
        guard v.isFinite else { return dash }
        return v < 9.95 ? String(format: "%.1fG", v) : String(format: "%.0fG", v)
    }
    /// Disk space given in GB: "8.5G", "536G", "1.2T".
    static func storage(_ v: Float) -> String {
        v >= 999.5 ? String(format: v < 9950 ? "%.1fT" : "%.0fT", v / 1000) : gb(v)
    }
    static func rpmShort(_ v: Float) -> String {
        guard v.isFinite else { return dash }
        if v < 1 { return "0" }
        return v < 1000 ? "\(Int(v))" : String(format: "%.1fk", v / 1000)
    }
    static func mbShort(_ v: Float) -> String {
        guard v.isFinite else { return dash }
        if v >= 999.5 { return String(format: "%.1fG", v / 1000) }
        return v < 9.95 ? String(format: "%.1fM", v) : String(format: "%.0fM", v)
    }
    /// A network rate given in MB/s: "0", "14K", "1.2M", "120M", "1.1G".
    static func netShort(_ v: Float) -> String {
        guard v.isFinite else { return dash }
        if v >= 0.9995 { return mbShort(v) }
        let kb = (v * 1000).rounded()
        return kb < 1 ? "0" : "\(Int(kb))K"
    }
    /// The same with its unit, for a chart's scale: "100 KB/s", "2.5 MB/s", "1.2 GB/s".
    static func netRate(_ v: Float) -> String {
        guard v.isFinite else { return dash }
        if v >= 999.5 { return num(v / 1000) + " GB/s" }
        return v >= 0.9995 ? num(v) + " MB/s" : "\(Int((v * 1000).rounded())) KB/s"
    }
    /// Operations per second: "730", "8.9k", "42k".
    static func ops(_ v: Float) -> String {
        guard v.isFinite else { return dash }
        if v < 999.5 { return "\(Int(v.rounded()))" }
        if v < 9950 {
            let k = String(format: "%.1f", v / 1000)
            return (k.hasSuffix(".0") ? String(k.dropLast(2)) : k) + "k"
        }
        return String(format: "%.0fk", v / 1000)
    }
    /// Plain number: one decimal below 10, none above.
    static func num(_ v: Float) -> String {
        guard v.isFinite else { return dash }
        return v < 9.95 ? String(format: "%.1f", v) : String(format: "%.0f", v)
    }
    static func bytes(_ b: Double) -> String {
        if b >= 1e9 { return String(format: "%.1fG", b / 1e9) }
        if b >= 1e6 { return String(format: "%.0fM", b / 1e6) }
        return String(format: "%.0fK", b / 1e3)
    }
    /// Time in compact units: "8.2s", "42s", "12m 05s", "3h 12m", "2d 04h".
    static func duration(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return dash }
        if s < 9.95 { return String(format: "%.1fs", s) }
        let t = Int(s.rounded())
        if t < 60 { return "\(t)s" }
        if t < 3600 { return String(format: "%dm %02ds", t / 60, t % 60) }
        if t < 86400 { return String(format: "%dh %02dm", t / 3600, t % 3600 / 60) }
        return String(format: "%dd %02dh", t / 86400, t % 86400 / 3600)
    }
    static func rate(_ bps: Double?) -> String {
        guard let b = bps else { return dash }
        if b < 50_000 { return "0" }
        if b >= 1e9 { return String(format: "%.1fG/s", b / 1e9) }
        return b < 9.95e6 ? String(format: "%.1fM/s", b / 1e6) : String(format: "%.0fM/s", b / 1e6)
    }
}

/// The app's own battery time, from what history keeps for every bar (the level, the battery's
/// watts, the Mac's watts) and the battery's capacity, so it works on past bars too, and while
/// charging is on hold, when macOS has no estimate. It takes the watts as they are, so it doesn't
/// know that charging slows near full: there "to full" comes out early. Shown with a "~", to tell
/// it from macOS's.
enum BatteryEstimate {
    /// Battery watts within this either way: neither charging nor draining (full, or on hold).
    static let idleW: Float = 0.5

    enum Kind: Equatable { case left, toFull, ifUnplugged, full }

    /// Minutes to empty (draining), to full (charging), or to empty if unplugged now (on hold);
    /// `.full` with 0. Nil without the level, the watts, or (but for full) the capacity.
    /// - batteryW: the battery's watts at that moment (a bar's, or now): which way it goes.
    /// - chargeW: the battery's watts over the last minutes: how fast it charges.
    /// - systemW: the Mac's watts over the last minutes: what the battery gives while draining
    ///   (the two match within a few percent) or would give if unplugged. Unlike the battery's,
    ///   they don't flip when you plug in or out, so the average isn't thrown off by the time before.
    static func minutes(pct: Float, batteryW: Float, chargeW: Float, systemW: Float, capacityWh: Float) -> (minutes: Float, kind: Kind)? {
        guard pct.isFinite, batteryW.isFinite else { return nil }
        if batteryW >= -idleW, pct >= 99.5 { return (0, .full) }
        guard capacityWh > 0 else { return nil }
        let wh = capacityWh * min(max(pct, 0), 100) / 100
        if batteryW > idleW { return ((capacityWh - wh) / (chargeW > idleW ? chargeW : batteryW) * 60, .toFull) }
        if batteryW < -idleW { return (wh / (systemW > idleW ? systemW : -batteryW) * 60, .left) }
        guard systemW > idleW else { return nil }
        return (wh / systemW * 60, .ifUnplugged)
    }

    /// "~2h 10m left", "~45m to full", "~7h 30m if unplugged", "~11h if unplugged", "full". It
    /// goes in 5-minute steps over an hour and in hours from 10, so it doesn't tick with every
    /// reading.
    static func text(pct: Float, batteryW: Float, chargeW: Float, systemW: Float, capacityWh: Float) -> String? {
        guard let e = minutes(pct: pct, batteryW: batteryW, chargeW: chargeW, systemW: systemW, capacityWh: capacityWh)
        else { return nil }
        let m = e.minutes, t: String
        if m >= 9.5 * 60 { t = "~\(Int((m / 60).rounded()))h" }
        else { t = "~" + Fmt.duration(m < 60 ? m : (m / 5).rounded() * 5) }
        switch e.kind {
        case .left: return t + " left"
        case .toFull: return t + " to full"
        case .ifUnplugged: return t + " if unplugged"
        case .full: return "full"
        }
    }

    /// The time alone, for where the words after it don't fit: "~7h 30m if unplugged" → "~7h 30m",
    /// "3h 05m left" → "3h 05m". Nil for anything else.
    static func short(_ text: String) -> String? {
        for tail in [" if unplugged", " to full", " left"] where text.hasSuffix(tail) { return String(text.dropLast(tail.count)) }
        return nil
    }
}
