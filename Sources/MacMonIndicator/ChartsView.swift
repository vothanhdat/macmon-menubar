import AppKit

/// Charts the user can show in the menu, in their chosen order.
enum ChartID: String, CaseIterable {
    // New charts go at the end: Settings shows them once to people who already chose theirs.
    case cpu, gpu, ram, power, battery, temp, fans, disk, diskOps, network, batteryLevel
    case batteryTime, tempFans
    case storage

    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .ram: return "RAM"
        case .power: return "Power"
        case .battery: return "Battery"
        case .temp: return "Temp"
        case .fans: return "Fans"
        case .disk: return "Disk"
        case .diskOps: return "Disk ops"
        case .network: return "Network"
        case .batteryLevel: return "Battery level"
        case .batteryTime: return "Battery & time"
        case .tempFans: return "Temp & fans"
        case .storage: return "Storage"
        }
    }
}

/// How the chart grid is arranged.
struct ChartLayout: Equatable {
    enum Value: String, CaseIterable {
        case chart   // whole value in a small chip at the chart's bottom-right
        case label   // whole value on the label row, right-aligned
        case split   // main value in the chart chip, details on the label row
    }
    var columns = 2
    var value: Value = .split
    /// Height of each chart in points; nil uses the default for the column count.
    var height: CGFloat?

    static let heightRange: ClosedRange<CGFloat> = 20...90
    var chartHeight: CGFloat { height ?? (columns == 1 ? 25 : 30) }
}

/// All charts drawn in one view. Each cell is a label row above a filled bar chart (avg solid,
/// max faint). Cells flow into 1 or 2 columns. Faint gridlines mark local clock times; the chart
/// under the pointer labels them, with the time under the cursor highlighted on the same line.
/// Hovering shows the values at that moment in every cell;
/// clicking a chart shows it alone at full size, and another click goes back to the grid.
/// Scrolling (wheel or trackpad) or pinching zooms in and out in time around the pointer,
/// scrolling sideways moves through time, and dragging across a chart zooms into that range; all
/// charts show the same range (ChartZoom.swift). A range tab goes back to its whole window.
///
/// The bars change only when data arrives (once a second while the menu is open), but the pointer
/// can move 120 times a second. So the cursor and the values live in a separate overlay layer, and
/// moving the pointer redraws only the small parts of it that change, never the bars. The time
/// labels live there too, so they can show on the hovered chart only.
final class ChartsView: NSView {
    /// `smart` zooms to the range the data actually covers (at least `minSpan` wide), for slow
    /// metrics like temperature, RAM and storage. It only applies when "Zoom Temp, RAM and
    /// Storage" is on in Settings; otherwise the `otherwise` scale is used.
    indirect enum Scale { case fixed(Float), auto(min: Float), ramTotal, storageTotal, fanMax, smart(minSpan: Float, otherwise: Scale) }
    enum Shape { case up, mirrored(Series), signed }

    struct Row {
        let id: ChartID
        let series: Series
        let shape: Shape
        let scale: Scale
        let color: NSColor
        let color2: NSColor?
        /// Main value (e.g. "9.1W") and optional details (e.g. "CPU 0.9 · GPU 0.2"), from the values
        /// at the hovered moment or now; `live` is the reading now, nil while hovering.
        let text: (_ value: (Series) -> Float, _ live: Sample?, _ context: TextContext) -> (main: String, detail: String?)
        /// Formats axis labels: the data's min/max on smart-scaled charts, the scale on charts whose
        /// scale isn't a fixed full range (see `labelsScale`) and on a zoomed chart.
        private(set) var axisLabel: ((Float) -> String)?
        /// Warning limit drawn as a dashed line when it falls inside the visible range.
        private(set) var limit: ((Thresholds, Sample?) -> Float?)?
        /// A second value drawn as a line over the bars, on its own scale.
        private(set) var line: Line?
        /// Colors each bar by another value in the same bucket.
        private(set) var barColors: BarColors?
        /// A shorter form of the details' first part, for a label row too short for it (Battery &
        /// time: the time without "left" or "if unplugged"); nil when there is none.
        private(set) var shorten: ((String) -> String?)?

        var title: String { id.title }

        init(id: ChartID, series: Series, shape: Shape, scale: Scale, color: NSColor, color2: NSColor?,
             text: @escaping (_ value: (Series) -> Float, _ live: Sample?, _ context: TextContext) -> (main: String, detail: String?)) {
            self.id = id; self.series = series; self.shape = shape; self.scale = scale
            self.color = color; self.color2 = color2; self.text = text
        }

        func with(axis: ((Float) -> String)? = nil, limit: ((Thresholds, Sample?) -> Float?)? = nil) -> Row {
            var r = self
            r.axisLabel = axis
            r.limit = limit
            return r
        }
        func with(line: Line) -> Row { var r = self; r.line = line; return r }
        func with(barColors: BarColors) -> Row { var r = self; r.barColors = barColors; return r }
        func with(shorten: @escaping (String) -> String?) -> Row { var r = self; r.shorten = shorten; return r }
    }

    /// What a row's text can use besides the values at that moment.
    struct TextContext {
        /// The newest reading, also while hovering: for what hardly changes, like the battery's capacity.
        var latest: Sample?
        /// The value over the 2 minutes up to that moment (over its bar, where a bar is longer):
        /// for estimates that would jump with every reading. Without that history, the value itself.
        var steady: (Series) -> Float
    }
    /// How far back `TextContext.steady` looks.
    static let steadySpan: TimeInterval = 120

    /// A line over an upward chart's bars (Temp & fans: the fans' speed over the temperature), on
    /// its own scale, labelled in its color at the top right. With several series it follows the
    /// highest one in each bucket.
    struct Line {
        let series: [Series]
        let scale: Scale
        let color: NSColor
        let axisLabel: (Float) -> String
    }

    /// Bar colors by another series in the same bucket (Battery & time: draining, charging, or
    /// neither, by the battery's watts). `pick` gives the index into `colors`.
    struct BarColors {
        let series: Series
        let colors: [NSColor]
        let pick: (Float) -> Int
    }

    private static let inset = Dashboard.inset, colGap: CGFloat = 10
    private static let titleH: CGFloat = 12, chartGap: CGFloat = 1, cellGap: CGFloat = 5
    /// A zoomed chart takes the grid's place, and is at least this tall.
    private static let minZoomedHeight: CGFloat = 150
    private static func cellH(_ layout: ChartLayout) -> CGFloat { titleH + chartGap + layout.chartHeight + cellGap }

    /// Height needed for `count` charts, or for one zoomed chart in their place.
    static func height(count: Int, layout: ChartLayout, zoomed: Bool = false) -> CGFloat {
        let rows = (count + layout.columns - 1) / max(1, layout.columns)
        let grid = CGFloat(rows) * cellH(layout) - cellGap + 2
        return zoomed ? max(grid, minZoomedHeight) : grid
    }

    /// The tallest whole-point chart height at which `count` charts fit in `height` (the inverse of
    /// `height(count:layout:)`), for a window that gives the charts its space.
    static func chartHeight(fitting height: CGFloat, count: Int, layout: ChartLayout) -> CGFloat {
        let rows = CGFloat(max(1, (count + layout.columns - 1) / max(1, layout.columns)))
        return floor((height - 2 + cellGap) / rows - titleH - chartGap - cellGap)
    }

    var rows: [Row] = [] {
        didSet {
            if let z = zoomed, !rows.contains(where: { $0.id == z }) { zoomed = nil }
            contentChanged()
        }
    }
    var layout = ChartLayout() { didSet { contentChanged() } }
    /// The range tab: its whole window shows, unless zoomed in (`timeZoom`).
    var tier = 0 { didSet { contentChanged() } }
    /// A zoomed-in range (ChartZoom.swift), or nil for the tab's whole window.
    private(set) var timeZoom: ChartZoom? { didSet { if timeZoom != oldValue { contentChanged() } } }
    /// Called after a gesture changed the range: zoomed, or onto another tab (`tier`).
    var onRangeChange: (() -> Void)?
    var latest: Sample? { didSet { contentChanged() } }
    var history: HistoryStore? { didSet { contentChanged() } }
    /// For another Mac's charts: when its copy was made (OtherMacs.swift); nil for this Mac's.
    /// Its charts still end now, like this Mac's, so switching Macs keeps every time in place. The
    /// buckets after the copy's last one are grey and hatched ("not synced yet"), unlike gaps in
    /// the data (that Mac was asleep or off), which stay empty.
    var syncedUntil: TimeInterval? { didSet { contentChanged() } }
    /// The charts always end at the current time, for every Mac.
    private var now: TimeInterval { Date().timeIntervalSince1970 }
    var onHover: ((TimeInterval?) -> Void)?
    /// Called after a click zooms in or out; the view's height needs updating then.
    var onZoom: (() -> Void)?

    /// The chart shown alone at full size, or nil for the grid.
    private(set) var zoomed: ChartID? {
        didSet {
            guard zoomed != oldValue else { return }
            hoverIndex = nil
            hoverChart = nil
            contentChanged()
            onZoom?()
        }
    }

    /// Bucket under the pointer: its x position scaled to the bucket count, no searching.
    private var hoverIndex: Int? {
        didSet {
            guard hoverIndex != oldValue else { return }
            updateCursors()
            scheduleHoverValues()
        }
    }
    /// The chart under the pointer: it shows the time labels.
    private var hoverChart: ChartID? {
        didSet { if hoverChart != oldValue { updateTimeLabels() } }
    }
    /// Each chart's bottom scale label from the last draw; the time labels leave room for it.
    private var bottomLabels: [ChartID: String] = [:]
    /// The time labels showing now, so a pointer move that keeps them doesn't redraw them.
    private var shownTimeLabels: (chart: CGRect, labels: [TimeLabel])?
    private var shownCursorTime: TimeLabel?
    /// The cursor follows every pointer move; the values (and the time) at most 30 times a second,
    /// since text changing faster can't be read anyway. The last move always shows.
    private var lastHoverValues: CFTimeInterval = 0
    private var hoverValuesTimer: Timer?
    private let overlay = Overlay()
    private var avgBuf: [Float] = [], maxBuf: [Float] = [], avgBuf2: [Float] = [], maxBuf2: [Float] = []
    private var lineBuf: [Float] = [], lineBuf2: [Float] = [], colorBuf: [Float] = [], spareBuf: [Float] = []
    private var fitScale = false // Settings.zoomCharts, read once per draw
    private let titleFont = NSFont.systemFont(ofSize: 10, weight: .medium)
    private let axisAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .regular),
                                                            .foregroundColor: NSColor.secondaryLabelColor]
    private lazy var axisLabelH = ceil(("0" as NSString).size(withAttributes: axisAttrs).height) - 1
    private let timeAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 7, weight: .regular),
                                                            .foregroundColor: NSColor.secondaryLabelColor]
    private lazy var timeLabelH = ceil(("0" as NSString).size(withAttributes: timeAttrs).height) - 1
    private lazy var cursorTimeAttrs = timeAttrs.merging([.foregroundColor: NSColor.windowBackgroundColor]) { $1 }
    private let mainAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
                                                            .foregroundColor: NSColor.labelColor]
    private let detailAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
                                                              .foregroundColor: NSColor.secondaryLabelColor]
    private let chipAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium),
                                                            .foregroundColor: NSColor.labelColor]
    private lazy var hotMainAttrs = mainAttrs.merging([.foregroundColor: NSColor.systemRed]) { $1 }
    private lazy var hotChipAttrs = chipAttrs.merging([.foregroundColor: NSColor.systemRed]) { $1 }

    override init(frame: NSRect) {
        super.init(frame: frame)
        overlay.frame = bounds
        overlay.autoresizingMask = [.width, .height]
        addSubview(overlay)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    /// In a window that isn't in front, the first click already zooms.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateOverlay()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateOverlay()
    }

    private func contentChanged() {
        needsDisplay = true
        updateOverlay()
    }

    /// Shows a tab's whole window (a tab was clicked).
    func showTier(_ t: Int) {
        hoverIndex = nil
        timeZoom = nil
        tier = t
    }

    /// The range on screen now, and the tier whose buckets show it.
    private func viewport(_ now: TimeInterval) -> Viewport { Viewport(tier: tier, zoom: timeZoom, now: now) }

    /// The length of the buckets on screen (the tab's, or a finer tier's when zoomed in).
    var shownBucket: TimeInterval { viewport(now).bucket }

    /// Another Mac's copy gets no new samples, but its charts still move on with the clock: called
    /// with each of this Mac's samples (once a second while the charts show).
    func timePassed() { contentChanged() }

    /// The first bucket of tier `t`'s window that comes after the copy's last one (`syncedUntil`):
    /// from 0 (the whole window is after it) to the bucket count (none is, as for this Mac).
    static func firstUnsynced(tier t: Int, syncedUntil: TimeInterval?, now: TimeInterval) -> Int {
        let tier = HistoryStore.tiers[t]
        guard let syncedUntil else { return tier.capacity }
        let start = (now / tier.bucket).rounded(.down) - Double(tier.capacity - 1)
        let i = (syncedUntil / tier.bucket).rounded(.down) - start + 1
        return Int(min(Double(tier.capacity), max(0, i)))
    }

    // MARK: - Geometry

    /// One chart on screen: its label row starts at `origin`, its bars fill `chart`.
    fileprivate struct Cell {
        let row: Row
        let origin: CGPoint
        let chart: CGRect
        /// Everything that belongs to this chart, for clicks.
        var frame: CGRect { CGRect(x: origin.x, y: origin.y, width: chart.width, height: chart.maxY - origin.y) }
    }

    /// The grid, or only the zoomed chart filling the view.
    fileprivate func cells() -> [Cell] {
        let top = Self.titleH + Self.chartGap
        if let z = zoomed, let row = rows.first(where: { $0.id == z }) {
            let w = bounds.width - Self.inset * 2
            return [Cell(row: row, origin: CGPoint(x: Self.inset, y: 0),
                         chart: CGRect(x: Self.inset, y: top, width: w, height: bounds.height - top - 2))]
        }
        let cols = max(1, layout.columns)
        let w = (bounds.width - Self.inset * 2 - Self.colGap * CGFloat(cols - 1)) / CGFloat(cols)
        return rows.enumerated().map { i, row in
            let o = CGPoint(x: Self.inset + CGFloat(i % cols) * (w + Self.colGap), y: CGFloat(i / cols) * Self.cellH(layout))
            return Cell(row: row, origin: o, chart: CGRect(x: o.x, y: o.y + top, width: w, height: layout.chartHeight))
        }
    }

    /// The hover cursor of bucket `h`.
    fileprivate func cursorRect(_ c: Cell, _ h: Int, _ vp: Viewport) -> CGRect {
        let x = vp.x(index: h, in: c.chart) + vp.bucketWidth(in: c.chart) / 2
        return CGRect(x: x - 0.5, y: c.chart.minY - 1, width: 1, height: c.chart.height + 2)
    }

    // MARK: - Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let vp = viewport(now)
        // All charts share one time axis, so only the x position within a column matters.
        hoverIndex = column(p.x).map { vp.index(atX: p.x, in: $0.chart) }
        hoverChart = cells().first { $0.frame.contains(p) }?.row.id
    }

    /// The chart in the column at `x`.
    private func column(_ x: CGFloat) -> Cell? { cells().first { x >= $0.chart.minX && x < $0.chart.maxX } }

    override func mouseExited(with event: NSEvent) {
        hoverIndex = nil
        hoverChart = nil
    }

    override func mouseDown(with event: NSEvent) {
        pressX = convert(event.locationInWindow, from: nil).x
    }

    /// Dragging across a chart picks a range to zoom into; a band shows it on every chart.
    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        mouseMoved(with: event) // the cursor follows: no moves come while the button is down
        let start = pressX ?? p.x // in case a menu doesn't deliver mouseDown
        pressX = start
        guard selection != nil || abs(p.x - start) >= Self.dragDistance, let c = column(start) else { return }
        let vp = viewport(now)
        let x = min(c.chart.maxX, max(c.chart.minX, p.x))
        selection = (vp.time(atX: start, in: c.chart), vp.time(atX: x, in: c.chart))
    }

    // Menus deliver mouseUp to custom item views and stay open. A click shows the chart alone or
    // goes back to the grid; the end of a drag zooms into the range dragged across.
    override func mouseUp(with event: NSEvent) {
        pressX = nil
        if let s = selection {
            selection = nil
            applyRange(ChartZoom.selected(from: s.from, to: s.to, now: now))
        } else if zoomed != nil {
            zoomed = nil
        } else {
            let p = convert(event.locationInWindow, from: nil)
            guard let c = cells().first(where: { $0.frame.contains(p) }) else { return }
            zoomed = c.row.id
        }
        mouseMoved(with: event) // the cursor at the pointer, in the new layout
    }

    // MARK: - Zooming in time

    /// A drag shorter than this is a click.
    private static let dragDistance: CGFloat = 4
    /// Where the button went down, while it is.
    private var pressX: CGFloat?
    /// The range being dragged across, as times.
    private var selection: (from: TimeInterval, to: TimeInterval)? { didSet { updateBand() } }

    /// Scrolling up and down zooms in and out around the pointer; sideways it moves through time.
    override func scrollWheel(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        // Not the glide after the fingers lift: it would zoom much further than meant.
        guard event.momentumPhase.isEmpty else { return }
        guard let c = column(p.x) else { super.scrollWheel(with: event); return }
        let dx = Double(event.scrollingDeltaX), dy = Double(event.scrollingDeltaY)
        let now = self.now, vp = viewport(now)
        // A mouse wheel moves in lines, a trackpad in points.
        let precise = event.hasPreciseScrollingDeltas
        if abs(dx) > abs(dy) {
            let points = precise ? dx : dx * 10
            applyRange(ChartZoom.panned(current(vp), by: -points / Double(c.chart.width) * vp.span, now: now))
        } else if dy != 0 {
            let factor = exp(-dy * (precise ? 0.01 : 0.15))
            applyRange(ChartZoom.zoomed(current(vp), by: factor, around: vp.time(atX: p.x, in: c.chart), now: now))
        }
        mouseMoved(with: event)
    }

    /// Pinching zooms around the pointer too.
    override func magnify(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let c = column(p.x), event.magnification > -0.9 else { return }
        let now = self.now, vp = viewport(now)
        applyRange(ChartZoom.zoomed(current(vp), by: 1 / (1 + Double(event.magnification)),
                               around: vp.time(atX: p.x, in: c.chart), now: now))
        mouseMoved(with: event)
    }

    /// A two-finger double tap goes back to the tab's whole window.
    override func smartMagnify(with event: NSEvent) {
        guard timeZoom != nil else { return }
        applyRange(.tier(tier))
        mouseMoved(with: event)
    }

    private func current(_ vp: Viewport) -> ChartZoom.Current {
        ChartZoom.Current(start: vp.start, span: vp.span, live: timeZoom?.live ?? true)
    }

    /// Shows the range a gesture led to (snapshots use it too), and tells `onRangeChange`.
    func applyRange(_ r: ChartZoom.Result) {
        switch r {
        case .zoom(let z):
            guard z != timeZoom else { return }
            hoverIndex = nil
            timeZoom = z
        case .tier(let t):
            guard t != tier || timeZoom != nil else { return }
            showTier(t)
        }
        onRangeChange?()
    }

    /// Shows the range being dragged across as a band on every chart, or hides it.
    private func updateBand() {
        guard window != nil else { return }
        let vp = viewport(now)
        for (c, l) in zip(cells(), overlay.cells) {
            guard let s = selection else { l.band.isHidden = true; continue }
            let a = max(c.chart.minX, vp.x(min(s.from, s.to), in: c.chart))
            let b = min(c.chart.maxX, vp.x(max(s.from, s.to), in: c.chart))
            l.band.frame = CGRect(x: a, y: c.chart.minY, width: max(0, b - a), height: c.chart.height)
            l.band.isHidden = false
        }
    }

    // MARK: - Drawing

    /// Draw count and time, collected while MemoryProbe is on (see MenuCycler).
    static var drawStats = (count: 0, seconds: 0.0)

    /// The bars, scale and titles. The overlay shows the rest, except offscreen (snapshots), where
    /// there are no layers: then the values are drawn here too.
    override func draw(_ dirtyRect: NSRect) {
        let t0 = MemoryProbe.enabled ? CACurrentMediaTime() : 0
        defer { if MemoryProbe.enabled { Self.drawStats.count += 1; Self.drawStats.seconds += CACurrentMediaTime() - t0 } }
        guard let ctx = NSGraphicsContext.current?.cgContext, let history else { return }
        let now = self.now, vp = viewport(now)
        let cap = HistoryStore.tiers[vp.tier].capacity
        let thresholds = Settings.shared.thresholds
        fitScale = Settings.shared.zoomCharts
        let isZoomed = zoomed != nil, offscreen = window == nil
        let ticks = timeTicks(from: vp.start, span: vp.span)
        let px = 1 / (window?.backingScaleFactor ?? 2)
        // A light menu turns grey over a dark wallpaper, and the faint fills go grey with it. A
        // white backing under the bars, fading out toward the base, keeps the fills light; over a
        // light wallpaper it changes next to nothing. Windows have an opaque background and skip it.
        let lightMenu = enclosingMenuItem != nil && effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
        let unsynced = Self.firstUnsynced(tier: vp.tier, syncedUntil: syncedUntil, now: now)
        let wholeWindow = vp.first == 0 && vp.last == cap - 1

        for c in cells() {
            let row = c.row, rect = c.chart
            let bw = vp.bucketWidth(in: rect), x0 = vp.x(index: vp.first, in: rect)

            (row.title as NSString).draw(at: NSPoint(x: c.origin.x, y: c.origin.y - 1),
                                         withAttributes: [.font: titleFont, .foregroundColor: NSColor.secondaryLabelColor])

            /// One series' averages and peaks for the buckets on screen.
            func load(_ s: Series, _ avg: inout [Float], _ mx: inout [Float]) {
                history.window(tier: vp.tier, series: s, now: now, avg: &avg, max: &mx)
                // Nothing after the copy, not even a short hole filled from the bucket before it.
                for i in unsynced..<cap { avg[i] = .nan; mx[i] = .nan }
                // Zoomed in: only the buckets on screen, so the scales fit what shows.
                if !wholeWindow { avg = Array(avg[vp.first...vp.last]); mx = Array(mx[vp.first...vp.last]) }
            }
            load(row.series, &avgBuf, &maxBuf)
            if case .mirrored(let down) = row.shape { load(down, &avgBuf2, &maxBuf2) }
            if let bc = row.barColors { load(bc.series, &colorBuf, &spareBuf) }
            if let line = row.line {
                for (k, s) in line.series.enumerated() {
                    if k == 0 { load(s, &lineBuf, &spareBuf); continue }
                    load(s, &lineBuf2, &spareBuf)
                    for i in lineBuf.indices where lineBuf2[i].isFinite {
                        lineBuf[i] = lineBuf[i].isFinite ? max(lineBuf[i], lineBuf2[i]) : lineBuf2[i]
                    }
                }
            }
            var r = range(row)
            // Both halves of a mirrored chart (reads and writes, received and sent) share one
            // scale, the larger of the two, so bars of the same height mean the same amount.
            var lowerHi = r.hi
            if case .mirrored = row.shape {
                r.hi = max(r.hi, range(row, lowerHalf: true).hi)
                lowerHi = r.hi
            }
            let limit = row.limit?(thresholds, latest)
            /// The bars, or with `backing` only the white backing under them.
            func bars(backing: Bool) {
                switch row.shape {
                case .up:
                    guard let bc = row.barColors, !backing else {
                        drawBars(ctx, rect, x0, bw, avgBuf, maxBuf, r.lo, r.hi, row.color, from: .bottom,
                                 warn: warnRange(row, limit: limit), backing: backing)
                        return
                    }
                    // One pass per color, with the other buckets left out.
                    let picks = colorBuf.map(bc.pick)
                    for (k, color) in bc.colors.enumerated() where picks.contains(k) {
                        let avg = avgBuf.indices.map { picks[$0] == k ? avgBuf[$0] : .nan }
                        let mx = maxBuf.indices.map { picks[$0] == k ? maxBuf[$0] : .nan }
                        drawBars(ctx, rect, x0, bw, avg, mx, r.lo, r.hi, color, from: .bottom,
                                 warn: warnRange(row, limit: limit))
                    }
                case .signed:
                    drawBars(ctx, rect, x0, bw, avgBuf, maxBuf, 0, r.hi, row.color, from: .center, backing: backing)
                case .mirrored:
                    var top = rect; top.size.height /= 2
                    var bottom = top; bottom.origin.y += top.height
                    drawBars(ctx, top, x0, bw, avgBuf, maxBuf, 0, r.hi, row.color, from: .bottom, backing: backing)
                    drawBars(ctx, bottom, x0, bw, avgBuf2, maxBuf2, 0, lowerHi, row.color2 ?? row.color, from: .top, backing: backing)
                }
            }

            // Chart: rounded track tinted with the chart's color; everything below is clipped to it.
            // The backing goes first, so the tint and the gridlines still show through the fill.
            ctx.saveGState()
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 4, cornerHeight: 4, transform: nil))
            ctx.clip()
            if lightMenu { bars(backing: true) }
            // The tint shows where there is data, or could be; the part not synced yet is grey.
            let syncX = unsynced == cap ? rect.maxX
                : min(rect.maxX, max(rect.minX, (vp.x(index: unsynced, in: rect) / px).rounded() * px))
            ctx.setFillColor(row.color.withAlphaComponent(0.08).cgColor)
            ctx.fill(CGRect(x: rect.minX, y: rect.minY, width: syncX - rect.minX, height: rect.height))
            let unsyncedRect = CGRect(x: syncX, y: rect.minY, width: rect.maxX - syncX, height: rect.height)
            if syncX < rect.maxX { drawUnsynced(ctx, unsyncedRect, px: px) }

            // Time gridlines, one device pixel wide, under the bars.
            ctx.setFillColor(NSColor.labelColor.withAlphaComponent(0.1).cgColor)
            for t in ticks {
                ctx.fill(CGRect(x: tickX(t, in: rect, start: vp.start, span: vp.span, px: px), y: rect.minY, width: px, height: rect.height))
            }

            bars(backing: false)

            // Warning limit as a dashed line, if it is inside the visible range (up to the part not synced yet).
            if let limit, limit > r.lo, limit < r.hi, syncX > rect.minX {
                let y = rect.maxY - CGFloat((limit - r.lo) / (r.hi - r.lo)) * rect.height
                ctx.setStrokeColor(NSColor.systemRed.withAlphaComponent(0.55).cgColor)
                ctx.setLineWidth(0.75)
                ctx.setLineDash(phase: 0, lengths: [2, 2])
                ctx.strokeLineSegments(between: [CGPoint(x: rect.minX, y: y), CGPoint(x: syncX, y: y)])
                ctx.setLineDash(phase: 0, lengths: [])
            }

            // The second value's line, over everything else in the chart, and its scale.
            if let line = row.line {
                let lr = range(line.scale, lineBuf, lineBuf)
                drawLine(ctx, rect, x0, bw, lineBuf, lr.lo, lr.hi, line.color)
                if syncX > rect.minX { drawTopRightLabel(ctx, line.axisLabel(lr.hi), in: rect, color: line.color) }
            }

            // Axis labels: smart-scaled charts don't start at zero, so they show what the top and
            // bottom mean. Charts whose scale follows the data or the Mac show it, as does a zoomed chart.
            // None while all of the window is after another Mac's copy: there is nothing to scale.
            var top: String?, bottom: String?
            if let fmt = row.axisLabel, syncX > rect.minX {
                if r.dataMin.isFinite, r.dataMax.isFinite {
                    top = fmt(r.dataMax); bottom = fmt(r.dataMin)
                } else if isZoomed || Self.labelsScale(row.scale) {
                    top = fmt(r.hi)
                    switch row.shape {
                    case .up: break
                    case .signed: bottom = fmt(-r.hi)
                    case .mirrored: bottom = fmt(lowerHi)
                    }
                }
            }
            if let top { drawAxisLabel(ctx, top, in: rect, atTop: true) }
            // A very short chart has room for one label only.
            var bottomText: String?
            if let bottom, top == nil || rect.height >= 2 * axisLabelH + 6 {
                drawAxisLabel(ctx, bottom, in: rect, atTop: false)
                bottomText = bottom
            }
            bottomLabels[row.id] = bottomText
            if syncX < rect.maxX {
                let chip = values(row, now: now, thresholds: thresholds).chip.map { chipRect($0, in: rect) }
                drawUnsyncedNote(ctx, in: unsyncedRect, avoiding: chip)
            }
            let hoverLabels = offscreen && hoverChart == row.id ? hoverTimeLabels(c, now: now) : nil
            if let hoverLabels { drawTimeLabels(ctx, hoverLabels.axis) }
            ctx.restoreGState()

            if offscreen {
                let v = values(row, now: now, thresholds: thresholds)
                if let line = labelLine(v, c) { drawLabel(v, line) }
                if let chip = v.chip { drawChip(chip, at: chipRect(chip, in: rect), hot: v.hot) }
                if let cursor = hoverLabels?.cursor { drawCursorTime(cursor) }
            }
        }
    }

    /// The part of another Mac's chart after its copy: a neutral grey with faint diagonal hatching,
    /// so it reads as "no data yet", not as a gap. The hatching is fixed to the view, so it doesn't
    /// crawl as the part grows with the clock.
    private func drawUnsynced(_ ctx: CGContext, _ r: CGRect, px: CGFloat) {
        ctx.saveGState()
        ctx.clip(to: r)
        ctx.setFillColor(NSColor.labelColor.withAlphaComponent(0.05).cgColor)
        ctx.fill(r)
        ctx.setStrokeColor(NSColor.labelColor.withAlphaComponent(0.09).cgColor)
        ctx.setLineWidth(1)
        let step: CGFloat = 5
        var x = (r.minX / step).rounded(.down) * step - r.height
        var lines: [CGPoint] = []
        while x < r.maxX {
            lines += [CGPoint(x: x, y: r.maxY), CGPoint(x: x + r.height, y: r.minY)]
            x += step
        }
        ctx.strokeLineSegments(between: lines)
        // Its edge, where the copy ends.
        ctx.setFillColor(NSColor.labelColor.withAlphaComponent(0.2).cgColor)
        ctx.fill(CGRect(x: r.minX, y: r.minY, width: px, height: r.height))
        ctx.restoreGState()
    }

    private static let unsyncedNote = "not synced yet"

    /// "not synced yet" in the middle of that part, left of the value chip if they would touch;
    /// left out where it doesn't fit.
    private func drawUnsyncedNote(_ ctx: CGContext, in r: CGRect, avoiding chip: CGRect?) {
        let w = ceil((Self.unsyncedNote as NSString).size(withAttributes: axisAttrs).width) + 4
        guard r.height >= axisLabelH + 4 else { return }
        var box = CGRect(x: r.midX - w / 2, y: (r.midY - axisLabelH / 2).rounded(), width: w, height: axisLabelH)
        if let chip, box.insetBy(dx: -3, dy: 0).intersects(chip) { box.origin.x = chip.minX - 4 - w }
        guard box.minX >= r.minX + 3, box.maxX <= r.maxX - 3 else { return }
        drawTag(ctx, Self.unsyncedNote, in: box)
    }

    /// An axis label in the chart's top- or bottom-left corner.
    private func drawAxisLabel(_ ctx: CGContext, _ text: String, in rect: CGRect, atTop: Bool) {
        drawTag(ctx, text, in: axisLabelBox(text, in: rect, atTop: atTop))
    }

    /// The scale of a chart's line (`Row.line`), in the line's color, in the top-right corner.
    private func drawTopRightLabel(_ ctx: CGContext, _ text: String, in rect: CGRect, color: NSColor) {
        let attrs = axisAttrs.merging([.foregroundColor: color]) { $1 }
        let w = (text as NSString).size(withAttributes: attrs).width
        drawTag(ctx, text, in: CGRect(x: rect.maxX - w - 6, y: rect.minY + 1.5, width: w + 4, height: axisLabelH), attrs: attrs)
    }

    private func axisLabelBox(_ text: String, in rect: CGRect, atTop: Bool) -> CGRect {
        let w = (text as NSString).size(withAttributes: axisAttrs).width
        return CGRect(x: rect.minX + 2, y: atTop ? rect.minY + 1.5 : rect.maxY - axisLabelH - 1.5, width: w + 4, height: axisLabelH)
    }

    /// Small axis text on a translucent backing like the value chip, so it stays readable over the bars.
    private func drawTag(_ ctx: CGContext, _ text: String, in box: CGRect,
                         attrs: [NSAttributedString.Key: Any]? = nil, padding: CGFloat = 2) {
        ctx.setFillColor(NSColor.windowBackgroundColor.withAlphaComponent(0.6).cgColor)
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
        ctx.fillPath()
        (text as NSString).draw(at: NSPoint(x: box.minX + padding, y: box.minY), withAttributes: attrs ?? axisAttrs)
    }

    // MARK: - Time axis

    /// A gridline at a local clock time, with its label.
    private struct Tick { let time: TimeInterval; let label: String; let width: CGFloat }
    /// Ticks only change when the range moves on.
    private var tickCache: (start: TimeInterval, span: TimeInterval, ticks: [Tick])?

    /// Ticks for the range from `start`, on local wall-clock boundaries, at most 7 (see
    /// Viewport.tickStep): every 10 seconds for 1m, every minute for 5m, 10 minutes for 1h, 4 hours
    /// for 24h ("0h", "4h"…), and for 7d every midnight, for 30d the 5th, 10th, 15th… of the month,
    /// labeled with the day ("10"). Zoomed-in ranges get the step that fits their length.
    private func timeTicks(from start: TimeInterval, span: TimeInterval) -> [Tick] {
        if let c = tickCache, c.start == start, c.span == span { return c.ticks }
        let full = Viewport.tickStep(span: span)
        // Steps of several days go a day at a time, labeling the days that divide by it.
        let everyDays = full > 86400 ? Int(full / 86400) : 1
        let step = min(full, 86400)
        let tz = TimeZone.current
        func offset(_ t: TimeInterval) -> TimeInterval { TimeInterval(tz.secondsFromGMT(for: Date(timeIntervalSince1970: t))) }
        func hhmm(_ s: Int) -> String { String(format: "%02d:%02d", s / 3600, s / 60 % 60) }
        var ticks: [Tick] = []
        // `wall` counts seconds as the local clock shows them, so steps land on round local times.
        var wall = ((start + offset(start)) / step).rounded(.up) * step
        while true {
            defer { wall += step }
            let t = wall - offset(wall - offset(wall)) // the moment the local clock shows `wall`
            if t >= start + span { break }
            guard t >= start, t > ticks.last?.time ?? -.infinity else { continue }
            let s = Int(wall.truncatingRemainder(dividingBy: 86400)) // seconds into the local day
            let text: String
            if step < 60 {
                text = s % 60 == 0 ? hhmm(s) : String(format: ":%02d", s % 60)
            } else if step < 3600 {
                text = hhmm(s)
            } else if step < 86400 {
                text = "\(s / 3600)h"
            } else {
                let day = Calendar.current.component(.day, from: Date(timeIntervalSince1970: t))
                guard day % everyDays == 0 else { continue }
                text = String(day)
            }
            ticks.append(Tick(time: t, label: text, width: ceil((text as NSString).size(withAttributes: timeAttrs).width)))
        }
        tickCache = (start, span, ticks)
        return ticks
    }

    /// x of a tick's gridline, on a device pixel.
    private func tickX(_ t: Tick, in rect: CGRect, start: TimeInterval, span: TimeInterval, px: CGFloat) -> CGFloat {
        ((rect.minX + CGFloat((t.time - start) / span) * rect.width) / px).rounded() * px
    }

    private struct TimeLabel: Equatable { let text: String; let box: CGRect }

    /// A chart's time labels: along its bottom edge, each centered on its gridline, a size smaller
    /// than the scale labels. The value chip shows over them. One that would run onto the bottom
    /// scale label, past the chart or onto the label before it is left out.
    private func timeLabels(in rect: CGRect, bottomLabel: String?, now: TimeInterval) -> [TimeLabel] {
        let vp = viewport(now), start = vp.start, span = vp.span
        let px = 1 / (window?.backingScaleFactor ?? 2)
        var lastMaxX = max(rect.minX - 1, bottomLabel.map { axisLabelBox($0, in: rect, atTop: false).maxX } ?? -.infinity)
        var labels: [TimeLabel] = []
        for t in timeTicks(from: start, span: span) {
            let w = t.width + 3
            let box = CGRect(x: tickX(t, in: rect, start: start, span: span, px: px) + px / 2 - w / 2, y: rect.maxY - timeLabelH - 1.5,
                             width: w, height: timeLabelH)
            guard box.minX >= lastMaxX + 2, box.maxX <= rect.maxX - 1 else { continue }
            labels.append(TimeLabel(text: t.label, box: box))
            lastMaxX = box.maxX
        }
        return labels
    }

    /// On the same backing as the scale labels.
    private func drawTimeLabels(_ ctx: CGContext, _ labels: [TimeLabel]) {
        for l in labels { drawTag(ctx, l.text, in: l.box, attrs: timeAttrs, padding: 1.5) }
    }

    private static func timeFormatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.dateFormat = format
        return f
    }
    private static let cursorTimeFormatters = (seconds: timeFormatter("HH:mm:ss"), minutes: timeFormatter("HH:mm"),
                                               days: timeFormatter("d HH:mm"))

    /// The time under the cursor (its bucket's start), centered on the cursor on the time labels'
    /// line and kept inside the chart: seconds for buckets under a minute, the day of the month
    /// from 30-minute buckets (7d, 30d) on.
    private func cursorTimeLabel(_ c: Cell, _ h: Int, now: TimeInterval) -> TimeLabel? {
        let vp = viewport(now), bucket = vp.bucket
        let f = bucket < 60 ? Self.cursorTimeFormatters.seconds : bucket < 1800 ? Self.cursorTimeFormatters.minutes
            : Self.cursorTimeFormatters.days
        let text = f.string(from: Date(timeIntervalSince1970: vp.windowStart + Double(h) * bucket))
        let w = ceil((text as NSString).size(withAttributes: timeAttrs).width) + 3
        let x = min(max(c.chart.minX + 1, cursorRect(c, h, vp).midX - w / 2), c.chart.maxX - 1 - w)
        return TimeLabel(text: text, box: CGRect(x: x, y: c.chart.maxY - timeLabelH - 1.5, width: w, height: timeLabelH))
    }

    /// A hovered chart's time labels, and the cursor's time label that shows over them.
    private func hoverTimeLabels(_ c: Cell, now: TimeInterval) -> (axis: [TimeLabel], cursor: TimeLabel?) {
        (timeLabels(in: c.chart, bottomLabel: bottomLabels[c.row.id], now: now), hoverIndex.flatMap { cursorTimeLabel(c, $0, now: now) })
    }

    /// Inverted, like the cursor: the label color as an opaque backing, so it stands out from and
    /// covers the time labels and the value under it.
    private func drawCursorTime(_ l: TimeLabel) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(NSColor.labelColor.withAlphaComponent(1).cgColor)
        ctx.addPath(CGPath(roundedRect: l.box, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
        ctx.fillPath()
        (l.text as NSString).draw(at: NSPoint(x: l.box.minX + 1.5, y: l.box.minY), withAttributes: cursorTimeAttrs)
    }

    /// Shows the time labels of the chart under the pointer in the overlay, or hides them. Each
    /// layer is redrawn only when what it shows changes.
    private func updateTimeLabels() {
        guard window != nil else { return }
        let cell = hoverChart.flatMap { id in cells().first { $0.row.id == id } }
        let labels = cell.map { hoverTimeLabels($0, now: now) }
        let axis = cell.flatMap { c in labels.map { (chart: c.chart, labels: $0.axis) } }
        if axis?.chart != shownTimeLabels?.chart || axis?.labels != shownTimeLabels?.labels {
            shownTimeLabels = axis
            if let axis, let first = axis.labels.first, let last = axis.labels.last {
                overlay.time.show(first.box.union(last.box)) { [weak self] in
                    guard let self, let ctx = NSGraphicsContext.current?.cgContext else { return }
                    ctx.addPath(CGPath(roundedRect: axis.chart, cornerWidth: 4, cornerHeight: 4, transform: nil))
                    ctx.clip()
                    self.drawTimeLabels(ctx, axis.labels)
                }
            } else {
                overlay.time.show(nil) {}
            }
        }
        let cursor = labels?.cursor
        if cursor != shownCursorTime {
            shownCursorTime = cursor
            overlay.cursorTime.show(cursor?.box) { [weak self] in if let cursor { self?.drawCursorTime(cursor) } }
        }
    }

    // MARK: - Cursor and values

    /// The value texts of one chart, placed as the layout setting says.
    fileprivate struct Values: Equatable {
        var labelMain: String?, labelDetail: String?, chip: String?
        /// The main value is at or over the warning limit: it shows in red, as in the menu bar.
        var hot = false
    }

    /// Values at the hovered moment, or live.
    private func values(_ row: Row, now: TimeInterval, thresholds: Thresholds) -> Values {
        let value: (Series) -> Float, live: Sample?, steady: (Series) -> Float
        let dataTier = viewport(now).tier
        if let h = hoverIndex, h >= Self.firstUnsynced(tier: dataTier, syncedUntil: syncedUntil, now: now) {
            value = { _ in .nan } // after another Mac's copy: nothing yet
            live = nil
            steady = value
        } else if let h = hoverIndex, let history {
            let v: (Series) -> Float = { history.value(tier: dataTier, series: $0, index: h, now: now) }
            let bucket = HistoryStore.tiers[dataTier].bucket
            let end = history.bucketStart(tier: dataTier, index: h, now: now) + bucket
            value = v
            live = nil
            steady = bucket >= Self.steadySpan ? v : { s in
                let a = history.average(series: s, seconds: Self.steadySpan, endingAt: end)
                return a.isFinite ? a : v(s)
            }
        } else {
            let l = latest, history = history
            value = { l?.value($0) ?? .nan }
            live = l
            steady = { s in
                let a = history?.average(series: s, seconds: Self.steadySpan, endingAt: now) ?? .nan
                return a.isFinite ? a : (l?.value(s) ?? .nan)
            }
        }
        let t = row.text(value, live, TextContext(latest: latest, steady: steady))
        let hot = row.limit?(thresholds, latest).map { value(row.series) >= $0 } ?? false
        switch layout.value {
        case .chart: return Values(chip: [t.main, t.detail].compactMap { $0 }.joined(separator: " · "), hot: hot)
        case .label: return Values(labelMain: t.main, labelDetail: t.detail, hot: hot)
        case .split: return Values(labelDetail: t.detail, chip: t.main, hot: hot)
        }
    }

    private func scheduleHoverValues() {
        guard hoverValuesTimer == nil else { return }
        let wait = lastHoverValues + 1.0 / 30 - CACurrentMediaTime()
        guard wait > 0 else { showHoverValues(); return }
        let t = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            self?.hoverValuesTimer = nil
            self?.showHoverValues()
        }
        RunLoop.main.add(t, forMode: .common) // also while the menu tracks the mouse
        hoverValuesTimer = t
    }

    private func showHoverValues() {
        lastHoverValues = CACurrentMediaTime()
        updateOverlay()
        let now = self.now
        let vp = viewport(now)
        onHover?(hoverIndex.map { vp.windowStart + Double($0) * vp.bucket })
    }

    private func updateCursors() {
        guard window != nil else { return }
        let vp = viewport(now)
        for (c, l) in zip(cells(), overlay.cells) {
            if let h = hoverIndex { l.cursor.frame = cursorRect(c, h, vp) }
            l.cursor.isHidden = hoverIndex == nil
        }
    }

    /// Moves the cursors and redraws the value texts that changed, all in plain layers (see
    /// TextLayer.swift for why). The layers show the changes with the next screen refresh.
    private func updateOverlay() {
        // Offscreen (snapshots) there are no layers to show; draw(_:) draws the values then.
        overlay.isHidden = window == nil
        guard window != nil else { return }
        let cs = cells(), now = self.now, thresholds = Settings.shared.thresholds, vp = viewport(now)
        overlay.prepare(count: cs.count)
        for (c, l) in zip(cs, overlay.cells) {
            if let h = hoverIndex { l.cursor.frame = cursorRect(c, h, vp) }
            l.cursor.isHidden = hoverIndex == nil
            let v = values(c.row, now: now, thresholds: thresholds)
            guard v != l.values || c.chart != l.chart || c.origin != l.origin else { continue }
            l.values = v
            l.chart = c.chart
            l.origin = c.origin
            let line = labelLine(v, c)
            l.label.show(line?.rect) { [weak self] in if let line { self?.drawLabel(v, line) } }
            let chip = v.chip.map { (text: $0, rect: chipRect($0, in: c.chart)) }
            l.chip.show(chip?.rect) { [weak self] in if let chip { self?.drawChip(chip.text, at: chip.rect, hot: v.hot) } }
        }
        updateTimeLabels()
        updateBand()
    }

    /// The label-row values, laid out right-aligned on the label row. `detail` is the part of the
    /// details that fits.
    private struct LabelLine { let rect: CGRect; let mainX: CGFloat; let detailX: CGFloat; let detail: String? }

    /// Details that would run into the title lose their last " · " parts, as many as it takes (all
    /// of them in a narrow chart).
    private func labelLine(_ v: Values, _ c: Cell) -> LabelLine? {
        let mainW = v.labelMain.map { ($0 as NSString).size(withAttributes: mainAttrs).width } ?? 0
        let mainX = c.chart.maxX - mainW
        let right = v.labelMain != nil ? mainX - 6 : c.chart.maxX
        let titleEnd = c.origin.x + (c.row.title as NSString).size(withAttributes: [.font: titleFont]).width + 8
        var parts = v.labelDetail?.components(separatedBy: " · ") ?? []
        var detail: String? { parts.isEmpty ? nil : parts.joined(separator: " · ") }
        var detailW: CGFloat { detail.map { ($0 as NSString).size(withAttributes: detailAttrs).width } ?? 0 }
        // Where it's too long: the last parts go, and then the first one's shorter form, if it has one.
        while !parts.isEmpty, right - detailW < titleEnd {
            if parts.count == 1, let short = c.row.shorten?(parts[0]), short != parts[0] { parts[0] = short } else { parts.removeLast() }
        }
        guard mainW + detailW > 0 else { return nil }
        let detailX = right - detailW
        return LabelLine(rect: CGRect(x: detailX, y: c.origin.y - 0.5, width: c.chart.maxX - detailX, height: 13),
                         mainX: mainX, detailX: detailX, detail: detail)
    }

    /// Main value in the label color (red when over the limit), details dimmer before it.
    private func drawLabel(_ v: Values, _ line: LabelLine) {
        (v.labelMain as NSString?)?.draw(at: NSPoint(x: line.mainX, y: line.rect.minY), withAttributes: v.hot ? hotMainAttrs : mainAttrs)
        (line.detail as NSString?)?.draw(at: NSPoint(x: line.detailX, y: line.rect.minY), withAttributes: detailAttrs)
    }

    /// The value chip in the chart's bottom-right corner.
    private func chipRect(_ text: String, in rect: CGRect) -> CGRect {
        let size = (text as NSString).size(withAttributes: chipAttrs)
        return CGRect(x: rect.maxX - size.width - 8, y: rect.maxY - size.height - 3, width: size.width + 6, height: size.height + 1)
    }

    /// Small value chip, translucent so bars still show around it.
    private func drawChip(_ text: String, at chip: CGRect, hot: Bool) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(NSColor.windowBackgroundColor.withAlphaComponent(0.75).cgColor)
        ctx.addPath(CGPath(roundedRect: chip, cornerWidth: 3, cornerHeight: 3, transform: nil))
        ctx.fillPath()
        (text as NSString).draw(at: NSPoint(x: chip.minX + 3, y: chip.minY + 0.5), withAttributes: hot ? hotChipAttrs : chipAttrs)
    }

    /// Over the charts: per chart a cursor layer, which only ever moves, and two small text
    /// layers, redrawn when their text changes.
    private final class Overlay: LayerHostView {
        final class CellLayers {
            /// `band` shows the range being dragged across, under the bars' read-outs.
            let cursor = StillLayer(), band = StillLayer(), label: TextLayer, chip: TextLayer
            var values: Values?
            var chart = CGRect.null, origin = CGPoint.zero
            init(label: TextLayer, chip: TextLayer) { self.label = label; self.chip = chip }
        }
        private(set) var cells: [CellLayers] = []
        /// The hovered chart's time labels, under the value chips.
        private(set) lazy var time: TextLayer = {
            let t = addTextLayer()
            t.zPosition = -1
            return t
        }()
        /// The time under the cursor, over everything.
        private(set) lazy var cursorTime: TextLayer = {
            let t = addTextLayer()
            t.zPosition = 1
            return t
        }()

        /// One set of layers per chart on screen.
        func prepare(count: Int) {
            guard cells.count != count else { return }
            while cells.count > count {
                let c = cells.removeLast()
                [c.cursor, c.band, c.label, c.chip].forEach { $0.removeFromSuperlayer() }
            }
            while cells.count < count {
                let c = CellLayers(label: addTextLayer(), chip: addTextLayer())
                c.cursor.isHidden = true
                c.band.isHidden = true
                c.band.zPosition = -2
                layer?.addSublayer(c.cursor)
                layer?.addSublayer(c.band)
                cells.append(c)
            }
            restyle()
        }

        override func restyle() {
            super.restyle()
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let color = NSColor.labelColor.withAlphaComponent(0.6).cgColor
                let band = NSColor.controlAccentColor.withAlphaComponent(0.22).cgColor
                for c in cells { c.cursor.backgroundColor = color; c.band.backgroundColor = band }
            }
        }
    }

    /// Visible value range for a row (or for the lower half of a mirrored chart), plus the data's
    /// own min/max (for smart-scale labels).
    private func range(_ row: Row, lowerHalf: Bool = false) -> (lo: Float, hi: Float, dataMin: Float, dataMax: Float) {
        lowerHalf ? range(row.scale, avgBuf2, maxBuf2) : range(row.scale, avgBuf, maxBuf)
    }

    private func range(_ scale: Scale, _ avgs: [Float], _ peaks: [Float]) -> (lo: Float, hi: Float, dataMin: Float, dataMax: Float) {
        Self.range(scale, avgs, peaks, latest: latest, fit: fitScale)
    }

    /// Visible value range for `scale` over a window's averages and peaks; `fit` is "Zoom Temp, RAM
    /// and Storage". Also used by the terminal view.
    static func range(_ scale: Scale, _ avgs: [Float], _ peaks: [Float], latest: Sample?,
                      fit: Bool) -> (lo: Float, hi: Float, dataMin: Float, dataMax: Float) {
        let maxAbs = { (b: [Float]) in b.lazy.filter(\.isFinite).map { abs($0) }.max() ?? 0 }
        switch scale {
        case .fixed(let v):
            return (0, v, .nan, .nan)
        case .ramTotal:
            return (0, latest?.ramTotalGB ?? max(1, maxAbs(peaks)), .nan, .nan)
        case .storageTotal:
            return (0, (latest?.storageTotalGB).flatMap { $0 > 0 ? $0 : nil } ?? max(1, maxAbs(peaks)), .nan, .nan)
        case .fanMax:
            return (0, (latest?.fanMax).flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 6000, .nan, .nan)
        case .auto(let minV):
            return (0, Self.roundUp(max(minV, maxAbs(peaks) * 1.05)), .nan, .nan)
        case .smart(_, let otherwise) where !fit:
            return range(otherwise, avgs, peaks, latest: latest, fit: fit)
        case .smart(let minSpan, _):
            let lows = avgs.filter(\.isFinite), highs = peaks.filter(\.isFinite)
            guard let dMin = lows.min(), let dMax = highs.max() ?? lows.max() else { return (0, 1, .nan, .nan) }
            var lo = dMin, hi = max(dMax, dMin)
            if hi - lo < minSpan { let mid = (lo + hi) / 2; lo = mid - minSpan / 2; hi = mid + minSpan / 2 }
            let pad = (hi - lo) * 0.12
            return (max(0, lo - pad), hi + pad, dMin, dMax)
        }
    }

    /// Whether the grid labels a chart's scale: only scales that follow the data (power, battery,
    /// disk) or the Mac (fan max). 0–100% charts, temperature (0–100°), RAM and storage (0 to
    /// total) need none. With "Zoom Temp, RAM and Storage" on, those show the data's min and max instead.
    private static func labelsScale(_ scale: Scale) -> Bool {
        switch scale {
        case .auto, .fanMax: return true
        case .fixed, .ramTotal, .storageTotal: return false
        case .smart(_, let otherwise): return labelsScale(otherwise)
        }
    }

    /// The next round number up (1, 1.5, 2, 2.5, 3, 4, 5, 6 or 8 times a power of ten), so a
    /// scale label reads "20W", not "17.3W".
    static func roundUp(_ v: Float) -> Float {
        guard v > 0, v.isFinite else { return v }
        let p = pow(10, floor(log10(v)))
        return ([1, 1.5, 2, 2.5, 3, 4, 5, 6, 8] as [Float]).first { $0 * p >= v * 0.9999 }.map { $0 * p } ?? 10 * p
    }

    private enum Anchor { case bottom, top, center }

    /// Opacity of the white backing under the bars in a light menu, at full height (clear at the base).
    private static let menuBacking: CGFloat = 0.6

    /// Opacity of the average's gradient fill at the top and the bottom of the chart.
    private static let avgAlpha: (tip: CGFloat, base: CGFloat) = (0.5, 0.04)

    /// How far below the warning limit bars start turning red, as a share of the chart's full
    /// (unzoomed) scale: 25 points for percentages and temperatures, a quarter of total RAM.
    static let warnBand: Float = 0.25

    /// Where the red blend starts and ends for a row, or nil without a limit.
    private func warnRange(_ row: Row, limit: Float?) -> (start: Float, limit: Float)? {
        guard let limit, limit > 0 else { return nil }
        var full = row.scale
        if case .smart(_, let otherwise) = full { full = otherwise }
        return (max(0, limit - Self.warnBand * range(full, avgBuf, maxBuf).hi), limit)
    }

    /// Bars per bucket, no smoothing: a faint layer for the bucket max, a gradient fill for the
    /// average (strong at the tip, nearly clear at the base), and a crisp stepped edge on top.
    /// Bar `i` starts at `x0 + i * bw`; zoomed in, the first and last can reach past the chart.
    ///
    /// With a warning range (`warn`), the color follows the value: the chart's color below
    /// `start`, blending into red up to `limit`, red from there up. It depends on the value, not on
    /// the bar's height, so it means the same on a zoomed-in scale.
    ///
    /// With `backing`, it only fills the area the bars cover (peaks and average) with white, fading
    /// from `menuBacking` at full height to clear at the base.
    private func drawBars(_ ctx: CGContext, _ rect: CGRect, _ x0: CGFloat, _ bw: CGFloat, _ avg: [Float], _ mx: [Float],
                          _ lo: Float, _ hi: Float, _ color: NSColor, from anchor: Anchor,
                          warn: (start: Float, limit: Float)? = nil, backing: Bool = false) {
        guard hi > lo else { return }
        // Buckets touch (a stepped area under the edge line); the slight overlap avoids hairline seams.
        let width = bw + 0.3
        let span = hi - lo

        func height(_ v: Float) -> CGFloat {
            switch anchor {
            case .center: return CGFloat(min(1, abs(v) / hi)) * rect.height / 2
            default: return CGFloat(min(1, max(0, (v - lo) / span))) * rect.height
            }
        }
        /// y of the bar's tip.
        func tip(_ v: Float) -> CGFloat {
            let h = height(v)
            switch anchor {
            case .bottom: return rect.maxY - h
            case .top: return rect.minY + h
            case .center: return v > 0 ? rect.midY - h : rect.midY + h
            }
        }
        func barRect(_ i: Int, _ v: Float) -> CGRect {
            let x = x0 + CGFloat(i) * bw, t = tip(v)
            switch anchor {
            case .bottom: return CGRect(x: x, y: t, width: width, height: rect.maxY - t)
            case .top: return CGRect(x: x, y: rect.minY, width: width, height: t - rect.minY)
            case .center: return CGRect(x: x, y: min(t, rect.midY), width: width, height: abs(rect.midY - t))
            }
        }
        let visible: (Float) -> Bool = { $0.isFinite && height($0) > 0.01 }
        /// Fills the current path with a gradient over the chart: its first color at full height
        /// (where the tips reach), its last at the anchor.
        func fillTipToBase(_ gradient: CGGradient) {
            ctx.saveGState()
            ctx.clip()
            switch anchor {
            case .bottom:
                ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: rect.minY), end: CGPoint(x: 0, y: rect.maxY), options: [])
            case .top:
                ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: rect.maxY), end: CGPoint(x: 0, y: rect.minY), options: [])
            case .center:
                ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: rect.minY), end: CGPoint(x: 0, y: rect.midY), options: [])
                ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: rect.maxY), end: CGPoint(x: 0, y: rect.midY), options: [])
            }
            ctx.restoreGState()
        }

        if backing {
            // One path, clipped once (nonzero winding), so overlapping bars don't stack the alpha.
            // It fades out toward the base like the average's fill.
            let area = CGMutablePath()
            for (i, v) in mx.enumerated() where visible(v) { area.addRect(barRect(i, v)) }
            for (i, v) in avg.enumerated() where visible(v) { area.addRect(barRect(i, v)) }
            if !area.isEmpty, let g = CGGradient(colorsSpace: nil, colors: [NSColor.white.withAlphaComponent(Self.menuBacking).cgColor,
                                                                           NSColor.white.withAlphaComponent(0).cgColor] as CFArray,
                                                 locations: [0, 1]) {
                ctx.addPath(area)
                fillTipToBase(g)
            }
            return
        }

        // Warning colors, only for upward bars and only when some value reaches the fade.
        let heat: ((CGFloat, CGFloat) -> CGGradient?)? = {
            guard anchor == .bottom, let warn, warn.limit > warn.start,
                  mx.contains(where: { $0 > warn.start }) || avg.contains(where: { $0 > warn.start }) else { return nil }
            return { top, bottom in
                Self.heatGradient(color, lo: lo, hi: hi, fadeStart: warn.start, limit: warn.limit, alpha: (top, bottom))
            }
        }()
        /// Fills the current path with a top-to-bottom gradient over the chart.
        func fill(_ gradient: CGGradient) {
            ctx.saveGState()
            ctx.clip()
            ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: rect.minY), end: CGPoint(x: 0, y: rect.maxY), options: [])
            ctx.restoreGState()
        }

        // Peaks: faint solid bars.
        let peaks = CGMutablePath()
        for (i, v) in mx.enumerated() where visible(v) { peaks.addRect(barRect(i, v)) }
        if !peaks.isEmpty {
            ctx.addPath(peaks)
            if let g = heat?(0.16, 0.16) {
                fill(g)
            } else {
                ctx.setFillColor(color.withAlphaComponent(0.16).cgColor)
                ctx.fillPath()
            }
        }

        // Average: gradient fill, clipped to the bars.
        let path = CGMutablePath()
        for (i, v) in avg.enumerated() where visible(v) { path.addRect(barRect(i, v)) }
        if !path.isEmpty, let g = heat?(Self.avgAlpha.tip, Self.avgAlpha.base) {
            ctx.addPath(path)
            fill(g)
        } else if !path.isEmpty, let gradient = CGGradient(colorsSpace: nil, colors: [color.withAlphaComponent(Self.avgAlpha.tip).cgColor,
                                                                                    color.withAlphaComponent(Self.avgAlpha.base).cgColor] as CFArray,
                                                          locations: [0, 1]) {
            ctx.addPath(path)
            fillTipToBase(gradient)
        }

        // Edge: a stepped line along the tips; it breaks at gaps (no data).
        let edge = CGMutablePath()
        var last = -2
        for (i, v) in avg.enumerated() where v.isFinite {
            let x = x0 + CGFloat(i) * bw, y = tip(v)
            if i == last + 1 { edge.addLine(to: CGPoint(x: x, y: y)) } else { edge.move(to: CGPoint(x: x, y: y)) }
            edge.addLine(to: CGPoint(x: x + bw, y: y))
            last = i
        }
        ctx.setLineWidth(1)
        ctx.setLineJoin(.miter)
        ctx.addPath(edge)
        if !edge.isEmpty, let g = heat?(0.95, 0.95) {
            ctx.replacePathWithStrokedPath()
            fill(g)
        } else {
            ctx.setStrokeColor(color.withAlphaComponent(0.95).cgColor)
            ctx.strokePath()
        }

        if anchor == .center {
            ctx.setFillColor(NSColor.labelColor.withAlphaComponent(0.15).cgColor)
            ctx.fill(CGRect(x: rect.minX, y: rect.midY - 0.25, width: rect.width, height: 0.5))
        }
    }

    /// A line through the buckets' averages, at the middle of each bucket, from `lo` at the bottom
    /// to `hi` at the top (fans off run along the bottom). It breaks at gaps (no data).
    private func drawLine(_ ctx: CGContext, _ rect: CGRect, _ x0: CGFloat, _ bw: CGFloat, _ values: [Float],
                          _ lo: Float, _ hi: Float, _ color: NSColor) {
        guard hi > lo else { return }
        let path = CGMutablePath(), h = rect.height - 2
        var drawing = false
        for (i, v) in values.enumerated() {
            guard v.isFinite else { drawing = false; continue }
            let p = CGPoint(x: x0 + (CGFloat(i) + 0.5) * bw, y: rect.maxY - 1 - CGFloat(min(1, max(0, (v - lo) / (hi - lo)))) * h)
            if drawing { path.addLine(to: p) } else { path.move(to: p); path.addLine(to: CGPoint(x: p.x + 0.01, y: p.y)) }
            drawing = true
        }
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setStrokeColor(color.withAlphaComponent(0.95).cgColor)
        ctx.setLineWidth(1.25)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// A top-to-bottom gradient over a chart showing `lo...hi`, colored by the value at each height:
    /// `color` below `fadeStart`, red from `limit` up, blended in between. The blend is mixed in
    /// OKLab, so it changes evenly (purple → rose → red) instead of passing through a brighter
    /// magenta. Alpha runs from `alpha.top` to `alpha.bottom`.
    private static func heatGradient(_ color: NSColor, lo: Float, hi: Float, fadeStart: Float, limit: Float,
                                     alpha: (top: CGFloat, bottom: CGFloat)) -> CGGradient? {
        guard let a = color.usingColorSpace(.sRGB), let b = NSColor.systemRed.usingColorSpace(.sRGB) else { return nil }
        let span = hi - lo
        // Position from the top (0) to the bottom (1) of the value v.
        func loc(_ v: Float) -> CGFloat { CGFloat(min(1, max(0, (hi - v) / span))) }
        let la = OKLab(a), lb = OKLab(b)
        func colorAt(_ l: CGFloat) -> CGColor {
            let v = hi - Float(l) * span
            let x = CGFloat(min(1, max(0, (v - fadeStart) / (limit - fadeStart))))
            let w = x * x * (3 - 2 * x) // eases in and out of the blend
            let mix = { (p: CGFloat, q: CGFloat) in p + (q - p) * w }
            return OKLab(L: mix(la.L, lb.L), a: mix(la.a, lb.a), b: mix(la.b, lb.b))
                .cgColor(alpha: alpha.top + (alpha.bottom - alpha.top) * l)
        }
        // Outside the blend the color is constant, so the ends and a few steps inside it are enough.
        let top = loc(limit), bottom = loc(fadeStart)
        var stops: [CGFloat] = [0, 1, top, bottom]
        if bottom > top { stops += (1..<8).map { top + (bottom - top) * CGFloat($0) / 8 } }
        stops = Array(Set(stops)).sorted()
        return CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map(colorAt) as CFArray, locations: stops)
    }
}

extension ChartsView {
    /// Battery watts this close to 0 count as neither charging nor draining (full, or on hold).

    private static func rpm(_ v: Float) -> String { v.isFinite ? "\(Int(v.rounded())) rpm" : Fmt.dash }

    /// "2400 rpm", "2400 / 2450 rpm" with two fans, or "fan off" / "fans off".
    private static func fanText(_ a: Float, _ b: Float?) -> String {
        let all = [a] + (b.map { [$0] } ?? [])
        if all.allSatisfy({ $0.isFinite && $0 < 1 }) { return all.count > 1 ? "fans off" : "fan off" }
        return all.map { $0.isFinite ? "\(Int($0.rounded()))" : Fmt.dash }.joined(separator: " / ") + " rpm"
    }

    /// Rows for the chosen charts, in order. Battery and fans are skipped on Macs that don't have them.
    static func rows(for ids: [ChartID], hasBattery: Bool, fanCount: Int) -> [Row] {
        ids.compactMap { id -> Row? in
            switch id {
            case .cpu:
                return Row(id: id, series: .cpu, shape: .up, scale: .fixed(100), color: .systemIndigo, color2: nil) { v, _, _ in
                    let e = v(.ecpu), p = v(.pcpu)
                    return (Fmt.pct(v(.cpu)), e.isFinite && p.isFinite ? "E \(Int(e.rounded())) · P \(Int(p.rounded()))" : nil)
                }.with(axis: Fmt.pct, limit: { t, _ in t.cpu })
            case .gpu:
                return Row(id: id, series: .gpu, shape: .up, scale: .fixed(100), color: .systemIndigo, color2: nil) { v, _, _ in
                    (Fmt.pct(v(.gpu)), nil)
                }.with(axis: Fmt.pct, limit: { t, _ in t.gpu })
            case .ram:
                return Row(id: id, series: .ram, shape: .up, scale: .smart(minSpan: 2, otherwise: .ramTotal), color: .systemGreen, color2: nil) { v, live, _ in
                    var main = Fmt.gb(v(.ram))
                    if let total = live?.ramTotalGB, total.isFinite { main += " / " + Fmt.gb(total) }
                    let sw = v(.swap)
                    return (main, sw.isFinite && sw > 0.05 ? "swap " + Fmt.gb(sw) : nil)
                }.with(axis: Fmt.gb, limit: { t, s in s.map { $0.ramTotalGB * t.ram / 100 } })
            case .power:
                return Row(id: id, series: .sysPower, shape: .up, scale: .auto(min: 10), color: .systemOrange, color2: nil) { v, _, _ in
                    (Fmt.watts(v(.sysPower)), "CPU " + Fmt.num(v(.cpuPower)) + " · GPU " + Fmt.num(v(.gpuPower)))
                }.with(axis: Fmt.watts)
            case .battery:
                guard hasBattery else { return nil }
                return Row(id: id, series: .batteryW, shape: .signed, scale: .auto(min: 10), color: .systemOrange, color2: nil) { v, _, _ in
                    (Fmt.signedWatts(v(.batteryW)), Fmt.pct(v(.batteryPct)))
                }.with(axis: Fmt.signedWatts)
            case .temp:
                return Row(id: id, series: .cpuTemp, shape: .up, scale: .smart(minSpan: 6, otherwise: .fixed(100)), color: .systemOrange, color2: nil) { v, _, _ in
                    (Fmt.temp(v(.cpuTemp)), "GPU " + Fmt.temp(v(.gpuTemp)))
                }.with(axis: Fmt.temp, limit: { t, _ in t.temp })
            case .fans:
                guard fanCount > 0 else { return nil }
                return Row(id: id, series: .fan0, shape: .up, scale: .fanMax, color: .systemGray, color2: nil) { v, _, _ in
                    let a = v(.fan0), b = v(.fan1)
                    let fmt: (Float) -> String = { $0.isFinite ? "\(Int($0.rounded()))" : Fmt.dash }
                    return ((fanCount > 1 ? fmt(a) + " / " + fmt(b) : fmt(a)) + " rpm", nil)
                }.with(axis: rpm)
            case .disk:
                return Row(id: id, series: .diskRead, shape: .mirrored(.diskWrite), scale: .auto(min: 10),
                           color: .systemBlue, color2: .systemPink) { v, _, _ in
                    ("R " + Fmt.num(v(.diskRead)) + " · W " + Fmt.num(v(.diskWrite)) + " MB/s", nil)
                }.with(axis: { $0 >= 999.5 ? Fmt.num($0 / 1000) + " GB/s" : Fmt.num($0) + " MB/s" })
            case .diskOps:
                // Operations per second: many small reads or writes slow the Mac down while the
                // MB/s stay low. Idle is usually well under 1000.
                return Row(id: id, series: .diskReadOps, shape: .mirrored(.diskWriteOps), scale: .auto(min: 1000),
                           color: .systemBlue, color2: .systemPink) { v, _, _ in
                    ("R " + Fmt.ops(v(.diskReadOps)) + " · W " + Fmt.ops(v(.diskWriteOps)) + " ops/s", nil)
                }.with(axis: { Fmt.ops($0) + " ops/s" })
            case .network:
                // Received on top, sent below, over Ethernet and Wi-Fi. Idle is a few KB/s, so
                // the scale starts at 100 KB/s.
                return Row(id: id, series: .netIn, shape: .mirrored(.netOut), scale: .auto(min: 0.1),
                           color: .systemBlue, color2: .systemPink) { v, _, _ in
                    ("↓ " + Fmt.netShort(v(.netIn)) + " · ↑ " + Fmt.netShort(v(.netOut)) + "/s", nil)
                }.with(axis: Fmt.netRate)
            case .batteryLevel:
                // The charge over time, 0–100%, with the charge/discharge watts beside it.
                guard hasBattery else { return nil }
                return Row(id: id, series: .batteryPct, shape: .up, scale: .fixed(100), color: .systemGreen, color2: nil) { v, _, _ in
                    (Fmt.pct(v(.batteryPct)), Fmt.signedWatts(v(.batteryW)))
                }.with(axis: Fmt.pct)
            case .batteryTime:
                // Battery level, with each bar colored by what the battery did then: draining
                // (orange, as on the Battery chart), charging (green), or neither (grey: full, or
                // charging on hold). The time: now, macOS's estimate when it has one; otherwise,
                // and on past bars, the app's own (BatteryEstimate), from the watts over 2 minutes.
                guard hasBattery else { return nil }
                return Row(id: id, series: .batteryPct, shape: .up, scale: .fixed(100), color: .systemGreen, color2: nil) { v, live, c in
                    let ours = BatteryEstimate.text(pct: v(.batteryPct), batteryW: v(.batteryW), chargeW: c.steady(.batteryW),
                                                    systemW: c.steady(.sysPower), capacityWh: c.latest?.batteryWh ?? .nan)
                    let time = if let live { Fmt.batteryTime(live, estimate: ours) } else { ours }
                    // The time first: where the label row is short, the watts go (the color shows them),
                    // and then the words after the time.
                    let watts = Fmt.signedWatts(v(.batteryW))
                    return (Fmt.pct(v(.batteryPct)), time.map { $0 + " · " + watts } ?? watts)
                }.with(axis: Fmt.pct)
                 .with(barColors: BarColors(series: .batteryW, colors: [.systemOrange, .systemGreen, .systemGray]) { w in
                     w < -BatteryEstimate.idleW ? 0 : w > BatteryEstimate.idleW ? 1 : 2
                 })
                 .with(shorten: BatteryEstimate.short)
            case .tempFans:
                // The temperature as on Temp, with the fans' speed as a line over it, from 0 to
                // their top speed. On a Mac without fans it is the Temp chart.
                let temp = Row(id: id, series: .cpuTemp, shape: .up, scale: .smart(minSpan: 6, otherwise: .fixed(100)),
                               color: .systemOrange, color2: nil) { v, _, _ in
                    let gpu = "GPU " + Fmt.temp(v(.gpuTemp))
                    return (Fmt.temp(v(.cpuTemp)), fanCount > 0 ? gpu + " · " + fanText(v(.fan0), fanCount > 1 ? v(.fan1) : nil) : gpu)
                }.with(axis: Fmt.temp, limit: { t, _ in t.temp })
                guard fanCount > 0 else { return temp }
                return temp.with(line: Line(series: fanCount > 1 ? [.fan0, .fan1] : [.fan0], scale: .fanMax,
                                            color: .systemBlue, axisLabel: rpm))
            case .storage:
                // The startup disk's used space, 0 to its size, and what is free. The size is the
                // newest reading's, so past bars show what was free then too.
                return Row(id: id, series: .storageUsed, shape: .up, scale: .smart(minSpan: 5, otherwise: .storageTotal),
                           color: .systemBlue, color2: nil) { v, live, c in
                    let used = v(.storageUsed), total = c.latest?.storageTotalGB ?? .nan
                    return (Fmt.storage(used) + (live != nil && total.isFinite ? " / " + Fmt.storage(total) : ""),
                            (total - used).isFinite ? Fmt.storage(max(0, total - used)) + " free" : nil)
                }.with(axis: Fmt.storage)
            }
        }
    }
}

/// A color in OKLab, a color space where equal steps look like equal changes. Mixing two colors
/// here gives an even blend, without the brighter band a mix of hues (HSB) gives.
private struct OKLab {
    var L: CGFloat, a: CGFloat, b: CGFloat

    init(L: CGFloat, a: CGFloat, b: CGFloat) { self.L = L; self.a = a; self.b = b }

    /// From an sRGB color.
    init(_ c: NSColor) {
        func linear(_ x: CGFloat) -> CGFloat { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        let r = linear(c.redComponent), g = linear(c.greenComponent), bl = linear(c.blueComponent)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * bl)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * bl)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * bl)
        L = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        b = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
    }

    func cgColor(alpha: CGFloat) -> CGColor {
        let l = pow(L + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m = pow(L - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s = pow(L - 0.0894841775 * a - 1.2914855480 * b, 3)
        func encode(_ x: CGFloat) -> CGFloat {
            let x = min(1, max(0, x))
            return x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055
        }
        return CGColor(srgbRed: encode(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
                       green: encode(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
                       blue: encode(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s), alpha: alpha)
    }
}
