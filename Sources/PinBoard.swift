import AppKit
import PDFKit

struct SavedPin: Codable {
    var page: Int
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    let title: String
    var imageID: UUID? = nil

    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

struct SavedPinBoard: Codable {
    let collapsed: Bool
    var items: [SavedPin]
    let width: Double?
    let height: Double?
    let anchorH: String?
    let anchorV: String?
    let xOffset: Double?
    let yOffset: Double?
}

private final class PinList: NSView {
    override var isFlipped: Bool { true }
}

private final class PinHeaderDragView: NSView {
    var onClick: (() -> Void)?
    var onBeginDrag: (() -> Void)?
    var onDrag: ((CGFloat, CGFloat) -> Void)?
    var onEndDrag: ((Bool) -> Void)?
    var isDragging: Bool { didDrag }
    private var startInStage: CGPoint?
    private var dragTarget: NSView? { superview?.superview }
    private var didDrag = false
    private var tracking: NSTrackingArea?

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: didDrag ? .closedHand : .openHand)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInActiveApp, .inVisibleRect],
            owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
    }
    override var isHidden: Bool {
        didSet { if isHidden { cancelDrag() } }
    }
    override func viewDidHide() {
        cancelDrag()
        super.viewDidHide()
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { cancelDrag() }
        super.viewWillMove(toWindow: newWindow)
    }
    func cancelDrag() {
        startInStage = nil
        if didDrag {
            didDrag = false
            NSCursor.pop()
            window?.invalidateCursorRects(for: self)
            onEndDrag?(false)
        }
    }
    override func cursorUpdate(with event: NSEvent) {
        guard didDrag || window?.contentView?.hitTest(event.locationInWindow) === self else { return }
        (didDrag ? NSCursor.closedHand : .openHand).set()
    }
    override func mouseMoved(with event: NSEvent) {
        guard didDrag || window?.contentView?.hitTest(event.locationInWindow) === self else { return }
        (didDrag ? NSCursor.closedHand : .openHand).set()
    }
    override func mouseEntered(with event: NSEvent) {
        guard didDrag || window?.contentView?.hitTest(event.locationInWindow) === self else { return }
        (didDrag ? NSCursor.closedHand : .openHand).set()
    }
    override func mouseDown(with event: NSEvent) {
        let target = dragTarget ?? self
        startInStage = target.convert(event.locationInWindow, from: nil)
        didDrag = false
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start = startInStage else { return }
        let target = dragTarget ?? self
        let now = target.convert(event.locationInWindow, from: nil)
        let dx = now.x - start.x
        let dy = now.y - start.y
        if !didDrag {
            guard hypot(dx, dy) >= 4 else { return }
            didDrag = true
            NSCursor.closedHand.push()
            onBeginDrag?()
        }
        NSCursor.closedHand.set()
        onDrag?(dx, dy)
    }
    override func mouseUp(with event: NSEvent) {
        startInStage = nil
        if didDrag {
            didDrag = false
            NSCursor.pop()
            window?.invalidateCursorRects(for: self)
            onEndDrag?(!event.modifierFlags.contains(.option))
        } else {
            onClick?()
        }
    }
}

/// A pin owns a crop, not the PDFPage or the whole compiler output.
final class PinCard: NSView {
    let page: Int
    let rect: CGRect
    let title: String
    let image: NSImage
    let jump: Tool
    let close = CloseButton("取消固定")
    let expand = Tool("rectangle.portrait.and.arrow.right", "浮窗", "在独立浮窗中打开") {}
    let paper = PinImageButton()
    var imageID: UUID?
    private(set) weak var preview: PinPreview?
    override var isFlipped: Bool { true }

    init(_ image: NSImage, page: Int, title: String, rect: CGRect) {
        self.image = image
        self.page = page
        self.title = title
        self.rect = rect
        jump = Tool("arrow.up.right", "第\(page+1)页", "返回第\(page+1)页的固定位置") {}
        super.init(frame: .zero)
        jump.font = .systemFont(ofSize: 11.5, weight: .medium)
        jump.image = systemIcon("arrow.up.right", 10)
        jump.imagePosition = .imageTrailing
        jump.tint = adaptiveInk(0x466354, 0xb4cdbf)
        close.setAccessibilityLabel("取消固定第\(page+1)页的选区")
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        expand.image = systemIcon("pip.exit", 12) ?? systemIcon("macwindow.on.rectangle", 12)
        expand.font = .systemFont(ofSize: 11, weight: .medium)
        expand.tint = irisInk
        expand.normal = irisInk.withAlphaComponent(0.055)
        paper.wantsLayer = true
        paper.layer?.masksToBounds = true
        paper.layer?.cornerRadius = 5
        paper.layer?.cornerCurve = .continuous
        paper.title = ""
        paper.image = image
        paper.imageScaling = .scaleProportionallyUpOrDown
        paper.isBordered = false
        paper.target = self
        paper.action = #selector(enlarge)
        paper.setAccessibilityLabel("放大查看第\(page+1)页的\(title)")
        paper.toolTip = "单击放大查看，再次单击或按Esc关闭"
        for control in [jump, expand, close, paper] as [NSView] { addSubview(control) }
    }
    required init?(coder: NSCoder) { fatalError() }

    private func imageHeight(_ width: CGFloat) -> CGFloat {
        // Don't inflate a three-character excerpt to the width of an entire figure.
        let ratio = image.size.height / max(1, image.size.width)
        return ceil(min(width - 18, max(64, image.size.width * 0.64)) * ratio)
    }
    func height(width: CGFloat, limit: CGFloat) -> CGFloat {
        min(limit, max(66, imageHeight(width) + 42))
    }
    override func layout() {
        super.layout()
        let mid: CGFloat = 17
        let expanded = bounds.width >= 184
        if expand.title.isEmpty == expanded {
            expand.title = expanded ? "浮窗" : ""
            expand.imagePosition = expanded ? .imageLeading : .imageOnly
            expand.style()
        }
        let popW: CGFloat = expanded ? 55 : 24
        jump.frame = CGRect(
            x: 5, y: mid - 12,
            width: max(22, min(bounds.width - popW - 40, ceil(jump.intrinsicContentSize.width))), height: 24)
        close.frame = CGRect(x: bounds.width - 28, y: mid - 11, width: 22, height: 22)
        expand.frame = CGRect(x: close.frame.minX - 4 - popW, y: mid - 11, width: popW, height: 22)
        let h = min(bounds.height - 40, max(24, imageHeight(bounds.width)))
        paper.frame = CGRect(
            x: 9, y: 32 + floor((bounds.height - 40 - h) / 2),
            width: max(1, bounds.width - 18), height: max(1, h))
    }
    override func draw(_ rect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        adaptiveInk(0xffffff, 0x38383c).setFill()
        path.fill()
        NSColor.labelColor.withAlphaComponent(0.085).setStroke()
        path.lineWidth = 0.75
        path.stroke()
    }
    @objc func enlarge() {
        guard let host = window?.contentView else { return }
        if let preview {
            preview.dismiss()
            return
        }
        for view in host.subviews where view is PinPreview { view.removeFromSuperview() }
        let view = PinPreview(self, host: host)
        host.addSubview(view, positioned: .above, relativeTo: nil)
        preview = view
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { preview?.dismiss() }
        super.viewWillMove(toWindow: newWindow)
    }

}

final class PinBoard: NSView {
    enum HorizontalAnchor: String { case left, right, free }
    enum VerticalAnchor: String { case top, bottom, free }

    weak var reader: Reader?
    weak var markdown: MarkdownReading?
    private func placeBoard() {
        if let reader { reader.stage.place() } else { markdown?.place() }
    }
    private let scroll = NSScrollView(), list = PinList()
    private let indicator = Surface(quietInk.withAlphaComponent(0.34), 1.5)
    private let scrollMask = CAGradientLayer()
    @objc private func updateScrollIndicator() {
        let visible = scroll.contentView.bounds
        indicator.isHidden = collapsed || list.frame.height <= visible.height + 1
        guard !indicator.isHidden, visible.height > 0 else {
            scroll.layer?.mask = nil
            return
        }
        // Fade only clipped ends of the list. Keep the last complete card
        // crisp and the scroll indicator outside both cards and controls.
        let solid = NSColor.black.cgColor
        let clear = NSColor.clear.cgColor
        let top = visible.minY > 1 ? clear : solid
        let bottom = visible.maxY < list.frame.height - 1 ? clear : solid
        let fade = min(0.15, 10 / visible.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        scrollMask.frame = scroll.bounds
        scrollMask.startPoint = CGPoint(x: 0.5, y: scroll.layer?.isGeometryFlipped == true ? 0 : 1)
        scrollMask.endPoint = CGPoint(x: 0.5, y: 1 - scrollMask.startPoint.y)
        scrollMask.colors = [top, solid, solid, bottom]
        scrollMask.locations = [0, NSNumber(value: Double(fade)), NSNumber(value: Double(1 - fade)), 1]
        if scroll.layer?.mask !== scrollMask { scroll.layer?.mask = scrollMask }
        CATransaction.commit()
        let h = max(14, floor(visible.height * visible.height / list.frame.height))
        let ratio = min(1, max(0, visible.minY / max(1, list.frame.height - visible.height)))
        indicator.frame = CGRect(
            x: bounds.maxX - 6, y: scroll.frame.minY + round((visible.height - h) * ratio),
            width: 2.5, height: h)
    }
    private let heading = label("固定选区", 12, .semibold)
    private let count = label("", 11, .medium, irisInk)
    private let pin = NSImageView()
    private let fold = Tool("chevron.up", "", "收起固定选区") {}
    private let headerDrag = PinHeaderDragView()
    let rim = SelectionRim(radius: 14, outside: 5)
    private(set) var cards = [PinCard]()
    private(set) var collapsed = false
    private(set) var anchorH: HorizontalAnchor = .right
    private(set) var anchorV: VerticalAnchor = .top
    private var freeLeftOffset: CGFloat?
    private var freeTopOffset: CGFloat?
    var onChange: (() -> Void)?
    private var preferredWidth: CGFloat?
    private var preferredHeight: CGFloat?
    private var dragBaseFrame: CGRect = .zero
    private var lastArea: CGRect = .zero
    private var dragging = false
    private var revealNew = false
    private var minBoardHeight: CGFloat { bar + 82 }
    private let bar: CGFloat = 34
    private let minBoardWidth: CGFloat = 148
    private let leftInset: CGFloat = 12
    private let rightInset: CGFloat = 16
    private let topInset: CGFloat = 12
    private let bottomInset: CGFloat = 12
    private let snapThreshold: CGFloat = 20
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowRadius = 14
        layer?.shadowOpacity = 0.13
        layer?.shadowOffset = CGSize(width: 0, height: -4)

        pin.image = systemIcon("pin.fill", 11)
        pin.contentTintColor = adaptiveInk(0x6c6387, 0xc8bfe0)
        count.alignment = .center
        count.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        headerDrag.toolTip = "拖动调整位置，单击收起或展开"
        headerDrag.onClick = { [weak self] in self?.toggle() }
        headerDrag.onBeginDrag = { [weak self] in
            guard let self else { return }
            self.dragging = true
            self.dragBaseFrame = self.frame
            self.layer?.shadowOpacity = 0.24
            self.layer?.shadowRadius = 18
        }
        headerDrag.onDrag = { [weak self] dx, dy in
            guard let self else { return }
            self.dragBoard(to: CGPoint(x: self.dragBaseFrame.minX + dx, y: self.dragBaseFrame.minY + dy))
        }
        headerDrag.onEndDrag = { [weak self] snap in
            guard let self else { return }
            self.layer?.shadowOpacity = 0.13
            self.layer?.shadowRadius = 14
            self.finishDrag(snap: snap, animated: true)
        }
        fold.handler = { [weak self] in self?.toggle() }

        scroll.documentView = list
        scroll.hasVerticalScroller = false
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateScrollIndicator),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        addSubview(indicator)
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 10
        scroll.layer?.masksToBounds = true

        configureResizeHandles()

        for view in [pin, heading, count, headerDrag, fold, scroll] as [NSView] {
            addSubview(view)
        }
        addSubview(rim)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func configureResizeHandles() {
        rim.protected = { [weak self] point in
            guard let self else { return false }
            return self.fold.frame.contains(self.convert(point, from: self.rim))
        }
        rim.begin = { [weak self] in
            guard let self else { return }
            self.dragBaseFrame = self.frame
        }
        rim.drag = { [weak self] zone, dx, dy in
            self?.resizeFromDrag(zone, dx: dx, dy: dy)
        }
        rim.end = { [weak self] in
            self?.invalidateAllCursorRects()
            self?.onChange?()
        }
    }

    private func resizeFromDrag(_ zone: SelectionRim.Zone, dx: CGFloat, dy: CGFloat) {
        guard let area = availableArea() else { return }
        let base = dragBaseFrame
        if zone.leftEdge || zone.rightEdge {
            let limit = zone.leftEdge ? base.maxX - area.minX - leftInset : area.maxX - rightInset - base.minX
            let w = min(limit, max(minBoardWidth, base.width + (zone.leftEdge ? -dx : dx))).rounded()
            preferredWidth = w
            if !(zone.leftEdge && anchorH == .right || zone.rightEdge && anchorH == .left) {
                anchorH = .free
                freeLeftOffset = (zone.leftEdge ? base.maxX - w : base.minX) - area.minX
            }
        }
        if zone.topEdge || zone.bottomEdge {
            let limit = zone.topEdge ? area.maxY - topInset - base.minY : base.maxY - area.minY - bottomInset
            let h = min(limit, max(minBoardHeight, base.height + (zone.topEdge ? dy : -dy))).rounded()
            preferredHeight = h
            if !(zone.topEdge && anchorV == .bottom || zone.bottomEdge && anchorV == .top) {
                anchorV = .free
                freeTopOffset = area.maxY - (zone.topEdge ? base.minY + h : base.maxY)
            }
        } else if preferredHeight == nil {
            preferredHeight = base.height
        }
        // Only the shelf changes. Relaying the entire PDF stage here also
        // invalidated the navigator and PDF cursor regions on each mouse move.
        _ = place(in: area, hidden: false)
    }

    private func availableArea() -> CGRect? {
        if lastArea.width > 0, lastArea.height > 0 { return lastArea }
        guard let stage = reader?.stage, stage.bounds.width > 0, stage.bounds.height > 0 else { return nil }
        return stage.bounds
    }

    func cursor(at point: CGPoint) -> NSCursor {
        if let zone = rim.zone(at: rim.convert(point, from: self)) { return zone.cursor }
        if let hit = super.hitTest(convert(point, to: superview)), hit is PinImageButton { return .zoomIn }
        if headerDrag.frame.contains(point) {
            return headerDrag.isDragging ? .closedHand : .openHand
        }
        return .arrow
    }

    private func invalidateAllCursorRects() {
        guard let window else { return }
        window.invalidateCursorRects(for: self)
        window.invalidateCursorRects(for: headerDrag)
    }

    override func mouseDown(with event: NSEvent) {}
    override func resetCursorRects() {
        addCursorRect(headerDrag.frame, cursor: headerDrag.isDragging ? .closedHand : .openHand)
        addCursorRect(fold.frame, cursor: .arrow)
    }

    private func snappedResult(for origin: CGPoint, size: CGSize, in area: CGRect, snap: Bool)
        -> (origin: CGPoint, h: HorizontalAnchor, v: VerticalAnchor, leftOff: CGFloat?, topOff: CGFloat?)
    {
        let minX = area.minX + leftInset
        let maxX = max(minX, area.maxX - rightInset - size.width)
        let minY = area.minY + bottomInset
        let maxY = max(minY, area.maxY - topInset - size.height)
        let clampedX = min(maxX, max(minX, origin.x))
        let clampedY = min(maxY, max(minY, origin.y))
        var h: HorizontalAnchor = .free
        var v: VerticalAnchor = .free
        var leftOff: CGFloat? = clampedX - area.minX
        var topOff: CGFloat? = area.maxY - (clampedY + size.height)
        var finalX = clampedX
        var finalY = clampedY
        if snap {
            if clampedX - minX <= snapThreshold {
                h = .left
                leftOff = nil
                finalX = minX
            } else if maxX - clampedX <= snapThreshold {
                h = .right
                leftOff = nil
                finalX = maxX
            }
            if maxY - clampedY <= snapThreshold {
                v = .top
                topOff = nil
                finalY = maxY
            } else if clampedY - minY <= snapThreshold {
                v = .bottom
                topOff = nil
                finalY = minY
            }
        }
        return (CGPoint(x: finalX.rounded(), y: finalY.rounded()), h, v, leftOff, topOff)
    }

    func dragBoard(to proposedOrigin: CGPoint) {
        guard let area = availableArea() else { return }
        let res = snappedResult(for: proposedOrigin, size: frame.size, in: area, snap: false)
        anchorH = res.h
        anchorV = res.v
        freeLeftOffset = res.leftOff
        freeTopOffset = res.topOff
        if frame.origin != res.origin { setFrameOrigin(res.origin) }
    }

    func finishDrag(snap: Bool = true, animated: Bool = false) {
        dragging = false
        guard let area = availableArea() else { return }
        let res = snappedResult(for: frame.origin, size: frame.size, in: area, snap: snap)
        anchorH = res.h
        anchorV = res.v
        freeLeftOffset = res.leftOff
        freeTopOffset = res.topOff
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && res.origin != frame.origin
        {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                self.animator().setFrameOrigin(res.origin)
            } completionHandler: { [weak self] in
                self?.invalidateAllCursorRects()
            }
        } else {
            if frame.origin != res.origin { setFrameOrigin(res.origin) }
            invalidateAllCursorRects()
        }
        onChange?()
    }

    func moveBoard(to proposedOrigin: CGPoint, snap: Bool = true) {
        guard let area = availableArea() else { return }
        let res = snappedResult(for: proposedOrigin, size: frame.size, in: area, snap: snap)
        anchorH = res.h
        anchorV = res.v
        freeLeftOffset = res.leftOff
        freeTopOffset = res.topOff
        placeBoard()
    }

    func resizeWidth(to newWidth: CGFloat) {
        guard let area = availableArea() else { return }
        let maxW = max(minBoardWidth, area.width - leftInset - rightInset)
        let minW = min(minBoardWidth, maxW)
        preferredWidth = min(maxW, max(minW, newWidth.rounded()))
        placeBoard()
    }
    func resizeHeight(to newHeight: CGFloat) {
        guard let area = availableArea() else { return }
        let minH = minBoardHeight
        let maxH = max(minH, area.height - topInset - bottomInset)
        let minBoundH = min(minH, maxH)
        preferredHeight = min(maxH, max(minBoundH, newHeight.rounded()))
        placeBoard()
    }

    private func makeCard(_ image: NSImage, page: Int, title: String, rect: CGRect) -> PinCard {
        let card = PinCard(image, page: page, title: title, rect: rect)
        card.close.handler = { [weak self, weak card] in
            if let card { self?.remove(card) }
        }
        if let markdown {
            markdown.configure(card)
            return card
        }
        let clip = Clipping(page: page, rect: rect)
        let version = reader?.identity
        let enlarge = { [weak self] in
            guard let reader = self?.reader else { return }
            reader.popOut(clip, image: version == reader.identity ? image : nil)
        }
        card.expand.handler = enlarge
        let menu = NSMenu()
        menu.addItem(Choice("在独立浮窗中打开") { enlarge() })
        if reader?.current?.allowsCopying == true {
            menu.addItem(Choice("复制截图") { [weak self] in if let r = self?.reader { clip.copy(r) } })
            if (reader?.owner ?? reader?.previewOwner) != nil {
                menu.addItem(Choice("摘录到笔记") { [weak self] in if let r = self?.reader { clip.excerpt(r) } })
            }
        }
        card.paper.menu = menu
        card.paper.beginDragPayload = { [weak self, weak card] in
            guard let self, let card, let r = self.reader, r.current?.allowsCopying == true,
                let source = r.owner ?? r.previewOwner
            else { return nil }
            let payload = ExcerptDragRegistry.Payload(
                source: source,
                page: page,
                fragment: clip.fragment,
                alt: "p.\(page + 1)",
                exportPNG: { [weak r] in r.flatMap { clip.png($0) } })
            return (card.image, payload)
        }
        card.jump.handler = { [weak self] in
            guard let r = self?.reader, let p = r.current?.page(at: page) else { return }
            r.show(p, rect)
        }
        return card
    }

    func add(_ image: NSImage, page: Int, title: String, rect: CGRect, imageID: UUID? = nil) {
        (reader?.owner ?? reader?.previewOwner)?.keepTab()
        if let old = cards.first(where: { $0.page == page && $0.rect.equalTo(rect) }) {
            old.removeFromSuperview()
            cards.removeAll { $0 === old }
        }
        let card = makeCard(image, page: page, title: title, rect: rect)
        card.imageID = imageID
        cards.insert(card, at: 0)
        list.addSubview(card)
        collapsed = false
        revealNew = true
        onChange?()
    }
    private func remove(_ card: PinCard) {
        cards.removeAll { $0 === card }
        card.removeFromSuperview()
        if cards.isEmpty { preferredHeight = nil }
        placeBoard()
        onChange?()
    }
    func updateDocument(keep: Bool, count: Int) {
        guard !cards.isEmpty else { return }
        cards.removeAll { card in
            if keep && card.page < count { return false }
            card.removeFromSuperview()
            return true
        }
        if cards.isEmpty { preferredHeight = nil }
        placeBoard()
    }
    func toggle() {
        collapsed.toggle()
        placeBoard()
        onChange?()
    }
    func exportState() -> SavedPinBoard {
        SavedPinBoard(
            collapsed: collapsed,
            items: cards.map {
                SavedPin(
                    page: $0.page, x: $0.rect.minX, y: $0.rect.minY,
                    width: $0.rect.width, height: $0.rect.height, title: $0.title, imageID: $0.imageID)
            },
            width: preferredWidth.map(Double.init),
            height: preferredHeight.map(Double.init),
            anchorH: anchorH.rawValue,
            anchorV: anchorV.rawValue,
            xOffset: freeLeftOffset.map(Double.init),
            yOffset: freeTopOffset.map(Double.init))
    }
    private func beginRestore(_ state: SavedPinBoard) {
        for card in cards { card.removeFromSuperview() }
        cards.removeAll()
        preferredWidth = state.width.map { CGFloat($0) }
        preferredHeight = state.height.map { CGFloat($0) }
        anchorH = state.anchorH.flatMap(HorizontalAnchor.init(rawValue:)) ?? .right
        anchorV = state.anchorV.flatMap(VerticalAnchor.init(rawValue:)) ?? .top
        freeLeftOffset = state.xOffset.map { CGFloat($0) }
        freeTopOffset = state.yOffset.map { CGFloat($0) }
    }
    func restoreMarkdown(_ state: SavedPinBoard, images: [UUID: NSImage]) {
        beginRestore(state)
        for item in state.items {
            guard let id = item.imageID, let image = images[id], item.page >= 0 else { continue }
            let card = makeCard(image, page: item.page, title: item.title, rect: item.rect)
            card.imageID = id
            cards.append(card)
            list.addSubview(card)
        }
        collapsed = !cards.isEmpty && state.collapsed
        revealNew = false
        placeBoard()
    }
    func restore(_ state: SavedPinBoard, in reader: Reader) {
        beginRestore(state)
        guard let doc = reader.current else {
            collapsed = false
            reader.stage.place()
            return
        }
        for saved in state.items {
            guard saved.page >= 0, saved.page < doc.pageCount, let p = doc.page(at: saved.page) else {
                continue
            }
            let box = p.bounds(for: .cropBox)
            let clamped = saved.rect.intersection(box)
            guard !clamped.isNull, !clamped.isEmpty, clamped.width > 1, clamped.height > 1 else { continue }
            let padding: CGFloat = clamped.equalTo(box) ? 0 : 2
            let img = reader.snapshot(p, clamped, padding: padding)
            let card = makeCard(img, page: saved.page, title: saved.title, rect: clamped)
            cards.append(card)
            list.addSubview(card)
        }
        collapsed = cards.isEmpty ? false : state.collapsed
        revealNew = false
        reader.stage.place()
    }

    /// Float above the reading area with free repositioning and smooth release-snap
    /// so pins never steal a layout column or jump away when collapsed.
    func place(in area: CGRect, hidden: Bool) -> CGRect {
        lastArea = area
        // A window is a second view of the selection. Its source card stays in this shelf.
        isHidden = cards.isEmpty || hidden
        guard !isHidden else { return area }
        let maxW = max(1, area.width - leftInset - rightInset)
        let titleW = max(58, ceil(heading.intrinsicContentSize.width) + 8)
        let defaultW = min(296, max(224, (area.width * 0.25).rounded()))
        let expandedW = min(maxW, max(min(minBoardWidth, maxW), preferredWidth ?? defaultW))
        let width = (collapsed ? min(maxW, max(144, 28 + titleW + 64)) : expandedW).rounded()

        let minH = minBoardHeight
        let maxAvailableH = max(1, area.height - topInset - bottomInset)
        let defaultCapH = min(maxAvailableH, max(bar + 96, floor(area.height * 0.56)))
        let cardLimit = max(66, min(maxAvailableH, preferredHeight ?? defaultCapH) - bar - 16)
        let cardW = max(1, width - 20)
        let top = scroll.contentView.bounds.minY
        let anchor = cards.first { $0.frame.maxY > top && $0.frame.height > 0 }
        let oldOffset = anchor.map { (top - $0.frame.minY) / $0.frame.height }
        var y: CGFloat = 0
        if !collapsed {
            for card in cards {
                let h = card.height(width: cardW, limit: cardLimit)
                let next = CGRect(x: 0, y: y, width: cardW, height: h)
                if card.frame != next {
                    card.frame = next
                    card.layoutSubtreeIfNeeded()
                }
                y += h + 8
            }
        }
        let naturalH = bar + 8 + y
        let height: CGFloat
        if collapsed {
            height = bar
        } else if let userH = preferredHeight {
            height = min(maxAvailableH, max(min(minH, maxAvailableH), userH))
        } else {
            height = min(defaultCapH, naturalH)
        }
        let finalH = min(maxAvailableH, height).rounded()

        let minX = area.minX + leftInset
        let maxX = max(minX, area.maxX - rightInset - width)
        let x: CGFloat
        switch anchorH {
        case .left: x = minX
        case .right: x = maxX
        case .free: x = min(maxX, max(minX, area.minX + (freeLeftOffset ?? (maxX - area.minX))))
        }

        let minY = area.minY + bottomInset
        let maxY = max(minY, area.maxY - topInset - finalH)
        let originY: CGFloat
        switch anchorV {
        case .top: originY = maxY
        case .bottom: originY = minY
        case .free:
            let topOffset = freeTopOffset ?? topInset
            originY = min(maxY, max(minY, area.maxY - topOffset - finalH))
        }
        frame = CGRect(x: x.rounded(), y: originY.rounded(), width: width, height: finalH)

        count.stringValue = "\(cards.count)"
        count.isHidden = cards.count == 1
        let foldHint = collapsed ? "展开固定选区" : "收起固定选区"
        if fold.image == nil || fold.toolTip != foldHint {
            fold.image = systemIcon(collapsed ? "chevron.down" : "chevron.up", 11)
            fold.toolTip = foldHint
            fold.setAccessibilityLabel(foldHint)
        }
        headerDrag.frame = CGRect(
            x: collapsed ? 0 : 10, y: collapsed ? 0 : 10,
            width: max(1, bounds.width - (collapsed ? 32 : 42)), height: collapsed ? bar : bar - 10)
        pin.frame = CGRect(x: 11, y: floor((bar - 16) / 2), width: 14, height: 16)
        centerLabel(heading, x: 28, containerHeight: bar, width: titleW)
        centerLabel(count, x: 28 + titleW, containerHeight: bar, width: 20)
        fold.frame = CGRect(x: bounds.width - 34, y: floor((bar - 22) / 2), width: 22, height: 22)
        scroll.isHidden = collapsed
        rim.isHidden = collapsed
        if !collapsed {
            let scrollH = max(1, bounds.height - bar - 16)
            scroll.frame = CGRect(x: 10, y: bar + 5, width: cardW, height: scrollH)
            list.frame = CGRect(x: 0, y: 0, width: scroll.frame.width, height: max(y - 8, scrollH))
            rim.fit(bounds)
            var desired = scroll.contentView.bounds.origin.y
            if revealNew {
                desired = 0
                revealNew = false
            } else if let anchor, let oldOffset {
                desired = anchor.frame.minY + oldOffset * anchor.frame.height
            }
            let clamped = min(max(0, desired), max(0, list.frame.height - scrollH))
            if abs(scroll.contentView.bounds.minY - clamped) > 0.25 {
                scroll.contentView.scroll(to: CGPoint(x: 0, y: clamped))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }
        needsDisplay = true
        updateScrollIndicator()
        if !dragging && !rim.resizing { invalidateAllCursorRects() }
        return area
    }
    override func draw(_ dirtyRect: NSRect) {
        let boundsRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: boundsRect, xRadius: 14, yRadius: 14)
        adaptiveInk(0xf4f4f5, 0x29292c).setFill()
        path.fill()
        NSColor.labelColor.withAlphaComponent(0.10).setStroke()
        path.lineWidth = 0.8
        path.stroke()
        if !count.isHidden {
            irisInk.withAlphaComponent(0.095).setFill()
            NSBezierPath(
                roundedRect: CGRect(x: count.frame.minX, y: (bar - 16) / 2, width: 20, height: 16),
                xRadius: 8, yRadius: 8
            ).fill()
        }
    }
}
