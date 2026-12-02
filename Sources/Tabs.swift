// Windows 11-style tabs: a strip in the title bar next to the window buttons, each tab with
// a folder icon, name and close button, a "+" button, drag to reorder, middle-click to close.
import AppKit

/// Something carried with the mouse after a tab left its strip: a new window, or the whole
/// window when it had a single tab.
protocol TabCarrier: AnyObject {
    func move(to screenPoint: NSPoint)
    func drop(at screenPoint: NSPoint)
}

/// Navigation state kept per tab while another tab is shown.
struct TabState {
    var url: URL
    var back: [URL] = []
    var forward: [URL] = []
    var selection: [URL] = []
    var scroll: NSPoint = .zero
}

enum TabColors {
    /// The strip behind the tabs.
    static let strip = NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.11, alpha: 1) : NSColor(white: 0.90, alpha: 1)
    }
    /// The selected tab and the address bar row under it, so they read as one surface.
    static let active = NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.17, alpha: 1) : NSColor(white: 0.98, alpha: 1)
    }
    static let hover = NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.07) : NSColor(white: 0, alpha: 0.05)
    }
}

/// A plain view filled with one colour (used for the strip and the address bar row).
final class FillView: NSView {
    var color: NSColor { didSet { needsDisplay = true } }
    var draggable = false
    init(color: NSColor) { self.color = color; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) { color.setFill(); dirtyRect.fill() }
    override var mouseDownCanMoveWindow: Bool { draggable }
}

final class TabBarView: NSView {
    var onSelect: ((Int) -> Void)?
    var onClose: ((Int) -> Void)?
    var onNew: (() -> Void)?
    var onMove: ((Int, Int) -> Void)?
    var onDuplicate: ((Int) -> Void)?
    var onCloseOthers: ((Int) -> Void)?
    var onCloseToRight: ((Int) -> Void)?
    /// Tab `index` was dragged out of the strip (screen point, where in the tab it was grabbed):
    /// returns what follows the pointer from now on.
    var onTearOff: ((Int, NSPoint, CGFloat) -> TabCarrier?)?
    var canDetach: Bool { tabViews.count > 1 }
    static let detachDistance: CGFloat = 30

    /// Space left for the red, yellow and green window buttons.
    var leadingInset: CGFloat = 80 { didSet { needsLayout = true } }

    private var tabViews: [TabItemView] = []
    private let plus = NSButton()
    private(set) var selected = 0

    static let tabHeight: CGFloat = 34
    static let maxTabWidth: CGFloat = 220
    static let minTabWidth: CGFloat = 90

    override init(frame: NSRect) {
        super.init(frame: frame)
        plus.image = NSImage(systemSymbolName: "plus", accessibilityDescription: L("file.newTab"))
        plus.isBordered = false
        plus.contentTintColor = .secondaryLabelColor
        plus.toolTip = L("file.newTab")
        plus.target = self
        plus.action = #selector(plusClicked)
        addSubview(plus)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { true }       // empty strip drags the window

    override func draw(_ dirtyRect: NSRect) {
        // Only inside our own bounds: in the title bar AppKit can hand us a dirty rect that
        // covers the whole window, and filling that would paint over the content.
        TabColors.strip.setFill()
        NSBezierPath(rect: bounds.intersection(dirtyRect)).fill()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) } else { super.mouseDown(with: event) }
    }

    func update(_ items: [(title: String, icon: NSImage, tooltip: String)], selected: Int) {
        self.selected = selected
        while tabViews.count > items.count { tabViews.removeLast().removeFromSuperview() }
        while tabViews.count < items.count {
            let v = TabItemView()
            v.bar = self
            addSubview(v, positioned: .below, relativeTo: plus)
            tabViews.append(v)
        }
        for (i, item) in items.enumerated() {
            let v = tabViews[i]
            v.index = i
            v.title = item.title
            v.icon = item.icon
            v.toolTip = item.tooltip
            v.isSelected = i == selected
            v.showSeparator = i != selected && i + 1 != selected && i != items.count - 1
        }
        needsLayout = true
    }

    private var tabWidth: CGFloat {
        let n = CGFloat(max(tabViews.count, 1))
        let avail = bounds.width - leadingInset - 40 - 8
        return min(Self.maxTabWidth, max(Self.minTabWidth, avail / n))
    }

    override func layout() {
        super.layout()
        let w = tabWidth
        for (i, v) in tabViews.enumerated() where !v.isDragging {
            v.frame = NSRect(x: leadingInset + CGFloat(i) * w, y: 0, width: w, height: Self.tabHeight)
        }
        let plusX = min(leadingInset + CGFloat(tabViews.count) * w + 4, bounds.width - 36)
        plus.frame = NSRect(x: plusX, y: (Self.tabHeight - 28) / 2 + 2, width: 28, height: 28)
    }

    @objc private func plusClicked() { onNew?() }

    // Called by tabs while dragging: the slot under the dragged tab's centre.
    fileprivate func slot(forCenterX x: CGFloat) -> Int {
        let i = Int(((x - leadingInset) / tabWidth).rounded(.down))
        return min(max(i, 0), tabViews.count - 1)
    }
}

final class TabItemView: NSView {
    weak var bar: TabBarView?
    var index = 0
    var title = "" { didSet { label.stringValue = title } }
    var icon: NSImage? { didSet { iconView.image = icon } }
    var isSelected = false { didSet { needsDisplay = true; updateClose() } }
    var showSeparator = false { didSet { needsDisplay = true } }
    private(set) var isDragging = false

    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let close = NSButton()
    private var hovered = false { didSet { needsDisplay = true; updateClose() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 12)
        label.lineBreakMode = .byTruncatingTail
        addSubview(iconView)
        addSubview(label)
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: L("tab.close"))
        close.isBordered = false
        close.contentTintColor = .secondaryLabelColor
        close.toolTip = L("tab.close")
        close.target = self
        close.action = #selector(closeClicked)
        addSubview(close)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }

    override func layout() {
        super.layout()
        let h = bounds.height
        iconView.frame = NSRect(x: 12, y: (h - 16) / 2, width: 16, height: 16)
        close.frame = NSRect(x: bounds.width - 28, y: (h - 20) / 2, width: 20, height: 20)
        label.frame = NSRect(x: 34, y: (h - 16) / 2, width: max(0, bounds.width - 34 - 30), height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 2, dy: 0)
        if isSelected || hovered {
            // Rounded top corners only, open at the bottom where it joins the address bar row.
            let path = NSBezierPath()
            let radius: CGFloat = 8
            path.move(to: NSPoint(x: r.minX, y: r.minY))
            path.line(to: NSPoint(x: r.minX, y: r.maxY - radius - 4))
            path.appendArc(withCenter: NSPoint(x: r.minX + radius, y: r.maxY - radius - 4), radius: radius,
                           startAngle: 180, endAngle: 90, clockwise: true)
            path.line(to: NSPoint(x: r.maxX - radius, y: r.maxY - 4))
            path.appendArc(withCenter: NSPoint(x: r.maxX - radius, y: r.maxY - radius - 4), radius: radius,
                           startAngle: 90, endAngle: 0, clockwise: true)
            path.line(to: NSPoint(x: r.maxX, y: r.minY))
            path.close()
            (isSelected ? TabColors.active : TabColors.hover).setFill()
            path.fill()
        } else if showSeparator {
            NSColor.separatorColor.setFill()
            NSRect(x: bounds.maxX - 0.5, y: bounds.midY - 8, width: 1, height: 16).fill()
        }
    }

    private func updateClose() { close.isHidden = !(isSelected || hovered) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    @objc private func closeClicked() { bar?.onClose?(index) }

    /// Middle click closes the tab, like in Windows.
    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { bar?.onClose?(index) }
    }

    /// Click selects; dragging along the strip reorders. Dragging out of the strip in any
    /// direction tears the tab off into a new window right away, which then follows the
    /// pointer until the button is released (like Chrome). With a single tab the drag moves
    /// the whole window instead.
    override func mouseDown(with event: NSEvent) {
        bar?.onSelect?(index)
        guard let window, let bar else { return }
        let start = bar.convert(event.locationInWindow, from: nil)
        let grabX = start.x - frame.minX                      // where in the tab it was grabbed
        var carrier: TabCarrier?
        while let e = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture,
                                      inMode: .eventTracking, dequeue: true) {
            let screen = NSEvent.mouseLocation
            if e.type == .leftMouseUp {
                carrier?.drop(at: screen)
                break
            }
            if let carrier { carrier.move(to: screen); continue }

            let p = bar.convert(window.convertPoint(fromScreen: screen), from: nil)
            if !isDragging {
                if abs(p.x - start.x) < 4 && abs(p.y - start.y) < 4 { continue }
                isDragging = true
                superview?.addSubview(self, positioned: .above, relativeTo: nil)   // keep on top while dragging
            }
            let d = TabBarView.detachDistance
            let left = p.y < -d || p.y > bar.bounds.height + d || p.x < -d || p.x > bar.bounds.width + d
            if left || !bar.canDetach {
                isDragging = false
                carrier = bar.onTearOff?(index, screen, grabX)
                carrier?.move(to: screen)
                continue
            }
            let nx = min(max(p.x - grabX, bar.leadingInset), bar.bounds.width - frame.width)
            setFrameOrigin(NSPoint(x: nx, y: frame.minY))
        }
        guard isDragging else { return }
        isDragging = false
        let to = bar.slot(forCenterX: frame.midX)
        if to != index { bar.onMove?(index, to) } else { bar.needsLayout = true }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        for (key, action) in [("tab.new", #selector(newTab)), ("tab.duplicate", #selector(duplicate)),
                              ("", nil),
                              ("tab.close", #selector(closeClicked)), ("tab.closeOthers", #selector(closeOthers)),
                              ("tab.closeRight", #selector(closeRight))] as [(String, Selector?)] {
            if let action {
                menu.addItem(withTitle: L(key), action: action, keyEquivalent: "").target = self
            } else {
                menu.addItem(.separator())
            }
        }
        return menu
    }
    @objc private func newTab() { bar?.onNew?() }
    @objc private func duplicate() { bar?.onDuplicate?(index) }
    @objc private func closeOthers() { bar?.onCloseOthers?(index) }
    @objc private func closeRight() { bar?.onCloseToRight?(index) }
}
