import AppKit

// A leaf owns its tabs. A fork records a proportion in its own coordinate
// space so rearranging another branch cannot change this split.
enum SplitSide: CaseIterable {
    case right, down, left, up
    var across: Bool { self == .right || self == .left }
    var first: Bool { self == .left || self == .up }
    var title: String {
        switch self {
        case .right: return "向右拆分"
        case .down: return "向下拆分"
        case .left: return "向左拆分"
        case .up: return "向上拆分"
        }
    }
    var symbol: String { across ? "rectangle.split.2x1" : "rectangle.split.1x2" }
}

final class TabGroup {
    var documents: [Document]
    var selected: Document { didSet { revealSelectedTab = true } }
    // A toolbar refresh or a pane swap must not undo a user's scroll.
    var tabOffset: CGFloat = 0
    var revealSelectedTab = true
    var frame = CGRect.zero
    init(_ doc: Document) {
        documents = [doc]
        selected = doc
    }
    func contains(_ doc: Document) -> Bool { documents.contains { $0 === doc } }
    func remove(_ doc: Document) {
        guard let i = documents.firstIndex(where: { $0 === doc }) else { return }
        documents.remove(at: i)
        if selected === doc && !documents.isEmpty { selected = documents[min(i, documents.count - 1)] }
    }
    func insert(_ doc: Document, at index: Int? = nil) {
        var slot = min(max(0, index ?? documents.count), documents.count)
        if let old = documents.firstIndex(where: { $0 === doc }) {
            documents.remove(at: old)
            if slot > old { slot -= 1 }
        }
        documents.insert(doc, at: slot)
        selected = doc
    }
}

enum PaneTree {
    case tabs(TabGroup)
    case fork(PaneFork)
    var leaves: [TabGroup] {
        switch self {
        case .tabs(let g): return [g]
        case .fork(let f): return f.a.leaves + f.b.leaves
        }
    }
    var dividers: [PaneDivider] {
        switch self {
        case .tabs: return []
        case .fork(let f): return [f.handle] + f.a.dividers + f.b.dividers
        }
    }
    var minimum: CGSize {
        switch self {
        case .tabs: return CGSize(width: 308, height: 198)
        case .fork(let f):
            let x = f.a.minimum
            let y = f.b.minimum
            return f.across
                ? CGSize(width: x.width + y.width + PaneDivider.thickness, height: max(x.height, y.height))
                : CGSize(width: max(x.width, y.width), height: x.height + y.height + PaneDivider.thickness)
        }
    }
    func replacing(_ group: TabGroup, with tree: PaneTree?) -> PaneTree? {
        switch self {
        case .tabs(let g): return g === group ? tree : self
        case .fork(let f):
            guard let a = f.a.replacing(group, with: tree) else { return f.b }
            guard let b = f.b.replacing(group, with: tree) else { return f.a }
            f.a = a
            f.b = b
            return self
        }
    }
    func place(_ rect: CGRect, desk: Desk) {
        switch self {
        case .tabs(let group):
            group.frame = rect
            let body = CGRect(
                x: rect.minX, y: rect.minY, width: rect.width,
                height: max(0, rect.height - WorkspaceHeader.height))
            if group.selected.body.frame != body { group.selected.body.frame = body }
        case .fork(let f):
            f.area = rect
            f.handle.desk = desk
            let span = max(0, (f.across ? rect.width : rect.height) - PaneDivider.thickness)
            let low = f.across ? f.a.minimum.width : f.a.minimum.height
            let high = f.across ? f.b.minimum.width : f.b.minimum.height
            let extent =
                span < low + high
                ? (span * low / (low + high)).rounded() : max(low, min(span - high, (span * f.ratio).rounded()))
            let edge: CGRectEdge = f.across ? .minXEdge : .maxYEdge
            let (first, rest) = rect.divided(atDistance: extent, from: edge)
            let (gap, last) = rest.divided(atDistance: PaneDivider.thickness, from: edge)
            f.a.place(first, desk: desk)
            f.b.place(last, desk: desk)
            f.handle.frame = PaneDivider.hitArea(gap, across: f.across).intersection(desk.split.bounds)
        }
    }
}
final class PaneFork {
    var a, b: PaneTree
    var ratio: CGFloat
    let across: Bool
    var area = CGRect.zero
    lazy var handle = PaneDivider(self)
    init(_ first: PaneTree, _ second: PaneTree, across: Bool, fraction: CGFloat) {
        a = first
        b = second
        self.across = across
        ratio = fraction
    }
    init(_ group: TabGroup, _ new: TabGroup, _ side: SplitSide, fraction: CGFloat = 0.5) {
        a = .tabs(side.first ? new : group)
        b = .tabs(side.first ? group : new)
        across = side.across
        ratio = fraction
    }
}

final class PaneDeck: NSView {
    var arrangedSubviews = [NSView]()
    func install(_ views: [NSView], handles: [PaneDivider]) {
        let next = views + handles
        for v in subviews where !next.contains(where: { $0 === v }) { v.removeFromSuperview() }
        for v in next where v.superview !== self {
            v.translatesAutoresizingMaskIntoConstraints = true
            v.autoresizingMask = []
            addSubview(v, positioned: v is PaneDivider ? .above : .below, relativeTo: nil)
        }
        arrangedSubviews = views
    }
}

/// The painted divider is narrow. Its wider tracking area stays on the
/// non-scroller side, including when a nested split is resized.
private final class DividerGlow: CALayer {
    func show(on view: NSView, rect: CGRect, across: Bool, active: Bool) {
        if superlayer == nil && !active { return }
        view.wantsLayer = true
        let strip = rect.divided(atDistance: PaneDivider.thickness, from: across ? .minXEdge : .maxYEdge).slice
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if superlayer == nil {
            opacity = 0
            view.layer?.addSublayer(self)
        }
        frame = strip.insetBy(dx: across ? 0.5 : 0, dy: across ? 0 : 0.5)
        view.effectiveAppearance.performAsCurrentDrawingAppearance { self.backgroundColor = irisInk.cgColor }
        let next: Float = active ? 0.85 : 0
        if opacity != next && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = presentation()?.opacity ?? opacity
            fade.toValue = next
            fade.duration = active ? 0.10 : 0.16
            add(fade, forKey: "hover")
        }
        opacity = next
        CATransaction.commit()
    }
}

final class PaneDivider: NSView {
    static let thickness: CGFloat = 3
    static let target: CGFloat = 11
    // Borrow only the next pane's leading margin. The preceding pane keeps
    // its entire scroll bar, including the pixel next to the rule.
    static func hitArea(_ gap: CGRect, across: Bool) -> CGRect {
        guard !gap.isEmpty else { return .zero }
        if across { return CGRect(x: gap.minX, y: gap.minY, width: target, height: gap.height) }
        return CGRect(x: gap.minX, y: gap.maxY - target, width: gap.width, height: target)
    }
    override var mouseDownCanMoveWindow: Bool { false }
    weak var branch: PaneFork?
    weak var desk: Desk?
    var offset: CGFloat?
    private let glow = DividerGlow()
    private(set) var hover = false {
        didSet {
            if oldValue != hover {
                glow.show(on: self, rect: bounds, across: across, active: hover || offset != nil)
                desk?.header.needsDisplay = true
            }
        }
    }
    var cursor: NSCursor { across ? .resizeLeftRight : .resizeUpDown }
    override func layout() {
        super.layout()
        glow.show(on: self, rect: bounds, across: across, active: hover || offset != nil)
    }
    private var tracking: NSTrackingArea?
    var across: Bool { branch?.across ?? true }
    init(_ fork: PaneFork) {
        branch = fork
        super.init(frame: .zero)
        toolTip = "拖动调整分栏，双击平分"
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel("分隔线，双击平分")
    }
    required init?(coder: NSCoder) { fatalError() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(
            rect: .zero,
            options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved, .cursorUpdate],
            owner: self)
        addTrackingArea(t)
        tracking = t
    }
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }
    override func mouseEntered(with event: NSEvent) {
        hover = true
        cursor.set()
    }
    override func cursorUpdate(with event: NSEvent) {
        hover = true
        cursor.set()
    }
    override func mouseMoved(with event: NSEvent) {
        hover = true
        cursor.set()
    }
    override func mouseExited(with event: NSEvent) { hover = false }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            recenter()
            return
        }
        hover = true
        cursor.set()
        let p = convert(event.locationInWindow, from: nil)
        offset = across ? p.x : bounds.height - p.y
        needsDisplay = true
    }
    func recenter() {
        offset = nil
        branch?.ratio = 0.5
        desk?.placeViews()
    }
    func drag(to p: CGPoint) {
        guard let f = branch, let offset else { return }
        let span = (across ? f.area.width : f.area.height) - Self.thickness
        guard span > 0 else { return }
        let distance = (across ? p.x - f.area.minX : f.area.maxY - p.y) - offset
        let lo = across ? f.a.minimum.width : f.a.minimum.height
        let hi = across ? f.b.minimum.width : f.b.minimum.height
        guard span > lo + hi else { return }
        f.ratio = max(0.01, min(0.99, max(lo, min(span - hi, distance)) / span))
        desk?.placeViews()
    }
    override func mouseDragged(with event: NSEvent) {
        cursor.set()
        if let host = superview { drag(to: host.convert(event.locationInWindow, from: nil)) }
    }
    override func mouseUp(with event: NSEvent) {
        offset = nil
        hover = bounds.contains(convert(event.locationInWindow, from: nil))
        glow.show(on: self, rect: bounds, across: across, active: hover)
        window?.invalidateCursorRects(for: self)
    }
    static func paint(_ rect: CGRect, across: Bool, hot: Bool) {
        let strip = rect.divided(atDistance: thickness, from: across ? .minXEdge : .maxYEdge).slice
        headerTone.setFill()
        strip.fill()
        (hot ? adaptiveInk(0x938fa1, 0xa6a2b4) : adaptiveInk(0xc6c6cc, 0x525258)).setFill()
        let inset: CGFloat = hot ? 0.5 : 1
        strip.insetBy(dx: across ? inset : 0, dy: across ? 0 : inset).fill()
    }
    override func draw(_ dirtyRect: NSRect) {
        Self.paint(bounds, across: across, hot: false)
    }
}

// Keep AppKit's live resizing while sharing the asymmetric hit zone
// used by the workspace dividers.
final class SourceSplit: NSSplitView {
    override var dividerThickness: CGFloat { PaneDivider.thickness }
    var centered: (() -> Void)?
    private var gap: CGRect {
        guard arrangedSubviews.count == 2, arrangedSubviews.allSatisfy({ !$0.isHidden }) else { return .zero }
        return CGRect(x: arrangedSubviews[0].frame.maxX, y: 0, width: PaneDivider.target, height: bounds.height)
    }
    private var tracking: NSTrackingArea?
    private let glow = DividerGlow()
    private(set) var hot = false {
        didSet {
            if oldValue != hot { glow.show(on: self, rect: gap, across: true, active: hot) }
        }
    }
    private var previousGap = CGRect.zero
    override func layout() {
        super.layout()
        if previousGap != gap {
            previousGap = gap
            updateTrackingAreas()
            window?.invalidateCursorRects(for: self)
            if let window {
                hot = gap.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
            }
            glow.show(on: self, rect: gap, across: true, active: hot)
        }
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        if !isHiddenOrHasHiddenAncestor && gap.contains(convert(point, from: superview)) { return self }
        return super.hitTest(point)
    }
    override func resetCursorRects() {
        super.resetCursorRects()
        if !gap.isEmpty { addCursorRect(gap, cursor: .resizeLeftRight) }
    }
    override func drawDivider(in rect: NSRect) { PaneDivider.paint(rect, across: true, hot: false) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
            self.tracking = nil
        }
        if !gap.isEmpty {
            let t = NSTrackingArea(
                rect: gap, options: [.activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved, .cursorUpdate],
                owner: self)
            addTrackingArea(t)
            tracking = t
        }
    }
    private func trackDivider(_ event: NSEvent) {
        hot = gap.contains(convert(event.locationInWindow, from: nil))
        if hot { NSCursor.resizeLeftRight.set() }
    }
    override func mouseEntered(with event: NSEvent) { trackDivider(event) }
    override func mouseMoved(with event: NSEvent) { trackDivider(event) }
    override func cursorUpdate(with event: NSEvent) { trackDivider(event) }
    override func mouseExited(with event: NSEvent) { hot = false }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 && gap.contains(convert(event.locationInWindow, from: nil)) {
            centered?()
        } else {
            super.mouseDown(with: event)
        }
    }
}

extension Desk {
    func group(of doc: Document?) -> TabGroup? {
        guard let doc else { return nil }
        return groups.first { $0.contains(doc) }
    }
    var focusedTabs: [Document] { group(of: active)?.documents ?? tabs }
    func insertTab(_ doc: Document, in target: TabGroup?, at index: Int? = nil) {
        if !tabs.contains(where: { $0 === doc }) { tabs.append(doc) }
        let validTarget = target.flatMap { g in groups.contains { $0 === g } ? g : nil }
        if let group = validTarget ?? groups.first {
            group.insert(doc, at: index)
        } else {
            tree = .tabs(TabGroup(doc))
        }
        active = doc
    }
    func removeTab(_ doc: Document) {
        guard let g = group(of: doc) else { return }
        g.remove(doc)
        if g.documents.isEmpty { tree = tree?.replacing(g, with: nil) }
        if active === doc { active = g.documents.isEmpty ? visible.first : g.selected }
    }
    func canSplit(_ group: TabGroup, to side: SplitSide) -> Bool {
        guard let tree else { return false }
        let screen =
            window.styleMask.contains(.fullScreen)
            ? root.bounds : window.screen?.visibleFrame ?? WindowLayout.visible
        func required(_ t: PaneTree) -> CGSize {
            switch t {
            case .tabs(let g):
                var s = t.minimum
                if g === group {
                    if side.across {
                        s.width = 2 * s.width + PaneDivider.thickness
                    } else {
                        s.height = 2 * s.height + PaneDivider.thickness
                    }
                }
                return s
            case .fork(let f):
                let a = required(f.a)
                let b = required(f.b)
                return f.across
                    ? CGSize(width: a.width + b.width + PaneDivider.thickness, height: max(a.height, b.height))
                    : CGSize(width: max(a.width, b.width), height: a.height + b.height + PaneDivider.thickness)
            }
        }
        let min = required(tree)
        return min.width <= screen.width && min.height <= screen.height
    }
    @discardableResult
    func divide(_ target: TabGroup, adding doc: Document, side: SplitSide, focusNew: Bool = true) -> Bool {
        guard groups.contains(where: { $0 === target }), canSplit(target, to: side),
            !(target.contains(doc) && target.documents.count == 1),
            doc.file.map({ !target.selected.matches($0) || target.selected === doc }) ?? true,
            active?.reader?.commitInlineIfNeeded() != false, doc.reader?.commitInlineIfNeeded() != false
        else { return false }
        doc.keepTab()
        if !tabs.contains(where: { $0 === doc }) { tabs.append(doc) }
        removeTab(doc)
        target.selected.keepTab()
        let fraction: CGFloat = target.selected.linkedNote === doc && side == .right ? 0.64 : 0.5
        let fork = PaneFork(target, TabGroup(doc), side, fraction: fraction)
        tree = tree?.replacing(target, with: .fork(fork))
        active = focusNew ? doc : target.selected
        showReading()
        return true
    }
    func splitWith(_ doc: Document, side: SplitSide = .right) {
        guard let target = group(of: active), target.selected !== doc else { return }
        _ = divide(target, adding: doc, side: side, focusNew: false)
    }
    func endComparison(keeping doc: Document? = nil) {
        guard let keep = doc ?? active, visible.allSatisfy({ $0.reader?.commitInlineIfNeeded() != false })
        else { return }
        let group = TabGroup(keep)
        group.documents = groups.flatMap(\.documents)
        var keptPreview = false
        for item in group.documents.reversed() where item.folderPreview {
            if keptPreview { item.keepTab() } else { keptPreview = true }
        }
        tree = .tabs(group)
        active = keep
        layout()
    }
    func merge(_ group: TabGroup) {
        guard let index = groups.firstIndex(where: { $0 === group }), groups.count > 1,
            active?.reader?.commitInlineIfNeeded() != false
        else { return }
        let target = groups[index > 0 ? index - 1 : index + 1]
        target.documents += group.documents
        var keptPreview = false
        for item in target.documents.reversed() where item.folderPreview {
            if keptPreview { item.keepTab() } else { keptPreview = true }
        }
        tree = tree?.replacing(group, with: nil)
        if let active, group.contains(active) { target.selected = active }
        layout()
    }
    func swapPanes() {
        guard groups.count == 2, case .fork(let f) = tree, active?.reader?.commitInlineIfNeeded() != false
        else { return }
        let first = f.a
        f.a = f.b
        f.b = first
        f.ratio = 1 - f.ratio
        layout()
    }
    @discardableResult func openForComparison(_ file: URL, side: SplitSide = .right, in group: TabGroup? = nil)
        -> Document?
    {
        guard let target = group ?? self.group(of: active), canSplit(target, to: side),
            active?.reader?.commitInlineIfNeeded() != false
        else { return nil }
        let url = file.normalized
        guard let flags = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isPackageKey]),
            flags.isRegularFile == true, flags.isDirectory != true, flags.isPackage != true
        else { return nil }
        if url.ext == "cliospace" { return openWorkspace(url) }
        if FileSafety.reserved.contains(where: { FileSafety.same($0, url) }) {
            alert("文件正在导出，请稍后打开")
            return nil
        }
        if let (other, existing) = findOpenDocument?(url), other !== self {
            other.window.makeKeyAndOrderFront(nil)
            existing.keepTab()
            other.activate(existing)
            return existing
        }
        if let existing = tabs.first(where: { $0.matches(url) }) {
            existing.keepTab()
            if visible.contains(where: { $0 === existing }) {
                activate(existing)
            } else {
                _ = divide(target, adding: existing, side: side)
            }
            remember(url)
            return existing
        }
        do {
            let doc = try Document(self, url)
            guard divide(target, adding: doc, side: side) else { return nil }
            remember(url)
            if doc.sample && doc.kind == "tex" { doc.compile() }
            return doc
        } catch {
            pretty(error)
            return nil
        }
    }
    func addForComparison(_ type: String = "md", side: SplitSide = .right) {
        guard let target = group(of: active), canSplit(target, to: side) else { return }
        do {
            let doc = try Document(self, nil, kind: type, title: nextUntitledName(type))
            _ = divide(target, adding: doc, side: side)
        } catch { pretty(error) }
    }
    func selectOtherFile(side: SplitSide = .right) {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = false
        p.canChooseDirectories = false
        p.prompt = side.title
        guard p.runModal() == .OK, let url = p.url else { return }
        openForComparison(url, side: side)
    }
}
