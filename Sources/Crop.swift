import AppKit
import PDFKit

enum CropGesture {
    case draw
    case move(CGRect)
    case resize(CGRect, Int, Int)
}
enum CropAction { case copy, note, pin, cancel }

extension Reader {
    func beginCrop() {
        guard commitInlineIfNeeded() else { return }
        if editing { toggleEditing() }
        if organizer != nil { closeOrganizer() }
        if annotationPopover.isShown { annotationPopover.close() }
        clearPDFSelection()
        endHover()
        clearFocusHighlight()
        cropMode.toggle()
        clearCropHover()
        pdf.updateTrackingAreas()
        cropStart = nil
        cropBox = nil
        cropDragging = false
        cropGesture = .draw
        cropBar?.removeFromSuperview()
        cropBar = nil
        stage.place()
        overlay.needsDisplay = true
        window?.makeFirstResponder(pdf)
        window?.invalidateCursorRects(for: pdf)
        refresh?()
    }
    private func cropGrips(_ page: PDFPage, _ box: CGRect) -> [CropGrip] {
        CropGrip.handles(box, flipped: pdf.isFlipped) { pdf.convert($0, from: page) }
    }
    func cropGrip(at point: CGPoint) -> CropGrip? {
        guard let (page, _) = cropStart, pdf.visiblePages.contains(page), let box = cropBox else { return nil }
        return CropGrip.hit(point, in: cropGrips(page, box))
    }
    func clearCropHover() {
        cropHalo?.removeFromSuperlayer()
        cropHalo = nil
    }
    func updateCropHover(at point: CGPoint) {
        guard cropMode, pdf.visibleRect.contains(point), let (page, _) = cropStart,
            pdf.visiblePages.contains(page), let box = cropBox,
            let h = cropGrip(at: point)
        else {
            clearCropHover()
            if cropMode && pdf.visibleRect.contains(point) {
                let inside =
                    cropStart.flatMap { start in
                        pdf.visiblePages.contains(start.0)
                            ? cropBox.map { pdf.convert($0, from: start.0).contains(point) } : nil
                    } ?? false
                (inside ? NSCursor.openHand : .crosshair).set()
            }
            return
        }
        h.cursor.set()
        let center = overlay.convert(h.center, from: pdf)
        guard cropHalo?.position != center, page.document === current, !box.isEmpty else { return }
        clearCropHover()
        cropHalo = CropTools.highlight(at: center, in: overlay)
    }
    func addCropCursors() {
        guard let (page, _) = cropStart, pdf.visiblePages.contains(page), let box = cropBox, !box.isEmpty
        else { return }
        let region = pdf.convert(box, from: page).insetBy(dx: 7, dy: 7)
        if region.intersects(pdf.bounds) {
            pdf.addCursorRect(region.intersection(pdf.bounds), cursor: .openHand)
        }
        for h in cropGrips(page, box) {
            let rect = h.area.intersection(pdf.bounds)
            if !rect.isEmpty { pdf.addCursorRect(rect, cursor: h.cursor) }
        }
    }
    func startCrop(_ pos: CGPoint) {
        clearCropHover()
        cropBar?.isHidden = true
        if let (p, _) = cropStart, pdf.visiblePages.contains(p), let box = cropBox, !box.isEmpty {
            let start = pdf.convert(pos, to: p)
            if let h = cropGrip(at: pos) {
                h.cursor.set()
                cropGesture = .resize(box, h.x, h.y)
                cropStart = (p, start)
                cropDragging = true
                return
            }
            if box.contains(start) {
                cropStart = (p, start)
                NSCursor.closedHand.set()
                cropGesture = .move(box)
                cropDragging = true
                return
            }
        }
        guard let page = pdf.page(for: pos, nearest: false) else {
            positionCropBar()
            return
        }
        cropStart = (page, pdf.convert(pos, to: page))
        cropGesture = .draw
        cropBox = nil
        cropDragging = true
        overlay.needsDisplay = true
    }
    func dragCrop(_ pos: CGPoint) {
        guard cropDragging, let (page, start) = cropStart else { return }
        let p = pdf.convert(pos, to: page)
        let area = page.bounds(for: .cropBox)
        cropBox = CropTools.drag(cropGesture, start, p, area)
        overlay.needsDisplay = true
    }
    func nudgeCrop(_ delta: CGPoint) {
        guard let (p, _) = cropStart, pdf.visiblePages.contains(p), let box = cropBox else { return }
        let base = pdf.convert(CGPoint.zero, to: p)
        let next = pdf.convert(delta, to: p)
        cropBox = WindowLayout.fitted(
            box.offsetBy(dx: next.x - base.x, dy: next.y - base.y), in: p.bounds(for: .cropBox))
        positionCropBar()
    }
    func finishCrop() {
        cropDragging = false
        cropGesture = .draw
        guard let (page, _) = cropStart, pdf.visiblePages.contains(page), let box = cropBox,
            box.width >= 2, box.height >= 2, box.isFiniteRegion, page.document === current
        else {
            cropStart = nil
            cropBox = nil
            positionCropBar()
            return
        }
        if cropBar == nil {
            let host = CropTools.bar(
                canCopy: current?.allowsCopying == true, canQuote: owner != nil || previewOwner != nil
            ) { [weak self] in self?.applyCrop($0) }
            scrollHost.addSubview(host)
            cropBar = host
        }
        positionCropBar()
    }
    func positionCropBar() {
        clearCropHover()
        if let (p, _) = cropStart, !pdf.visiblePages.contains(p), !cropDragging,
            pdf.displayMode == .singlePage || pdf.displayMode == .twoUp
        {
            cropStart = nil
            cropBox = nil
        }
        overlay.needsDisplay = true
        window?.invalidateCursorRects(for: pdf)
        guard let bar = cropBar else { return }
        guard let (p, _) = cropStart, pdf.visiblePages.contains(p), let box = cropBox, !box.isEmpty else {
            bar.isHidden = true
            return
        }
        let frame = scrollHost.convert(pdf.convert(box, from: p), from: pdf)
        let visible = scrollHost.bounds.insetBy(dx: 6, dy: 6)
        CropTools.position(bar, frame, visible)
    }
    func applyCrop(_ action: CropAction) {
        guard cropMode else { return }
        if action == .cancel {
            beginCrop()
            return
        }
        guard let (p, _) = cropStart, pdf.visiblePages.contains(p), let rect = cropBox, !rect.isEmpty,
            p.document === current
        else { return }
        let clip = Clipping(page: index(p), rect: rect)
        if (action == .copy || action == .note) && current?.allowsCopying != true {
            NSSound.beep()
            return
        }
        beginCrop()
        switch action {
        case .copy: clip.copy(self)
        case .note: clip.excerpt(self)
        case .pin:
            pins.add(snapshot(p, rect), page: clip.page, title: "框选", rect: rect)
            didPin()
        case .cancel: break
        }
    }
    func paintCrop() {
        guard cropMode else { return }
        if let (p, _) = cropStart, pdf.visiblePages.contains(p), let region = cropBox, !region.isEmpty {
            let rect = overlay.convert(pdf.convert(region, from: p), from: pdf)
            CropTools.paint(overlay.bounds, rect)
        } else {
            CropTools.paint(overlay.bounds, nil)
        }
    }
}

enum CropTools {
    static func highlight(at center: CGPoint, in view: NSView) -> CALayer {
        view.wantsLayer = true
        let halo = CALayer()
        halo.bounds = CGRect(x: 0, y: 0, width: 11, height: 11)
        halo.cornerRadius = 5.5
        halo.position = center
        halo.backgroundColor = irisInk.cgColor
        halo.borderColor = NSColor.white.cgColor
        halo.borderWidth = 1.6
        halo.shadowOpacity = 0.2
        halo.shadowOffset = CGSize(width: 0, height: -1)
        halo.shadowRadius = 2
        view.layer?.addSublayer(halo)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let pop = CABasicAnimation(keyPath: "transform.scale")
            pop.fromValue = 0.64
            pop.toValue = 1
            pop.duration = 0.12
            pop.timingFunction = CAMediaTimingFunction(name: .easeOut)
            halo.add(pop, forKey: "grip")
        }
        return halo
    }
    static func nudge(_ event: NSEvent, flipped: Bool) -> CGPoint {
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        let y: CGFloat = flipped ? -step : step
        return CGPoint(
            x: event.keyCode == 123 ? -step : event.keyCode == 124 ? step : 0,
            y: event.keyCode == 125 ? -y : event.keyCode == 126 ? y : 0)
    }

    static func bar(canCopy: Bool, canQuote: Bool, apply: @escaping (CropAction) -> Void) -> NSView {
        let host = CropBar()
        host.material = .popover
        host.blendingMode = .withinWindow
        host.state = .active
        host.wantsLayer = true
        host.layer?.cornerRadius = 9
        host.layer?.borderColor = NSColor.separatorColor.cgColor
        host.layer?.borderWidth = 0.75
        var items = [NSView]()
        func add(_ icon: String, _ title: String, _ help: String, _ action: CropAction) {
            let t = Tool(icon, title, help) { apply(action) }
            t.strong = action == .copy
            items.append(t)
        }
        if canCopy {
            add("doc.on.doc", "复制截图", "复制截图  ⌘C", .copy)
            if canQuote { add("quote.opening", "", "摘录到笔记  ⇧⌘M", .note) }
        }
        add("pin", "", "固定选区  ⇧⌘P", .pin)
        items.append(separator(true))
        add("xmark", "", "取消  Esc", .cancel)
        host.configure(items)
        return host
    }
    static func position(_ bar: NSView, _ frame: CGRect, _ visible: CGRect) {
        (bar as? CropBar)?.arrange(width: visible.width)
        let part = frame.intersection(visible)
        bar.isHidden = part.isEmpty
        guard !part.isEmpty else { return }
        var y = part.minY - 10 - bar.frame.height
        if y < visible.minY { y = part.maxY + 10 }
        if y + bar.frame.height > visible.maxY { y = max(visible.minY, part.minY + 12) }
        y = min(visible.maxY - bar.frame.height, max(visible.minY, y))
        let x = min(visible.maxX - bar.frame.width, max(visible.minX, part.midX - bar.frame.width / 2))
        bar.setFrameOrigin(CGPoint(x: x.rounded(), y: y.rounded()))
    }
    static func drag(_ gesture: CropGesture, _ start: CGPoint, _ p: CGPoint, _ area: CGRect) -> CGRect {
        let dx = p.x - start.x
        let dy = p.y - start.y
        switch gesture {
        case .draw:
            return CGRect(x: start.x, y: start.y, width: dx, height: dy).standardized.intersection(area)
        case .move(let initial):
            return WindowLayout.fitted(initial.offsetBy(dx: dx, dy: dy), in: area)
        case .resize(let initial, let x, let y):
            let left = x < 0 ? min(initial.maxX - 2, max(area.minX, initial.minX + dx)) : initial.minX
            let right = x > 0 ? max(initial.minX + 2, min(area.maxX, initial.maxX + dx)) : initial.maxX
            let low = y < 0 ? min(initial.maxY - 2, max(area.minY, initial.minY + dy)) : initial.minY
            let high = y > 0 ? max(initial.minY + 2, min(area.maxY, initial.maxY + dy)) : initial.maxY
            return CGRect(x: left, y: low, width: right - left, height: high - low)
        }
    }
    static func paint(_ bounds: CGRect, _ rect: CGRect?) {
        if let box = rect, !box.isEmpty {
            let shade = NSBezierPath(rect: bounds)
            shade.append(NSBezierPath(rect: box))
            shade.windingRule = .evenOdd
            NSColor.black.withAlphaComponent(0.18).setFill()
            shade.fill()
            irisInk.setStroke()
            let outline = NSBezierPath(rect: box)
            outline.lineWidth = 1.5
            outline.stroke()
            for point in CropGrip.centers(box) {
                let dot = NSBezierPath(
                    ovalIn: CGRect(x: point.x - 3.5, y: point.y - 3.5, width: 7, height: 7))
                NSColor.white.setFill()
                dot.fill()
                dot.lineWidth = 1.4
                dot.stroke()
            }
        } else {
            let hint = "框选截图" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.white,
            ]
            let size = hint.size(withAttributes: attrs)
            let box = CGRect(
                x: bounds.midX - size.width / 2 - 13, y: bounds.height - 46,
                width: size.width + 26, height: 30)
            NSColor.black.withAlphaComponent(0.72).setFill()
            NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
            hint.draw(at: CGPoint(x: box.minX + 13, y: box.midY - size.height / 2), withAttributes: attrs)
        }
    }
}
extension CGRect {
    fileprivate var isFiniteRegion: Bool { !isNull && !isInfinite && !isEmpty }
}
