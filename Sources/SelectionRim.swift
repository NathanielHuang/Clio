import AppKit

/// Corners take precedence over straight edges. The invisible target is wider
/// than the hint, which sits on the actual outline of the card or photo.
final class SelectionRim: NSView {
    enum Zone: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight, left, right, top, bottom
        var leftEdge: Bool { self == .left || self == .topLeft || self == .bottomLeft }
        var rightEdge: Bool { self == .right || self == .topRight || self == .bottomRight }
        var topEdge: Bool { self == .top || self == .topLeft || self == .topRight }
        var bottomEdge: Bool { self == .bottom || self == .bottomLeft || self == .bottomRight }
        var cursor: NSCursor {
            switch self {
            case .left, .right: .resizeLeftRight
            case .top, .bottom: .resizeUpDown
            case .topLeft, .bottomRight: .frameResize(position: .topLeft, directions: .all)
            case .topRight, .bottomLeft: .frameResize(position: .topRight, directions: .all)
            }
        }
    }
    var begin: (() -> Void)?
    var drag: ((Zone, CGFloat, CGFloat) -> Void)?
    var end: (() -> Void)?
    var protected: ((CGPoint) -> Bool)?
    private let radius: CGFloat
    private let outside: CGFloat
    private let hint = CAShapeLayer()
    private var tracking: NSTrackingArea?
    private var start: (zone: Zone, screen: CGPoint)?
    private(set) var hover: Zone?
    var resizing: Bool { start != nil }
    override var isHidden: Bool {
        didSet {
            if isHidden {
                start = nil
                mark(nil, at: .zero)
            }
        }
    }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    init(radius: CGFloat, outside: CGFloat = 0) {
        self.radius = radius
        self.outside = outside
        super.init(frame: .zero)
        wantsLayer = true
        hint.lineCap = .round
        hint.lineJoin = .round
        hint.fillColor = nil
        hint.opacity = 0
        layer?.addSublayer(hint)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    func fit(_ rect: CGRect) {
        let r = rect.insetBy(dx: -outside, dy: -outside)
        if frame != r { frame = r }
    }
    private var edge: CGFloat { outside + min(10, floor(bounds.height / 4)) }
    private var corner: CGFloat { outside + min(20, floor((bounds.height - 2 * outside) / 3)) }
    func zone(at p: CGPoint) -> Zone? {
        guard !isHidden, bounds.contains(p) else { return nil }
        let x = min(p.x, bounds.width - p.x)
        let y = min(p.y, bounds.height - p.y)
        guard x <= edge || y <= edge || (x <= corner && y <= corner),
            protected?(p) != true
        else { return nil }
        if x <= corner && y <= corner {
            if p.y < bounds.midY { return p.x < bounds.midX ? .topLeft : .topRight }
            return p.x < bounds.midX ? .bottomLeft : .bottomRight
        }
        if x <= edge { return p.x < bounds.midX ? .left : .right }
        return p.y < bounds.midY ? .top : .bottom
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        zone(at: convert(point, from: superview)) == nil ? nil : self
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [
                .inVisibleRect, .mouseEnteredAndExited,
                .mouseMoved, .cursorUpdate, .activeAlways,
            ], owner: self)
        tracking = area
        addTrackingArea(area)
    }
    private func mark(_ zone: Zone?, at point: CGPoint) {
        let previous = hover
        guard zone != nil || previous != nil else { return }
        hover = zone
        let alpha: Float = zone == nil ? 0 : (resizing ? 0.95 : 0.65)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if hint.opacity != alpha && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = hint.presentation()?.opacity ?? hint.opacity
            fade.toValue = alpha
            fade.duration = resizing ? 0 : (zone == nil ? 0.12 : 0.075)
            hint.add(fade, forKey: "fade")
        }
        hint.opacity = alpha
        guard let zone else {
            if previous?.cursor == NSCursor.current { NSCursor.arrow.set() }
            return
        }
        zone.cursor.set()
        let path = CGMutablePath()
        let r = bounds.insetBy(dx: outside + 1.1, dy: outside + 1.1)
        let cx = zone.leftEdge ? r.minX : r.maxX
        let cy = zone.topEdge ? r.minY : r.maxY
        let horizontal = zone.leftEdge || zone.rightEdge
        if horizontal && (zone.topEdge || zone.bottomEdge) {
            let length = min(radius + 5, r.height / 2)
            path.move(to: CGPoint(x: cx + (zone.leftEdge ? length : -length), y: cy))
            path.addArc(
                tangent1End: CGPoint(x: cx, y: cy),
                tangent2End: CGPoint(x: cx, y: cy + (zone.topEdge ? length : -length)), radius: radius - 1)
            path.addLine(to: CGPoint(x: cx, y: cy + (zone.topEdge ? length : -length)))
        } else {
            let span = horizontal ? r.height : r.width
            let half = max(3, min(21, (span - 2 * radius) / 2))
            let margin = outside + radius + half + 1
            let pos = horizontal ? point.y : point.x
            let center = max(margin, min(pos, span + 2 * outside + 2 - margin))
            path.move(to: horizontal ? CGPoint(x: cx, y: center - half) : CGPoint(x: center - half, y: cy))
            path.addLine(to: horizontal ? CGPoint(x: cx, y: center + half) : CGPoint(x: center + half, y: cy))
        }
        hint.frame = bounds
        hint.contentsScale = window?.backingScaleFactor ?? 2
        hint.path = path
        effectiveAppearance.performAsCurrentDrawingAppearance { hint.strokeColor = irisInk.cgColor }
        hint.lineWidth = resizing ? 2 : 1.5
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func cursorUpdate(with event: NSEvent) { mouseMoved(with: event) }
    override func viewDidHide() {
        start = nil
        mark(nil, at: .zero)
        super.viewDidHide()
    }
    override func mouseMoved(with event: NSEvent) {
        if !resizing && window?.contentView?.hitTest(event.locationInWindow) !== self {
            mark(nil, at: .zero)
            return
        }
        let p = convert(event.locationInWindow, from: nil)
        mark(start?.zone ?? zone(at: p), at: p)
    }
    override func mouseExited(with event: NSEvent) {
        if !resizing { mark(nil, at: .zero) }
    }
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let zone = zone(at: point), let window else { return }
        start = (zone, window.convertPoint(toScreen: event.locationInWindow))
        begin?()
        mark(zone, at: point)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start, let window else { return }
        // Resizing from the left or bottom changes the window's origin.
        let now = window.convertPoint(toScreen: event.locationInWindow)
        drag?(start.zone, now.x - start.screen.x, now.y - start.screen.y)
        mark(start.zone, at: convert(window.convertPoint(fromScreen: now), from: nil))
    }
    override func mouseUp(with event: NSEvent) {
        guard resizing else { return }
        start = nil
        end?()
        mouseMoved(with: event)
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            start = nil
            mark(nil, at: .zero)
        }
        super.viewWillMove(toWindow: newWindow)
    }
}
