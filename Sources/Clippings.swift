import AppKit
import PDFKit

struct Clipping {
    let page: Int
    let rect: CGRect
    var fragment: String {
        let coords = [rect.minX, rect.minY, rect.width, rect.height].map { value -> String in
            let rounded = (Double(value) * 10).rounded() / 10
            if rounded == rounded.rounded() { return String(Int(rounded)) }
            return String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), rounded)
        }
        return "#page=\(page+1)&rect=" + coords.joined(separator: ",")
    }
    static func parse(_ fragment: String) -> Self? {
        let text = fragment.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let fields = text.components(separatedBy: "&rect=")
        guard fields.count == 2, fields[0].hasPrefix("page="), let page = Int(fields[0].dropFirst(5)), page > 0
        else { return nil }
        let parts = fields[1].components(separatedBy: ",")
        guard parts.count == 4 else { return nil }
        let values = parts.compactMap(Double.init)
        guard values.count == 4, values.allSatisfy({ $0.isFinite && abs($0) < 1e8 }), values[2] > 0,
            values[3] > 0
        else { return nil }
        return Self(
            page: page - 1, rect: CGRect(x: values[0], y: values[1], width: values[2], height: values[3]))
    }
    func png(_ reader: Reader) -> Data? {
        guard let doc = reader.current, doc.allowsCopying else { return nil }
        return PDFExporter.exportImage(doc, page: page, format: .png, quality: .original, region: rect)
    }
    func copy(_ reader: Reader) {
        guard let data = png(reader) else {
            NSSound.beep()
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(data, forType: .png)
    }
    func excerpt(_ reader: Reader) {
        guard let source = reader.owner ?? reader.previewOwner, let data = png(reader) else {
            NSSound.beep()
            return
        }
        source.excerptImage(data, page: page, fragment: fragment)
    }
    func link(pdf: URL, asset: String, heading: Bool) -> String {
        let dest = pdf.name
            .replacingOccurrences(of: " ", with: "%20")
            .replacingOccurrences(of: "(", with: "%28")
            .replacingOccurrences(of: ")", with: "%29")
        let title = pdf.stem.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(
            of: "]", with: "\\]")
        return (heading ? "# " + pdf.stem : "")
            + "\n\n![p.\(page+1)](Clio-Images/\(asset))\n[\(title) p.\(page+1)](\(dest)\(fragment))\n"
    }
}

private final class ClippingPhoto: NSImageView, NSDraggingSource {
    var beginDragPayload: (() -> (NSImage, ExcerptDragRegistry.Payload)?)?
    private var activeToken: String?
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let scroll = enclosingScrollView {
            let point = scroll.documentView?.convert(event.locationInWindow, from: nil) ?? .zero
            scroll.setMagnification(scroll.magnification > 1.01 ? 1 : 2, centeredAt: point)
        } else if event.modifierFlags.contains(.option), let (img, payload) = beginDragPayload?() {
            let (token, item) = ExcerptDragRegistry.pasteboardItem(for: payload)
            activeToken = token
            let dragItem = NSDraggingItem(pasteboardWriter: item)
            let preview = ExcerptDragRegistry.dragImage(from: img)
            let p = convert(event.locationInWindow, from: nil)
            dragItem.setDraggingFrame(
                NSRect(
                    x: p.x - preview.size.width / 2, y: p.y - preview.size.height / 2,
                    width: preview.size.width, height: preview.size.height),
                contents: preview)
            beginDraggingSession(with: [dragItem], event: event, source: self)
        } else {
            window?.performDrag(with: event)
        }
    }
    func draggingSession(
        _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        .copy
    }
    func draggingSession(
        _ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation
    ) {
        if let token = activeToken {
            ExcerptDragRegistry.clear(token)
            activeToken = nil
        }
    }
}

private final class ClippingTool: Tool {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var trackingActivity: NSTrackingArea.Options { .activeAlways }
}

private final class ClippingSurface: Surface {
    let photo = ClippingPhoto()
    let jump = ClippingTool("arrow.up.right", "原文", "返回原文") {}
    let close = ClippingTool("xmark", "", "关闭浮窗") {}
    let copyShot = ClippingTool("doc.on.doc", "", "复制截图") {}
    let quote = ClippingTool("quote.opening", "", "摘录到笔记") {}
    let rim = SelectionRim(radius: 7)
    private let zoom = NSScrollView()
    private let sheet = Surface(.white)
    private let origin = Surface(raisedTone, 8)
    private let actions = Surface(raisedTone, 8)
    private var tracking: NSTrackingArea?
    private var controls: [NSView] { [origin, actions, jump, copyShot, quote, close] }
    private var showing = false
    override var mouseDownCanMoveWindow: Bool { true }
    init() {
        super.init(.white)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.black.withAlphaComponent(0.18).cgColor
        photo.imageScaling = .scaleProportionallyUpOrDown
        photo.setAccessibilityLabel("浮动选区，双击放大，拖动移动，右键显示操作")
        zoom.backgroundColor = .white
        zoom.drawsBackground = true
        zoom.allowsMagnification = true
        zoom.minMagnification = 1
        zoom.maxMagnification = 6
        sheet.addSubview(photo)
        zoom.documentView = sheet
        zoom.automaticallyAdjustsContentInsets = false
        addSubview(zoom)
        jump.tint = teal
        jump.imagePosition = .imageTrailing
        for (tool, icon) in [
            (jump, "arrow.up.right"), (copyShot, "doc.on.doc"), (quote, "quote.opening"), (close, "xmark"),
        ] {
            tool.image = systemIcon(icon, tool === jump || tool === close ? 11 : 12)
            tool.font = .systemFont(ofSize: 11.5, weight: .medium)
            tool.style()
        }
        for item in [origin, actions] {
            item.wantsLayer = true
            item.layer?.cornerRadius = 8
            item.layer?.borderWidth = 0.5
            item.layer?.borderColor = NSColor.gray.withAlphaComponent(0.32).cgColor
            item.shadow = NSShadow()
            item.layer?.shadowRadius = 4
            item.layer?.shadowOpacity = 0.13
            item.layer?.shadowOffset = CGSize(width: 0, height: -1)
        }
        for view in controls {
            view.isHidden = true
            addSubview(view)
        }
        addSubview(rim)
        rim.protected = { [weak self] point in
            guard let self else { return false }
            let local = self.convert(point, from: self.rim)
            return !self.close.isHidden && self.controls.contains { !$0.isHidden && $0.frame.contains(local) }
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    var canCopy = false, canQuote = false
    func updateMenu() {
        let menu = NSMenu()
        for item in [jump, copyShot, quote, close] {
            if (item === copyShot && !canCopy) || (item === quote && !canQuote) { continue }
            if item === close { menu.addItem(.separator()) }
            let text = item === jump ? "返回原文 · " + jump.title : item.toolTip ?? ""
            let action = Choice(text) { [weak item] in item?.handler?() }
            action.image = item.image
            menu.addItem(action)
        }
        photo.menu = menu
        self.menu = menu
        needsLayout = true
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, .activeAlways], owner: self)
        tracking = area
        addTrackingArea(area)
    }
    func hideTools() { reveal(false) }
    private func reveal(_ active: Bool) {
        guard active != showing else { return }
        showing = active
        placeTools()
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard !rim.resizing, rim.zone(at: rim.convert(p, from: self)) == nil else {
            reveal(false)
            return
        }
        reveal(bounds.contains(p) && bounds.maxY - p.y <= (showing ? 46 : min(36, bounds.height * 0.5)))
    }
    override func mouseExited(with event: NSEvent) { reveal(false) }
    private func placeTools() {
        guard showing || NSWorkspace.shared.isVoiceOverEnabled else {
            for view in controls { view.isHidden = true }
            return
        }
        let inset: CGFloat = 11
        let top = max(1, bounds.height - min(inset, floor((bounds.height - 28) / 2)) - 28)
        close.isHidden = false
        actions.isHidden = false
        copyShot.isHidden = !canCopy || bounds.width < 170
        quote.isHidden = !canQuote || bounds.width < 198
        var x = bounds.width - inset - 2
        for item in [close, quote, copyShot] where !item.isHidden {
            x -= 27
            item.frame = CGRect(x: x, y: top + 2, width: 27, height: 24)
        }
        actions.frame = CGRect(x: x - 2, y: top, width: bounds.width - inset - x + 2, height: 28)
        let w = jump.intrinsicContentSize.width
        jump.isHidden = x < w + inset + 14
        origin.isHidden = jump.isHidden
        origin.frame = CGRect(x: inset, y: top, width: w + 4, height: 28)
        jump.frame = origin.frame.insetBy(dx: 2, dy: 2)
    }
    override func layout() {
        super.layout()
        zoom.frame = bounds.insetBy(dx: 2, dy: 2)
        sheet.frame = CGRect(origin: .zero, size: zoom.bounds.size)
        photo.frame = sheet.bounds
        rim.fit(bounds)
        placeTools()
    }
}

// A stable page key keeps jumps accurate across page moves and undo.
final class ClippingPanel: NSPanel {
    static let minimum = CGSize(width: 94, height: 38)
    let panelID = UUID()
    fileprivate let surface = ClippingSurface()
    var rim: SelectionRim { surface.rim }
    private var dragBase = CGRect.zero
    private var dragScreen = CGRect.zero
    var key = UUID()
    var clip = Clipping(page: 0, rect: .zero)
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { close() }
    func configureResizing() {
        rim.begin = { [weak self] in
            guard let self else { return }
            self.surface.hideTools()
            self.dragBase = self.frame
            self.dragScreen = self.screen?.visibleFrame ?? WindowLayout.visible
        }
        rim.drag = { [weak self] zone, dx, dy in
            guard let self, let size = self.surface.photo.image?.size else { return }
            let rect = Self.resized(
                self.dragBase, photo: size, within: self.dragScreen, from: zone, dx: dx, dy: dy)
            if self.frame != rect {
                self.setFrame(rect, display: true, animate: false)
            }
        }
    }

    // Fit the image inside its 2pt rim. A long equation can become narrower
    // even once its window reaches the minimum usable height.
    static func resized(
        _ base: CGRect, photo: CGSize, within screen: CGRect,
        from zone: SelectionRim.Zone, dx: CGFloat, dy: CGFloat
    ) -> CGRect {
        let horizontal = zone.leftEdge || zone.rightEdge
        let vertical = zone.topEdge || zone.bottomEdge
        let deltaW = zone.leftEdge ? -dx : dx
        let deltaH = zone.bottomEdge ? -dy : dy
        let aspect = max(0.001, photo.width / max(1, photo.height))
        let maxW = max(
            base.width,
            !horizontal ? screen.width : (zone.leftEdge ? base.maxX - screen.minX : screen.maxX - base.minX))
        let maxH = max(
            base.height,
            !vertical ? screen.height : (zone.bottomEdge ? base.maxY - screen.minY : screen.maxY - base.minY))
        // Work on the long axis. Minimum chrome on the short axis must
        // never impose a minimum scale on very thin equations or tall plots.
        let wide = aspect >= 1
        let ratio = wide ? 1 / aspect : aspect
        let primary = wide ? deltaW : deltaH
        let secondary = wide ? deltaH : deltaW
        let change: CGFloat
        if horizontal && vertical {
            change = (primary + secondary * ratio) / (1 + ratio * ratio)
        } else if wide == horizontal {
            change = primary
        } else {
            // Limit the leverage of a one-pixel motion on the short axis.
            change = secondary / max(0.12, ratio)
        }
        let long = wide ? base.width : base.height
        let short = wide ? base.height : base.width
        let maxLong = wide ? maxW : maxH
        let maxShort = wide ? maxH : maxW
        let minLong = wide ? Self.minimum.width : Self.minimum.height
        let minShort = wide ? Self.minimum.height : Self.minimum.width
        let limit = max(long, min(maxLong, (maxShort - 4) / ratio + 4))
        let length = min(limit, max(minLong, long + change)).rounded()
        if length == long { return base }
        let ideal = (length - 4) * ratio + 4
        let breadth = max(
            minShort,
            min(
                maxShort,
                short > minShort && abs(short - ((long - 4) * ratio + 4)) > 1
                    ? short + (length - long) * ratio : ideal)
        ).rounded()
        let w = wide ? length : breadth
        let h = wide ? breadth : length
        let x = zone.leftEdge ? base.maxX - w : zone.rightEdge ? base.minX : base.midX - w / 2
        let y = zone.bottomEdge ? base.maxY - h : zone.topEdge ? base.minY : base.midY - h / 2
        return WindowLayout.fitted(CGRect(x: x.rounded(), y: y.rounded(), width: w, height: h), in: screen)
    }

    // Place once. Scrolling and switching tabs must never chase the pointer
    // or move a figure that the reader has already put in position.
    static func placement(
        size: CGSize, pane: CGRect, board: CGRect, window: CGRect,
        screen: CGRect, others: [CGRect]
    ) -> CGRect {
        let w = size.width
        let h = size.height
        let left = pane.minX + 14
        let right = pane.maxX - w - 14
        let top = pane.maxY - h - 14
        let bottom = pane.minY + 14
        let first = !board.isNull && board.midX < pane.midX ? left : right
        let second = first == left ? right : left
        func at(_ x: CGFloat, _ y: CGFloat) -> CGRect {
            WindowLayout.fitted(CGRect(origin: CGPoint(x: x.rounded(), y: y.rounded()), size: size), in: screen)
        }
        var candidates = [at(first, top), at(first, bottom), at(second, top), at(second, bottom)]
        if !board.isNull {
            candidates += [
                at(first, board.minY - h - 12), at(first, board.maxY + 12),
                at(board.minX - w - 12, top), at(board.maxX + 12, top),
            ]
        }
        // On a wide desktop, use the free strip immediately beside Clio
        // before obscuring text. Never put a panel on a different display.
        for x in [window.maxX + 12, window.minX - w - 12] {
            for y in [top, bottom] {
                let frame = at(x, y)
                guard !window.intersects(frame) else { continue }
                if !others.contains(where: { $0.intersects(frame) }) { return frame }
                candidates.append(frame)
            }
        }
        let center = pane.insetBy(dx: pane.width * 0.19, dy: pane.height * 0.16)
        func cost(_ candidate: CGRect) -> CGFloat {
            func overlap(_ area: CGRect) -> CGFloat {
                let r = candidate.intersection(area)
                return r.isNull ? 0 : r.width * r.height
            }
            let overlaps = others.reduce(CGFloat.zero) { $0 + overlap($1) }
            let otherPanes = max(0, overlap(window) - overlap(pane))
            return 8 * overlap(board) + 4 * overlaps + otherPanes + overlap(center)
        }
        return candidates.min { cost($0) < cost($1) } ?? candidates[0]
    }
    static func floatingImage() -> ClippingPanel {
        let panel = ClippingPanel(
            contentRect: CGRect(x: 0, y: 0, width: 350, height: 220),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovableByWindowBackground = true
        panel.acceptsMouseMovedEvents = true
        #if CLIO_QA
            panel.ignoresMouseEvents = true
            panel.alphaValue = 0
        #endif
        panel.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .moveToActiveSpace]
        let surface = panel.surface
        panel.contentView = surface
        surface.close.handler = { [weak panel] in panel?.close() }
        return panel
    }
    func placeImage(_ stage: NSView, pins: PinBoard, window: NSWindow) {
        let panel = self
        let size = surface.photo.image?.size ?? clip.rect.size
        let screen = window.screen?.visibleFrame ?? WindowLayout.visible
        let aspect = size.width / max(1, size.height)
        let maxHeight = screen.height * 0.68
        let w = min(
            620, screen.width * 0.8,
            max(ClippingPanel.minimum.width, min(max(300, size.width * 0.88), (maxHeight - 4) * aspect + 4))
        ).rounded()
        let h = min(maxHeight, max(ClippingPanel.minimum.height, (w - 4) / max(0.001, aspect) + 4)).rounded()
        panel.minSize = ClippingPanel.minimum
        panel.configureResizing()
        let pane = window.convertToScreen(stage.convert(stage.bounds, to: nil))
        let board = pins.isHidden ? CGRect.null : window.convertToScreen(pins.convert(pins.bounds, to: nil))
        let others = NSApp.windows.compactMap { item -> CGRect? in
            guard item is ClippingPanel, item.isVisible, item !== panel else { return nil }
            return item.frame
        }
        let frame = ClippingPanel.placement(
            size: CGSize(width: w, height: h),
            pane: pane, board: board, window: window.frame, screen: screen, others: others)
        panel.setFrame(frame, display: false)
    }
    func displayMarkdown(
        _ card: PinCard, jump: @escaping () -> Void, copy: @escaping () -> Void,
        note: @escaping () -> Void
    ) {
        clip = Clipping(page: card.page, rect: card.rect)
        title = card.jump.title + " · 固定选区"
        surface.jump.title = card.jump.title
        surface.jump.setAccessibilityLabel("回到" + card.jump.title)
        surface.jump.style()
        surface.photo.image = card.image
        surface.photo.beginDragPayload = card.paper.beginDragPayload
        surface.jump.handler = jump
        surface.copyShot.handler = copy
        surface.quote.handler = note
        surface.canCopy = true
        surface.canQuote = true
        surface.updateMenu()
    }
    func display(_ clipping: Clipping, reader: Reader, image: NSImage? = nil) {
        guard let page = reader.current?.page(at: clipping.page) else { return }
        clip = clipping
        title = "第\(clip.page+1)页 · 固定选区"
        surface.jump.title = "第\(clip.page+1)页"
        surface.jump.style()
        surface.jump.setAccessibilityLabel("回到第\(clip.page+1)页")
        surface.photo.image = image ?? reader.snapshot(page, clip.rect)
        surface.photo.beginDragPayload = { [weak reader, weak surface] in
            guard let reader, let img = surface?.photo.image, reader.current?.allowsCopying == true,
                let source = reader.owner ?? reader.previewOwner
            else { return nil }
            let payload = ExcerptDragRegistry.Payload(
                source: source,
                page: clipping.page,
                fragment: clipping.fragment,
                alt: "p.\(clipping.page + 1)",
                exportPNG: { [weak reader] in reader.flatMap { clipping.png($0) } })
            return (img, payload)
        }
        surface.canCopy = reader.current?.allowsCopying == true
        surface.canQuote = surface.canCopy && (reader.owner ?? reader.previewOwner) != nil
        surface.updateMenu()
    }
}
extension Reader {
    func refreshClippings(on touched: Set<Int>? = nil) {
        for panel in panels {
            if let touched, !touched.contains(panel.clip.page) { continue }
            guard let page = pageKeys.firstIndex(of: panel.key) else {
                panel.close()
                continue
            }
            panel.display(Clipping(page: page, rect: panel.clip.rect), reader: self)
        }
        stage.place()
    }
    func popOut(_ clipping: Clipping, image: NSImage? = nil) {
        guard pageKeys.indices.contains(clipping.page), let window else { return }
        (owner ?? previewOwner)?.keepTab()
        if let existing = panels.first(where: { $0.clip.page == clipping.page && $0.clip.rect == clipping.rect }
        ) {
            existing.orderFront(nil)
            return
        }
        let panel = ClippingPanel.floatingImage()
        let surface = panel.surface
        panel.key = pageKeys[clipping.page]
        panel.display(clipping, reader: self, image: image)
        surface.jump.handler = { [weak self, weak panel] in
            guard let self, let panel else { return }
            if let doc = self.owner ?? self.previewOwner, let desk = doc.desk {
                #if !CLIO_QA
                    NSApp.activate()
                #endif
                desk.window.makeKeyAndOrderFront(nil)
                desk.activate(doc)
                guard desk.active === doc else { return }
                if let editor = doc.editor, editor.mode == 0 { editor.chooseMode(2) }
                if self.organizer != nil { self.closeOrganizer() }
                desk.root.layoutSubtreeIfNeeded()
            }
            guard let target = self.current?.page(at: panel.clip.page) else { return }
            self.show(target, panel.clip.rect)
        }
        surface.copyShot.handler = { [weak self, weak panel] in if let self { panel?.clip.copy(self) } }
        surface.quote.handler = { [weak self, weak panel] in if let self { panel?.clip.excerpt(self) } }
        panel.placeImage(stage, pins: pins, window: window)
        panels.append(panel)
        panel.delegate = self
        stage.place()
        // An independent panel survives a tab switch without pulling the
        // source window forward or taking the insertion point from the editor.
        panel.orderFront(nil)
    }
    func closeClippings() {
        for panel in panels {
            panel.delegate = nil
            panel.close()
        }
        panels.removeAll()
        stage.place()
    }
    func locateExcerpt() {
        guard let d = owner, let desk = d.desk else { return }
        let page = number
        desk.openNotes(d, "", page, force: true, existingOnly: true)
        guard let editor = d.linkedNote?.editor else {
            alert("还没有关联的笔记", "选中文字按⇧⌘M，或框选截图后摘录到笔记。")
            return
        }
        let key = "#page=\(page+1)"
        let rawName = d.file?.name ?? ""
        let lines = editor.text.components(separatedBy: "\n")
        func matchesExcerpt(_ line: String) -> Bool {
            for segment in line.components(separatedBy: "](").dropFirst() {
                guard let keyRange = segment.range(of: key) else { continue }
                let after = segment[keyRange.upperBound...]
                guard after.hasPrefix("&rect=") || after.hasPrefix(")") else { continue }
                if rawName.isEmpty { return true }
                let rawPath = String(segment[..<keyRange.lowerBound])
                let decoded = rawPath.removingPercentEncoding ?? rawPath
                if decoded == rawName || decoded.hasSuffix("/" + rawName) { return true }
            }
            return false
        }
        let hits = lines.indices.filter { matchesExcerpt(lines[$0]) }
        guard !hits.isEmpty else {
            alert("这页还没有摘录")
            return
        }
        if let best = hits.min(by: { a, b in
            func distance(_ index: Int) -> CGFloat {
                guard let range = lines[index].range(of: key + "&rect="),
                    let tail = lines[index][range.lowerBound...].split(separator: ")", maxSplits: 1).first,
                    let clip = Clipping.parse(String(tail)), let p = visiblePage
                else { return .greatestFiniteMagnitude }
                return abs(pdf.convert(clip.rect, from: p).midY - pdf.bounds.midY)
            }
            return distance(a) < distance(b)
        }) {
            editor.jump(best + 1)
        }
    }
}
extension Reader: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? NSPanel else { return }
        panels.removeAll { $0 === panel }
        stage.place()
    }
}
