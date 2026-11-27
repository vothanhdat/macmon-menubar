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

    @Test func batteryEstimateGoesToOtherMacs() {
        let s = sample { $0.batteryMinutes = 42 }
        #expect(s.values["battery_min"] == 42)
        #expect(Sample(values: s.values, time: 0).batteryMinutes == 42)
        #expect(Sample(values: [:], time: 0).batteryMinutes.isNaN)
    }

    @Test func batteryAndTimeShowsTheEstimateOnlyNow() throws {
        let r = try #require(row(.batteryTime))
        let live = sample { $0.batteryPct = 43; $0.batteryW = -7.9; $0.batteryMinutes = 185; $0.onAC = false }
        let now = r.text({ live.value($0) }, live)
        #expect(now.main == "43%" && now.detail == "3h 05m left · −7.9W")
        // Hovering a past moment: no estimate was kept for it.
        let past = r.text({ live.value($0) }, nil)
        #expect(past.main == "43%" && past.detail == "−7.9W")
        #expect(row(.batteryTime, hasBattery: false) == nil)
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
        #expect(r.text({ s.value($0) }, s).main == "72°")
        #expect(r.text({ s.value($0) }, s).detail == "GPU 65° · 2400 / 2450 rpm")
        let off = sample { $0.cpuTemp = 45; $0.gpuTemp = 40; $0.fan0 = 0; $0.fan1 = 0 }
        #expect(r.text({ off.value($0) }, off).detail == "GPU 40° · fans off")
    }

    @Test func tempAndFansWithoutFansIsTheTempChart() throws {
        let r = try #require(row(.tempFans, fanCount: 0))
        #expect(r.line == nil)
        let s = sample { $0.cpuTemp = 50; $0.gpuTemp = 44 }
        #expect(r.text({ s.value($0) }, s).detail == "GPU 44°")
    }
}
