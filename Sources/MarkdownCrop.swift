import AppKit
import WebKit

extension Document {
    var markdownPreview: MarkdownReading? {
        guard let editor, editor.kind == "md", editor.mode != 0 || editor.isWriting else { return nil }
        return editor.markdown
    }
    var canCapture: Bool { visiblePDF != nil || (markdownPreview != nil && editor?.ready == true) }
    var cropping: Bool {
        visiblePDF?.cropMode == true || markdownPreview?.crop != nil || markdownPreview?.starting != nil
    }
    func capture() {
        if let reader = visiblePDF { reader.beginCrop() } else { markdownPreview?.toggleCrop() }
    }
    func clipAction(_ action: CropAction) {
        if let r = visiblePDF {
            if r.cropMode {
                r.applyCrop(action)
            } else if action == .pin {
                r.pin()
            } else if action == .note {
                r.quote()
            }
        } else if let md = markdownPreview {
            if let crop = md.crop { crop.apply(action) } else { md.selection(action) }
        }
    }
}

/// This overlay lives in the AppKit pane, outside the web content. The
/// WKWebView snapshot cannot include the handles, pin board, or action bar.
final class MarkdownCrop: NSView {
    weak var reading: MarkdownReading?
    var box: CGRect? {
        didSet {
            clearHover()
            needsDisplay = true
        }
    }
    private var start = CGPoint.zero
    private var gesture = CropGesture.draw
    private(set) var halo: CALayer?
    private var area: NSTrackingArea?
    private lazy var bar = CropTools.bar(canCopy: true, canQuote: true) { [weak self] in self?.apply($0) }
    override var acceptsFirstResponder: Bool { true }

    init(_ reading: MarkdownReading, frame: CGRect) {
        self.reading = reading
        super.init(frame: frame)
        addSubview(bar)
        bar.isHidden = true
        setAccessibilityLabel("在预览中框选截图")
    }
    required init?(coder: NSCoder) { fatalError() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(
            rect: .zero,
            options: [
                .activeInKeyWindow, .inVisibleRect, .cursorUpdate,
                .mouseMoved, .mouseEnteredAndExited,
            ], owner: self)
        addTrackingArea(a)
        area = a
    }
    func grip(_ point: CGPoint) -> CropGrip? {
        guard let box else { return nil }
        return CropGrip.hit(point, in: CropGrip.handles(box, flipped: isFlipped))
    }
    private func clearHover() {
        halo?.removeFromSuperlayer()
        halo = nil
    }
    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if !bar.isHidden && bar.frame.contains(point) {
            clearHover()
            NSCursor.arrow.set()
            return
        }
        let handle = grip(point)
        if halo?.position != handle?.center {
            clearHover()
            if let handle { halo = CropTools.highlight(at: handle.center, in: self) }
        }
        (handle?.cursor ?? (box?.contains(point) == true ? .openHand : .crosshair)).set()
    }
    override func cursorUpdate(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { clearHover() }
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if !bar.isHidden && bar.frame.contains(point) { return }
        window?.makeFirstResponder(self)
        start = point
        bar.isHidden = true
        clearHover()
        if let box, let h = grip(start) {
            gesture = .resize(box, h.x, h.y)
            h.cursor.set()
        } else if let box, box.contains(start) {
            gesture = .move(box)
            NSCursor.closedHand.set()
        } else {
            gesture = .draw
            box = nil
        }
    }
    override func mouseDragged(with event: NSEvent) {
        box = CropTools.drag(gesture, start, convert(event.locationInWindow, from: nil), bounds)
    }
    override func mouseUp(with event: NSEvent) {
        finish()
        mouseMoved(with: event)
    }
    override func scrollWheel(with event: NSEvent) {}
    func finish() {
        guard let box, box.width >= 2, box.height >= 2 else {
            self.box = nil
            bar.isHidden = true
            return
        }
        CropTools.position(bar, box, bounds.insetBy(dx: 6, dy: 6))
    }
    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 53: apply(.cancel)
        case 36, 76: apply(.copy)
        case 123...126:
            guard let box else { return }
            let delta = CropTools.nudge(e, flipped: isFlipped)
            self.box = WindowLayout.fitted(box.offsetBy(dx: delta.x, dy: delta.y), in: bounds)
            finish()
        default: break
        }
    }
    func apply(_ action: CropAction) {
        guard action != .cancel, let reading else {
            reading?.cancel()
            return
        }
        guard let box, box.width >= 2, box.height >= 2 else { return }
        let rect = CGRect(
            x: box.minX + reading.viewport.minX,
            y: reading.viewport.minY + bounds.height - box.maxY, width: box.width, height: box.height)
        reading.snapshot(rect, action)
    }
    override func draw(_ dirtyRect: NSRect) {
        CropTools.paint(bounds, box)
    }
}

extension MarkdownReading {
    static func rect(_ info: [String: Any]) -> CGRect? {
        guard let x = info["x"] as? CGFloat, let y = info["y"] as? CGFloat,
            let w = info["width"] as? CGFloat, let h = info["height"] as? CGFloat,
            x.isFinite, y.isFinite, w >= 1, h >= 1, w.isFinite, h.isFinite
        else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }
    func toggleCrop() {
        guard crop == nil && starting == nil else {
            cancel()
            return
        }
        guard let editor, editor.ready, editor.mode != 0 || editor.isWriting else { return }
        let token = UUID()
        starting = token
        if editor.isWriting {
            restorePresentationAfterCrop = editor.presentation
            editor.beginCropPreview()
        }
        let begin = { [weak self, weak editor] in
            guard let self, let editor, self.starting == token else { return }
            editor.web.evaluateJavaScript("window.clio.startShot()") { [weak self, weak editor] value, _ in
                guard let self, let editor, self.starting == token else { return }
                self.starting = nil
                guard let info = value as? [String: Any], let r = Self.rect(info), editor.mode != 0 else {
                    if let saved = self.restorePresentationAfterCrop {
                        self.restorePresentationAfterCrop = nil
                        editor.endCropPreview(restoring: saved)
                    }
                    return
                }
                self.viewport = r
                let overlay = MarkdownCrop(self, frame: self.previewFrame)
                self.crop = overlay
                self.place()
                editor.addSubview(overlay)
                editor.window?.makeFirstResponder(overlay)
                editor.refresh?()
            }
        }
        if restorePresentationAfterCrop != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: begin)
        } else {
            begin()
        }
    }
    func cancel() {
        starting = nil
        let saved = restorePresentationAfterCrop
        restorePresentationAfterCrop = nil
        if let overlay = crop {
            let focused = overlay.window?.firstResponder === overlay
            overlay.removeFromSuperview()
            crop = nil
            if let saved {
                editor?.endCropPreview(restoring: saved)
            } else {
                place()
            }
            if focused { editor?.focusWritingPane() }
            editor?.refresh?()
        } else if let saved {
            editor?.endCropPreview(restoring: saved)
        }
    }
    func snapshot(_ area: CGRect, _ action: CropAction) {
        guard let editor, !taking, editor.mode != 0, let window = editor.window else { return }
        let rect = area.intersection(viewport).integral.intersection(editor.web.bounds)
        guard rect.width >= 2, rect.height >= 2 else { return }
        let web = editor.web
        let oldCrop = crop
        let oldView = viewport
        taking = true
        web.evaluateJavaScript("window.clio.prepareShot(\(rect.minY),\(rect.height))") {
            [weak self, web] result, _ in
            guard let self, let data = result as? [String: Any], Self.rect(data) == oldView,
                let line = data["line"] as? Int, let top = data["top"] as? CGFloat,
                let revision = data["revision"] as? Int
            else {
                self?.taking = false
                web.evaluateJavaScript("window.clio?.finishShot()")
                return
            }
            let config = WKSnapshotConfiguration()
            config.rect = rect
            let scale = min(
                4, 8192 / max(rect.width, rect.height), sqrt(22_000_000 / (rect.width * rect.height)))
            config.snapshotWidth = NSNumber(
                value: Double(rect.width * scale / max(1, window.backingScaleFactor)))
            config.afterScreenUpdates = true
            web.takeSnapshot(with: config) { [weak self, web] image, error in
                web.evaluateJavaScript("window.clio.finishShot();window.clio.shotValid(\(top),\(revision))") {
                    [weak self] value, _ in
                    guard let self else { return }
                    self.taking = false
                    guard oldCrop === self.crop, oldView == self.viewport, self.editor?.mode != 0 else {
                        return
                    }
                    guard let image, value as? Bool == true,
                        let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                        let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
                    else {
                        alert("预览已变化，请重新框选", error?.localizedDescription ?? "")
                        return
                    }
                    self.cancel()
                    let origin = rect.offsetBy(dx: -oldView.minX, dy: top - oldView.minY)
                    self.use(png, line: line, rect: origin, action: action)
                }
            }
        }
    }
}
