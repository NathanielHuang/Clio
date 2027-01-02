import AppKit

final class PinImageButton: NSButton, NSDraggingSource {
    var beginDragPayload: (() -> (NSImage, ExcerptDragRegistry.Payload)?)?
    private var downEvent: NSEvent?
    private var activeToken: String?

    override func resetCursorRects() { addCursorRect(visibleRect, cursor: .zoomIn) }

    override func mouseDown(with event: NSEvent) {
        downEvent = event
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downEvent else { return }
        let dx = event.locationInWindow.x - start.locationInWindow.x
        let dy = event.locationInWindow.y - start.locationInWindow.y
        guard hypot(dx, dy) >= 5 else { return }
        guard let (image, payload) = beginDragPayload?() else { return }
        downEvent = nil
        let (token, item) = ExcerptDragRegistry.pasteboardItem(for: payload)
        activeToken = token
        let dragItem = NSDraggingItem(pasteboardWriter: item)
        let preview = ExcerptDragRegistry.dragImage(from: image)
        let point = convert(start.locationInWindow, from: nil)
        let frame = NSRect(
            x: point.x - preview.size.width / 2,
            y: point.y - preview.size.height / 2,
            width: preview.size.width,
            height: preview.size.height)
        dragItem.setDraggingFrame(frame, contents: preview)
        beginDraggingSession(with: [dragItem], event: start, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        // The preview consumes the next mouseDown to dismiss itself. AppKit
        // can still deliver that click's mouseUp to the last pressed button.
        guard downEvent != nil else { return }
        downEvent = nil
        guard visibleRect.contains(convert(event.locationInWindow, from: nil)), let action else { return }
        sendAction(action, to: target)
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

/// A peek belongs to the source window. No new window, document or responder
/// is created, and the next click dismisses it without reaching the PDF.
final class PinPreview: NSView {
    private let sheet = Surface(.white, 9)
    private let photo = NSImageView()
    private weak var source: PinCard?
    private var monitor: Any?
    override var mouseDownCanMoveWindow: Bool { false }
    init(_ card: PinCard, host: NSView) {
        source = card
        super.init(frame: host.bounds)
        autoresizingMask = [.width, .height]
        photo.image = card.image
        photo.imageScaling = .scaleProportionallyUpOrDown
        sheet.wantsLayer = true
        sheet.layer?.shadowColor = NSColor.black.cgColor
        sheet.layer?.shadowOffset = CGSize(width: 0, height: -4)
        sheet.layer?.shadowRadius = 18
        sheet.layer?.shadowOpacity = 0.17
        sheet.addSubview(photo)
        addSubview(sheet)
        setAccessibilityLabel("放大查看，单击或按Esc关闭")
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) {
            [weak self] event in
            guard let self, let window = self.window else { return event }
            if event.window !== window {
                self.dismiss()
                return event
            }
            if event.type == .keyDown && ![53, 49, 36].contains(event.keyCode) {
                self.dismiss()
                return event
            }
            self.dismiss()
            return nil
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        guard let source else { return }
        let image = source.image.size
        let w = max(1, bounds.width - 68)
        let h = max(1, bounds.height - 96)
        let scale = min(
            w / max(1, image.width), h / max(1, image.height),
            max(1.15, 270 / max(1, max(image.width, image.height))))
        let size = CGSize(width: ceil(image.width * scale) + 20, height: ceil(image.height * scale) + 20)
        sheet.frame = CGRect(
            x: floor(bounds.midX - size.width / 2),
            y: floor(bounds.midY - size.height / 2), width: size.width, height: size.height)
        photo.frame = sheet.bounds.insetBy(dx: 10, dy: 10)
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.19).setFill()
        bounds.fill()
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .zoomOut) }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func mouseDown(with event: NSEvent) { dismiss() }
    override func scrollWheel(with event: NSEvent) {}
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        super.viewWillMove(toWindow: newWindow)
    }
    func dismiss() { removeFromSuperview() }
}
