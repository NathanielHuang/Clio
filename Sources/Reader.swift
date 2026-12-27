import AppKit
import PDFKit

class PageCanvas: PDFView {
    weak var host: Reader?
    // The clear ring is the hotspot. Keep the eraser itself off the stroke.
    static let eraserCursor: NSCursor = {
        let image = NSImage(size: NSSize(width: 24, height: 24), flipped: false) { _ in
            let ring = NSBezierPath(ovalIn: CGRect(x: 1.75, y: 1.75, width: 6.5, height: 6.5))
            let body = NSBezierPath(
                roundedRect: CGRect(x: -4.5, y: -7, width: 9, height: 14), xRadius: 2, yRadius: 2)
            var transform = AffineTransform(translationByX: 14, byY: 14)
            transform.rotate(byDegrees: -42)
            body.transform(using: transform)
            NSColor.white.setStroke()
            NSColor.white.setFill()
            body.fill()
            for path in [body, ring] {
                path.lineWidth = 3.25
                path.stroke()
            }
            let tip = NSBezierPath(roundedRect: CGRect(x: -4.5, y: -7, width: 9, height: 6),
                xRadius: 1.8, yRadius: 1.8)
            tip.transform(using: transform)
            EditColorWell.vermilion.setFill()
            tip.fill()
            paperInk.setStroke()
            for path in [body, ring] {
                path.lineWidth = 1.25
                path.stroke()
            }
            return true
        }
        return NSCursor(image: image, hotSpot: CGPoint(x: 5, y: 19))
    }()
    private var dragStartInView: CGPoint?
    private var dragAnchor: (PDFPage, CGPoint)?
    private let selectionIndex = ReadingSelectionIndex()
    private var numberDrag: ReadingSelectionIndex.NumberDrag?
    var selectingNumbers: Bool { numberDrag != nil }
    private var selectingAll = false

    override func selectAll(_ sender: Any?) {
        // Select All requests the entire PDF, including headers and margin labels.
        selectingAll = true
        defer { selectingAll = false }
        super.selectAll(sender)
    }

    override func copy(_ sender: Any?) {
        guard let selection = currentSelection as? PaperSelection else {
            super.copy(sender)
            return
        }
        if !selection.write(to: .general) { NSSound.beep() }
    }

    // PDFKit tracks the drag inside mouseDown. Correct each update before it is
    // painted, including those delivered without a mouseDragged callback.
    override var currentSelection: PDFSelection? {
        get { super.currentSelection }
        set {
            if newValue == nil { numberDrag = nil }
            var next = newValue
            if let input = newValue, !selectingAll, input.color == nil, !(input is PaperSelection),
                let r = host, !r.editing, !r.cropMode, r.findBar.isHidden
            {
                next = selectionIndex.adjusted(input, in: r)
            }
            let drawing = next is PaperSelection
            let wasDrawing = super.currentSelection is PaperSelection
            if drawing != wasDrawing {
                host?.overlay.layer?.compositingFilter = drawing ? "multiplyBlendMode" : nil
            }
            super.currentSelection = next
            if drawing || wasDrawing { host?.overlay.needsDisplay = true }
        }
    }

    func flushSelectionVisuals(for pages: [PDFPage]) {
        guard let doc = document, !pages.isEmpty else { return }
        var seen = Set<ObjectIdentifier>()
        for page in pages where page.document === doc && seen.insert(ObjectIdentifier(page)).inserted {
            annotationsChanged(on: page)
            let rect = convert(page.bounds(for: displayBox), from: page)
            if !rect.isNull && !rect.isInfinite { setNeedsDisplay(rect) }
        }
        documentView?.needsDisplay = true
        needsDisplay = true
    }
    override func setFrameSize(_ newSize: NSSize) {
        if let r = host, !r.trail.busy, let anchor = r.desktopAnchor, bounds.size != newSize {
            r.trail.silent {
                super.setFrameSize(newSize)
                r.restoreViewport(anchor, page: r.current?.page(at: anchor.page))
            }
            return
        }
        let changingWidth = abs(newSize.width - bounds.width) > 0.5
        let y: CGFloat = changingWidth ? 0.5 : (isFlipped ? 0 : 1)
        guard let r = host, !r.trail.busy, r.fitting != "page", bounds.width > 80, newSize.width > 80,
            changingWidth || abs(newSize.height - bounds.height) > 0.5,
            let anchor = ReadingPosition(r, relativeY: y)
        else {
            super.setFrameSize(newSize)
            return
        }
        r.trail.silent {
            super.setFrameSize(newSize)
            anchor.restore(in: r)
        }
    }
    private func numberHit(_ event: NSEvent) -> ReadingSelectionIndex.NumberDrag? {
        let pos = convert(event.locationInWindow, from: nil)
        guard let r = host, !r.editing, !r.cropMode, r.findBar.isHidden,
            event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
            let page = page(for: pos, nearest: false)
        else { return nil }
        let point = convert(pos, to: page)
        guard let hit = selectionIndex.beginNumbers(on: page, at: point, in: r),
            page.annotation(at: point) == nil
        else { return nil }
        return hit
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        if let event, event.type == .leftMouseDown, numberHit(event) != nil { return true }
        return super.acceptsFirstMouse(for: event)
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        // A retiring TeX preview only supplies pixels, never input.
        guard host != nil, let original = super.hitTest(point) else { return nil }
        if let event = NSApp.currentEvent, event.type == .leftMouseDown {
            host?.stage.stopSidebarMotion()
            if host?.stage.railFloats == true { return self }
            // PDFKit's page subview can start its own text drag before PDFView receives it.
            if event.window === window, !(original is NSScroller), numberHit(event) != nil { return self }
        }
        if host?.cropMode == true || host?.editing == true
            || NSApp.currentEvent?.modifierFlags.contains(.command) == true
        {
            if original is NSScroller { return original }
            if NSApp.currentEvent?.type == .scrollWheel || NSApp.currentEvent?.type == .magnify {
                return original
            }
            return self
        }
        return original
    }
    private var hoverArea: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea {
            removeTrackingArea(hoverArea)
            self.hoverArea = nil
        }
        if host?.cropMode == true || host?.editing == true {
            let area = NSTrackingArea(
                rect: .zero,
                options: [
                    .activeInKeyWindow, .inVisibleRect, .cursorUpdate, .mouseEnteredAndExited, .mouseMoved,
                ], owner: self)
            addTrackingArea(area)
            hoverArea = area
        }
    }
    func trackCrop(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let host, let window, let parent = window.contentView?.superview,
            window.contentView?.hitTest(parent.convert(event.locationInWindow, from: nil)) === self
        else {
            host?.clearCropHover()
            return
        }
        host.updateCropHover(at: point)
    }
    private func trackEdit(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let host, let window, let parent = window.contentView?.superview,
            window.contentView?.hitTest(parent.convert(event.locationInWindow, from: nil)) === self
        else {
            host?.clearEditHover()
            return
        }
        if host.tool == "erase" { Self.eraserCursor.set() }
        host.updateEditHover(at: point, flags: event.modifierFlags)
    }
    override func cursorUpdate(with event: NSEvent) {
        if host?.cropMode == true {
            trackCrop(event)
        } else if host?.editing == true {
            super.cursorUpdate(with: event)
            trackEdit(event)
        } else {
            super.cursorUpdate(with: event)
        }
    }
    override func mouseMoved(with event: NSEvent) {
        if host?.cropMode == true {
            trackCrop(event)
        } else if host?.editing == true {
            trackEdit(event)
        } else {
            super.mouseMoved(with: event)
        }
    }
    override func mouseExited(with event: NSEvent) {
        if host?.cropMode == true {
            host?.clearCropHover()
        } else if host?.editing == true {
            host?.clearEditHover()
        } else {
            super.mouseExited(with: event)
        }
    }
    override func resetCursorRects() {
        super.resetCursorRects()
        if host?.cropMode == true {
            addCursorRect(bounds, cursor: .crosshair)
            host?.addCropCursors()
        } else if let r = host, r.editing {
            let cursor: NSCursor
            switch r.tool {
            case "text": cursor = .iBeam
            case "select": cursor = .arrow
            case "erase": cursor = Self.eraserCursor
            default: cursor = .crosshair
            }
            addCursorRect(bounds, cursor: cursor)
            r.editSession.addSelectionCursors()
        }
    }
    override func mouseDown(with e: NSEvent) {
        numberDrag = nil
        dragAnchor = nil
        let pos = convert(e.locationInWindow, from: nil)
        guard let r = host else { return }
        r.userFocused?()
        r.endHover()
        r.dismissFloatingNavigator()
        if r.cropMode {
            r.startCrop(pos)
            return
        }
        if r.editing {
            window?.makeFirstResponder(self)
            r.start(pos, e.clickCount, flags: e.modifierFlags)
            return
        }
        if !e.modifierFlags.contains(.command),
            let page = page(for: pos, nearest: false),
            let note = page.annotations.reversed().first(where: {
                ($0.type ?? "").replacingOccurrences(of: "/", with: "") == "Text"
                    && $0.bounds.insetBy(dx: -4, dy: -4).contains(convert(pos, to: page))
            })
        {
            if r.annotationEditor != nil && r.editingAnnotation === note { return }
            r.clearPDFSelection()
            r.editAnnotation(note, on: page)
            return
        }
        r.closeAnnotation()
        if let drag = numberHit(e),
            let initial = selectionIndex.numbers(drag, through: drag.page, at: convert(pos, to: drag.page), in: r)
        {
            window?.makeFirstResponder(self)
            numberDrag = drag
            currentSelection = initial
            return
        }
        dragStartInView = pos
        if e.clickCount == 1, e.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
            let page = page(for: pos, nearest: false)
        {
            dragAnchor = (page, convert(pos, to: page))
        }
        let priorPages = (currentSelection?.pages ?? []) + r.lastSelectionPages
        r.floatBar.isHidden = true
        super.mouseDown(with: e)
        let activeIDs = Set((currentSelection?.pages ?? []).map(ObjectIdentifier.init))
        let dropped = priorPages.filter { !activeIDs.contains(ObjectIdentifier($0)) }
        if !dropped.isEmpty { flushSelectionVisuals(for: dropped) }
    }
    private func extendNumbers(_ event: NSEvent) {
        guard let drag = numberDrag, let r = host else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard let page = page(for: point, nearest: true),
            let selection = selectionIndex.numbers(drag, through: page, at: convert(point, to: page), in: r)
        else { return }
        currentSelection = selection
    }
    override func mouseDragged(with e: NSEvent) {
        if selectingNumbers {
            if !bounds.contains(convert(e.locationInWindow, from: nil)) { _ = documentView?.autoscroll(with: e) }
            extendNumbers(e)
            return
        }
        if host?.cropMode == true {
            host?.dragCrop(convert(e.locationInWindow, from: nil))
            return
        }
        if host?.editing == true {
            host?.drag(convert(e.locationInWindow, from: nil), flags: e.modifierFlags)
            return
        }
        super.mouseDragged(with: e)
    }
    override func mouseUp(with e: NSEvent) {
        defer { dragAnchor = nil }
        if selectingNumbers {
            extendNumbers(e)
            numberDrag = nil
            host?.selectText()
            return
        }
        if host?.cropMode == true {
            host?.finishCrop()
            trackCrop(e)
            return
        }
        if host?.editing == true {
            host?.end()
            return
        }
        let pos = convert(e.locationInWindow, from: nil)
        let moved = dragStartInView.map { hypot(pos.x - $0.x, pos.y - $0.y) } ?? 99
        dragStartInView = nil
        let priorPages = host?.lastSelectionPages ?? []
        super.mouseUp(with: e)
        guard let r = host else { return }
        if moved >= 2, !(currentSelection is PaperSelection), r.findBar.isHidden,
            let (page, start) = dragAnchor, page.document === document,
            let letter = selectionIndex.lastLetter(on: page, from: start, to: convert(pos, to: page), in: r)
        {
            currentSelection = letter
        }
        let activeIDs = Set((currentSelection?.pages ?? []).map(ObjectIdentifier.init))
        let dropped = priorPages.filter { !activeIDs.contains(ObjectIdentifier($0)) }
        if !dropped.isEmpty { flushSelectionVisuals(for: dropped) }
        if moved < 4, e.clickCount == 1, currentSelection?.string?.isEmpty != false,
            let page = page(for: pos, nearest: false),
            let mark = AnnotationPalette.hitTestAnnotation(on: page, at: convert(pos, to: page))
        {
            r.editAnnotation(mark, on: page)
        } else {
            r.selectText()
        }
    }
    override func keyDown(with e: NSEvent) {
        if e.keyCode == 53 {
            if selectingNumbers {
                numberDrag = nil
                host?.clearPDFSelection()
                return
            }
            host?.cancel()
            return
        }
        if let r = host, r.cropMode {
            if e.keyCode == 36 || e.keyCode == 76 {
                r.applyCrop(.copy)
            } else if (123...126).contains(e.keyCode) {
                r.nudgeCrop(CropTools.nudge(e, flipped: isFlipped))
            }
            return
        }
        if let r = host, r.editing {
            switch e.keyCode {
            case 51, 117:
                r.deleteObject()
                return
            case 36, 76:
                r.rewrite()
                return
            case 123, 124, 125, 126:
                let delta: CGFloat = e.modifierFlags.contains(.shift) ? 10 : 1
                r.shift(
                    x: e.keyCode == 123 ? -delta : e.keyCode == 124 ? delta : 0,
                    y: e.keyCode == 125 ? -delta : e.keyCode == 126 ? delta : 0)
                return
            default: break
            }
        }
        if let r = host, !r.editing, e.modifierFlags.intersection([.command, .option, .control]).isEmpty {
            if e.keyCode == 123 || e.keyCode == 124 {
                r.turn(e.keyCode == 123 ? -1 : 1)
                return
            }
        }
        super.keyDown(with: e)
    }
    override func keyUp(with e: NSEvent) {
        if let r = host, r.editing, [123, 124, 125, 126].contains(e.keyCode) {
            r.editSession.flushNudge()
            return
        }
        super.keyUp(with: e)
    }
    private func visit(_ block: () -> Void) {
        guard let host else {
            block()
            return
        }
        host.trail.visit(host, block)
    }
    override func go(to page: PDFPage) { visit { super.go(to: page) } }
    override func go(to destination: PDFDestination) { visit { super.go(to: destination) } }
    override func go(to selection: PDFSelection) { visit { super.go(to: selection) } }
    override func go(to rect: CGRect, on page: PDFPage) { visit { super.go(to: rect, on: page) } }
    override func magnify(with event: NSEvent) {
        host?.stage.stopSidebarMotion()
        host?.fitting = "manual"
        super.magnify(with: event)
    }
    override func smartMagnify(with event: NSEvent) {
        if let host { host.fit(host.fitting == "width" ? "page" : "width") }
    }
    override func swipe(with event: NSEvent) {
        if abs(event.deltaX) > abs(event.deltaY), [.singlePage, .singlePageContinuous].contains(displayMode) {
            return
        }
        if abs(event.deltaX) > abs(event.deltaY), let host, !host.editing {
            host.turn(event.deltaX < 0 ? 1 : -1)
        } else {
            super.swipe(with: event)
        }
    }
    override func perform(_ action: PDFAction) {
        if let link = action as? PDFActionURL, let url = link.url,
            ["https", "http", "mailto"].contains(url.scheme ?? "")
        {
            NSWorkspace.shared.open(url)
        } else if let go = action as? PDFActionGoTo, let host {
            host.visit(go.destination)
        } else if action is PDFActionNamed {
            visit { super.perform(action) }
        }
    }
}
final class InkOverlay: NSView {
    weak var reader: Reader?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) { reader?.paint() }
}
struct ObjectSelection {
    var page: PDFPage
    var item: PDFObjects.Item?
    var runs: [PDFObjects.Item] = []
    var blockID: Int? = nil
    var note: PDFAnnotation?
    var box: CGRect

    var allItems: [PDFObjects.Item] {
        if !runs.isEmpty { return runs }
        return item.map { [$0] } ?? []
    }
    var isParagraph: Bool { blockID != nil && !runs.isEmpty }
    var primaryItem: PDFObjects.Item? { item ?? runs.first }
}
// A cold revision can be compressed without blocking scrolling or the next gesture.
final class Revision {
    let storage: UndoStorage
    let baseID: UUID
    let marks: [PDFDrawing]
    let page: Int
    let identity: UUID
    let bookmarks: [Int: String]
    let groups: [[ObjectStamp]]
    let paragraphBreaks: [UUID: PageLayout.ManualOverrides]
    let pins: SavedPinBoard
    let clips: [UUID: CGRect]
    let pageOrder: UUID
    let pageKeys: [UUID]
    init(_ reader: Reader) {
        let base = reader.drawing.baseID
        baseID = base
        storage = reader.history.last(where: { $0.baseID == base })?.storage
            ?? reader.future.last(where: { $0.baseID == base })?.storage
            ?? UndoStorage(reader.drawing.base)
        marks = reader.drawing.marks
        clips = Dictionary(uniqueKeysWithValues: reader.panels.map { ($0.panelID, $0.clip.rect) })
        page = reader.organizer?.selected.first ?? reader.number
        identity = reader.identity
        groups = reader.groups
        paragraphBreaks = reader.paragraphBreaks
        pins = reader.pins.exportState()
        bookmarks = reader.bookmarks
        pageOrder = reader.pageOrder
        pageKeys = reader.pageKeys
    }
    func compress() {
        if marks.isEmpty { storage.compress() }
    }
    var data: Data? { storage.data }
}
final class EditColorWell: NSColorWell {
    // Document inks stay identical across appearances, including when written to PDF.
    static let vermilion = NSColor(srgbRed: 0.73, green: 0.29, blue: 0.23, alpha: 1)
    static let inks: [(name: String, color: NSColor)] = [
        ("朱砂", vermilion),
        ("赭金", NSColor(srgbRed: 0.64, green: 0.40, blue: 0.14, alpha: 1)),
        ("苔绿", NSColor(srgbRed: 0.42, green: 0.47, blue: 0.22, alpha: 1)),
        ("松青", NSColor(srgbRed: 0.17, green: 0.475, blue: 0.42, alpha: 1)),
        ("矿蓝", NSColor(srgbRed: 0.225, green: 0.41, blue: 0.61, alpha: 1)),
        ("鸢尾", NSColor(srgbRed: 0.44, green: 0.36, blue: 0.61, alpha: 1)),
        ("胭脂", NSColor(srgbRed: 0.63, green: 0.27, blue: 0.425, alpha: 1)),
        ("墨黑", paperInk),
    ]

    static func inkMenu(current: NSColor?, choose: @escaping (NSColor) -> Void) -> NSMenu {
        let menu = NSMenu()
        let row = NSMenu.palette(colors: inks.map(\.color), titles: inks.map(\.name)) { palette in
            guard let selected = palette.selectedItems.first,
                let index = palette.items.firstIndex(of: selected) else { return }
            choose(inks[index].color)
        }
        row.selectionMode = .selectOne
        if let c = current?.usingColorSpace(.sRGB), let index = inks.firstIndex(where: {
            let ink = $0.color
            // Allow for an 8-bit round trip through PDFium.
            return max(abs(ink.redComponent - c.redComponent), abs(ink.greenComponent - c.greenComponent),
                abs(ink.blueComponent - c.blueComponent), abs(ink.alphaComponent - c.alphaComponent)) < 0.004
        }) {
            row.selectedItems = [row.items[index]]
        }
        let item = NSMenuItem()
        item.submenu = row
        menu.addItem(item)
        menu.addItem(.separator())
        return menu
    }

    func colorMenu(current: NSColor? = nil) -> NSMenu {
        let menu = Self.inkMenu(current: current ?? color) { [weak self] ink in
            guard let self else { return }
            self.color = ink
            self.sendAction(self.action, to: self.target)
        }
        menu.addItem(Choice("更多颜色…") { [weak self] in
            if let current { self?.color = current }
            self?.activate(true)
            NSColorPanel.shared.orderFront(nil)
        })
        return menu
    }

    @objc func showInks() { colorMenu().presentBelow(self, trailing: true) }

    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    override func draw(_ dirtyRect: NSRect) {
        let swatch = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 5, yRadius: 5)
        color.setFill()
        swatch.fill()
        NSColor.labelColor.withAlphaComponent(0.16).setStroke()
        swatch.lineWidth = 0.5
        swatch.stroke()
        if isActive {
            teal.setStroke()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6).stroke()
        }
    }
}
final class EditStrip: NSStackView {
    private let footer: Bool
    init(footer: Bool = false) {
        self.footer = footer
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        distribution = .fill
        spacing = footer ? 10 : 4
        detachesHiddenViews = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        headerTone.setFill()
        bounds.fill()
        let top = isFlipped ? bounds.minY : bounds.maxY - 1
        let bottom = isFlipped ? bounds.maxY - 1 : bounds.minY
        dividerTone.setFill()
        NSRect(x: 0, y: footer ? top : bottom, width: bounds.width, height: 1).fill()
        super.draw(dirtyRect)
    }
}

final class Reader: NSView, NSSearchFieldDelegate, PDFDocumentDelegate {
    private(set) var pdf = PageCanvas()
    let overlay = InkOverlay()
    let scrollHost = NSView(), thumbs = PDFThumbnailView()
    let stage = ReadingStage()
    let readingGeometry = ReadingTarget.Geometry()
    var nav: ReadingNavigator?
    private(set) var navigatorVisible = false
    private var lastBack = false, lastForward = false
    let trail = ReadingTrail()
    var canGoBack: Bool { !trail.back.isEmpty }
    var canGoForward: Bool { !trail.forward.isEmpty }
    let resultList = Tool("list.bullet", "", "搜索结果列表") {}
    let previousHit = Tool("chevron.up", "", "上一处  ⇧⌘G") {}
    let followingHit = Tool("chevron.down", "", "下一处  ⌘G") {}
    let findState = ReadingFind()
    var searching: Bool { findState.running }
    var searchOwnsSidebar = false
    var restoreNavigation = false
    let pagePopup = NSPopover()
    let pins = PinBoard()
    var organizer: PageOrganizer?
    var cropGesture: CropGesture = .draw
    var cropBar: NSView?
    var cropHalo: CALayer?
    var cropMode = false, cropDragging = false, cropStart: (PDFPage, CGPoint)?, cropBox: CGRect?
    var panels = [ClippingPanel]()
    // Preview readers use a separate owner so PDF-only editing and note
    // commands remain unavailable for generated TeX output.
    weak var previewOwner: Document?
    var pageOrder = UUID()
    var pageKeys = [UUID]()
    var groups = [[ObjectStamp]]()
    var paragraphBreaks = [UUID: PageLayout.ManualOverrides]()
    var bookmarks = [Int: String]()
    var chapterTask: DispatchWorkItem?
    var focusTicket = 0
    lazy var editSession = EditSession(self)
    let toolbar = EditStrip(), findBar = EditStrip(), finder = NSSearchField(),
        indicator = label("", 12, .medium, .secondaryLabelColor)
    let pageButton = Tool("", "", "前往页面") {}
    let scale = ZoomButton()
    let editFooter = EditStrip(footer: true)
    let editMode = label("", 11.5, .semibold, teal)
    let objectTitle = label("", 11.5, .regular, quietInk)
    let editKey = label("", 11.5, .regular, quietInk)
    let palette = EditColorWell()
    let floatBar = SelectionBar()
    weak var owner: Document?
    weak var editor: Editor?
    var editing = false, preview = false, permission = true
    var changed: (() -> Void)?, userFocused: (() -> Void)?, refresh: (() -> Void)?,
        excerpt: ((String, Int) -> Void)?, pinsChanged: (() -> Void)?
    var reverse: ((Int, CGPoint) -> Void)?
    var viewportChanged: (() -> Void)?
    var current: PDFDocument? { pdf.document }
    var number: Int { pdf.currentPage.map(index) ?? 0 }
    // Only the live view owns mutable annotations. Revisions, recovery and
    // background exports hold immutable drawing descriptions instead.
    var liveMarks = [PDFAnnotation]()
    var drawing = DrawingSnapshot(base: Data()) {
        didSet {
            if oldValue.baseID != drawing.baseID {
                liveMarks.removeAll()
                hoverLinks = HoverLinks()
            }
        }
    }
    // All destructive content mutations pass through canChange first.
    var bytes: Data { drawing.base }
    var history = [Revision](), future = [Revision]()
    var identity = UUID(), savedID = UUID()
    var dirty: Bool {
        identity != savedID || (editing && editSession.hasChanges)
            || annotationEditor?.hasPendingChanges == true
    }
    var engine: PDFObjects?, objects = [PDFObjects.Item]()
    var selected: ObjectSelection?, origin: CGPoint?, rubber: CGRect?, resizing = false
    var tool = "select", marquee = false
    var ghost: NSImage?
    var references = LocalReferences(), hoverID = 0
    var hoverLinks = HoverLinks()
    var peek = NSPopover(), peekTask: DispatchWorkItem?, peekLink: PDFAnnotation?
    var lastSelectionPages = [PDFPage]()
    var annotationEditor: AnnotationEditor?
    var annotationOrigin: CGPoint?
    weak var editingAnnotation: PDFAnnotation?
    var hitBox = CGRect.zero
    var suppression = Date(), findHits = [PDFSelection](), hitIndex = -1
    var focusRect: (PDFPage, CGRect)?
    var focusAlpha: CGFloat = 0
    private var focusTimer: Timer?
    var fitting = "page", resizeTask: DispatchWorkItem?
    var refreshID = 0
    var visiblePage: PDFPage? { pdf.currentPage ?? current?.page(at: 0) }
    func index(_ p: PDFPage) -> Int {
        guard let i = current?.index(for: p), i != NSNotFound, i >= 0 else { return 0 }
        return i
    }
    var clip: NSClipView? { pdf.documentView?.enclosingScrollView?.contentView }

    init(preview: Bool = false) {
        self.preview = preview
        super.init(frame: NSRect(x: 0, y: 0, width: 760, height: 620))
        overlay.reader = self
        overlay.wantsLayer = true
        scrollHost.fill(pdf)
        scrollHost.fill(overlay)
        stage.reader = self
        stage.wantsLayer = true
        stage.clipsToBounds = true
        stage.autoresizesSubviews = false
        stage.addSubview(scrollHost)
        pins.reader = self
        pins.onChange = { [weak self] in self?.pinsChanged?() }
        stage.addSubview(pins)
        thumbs.isHidden = true
        configureSearch()
        toolbar.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        toolbar.high(40)
        editFooter.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
        editFooter.high(25)
        editMode.setContentCompressionResistancePriority(.required, for: .horizontal)
        editKey.setContentCompressionResistancePriority(.required, for: .horizontal)
        editKey.alignment = .right
        editKey.wide(136)
        objectTitle.setContentHuggingPriority(.init(1), for: .horizontal)
        editFooter.replace([editMode, separator(true), objectTitle])
        editFooter.isHidden = true
        toolbar.isHidden = true
        fill(column([toolbar, findBar, stage, editFooter]))
        stage.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        pageButton.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        pageButton.handler = { [weak self] in self?.pickPage() }
        scale.reader = self
        palette.color = EditColorWell.vermilion
        palette.pulldownTarget = palette
        palette.pulldownAction = #selector(EditColorWell.showInks)
        palette.colorWellStyle = .minimal
        palette.isBordered = false
        palette.wantsLayer = true
        palette.layer?.cornerRadius = 6
        palette.layer?.masksToBounds = true
        palette.target = self
        palette.action = #selector(changeColor)
        palette.toolTip = "颜色"
        palette.wide(24).high(24)
        configureSelectionTools()
        connectCanvas(.singlePageContinuous)
    }
    private func connectCanvas(_ mode: PDFDisplayMode) {
        pdf.host = self
        // PDFKit normally claims Finder file drops before the workspace can open a tab.
        pdf.unregisterDraggedTypes()
        pdf.displayMode = mode
        pdf.displaysPageBreaks = true
        pdf.pageShadowsEnabled = true
        pdf.backgroundColor = canvasTone
        pdf.displaysAsBook = false
        let n = NotificationCenter.default
        pdf.postsFrameChangedNotifications = true
        n.addObserver(
            self, selector: #selector(canvasResized), name: NSView.frameDidChangeNotification, object: pdf)
        n.addObserver(self, selector: #selector(metrics), name: .PDFViewPageChanged, object: pdf)
        n.addObserver(self, selector: #selector(metrics), name: .PDFViewScaleChanged, object: pdf)
        n.addObserver(self, selector: #selector(selectText), name: .PDFViewSelectionChanged, object: pdf)
    }

    private func preparePreview(keep: Bool) {
        guard keep, current != nil, window?.isVisible == true, !pdf.isHiddenOrHasHiddenAncestor,
            !pdf.visibleRect.isEmpty else {
            (pdf as? TeXPreviewCanvas)?.reveal()
            return
        }
        let old = pdf
        let focused = (window?.firstResponder as? NSView)?.isDescendant(of: old) == true
        NotificationCenter.default.removeObserver(self, name: nil, object: old)
        old.host = nil
        old.document?.delegate = nil
        let next = TeXPreviewCanvas(frame: old.frame)
        pdf = next
        connectCanvas(old.displayMode)
        scrollHost.fill(next, below: old)
        next.prepare(behind: old)
        if thumbs.pdfView === old { thumbs.pdfView = next }
        if focused { window?.makeFirstResponder(next) }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit {
        focusTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }
    func `class`(forAnnotationType annotationType: String) -> AnyClass {
        let clean = annotationType.replacingOccurrences(of: "/", with: "")
        return clean == "Text" ? ClioNoteAnnotation.self : PDFAnnotation.self
    }
    func didMatchString(_ instance: PDFSelection) { findState.didMatchString(instance) }
    func documentDidEndDocumentFind(_ notification: Notification) {
        findState.documentDidEndDocumentFind(notification)
    }
    override func layout() {
        super.layout()
        annotationEditor?.constrainPosition()
    }
    func clearPDFSelection() {
        var stale = lastSelectionPages
        if let active = pdf.currentSelection?.pages { stale += active }
        lastSelectionPages = []
        pdf.setCurrentSelection(nil, animate: false)
        pdf.clearSelection()
        floatBar.isHidden = true
        pdf.flushSelectionVisuals(for: stale)
    }
    @objc func canvasResized() {
        eraseFrame = nil
        guard !changingSidebar else { return }
        endHover()
        if !floatBar.isHidden { selectText() }
        if cropMode { positionCropBar() }
        if editing { editSession.position() }
        guard fitting != "manual", desktopAnchor == nil else { return }
        resizeTask?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let r = self, r.window != nil, r.pdf.bounds.width > 80, r.fitting != "manual" else { return }
            r.suppression = Date().addingTimeInterval(0.35)
            r.fit(r.fitting)
        }
        resizeTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: task)
    }
    @objc func historyChanged() {
        guard !preview, lastBack != canGoBack || lastForward != canGoForward else { return }
        lastBack = canGoBack
        lastForward = canGoForward
        DispatchQueue.main.async { [weak self] in self?.refresh?() }
    }

    @objc func metrics() {
        guard !changingSidebar else { return }
        if editing { clearEditHover() }
        if !floatBar.isHidden { selectText() }
        if cropMode { positionCropBar() }
        if let d = current {
            let pageTitle = "\(number+1) / \(d.pageCount)"
            if pageButton.title != pageTitle {
                pageButton.title = pageTitle
                pageButton.style()
                pageButton.invalidateIntrinsicContentSize()
            }
            scale.sync()
        }
        overlay.needsDisplay = true
        if editing { editSession.position() }
        scheduleChapterSync()
        viewportChanged?()
    }
    private func scheduleChapterSync() {
        guard navigatorVisible, nav?.mode == .chapters, chapterTask == nil else { return }
        let task = DispatchWorkItem { [weak self] in
            self?.chapterTask = nil
            self?.nav?.syncChapter()
        }
        chapterTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09, execute: task)
    }
    @objc func scrolled() {
        guard !changingSidebar else { return }
        if !trail.busy { eraseFrame = nil }
        if editing { clearEditHover() }
        if cropMode { positionCropBar() }
        // Bounds changes also fire on relayout. Keep an in-progress note
        // open until the user scrolls its mark out of the viewport.
        if let mark = editingAnnotation, let page = mark.page,
            !pdf.convert(mark.bounds, from: page).intersects(pdf.bounds)
        {
            closeAnnotation()
        }
        overlay.needsDisplay = true
        floatBar.isHidden = true
        endHover()
        if editing { editSession.position() }
        scheduleChapterSync()
        viewportChanged?()
    }
    var viewport: (ratio: CGFloat, progress: CGFloat)? {
        guard let clip, clip.bounds.height > 0, clip.documentRect.height > 0 else { return nil }
        let rect = clip.documentRect
        let bounds = clip.bounds
        let span = rect.height - bounds.height
        let offset = clip.isFlipped ? bounds.minY - rect.minY : rect.maxY - bounds.maxY
        return (min(1, bounds.height / rect.height), span > 0 ? min(1, max(0, offset / span)) : 0)
    }
    func handleSourceClick(_ event: NSEvent, requireText: Bool) -> Bool {
        let stagePoint = stage.convert(event.locationInWindow, from: nil)
        guard !cropMode, let reverse, !isHiddenOrHasHiddenAncestor, !stage.railFloats,
            pins.isHidden || !pins.frame.contains(stagePoint),
            let hit = scrollHost.hitTest(stagePoint),
            !(hit is NSScroller), hit === pdf || hit.isDescendant(of: pdf)
        else { return false }
        let pos = pdf.convert(event.locationInWindow, from: nil)
        guard let page = pdf.page(for: pos, nearest: false) else { return false }
        let point = pdf.convert(pos, to: page)
        if requireText {
            let area = CGRect(x: point.x - 2, y: point.y - 2, width: 4, height: 4)
            guard
                page.selection(for: area)?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    == false || page.selectionForWord(at: point)?.bounds(for: page).intersects(area) == true
            else { return false }
        }
        userFocused?()
        clearPDFSelection()
        endHover()
        reverse(index(page), point)
        return true
    }
    func scrollPreview(to progress: CGFloat) {
        guard let clip else { return }
        let rect = clip.documentRect
        var target = clip.bounds
        let span = rect.height - target.height
        guard span > 0 else { return }
        target.origin.y = rect.minY + (clip.isFlipped ? progress : 1 - progress) * span
        guard abs(target.minY - clip.bounds.minY) > 0.25 else { return }
        clip.scroll(to: clip.constrainBoundsRect(target).origin)
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
    }
    func clearFocusHighlight() {
        focusTicket += 1
        focusTimer?.invalidate()
        focusTimer = nil
        focusRect = nil
        focusAlpha = 0
        overlay.needsDisplay = true
    }
    func flashFocus(on page: PDFPage, rect: CGRect) {
        clearFocusHighlight()
        guard !cropMode else { return }
        focusRect = (page, rect)
        focusAlpha = 1
        let ticket = focusTicket
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            later(1.2) { [weak self] in
                guard let self, self.focusTicket == ticket else { return }
                self.focusRect = nil
                self.focusAlpha = 0
                self.overlay.needsDisplay = true
            }
            return
        }
        let started = ProcessInfo.processInfo.systemUptime
        let hold = 0.55
        let fade = 0.80
        let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self] t in
            guard let self, self.focusTicket == ticket else {
                t.invalidate()
                return
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            if elapsed >= hold + fade {
                t.invalidate()
                self.focusTimer = nil
                self.focusRect = nil
                self.focusAlpha = 0
            } else if elapsed > hold {
                let p = (elapsed - hold) / fade
                self.focusAlpha = CGFloat(max(0, 1 - p * p))
            } else {
                self.focusAlpha = 1
            }
            self.overlay.needsDisplay = true
        }
        RunLoop.main.add(timer, forMode: .common)
        focusTimer = timer
    }
    func scrollTo(page p: PDFPage, rect: CGRect, flash: Bool = true, recordTrail: Bool = true,
        centered: Bool = false) {
        refreshID += 1
        suppression = Date().addingTimeInterval(0.55)
        let action = {
            if [.singlePage, .twoUp].contains(self.pdf.displayMode) && self.pdf.currentPage !== p {
                self.pdf.go(to: p)
            }
            if let clip = self.clip, self.pdf.bounds.height > 10 {
                if self.pdf.currentPage !== p
                    && [.singlePageContinuous, .twoUpContinuous].contains(self.pdf.displayMode)
                {
                    self.pdf.go(to: p)
                }
                let desiredY = self.pdf.bounds.height * (self.pdf.isFlipped ? 0.38 : 0.62)
                let seen = clip.convert(
                    self.pdf.convert(CGPoint(x: rect.midX, y: rect.midY), from: p), from: self.pdf)
                let desired = clip.convert(CGPoint(x: self.pdf.bounds.midX, y: desiredY), from: self.pdf)
                var frame = clip.bounds
                frame.origin.y += seen.y - (centered ? clip.bounds.midY : desired.y)
                let targetView = self.pdf.convert(rect, from: p)
                if targetView.minX < self.pdf.bounds.minX || targetView.maxX > self.pdf.bounds.maxX {
                    frame.origin.x += seen.x - desired.x
                }
                if frame.minX.isFinite && frame.minY.isFinite {
                    clip.scroll(to: clip.constrainBoundsRect(frame).origin)
                    clip.enclosingScrollView?.reflectScrolledClipView(clip)
                }
            } else {
                self.pdf.go(to: rect, on: p)
            }
        }
        if recordTrail { trail.visit(self, action) } else { trail.silent(action) }
        metrics()
        if flash { flashFocus(on: p, rect: rect) }
    }
    func show(_ p: PDFPage, _ rect: CGRect) {
        scrollTo(page: p, rect: rect, flash: true, recordTrail: true)
    }
    func jumpToPage(_ n: Int, flash: Bool = true) {
        guard commitInlineIfNeeded(), let d = current, n >= 0, n < d.pageCount, let p = d.page(at: n) else {
            return
        }
        endHover()
        let box = p.bounds(for: .cropBox)
        let target: CGRect
        if let firstLine = p.selection(for: box)?.selectionsByLine().first(where: {
            $0.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }) {
            target = firstLine.bounds(for: p)
        } else {
            target = CGRect(
                x: box.minX + 24, y: max(box.minY, box.maxY - 64),
                width: max(20, box.width - 48), height: 22)
        }
        scrollTo(page: p, rect: target, flash: flash, recordTrail: true)
    }
    // PDFKit removes the old tiles before rendering new ones for native page
    // objects. Bridge just the visible paper with the already edited content.
    var eraseFrame: CALayer? {
        didSet { oldValue?.removeFromSuperlayer() }
    }
    private func prepareEraseFrame(_ next: PDFDocument) -> CALayer? {
        guard let window, let ink = overlay.layer, !isHiddenOrHasHiddenAncestor,
            current?.pageCount == next.pageCount, pdf.displayBox == .cropBox else { return nil }
        let frame = CALayer()
        frame.frame = overlay.bounds
        frame.masksToBounds = true
        let scope = pdf.visibleRect.intersection(pdf.bounds)
        let scale = window.backingScaleFactor * pdf.scaleFactor
        var pages = pdf.visiblePages
        if pages.isEmpty, let doc = current, doc.pageCount > 0 {
            let center = max(0, min(number, doc.pageCount - 1))
            let low = max(0, center - 2)
            let high = min(doc.pageCount - 1, center + 2)
            pages = (low...high).compactMap { doc.page(at: $0) }
        }
        for old in pages {
            guard let page = next.page(at: index(old)), page.rotation == old.rotation,
                page.bounds(for: .cropBox) == old.bounds(for: .cropBox) else { return nil }
            let rect = pdf.convert(old.bounds(for: .cropBox), from: old).intersection(scope)
            guard !rect.isEmpty else { continue }
            let crop = pdf.convert(rect, to: old)
            let tile = CALayer()
            tile.frame = overlay.convert(rect, from: pdf)
            let image = snapshot(page, crop, scale: scale)
            guard let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            tile.contents = pixels
            frame.addSublayer(tile)
        }
        guard frame.sublayers?.isEmpty == false else { return nil }
        ink.addSublayer(frame)
        // Submit the visible paper before PDFKit detaches the old tile layers.
        CATransaction.flush()
        return frame
    }

    func install(
        _ data: Data, page: Int? = nil, keep: Bool = false, interactive: Bool = true, marks: [PDFDrawing] = [],
        baseID: UUID = UUID()
    ) -> Bool {
        guard let d = PDFDocument(data: data) else { return false }
        if d.isLocked {
            guard interactive,
                let word = ask("解锁PDF", "", "输入文档密码", secret: true, action: "解锁", valid: { _ in true }),
                d.unlock(withPassword: word)
            else {
                return false
            }
        }
        guard d.pageCount > 0 else { return false }
        d.delegate = self
        let notes = marks.compactMap { $0.apply(to: d) }
        guard notes.count == marks.count else {
            d.delegate = nil
            return false
        }
        eraseFrame = nil
        let cover = keep && editing && tool == "erase" && (page ?? number) == number ? prepareEraseFrame(d) : nil
        let target = max(0, min(page ?? (keep ? number : 0), d.pageCount - 1))
        let anchor = keep && target == number ? ReadingPosition(self) : nil
        if !keep || d.pageCount != current?.pageCount {
            trail.reset()
            historyChanged()
        }
        let old = pdf.scaleFactor
        if let clip {
            NotificationCenter.default.removeObserver(
                self, name: NSView.boundsDidChangeNotification, object: clip)
        }
        suppression = Date().addingTimeInterval(0.65)
        closeAnnotation()
        findState.stop()
        references = LocalReferences()
        if cropMode { beginCrop() }
        clearFocusHighlight()
        lastSelectionPages = []
        endHover()
        clearSelection()
        editSession.cancelPolygon()
        clearPDFSelection()
        engine = nil
        objects = []
        drawing = DrawingSnapshot(base: data, marks: marks, baseID: baseID)
        liveMarks = notes
        stage.stopSidebarMotion()
        sidebarPosition = nil
        if preview { preparePreview(keep: keep) }
        trail.silent { pdf.document = d }
        // PDFKit resets its scale limits when a new document is installed.
        pdf.minScaleFactor = 0.1
        pdf.maxScaleFactor = 12
        permission = !d.isEncrypted && d.allowsCommenting && !preview
        findHits = []
        hitIndex = -1
        indicator.stringValue = ""
        pdf.highlightedSelections = []
        pins.updateDocument(keep: keep, count: d.pageCount)
        nav?.reset()
        if !findBar.isHidden { findState.schedule(immediate: true) }
        pdf.layoutDocumentView()
        // In continuous mode PDFKit autoscaling fits the full width first.
        // Set the intended scale before layout creates tiles for the wrong size.
        pdf.autoScales = false
        if keep && old > 0.01 && old.isFinite && fitting != "page" {
            pdf.scaleFactor = old
        } else {
            fit(keep ? fitting : "reading")
        }
        observeScrolling()
        refreshID += 1
        let ticket = refreshID
        let position = { [weak self] in
            guard let s = self, s.refreshID == ticket, let p = d.page(at: target) else { return }
            s.trail.silent {
                if let anchor { anchor.restore(in: s) } else { s.pdf.go(to: p) }
            }
            s.metrics()
        }
        position()
        DispatchQueue.main.async { [weak self] in
            if !keep && self?.refreshID == ticket && self?.fitting == "reading" { self?.fit("reading") }
            position()
        }
        if let cover {
            eraseFrame = cover
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) { [weak self, weak cover] in
                if let cover, self?.eraseFrame === cover { self?.eraseFrame = nil }
            }
        }
        return true
    }
    func load(_ data: Data, page: Int? = nil, keep: Bool = false, interactive: Bool = true) -> Bool {
        let pinned = pins.exportState()
        let previous = pageKeys
        guard install(data, page: page, keep: keep, interactive: interactive), let current else { return false }
        pageKeys = (0..<current.pageCount).map {
            keep && previous.indices.contains($0) ? previous[$0] : UUID()
        }
        identity = UUID()
        paragraphBreaks.removeAll()
        editSession.clearLayoutCache()
        if keep && !pinned.items.isEmpty {
            var state = pinned
            state.items = pinned.items.compactMap { pin in
                guard previous.indices.contains(pin.page),
                    let index = pageKeys.firstIndex(of: previous[pin.page])
                else { return nil }
                var next = pin
                next.page = index
                return next
            }
            pins.restore(state, in: self)
        }
        refreshClippings()
        bookmarks = bookmarks.filter { (0..<current.pageCount).contains($0.key) }
        if nav?.mode == .bookmarks { nav?.show(.bookmarks) }
        pageOrder = UUID()
        history = []
        future = []
        savedID = identity
        if let organizer { organizer.reload(selecting: organizer.selected) }
        return true
    }
    func go(_ n: Int) {
        guard commitInlineIfNeeded(), let d = current, n >= 0, n < d.pageCount, let p = d.page(at: n) else {
            return
        }
        // A citation can navigate immediately after opening a document.
        // Its page must win over the pending restoration of the saved page.
        refreshID += 1
        pdf.go(to: p)
        metrics()
    }
    func pickPage() {
        if pagePopup.isShown {
            pagePopup.close()
            return
        }
        guard window != nil, current != nil else { return }
        let chooser = ReadingPageChooser(self)
        pagePopup.contentViewController = chooser
        pagePopup.contentSize = chooser.view.frame.size
        pagePopup.behavior = .transient
        if let anchor = pageButton.superview, pageButton.window != nil {
            let box = CGRect(x: pageButton.frame.midX - 1, y: pageButton.frame.minY - 5, width: 2, height: 1)
            pagePopup.show(relativeTo: box, of: anchor, preferredEdge: .minY)
        } else {
            let box = CGRect(x: pdf.bounds.midX, y: pdf.bounds.maxY - 12, width: 1, height: 1)
            pagePopup.show(relativeTo: box, of: pdf, preferredEdge: .minY)
        }
        chooser.selectPageNumber()
    }
    private func observeScrolling() {
        guard let clip else { return }
        clip.enclosingScrollView?.horizontalScrollElasticity =
            [.singlePage, .singlePageContinuous].contains(pdf.displayMode) ? .none : .automatic
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
    }
    func setPageLayout(_ mode: PDFDisplayMode) {
        guard pdf.displayMode != mode, commitInlineIfNeeded() else { return }
        stage.stopSidebarMotion()
        sidebarPosition = nil
        let anchor = ReadingPosition(self)
        if let clip {
            NotificationCenter.default.removeObserver(
                self, name: NSView.boundsDidChangeNotification, object: clip)
        }
        trail.silent {
            pdf.displayMode = mode
            pdf.layoutDocumentView()
            if fitting != "manual" { fit(fitting) }
            if fitting == "page", let anchor, let p = current?.page(at: anchor.page) {
                pdf.go(to: p)
            } else {
                anchor?.restore(in: self)
            }
            metrics()
        }
        observeScrolling()
    }
    func zoom(_ by: CGFloat, absolute: Bool = false) {
        guard by.isFinite && by > 0 else { return }
        endHover()
        fitting = "manual"
        applyScale(max(pdf.minScaleFactor, min(pdf.maxScaleFactor, absolute ? by : pdf.scaleFactor * by)))
        metrics()
    }
    private func applyScale(_ scale: CGFloat) {
        stage.stopSidebarMotion()
        sidebarPosition = nil
        let anchor = ReadingPosition(self)
        trail.silent {
            pdf.autoScales = false
            guard abs(pdf.scaleFactor - scale) > 0.0001 else { return }
            pdf.scaleFactor = scale
            anchor?.restore(in: self)
        }
    }
    func fitScale(for mode: String, page: PDFPage? = nil) -> CGFloat? {
        guard let p = page ?? visiblePage else { return nil }
        let box = pdf.convert(p.bounds(for: pdf.displayBox), from: p)
        let w = box.width / pdf.scaleFactor
        let h = box.height / pdf.scaleFactor
        guard w.isFinite, h.isFinite, w > 0, h > 0, pdf.bounds.width > 80, pdf.bounds.height > 80 else {
            return nil
        }
        let pages: CGFloat = (pdf.displayMode == .twoUp || pdf.displayMode == .twoUpContinuous) ? 2 : 1
        let width = (pdf.bounds.width - 28) / (w * pages)
        if mode == "page" {
            let height = (pdf.bounds.height - 28) / h
            return min(10, max(0.1, min(width, height)))
        }
        return min(mode == "reading" ? 1.35 : 10, max(0.1, width))
    }
    func fit(_ mode: String) {
        fitting = mode
        guard let p = visiblePage, let target = fitScale(for: mode) else { return }
        applyScale(target)
        if mode == "page" { trail.silent { pdf.go(to: p) } }
        metrics()
    }
    private var changingSidebar = false
    private var sidebarPosition: (viewport: CGRect, point: ReadingPosition)?

    fileprivate var desktopAnchor: ReadingPosition? {
        (owner ?? previewOwner)?.desk?.desktopFill?.anchors[ObjectIdentifier(self)]
    }

    func windowResizeAnchor() -> ReadingPosition? {
        stage.stopSidebarMotion()
        resizeTask?.cancel()
        resizeTask = nil
        return viewportAnchor()
    }

    private func viewportAnchor() -> ReadingPosition? {
        // PDFKit clamps the scroll origin when a spread or the whole document
        // fits. Reuse the original point only until the reader scrolls away.
        if let saved = sidebarPosition, saved.viewport == clip?.bounds,
            pdf.displayMode == .singlePageContinuous || pdf.displayMode == .twoUpContinuous
        {
            return saved.point
        }
        // Preserve the distribution of whitespace above and below a fully
        // visible sheet. Pinning the viewport center could cut off the first
        // or last page when the sidebar closes and the sheet grows again.
        if fitting == "page", let page = visiblePage {
            let sheet = pdf.convert(page.bounds(for: pdf.displayBox), from: page)
            let space = pdf.bounds.height - sheet.height
            if space > 1, sheet.minY >= 0, sheet.maxY <= pdf.bounds.height {
                return ReadingPosition(self, relativeY: sheet.minY / space)
            }
        }
        return ReadingPosition(self)
    }

    // Keep one paper point throughout the transition, even when PDFKit temporarily
    // clamps the scroll position. Waiting for the usual resize debounce causes a second jump.
    fileprivate func restoreViewport(_ anchor: ReadingPosition?, page: PDFPage?) {
        if fitting != "manual", let scale = fitScale(for: fitting, page: page),
            abs(pdf.scaleFactor - scale) > 0.0001
        {
            pdf.scaleFactor = scale
        }
        anchor?.restore(in: self)
    }

    func setNavigator(_ shown: Bool, mode: ReadingNavigator.Mode? = nil, animated: Bool = true) {
        if shown, let folder = (owner ?? previewOwner)?.desk?.folder, folder.floating {
            folder.toggleVisibility()
        }
        endHover()
        floatBar.isHidden = true
        if shown && nav == nil {
            let panel = ReadingNavigator(self)
            panel.isHidden = true
            panel.wantsLayer = true
            nav = panel
            stage.addSubview(panel)
        }
        if let nav {
            if navigatorVisible != shown {
                layoutSubtreeIfNeeded()
                stage.changeSidebar(nav, animated: animated) { layoutSidebar(nav, shown: shown) }
            } else if !animated {
                stage.stopSidebarMotion()
                stage.place()
            }
            if shown { nav.show(mode ?? nav.normalMode) }
        }
        resultList.chosen = showsResults
        refresh?()
    }

    // Resolve the new width, zoom and reading point in a single layout pass.
    // The 60 ms window-resize debounce must not re-fit the page a second time.
    private func layoutSidebar(_ nav: ReadingNavigator, shown: Bool) {
        let anchor = viewportAnchor()
        let page = anchor.flatMap { current?.page(at: $0.page) } ?? visiblePage
        let oldSize = pdf.bounds.size
        changingSidebar = true
        trail.silent {
            navigatorVisible = shown
            if !shown { nav.hide() }
            stage.place()
            scrollHost.layoutSubtreeIfNeeded()
            guard oldSize != pdf.bounds.size else { return }
            resizeTask?.cancel()
            resizeTask = nil
            restoreViewport(anchor, page: page)
            if let anchor, let clip { sidebarPosition = (clip.bounds, anchor) }
        }
        changingSidebar = false
        if oldSize != pdf.bounds.size {
            suppression = max(suppression, Date().addingTimeInterval(0.22))
            metrics()
        }
    }

    var showsResults: Bool { navigatorVisible && nav?.mode == .results }
    func toggleNavigator() {
        if !findBar.isHidden {
            hideSearch()
            if navigatorVisible { return }
        }
        setNavigator(!navigatorVisible)
    }
    func toggleThumbs() {
        if !findBar.isHidden { hideSearch() }
        setNavigator(!navigatorVisible || nav?.mode != .pages, mode: .pages)
    }
    func dismissFloatingNavigator() {
        if stage.railFloats { setNavigator(false) }
    }
    func visit(_ destination: PDFDestination, title: String? = nil) {
        guard let p = destination.page else { return }
        let page = index(p)
        guard commitInlineIfNeeded(), let doc = current, page >= 0, page < doc.pageCount,
            let target = doc.page(at: page)
        else { return }
        endHover()
        dismissFloatingNavigator()
        let rect = ReadingTarget.line(on: target, near: destination.point, title: title)
        scrollTo(page: target, rect: rect, flash: true, recordTrail: true)
    }
    func goBack() {
        guard canGoBack, commitInlineIfNeeded() else { return }
        endHover()
        dismissFloatingNavigator()
        trail.step(self, backwards: true)
    }
    func goForward() {
        guard canGoForward, commitInlineIfNeeded() else { return }
        endHover()
        dismissFloatingNavigator()
        trail.step(self, backwards: false)
    }
    func cancel() {
        if organizer != nil {
            closeOrganizer()
            return
        }
        if cropMode {
            beginCrop()
            return
        }
        if editing && editSession.escape() { return }
        if annotationEditor != nil {
            closeAnnotation()
            return
        }
        if peek.isShown {
            endHover()
        } else if !floatBar.isHidden {
            clearPDFSelection()
        } else if !findBar.isHidden {
            hideSearch()
        } else if selected != nil {
            clearSelection()
        } else if editing {
            toggleEditing()
        } else if stage.railFloats {
            setNavigator(false)
        } else if !pins.isHidden && !pins.collapsed {
            pins.toggle()
        }
    }
    func paint() {
        (pdf.currentSelection as? PaperSelection)?.paint(in: self)
        if let (p, box) = focusRect, focusAlpha > 0.01, p.document === current,
            pdf.visiblePages.contains(p)
        {
            let pageRect = overlay.convert(pdf.convert(p.bounds(for: pdf.displayBox), from: p), from: pdf)
            let rect = overlay.convert(pdf.convert(box, from: p), from: pdf)
                .insetBy(dx: -3, dy: -2).intersection(pageRect.insetBy(dx: 0.5, dy: 0.5))
            if !rect.isEmpty {
                let pill = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
                NSColor(srgbRed: 0.72, green: 0.64, blue: 0.90, alpha: 0.22 * focusAlpha).setFill()
                pill.fill()
                NSColor(srgbRed: 0.55, green: 0.46, blue: 0.78, alpha: 0.32 * focusAlpha).setStroke()
                pill.lineWidth = 1.0
                pill.stroke()
            }
        }
        if editing { paintEdits() }
        paintCrop()
    }
}
