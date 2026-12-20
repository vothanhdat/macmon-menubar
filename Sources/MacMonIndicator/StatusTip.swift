import AppKit

/// When the menu bar item's tooltip is up. An enter event only starts the watch: from then on the
/// mouse's actual position decides, so no exit event is needed for the tooltip to go away.
struct TipHover {
    static let delay: TimeInterval = 1

    private(set) var visible = false
    private var enteredAt: TimeInterval?
    private var dismissed = false   // the menu was opened during this hover

    var menuOpen = false {
        didSet {
            guard menuOpen else { return }
            dismissed = true
            visible = false
        }
    }

    mutating func enter(now: TimeInterval) {
        guard enteredAt == nil else { return }
        enteredAt = now
        dismissed = menuOpen
    }

    /// Returns whether the mouse is still worth watching.
    mutating func update(over: Bool, now: TimeInterval) -> Bool {
        guard over, let enteredAt else {
            enteredAt = nil
            dismissed = false
            visible = false
            return false
        }
        visible = !dismissed && now - enteredAt >= Self.delay
        return true
    }
}

/// The menu bar item's tooltip, drawn by the app. macOS's own tooltip can stay on screen long after
/// the mouse has left a menu bar item, however it is registered. This one checks where the mouse is
/// ten times a second while hovering, and costs nothing otherwise.
final class StatusTip: NSResponder {
    var text = "" {
        didSet { if text != oldValue, let panel { layout(panel) } }
    }
    var menuOpen = false {
        didSet {
            hover.menuOpen = menuOpen
            apply()
        }
    }

    private weak var button: NSStatusBarButton?
    private var hover = TipHover()
    private var timer: Timer?
    private var panel: NSPanel?
    private let label = NSTextField(labelWithString: "")

    private static let padding = NSSize(width: 8, height: 5)
    private static let gap: CGFloat = 4     // between the menu bar and the tooltip

    init(button: NSStatusBarButton) {
        self.button = button
        super.init()
        label.font = .toolTipsFont(ofSize: 0)
        button.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                              owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func mouseEntered(with event: NSEvent) {
        hover.enter(now: ProcessInfo.processInfo.systemUptime)
        guard timer == nil else { return }
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.watch() }
        t.tolerance = 0.05
        RunLoop.main.add(t, forMode: .common) // also while the menu is open
        timer = t
    }

    private func watch() {
        let watching = hover.update(over: mouseIsOver, now: ProcessInfo.processInfo.systemUptime)
        apply()
        if !watching {
            timer?.invalidate()
            timer = nil
        }
    }

    private var mouseIsOver: Bool {
        guard let window = button?.window else { return false }
        // One point taller: at the very top of the screen the mouse is just outside the frame.
        return window.frame.insetBy(dx: 0, dy: -1).contains(NSEvent.mouseLocation)
    }

    private func apply() {
        if hover.visible, panel == nil {
            let p = makePanel()
            panel = p
            layout(p)
            p.orderFrontRegardless()
        } else if !hover.visible, let p = panel {
            p.orderOut(nil)
            p.contentView = nil
            panel = nil
        }
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false     // this app is rarely the active one
        p.level = .popUpMenu
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.animationBehavior = .none
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let background = NSVisualEffectView()
        background.material = .toolTip
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 6
        background.layer?.masksToBounds = true
        background.addSubview(label)
        p.contentView = background
        return p
    }

    /// Under the menu bar item, kept on its screen.
    private func layout(_ panel: NSPanel) {
        guard let window = button?.window else { return }
        label.stringValue = text
        let textSize = label.fittingSize
        label.frame = NSRect(origin: NSPoint(x: Self.padding.width, y: Self.padding.height), size: textSize)
        let size = NSSize(width: ceil(textSize.width + Self.padding.width * 2), height: ceil(textSize.height + Self.padding.height * 2))
        let item = window.frame
        var x = item.midX - size.width / 2
        if let screen = window.screen?.visibleFrame {
            x = max(screen.minX + Self.gap, min(x, screen.maxX - size.width - Self.gap))
        }
        panel.setFrame(NSRect(x: x.rounded(), y: item.minY - Self.gap - size.height, width: size.width, height: size.height), display: true)
    }
}
