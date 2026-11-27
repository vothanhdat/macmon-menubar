import Foundation
import Testing
@testable import MacMonIndicator

/// The charts that show two things at once: Battery & time, and Temp & fans (ChartsView.swift).
@Suite struct CombinedChartsTests {
    private func row(_ id: ChartID, hasBattery: Bool = true, fanCount: Int = 2) -> ChartsView.Row? {
        ChartsView.rows(for: [id], hasBattery: hasBattery, fanCount: fanCount).first
    }

    private func sample(_ set: (inout Sample) -> Void) -> Sample {
        var s = Sample()
        set(&s)
        return s
    }

    /// A row's text now: `s` is both the values and the reading.
    private func now(_ r: ChartsView.Row, _ s: Sample) -> (main: String, detail: String?) {
        r.text({ s.value($0) }, s, .init(latest: s) { s.value($0) })
    }

    private func estimate(_ pct: Float, _ batteryW: Float, charge: Float? = nil, system: Float = .nan, wh: Float = 90) -> String? {
        BatteryEstimate.text(pct: pct, batteryW: batteryW, chargeW: charge ?? batteryW, systemW: system, capacityWh: wh)
    }

    @Test func batteryTimeInWords() {
        func text(_ minutes: Float, onAC: Bool, pct: Float = 60) -> String? {
            Fmt.batteryTime(sample { $0.batteryMinutes = minutes; $0.onAC = onAC; $0.batteryPct = pct })
        }
        #expect(text(185, onAC: false) == "3h 05m left")
        #expect(text(48, onAC: true) == "48m to full")
        #expect(text(60, onAC: true) == "1h 00m to full")
        #expect(text(-1, onAC: false) == "calculating")
        #expect(text(-1, onAC: true) == "calculating")
        #expect(text(0, onAC: true, pct: 100) == "full")
        #expect(text(0, onAC: true, pct: 80) == "not charging")
        #expect(text(.nan, onAC: false) == nil)
    }

    @Test func ourEstimateFromTheLevelAndTheWatts() {
        // 90 Wh full: 72 Wh at 80%.
        #expect(estimate(80, -10, system: 9) == "~8h 00m left")   // at the Mac's watts
        #expect(estimate(80, -9) == "~8h 00m left")               // or the battery's, without them
        // Just unplugged: the battery's watts over the last minutes are still the charging ones.
        #expect(estimate(80, -9, charge: 20, system: 9) == "~8h 00m left")
        #expect(estimate(25, 60, charge: 50) == "~1h 20m to full") // 67.5 Wh at 50 W over the last minutes
        #expect(estimate(25, 60) == "~1h 10m to full")           // 67.5 Wh at 60 W: 67.5 min, in 5-minute steps
        #expect(estimate(95, 10) == "~27m to full")              // under an hour: to the minute
        #expect(estimate(80, 0, system: 9.6) == "~7h 30m if unplugged") // on hold: at the Mac's watts
        #expect(estimate(80, 0.3, system: 9.6) == "~7h 30m if unplugged")
        #expect(estimate(80, 0, system: 6.5) == "~11h if unplugged")   // from 10 hours, in hours
        #expect(estimate(100, 0) == "full")
        #expect(estimate(100, 1.5) == "full")                    // topping up at 100%
        #expect(estimate(100, 0, wh: .nan) == "full")
        #expect(estimate(80, -9, wh: .nan) == nil)                // no capacity, no time
        #expect(estimate(80, 0) == nil)                           // on hold, the Mac's watts unknown
        #expect(estimate(80, .nan, system: 9.6) == nil)
        #expect(estimate(.nan, -9) == nil)
    }

    @Test func shortFormIsTheTimeAlone() throws {
        #expect(BatteryEstimate.short("~7h 30m if unplugged") == "~7h 30m")
        #expect(BatteryEstimate.short("~1h 10m to full") == "~1h 10m")
        #expect(BatteryEstimate.short("3h 05m left") == "3h 05m")
        #expect(BatteryEstimate.short("not charging") == nil)
        #expect(BatteryEstimate.short("full") == nil)
        let shorten = try #require(row(.batteryTime)?.shorten)
        #expect(shorten("~11h if unplugged") == "~11h")
        let temp = try #require(row(.temp))
        #expect(temp.shorten == nil)
    }

    @Test func macOSEstimateFirstThenOurs() {
        func text(_ minutes: Float, onAC: Bool, pct: Float = 80, ours: String?) -> String? {
            Fmt.batteryTime(sample { $0.batteryMinutes = minutes; $0.onAC = onAC; $0.batteryPct = pct }, estimate: ours)
        }
        #expect(text(185, onAC: false, ours: "~3h 30m left") == "3h 05m left")
        #expect(text(48, onAC: true, ours: "~40m to full") == "48m to full")
        #expect(text(0, onAC: true, pct: 100, ours: nil) == "full")
        // macOS has none: charging on hold, still working it out, or another Mac that doesn't send it.
        #expect(text(0, onAC: true, ours: "~7h 30m if unplugged") == "~7h 30m if unplugged")
        #expect(text(-1, onAC: false, ours: "~3h 30m left") == "~3h 30m left")
        #expect(text(.nan, onAC: false, ours: "~3h 30m left") == "~3h 30m left")
        #expect(text(0, onAC: true, ours: nil) == "not charging")
        #expect(text(-1, onAC: true, ours: nil) == "calculating")
    }

    @Test func batteryCapacityGoesToOtherMacs() {
        let s = sample { $0.batteryWh = 90.3 }
        #expect(s.values["battery_wh"] == 90.3)
        #expect(Sample(values: s.values, time: 0).batteryWh == 90.3)
        #expect(Sample(values: [:], time: 0).batteryWh.isNaN)
    }

    @Test func steadyIsTheAverageOverTheLastMinutes() {
        let dir = TempDir()
        let h = HistoryStore(directory: dir.url)
        let t0: TimeInterval = 1_700_000_000
        for i in 0..<30 { h.add(sample { $0.time = t0 + Double(i) * 10; $0.sysPower = i < 18 ? 40 : 10 }) }
        let end = t0 + 300
        #expect(h.average(series: .sysPower, seconds: 120, endingAt: end) == 10) // the last 12 buckets
        #expect(h.average(series: .sysPower, seconds: 300, endingAt: end) == 28) // (18×40 + 12×10) / 30
        #expect(h.average(series: .batteryW, seconds: 120, endingAt: end).isNaN)
        #expect(h.average(series: .sysPower, seconds: 120, endingAt: t0 - 3600).isNaN)
    }

    @Test func batteryEstimateGoesToOtherMacs() {
        let s = sample { $0.batteryMinutes = 42 }
        #expect(s.values["battery_min"] == 42)
        #expect(Sample(values: s.values, time: 0).batteryMinutes == 42)
        #expect(Sample(values: [:], time: 0).batteryMinutes.isNaN)
    }

    @Test func batteryAndTimeShowsMacOSTimeNowAndOursOnPastBars() throws {
        let r = try #require(row(.batteryTime))
        let live = sample { $0.batteryPct = 43; $0.batteryW = -7.9; $0.batteryMinutes = 185; $0.onAC = false; $0.batteryWh = 90 }
        let n = now(r, live)
        #expect(n.main == "43%" && n.detail == "3h 05m left · −7.9W")
        // Hovering a past bar: that bar's level, at its watts over 2 minutes, with today's capacity.
        let bar = sample { $0.batteryPct = 60; $0.batteryW = -11 }
        let past = r.text({ bar.value($0) }, nil, .init(latest: live) { $0 == .sysPower ? 12 : bar.value($0) })
        #expect(past.main == "60%" && past.detail == "~4h 30m left · −11W") // 54 Wh at the Mac's 12 W
        // A past bar of another Mac that doesn't send its capacity: no time.
        let old = r.text({ bar.value($0) }, nil, .init(latest: Sample()) { bar.value($0) })
        #expect(old.detail == "−11W")
        #expect(row(.batteryTime, hasBattery: false) == nil)
    }

    @Test func batteryAndTimeOnHoldShowsHowLongIfUnplugged() throws {
        let r = try #require(row(.batteryTime))
        let hold = sample { $0.batteryPct = 80; $0.batteryW = 0; $0.sysPower = 9.6; $0.batteryMinutes = 0; $0.onAC = true; $0.batteryWh = 90 }
        #expect(now(r, hold).detail == "~7h 30m if unplugged · 0.0W")
        var full = hold
        full.batteryPct = 100
        #expect(now(r, full).detail == "full · 0.0W")
        var unknown = hold
        unknown.batteryWh = .nan
        #expect(now(r, unknown).detail == "not charging · 0.0W")
    }

    @Test func batteryBarsAreColoredByTheWatts() throws {
        let bc = try #require(row(.batteryTime)?.barColors)
        #expect(bc.series == .batteryW && bc.colors.count == 3)
        #expect(bc.pick(-7.9) == 0)  // draining
        #expect(bc.pick(30) == 1)    // charging
        #expect(bc.pick(0.2) == 2)   // full, or charging on hold
        #expect(bc.pick(.nan) == 2)
    }

    @Test func tempAndFansDrawsTheFansAsALine() throws {
        let r = try #require(row(.tempFans))
        let line = try #require(r.line)
        #expect(r.series == .cpuTemp && line.series == [.fan0, .fan1])
        if case .fanMax = line.scale {} else { Issue.record("the line's scale should be the fans' top speed") }
        #expect(row(.tempFans, fanCount: 1)?.line?.series == [.fan0])

        let s = sample { $0.cpuTemp = 72; $0.gpuTemp = 65; $0.fan0 = 2400; $0.fan1 = 2450 }
        #expect(now(r, s).main == "72°")
        #expect(now(r, s).detail == "GPU 65° · 2400 / 2450 rpm")
        let off = sample { $0.cpuTemp = 45; $0.gpuTemp = 40; $0.fan0 = 0; $0.fan1 = 0 }
        #expect(now(r, off).detail == "GPU 40° · fans off")
    }

    @Test func tempAndFansWithoutFansIsTheTempChart() throws {
        let r = try #require(row(.tempFans, fanCount: 0))
        #expect(r.line == nil)
        let s = sample { $0.cpuTemp = 50; $0.gpuTemp = 44 }
        #expect(now(r, s).detail == "GPU 44°")
    }
}
