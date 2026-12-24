import AppKit
import PDFKit

private final class NumberedHeading: NSView {
    override func draw(_ dirtyRect: CGRect) {
        func write(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat) {
            (text as NSString).draw(
                at: CGPoint(x: x, y: y),
                withAttributes: [
                    .font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: NSColor.black,
                ])
        }
        write("410", 38, 240, 8)
        write("4.2.", 68, 238, 17)
        write("运动壁附近的材料输运", 115, 238, 17)
        write("411", 38, 208, 8)
        write("固壁退开时，源格中等面积", 95, 205, 15)
    }
}

@MainActor func checkNumberedNavigation(_ desk: Desk, _ qa: URL) {
    let heading = NumberedHeading(frame: CGRect(x: 0, y: 0, width: 408, height: 333))
    let data = heading.dataWithPDF(inside: heading.bounds)
    let r = Reader()
    r.frame = CGRect(x: 0, y: 0, width: 925, height: 472)
    desk.root.addSubview(r)
    defer { r.removeFromSuperview() }
    guard r.load(data), let doc = r.current, let page = doc.page(at: 0) else {
        test(false, "numbered heading PDF is readable")
        return
    }
    let root = PDFOutline()
    func chapter(_ name: String, _ parent: PDFOutline, _ y: CGFloat) -> PDFOutline {
        let item = PDFOutline()
        item.label = name
        item.destination = PDFDestination(page: page, at: CGPoint(x: 38, y: y))
        parent.insertChild(item, at: parent.numberOfChildren)
        return item
    }
    let main = chapter(
        "Conventional and genetic evidence\ndisease aetiology: a prospective study\nwomen in China", root, 310)
    _ = chapter("Introduction", main, 299)
    let methods = chapter("Methods", main, 284)
    _ = chapter("4.1. 流体单元的计算", methods, 277)
    let target = chapter("4.2. 运动壁附近的材料输运", methods, 257)
    _ = chapter("Results", main, 220)
    doc.outlineRoot = root
    r.setNavigator(true, mode: .chapters)
    r.layoutSubtreeIfNeeded()
    guard let nav = r.nav,
        let table = nav.subviews.compactMap({ ($0 as? NSScrollView)?.documentView as? NSOutlineView }).first
    else {
        test(false, "native table for long titles")
        return
    }
    table.expandItem(methods)
    nav.layoutSubtreeIfNeeded()
    table.layoutSubtreeIfNeeded()
    let cells = (0..<table.numberOfRows).compactMap {
        table.view(atColumn: 0, row: $0, makeIfNecessary: true) as? NSTableCellView
    }
    let title = cells.first?.textField
    test(
        cells.count == 6 && title?.stringValue.contains("\n") == false && title?.maximumNumberOfLines == 1
            && cells.allSatisfy { c in c.textField.map { c.bounds.contains($0.frame) } == true },
        "multiline paper title stays on one row, including in a nested outline")
    r.fit("reading")
    r.visit(target.destination!, title: target.label)
    r.layoutSubtreeIfNeeded()
    let box = r.focusRect?.1 ?? .zero
    trace("Target for numbered title \(box), text \(page.string ?? "")")
    let link = ReadingTarget.line(on: page, near: CGPoint(x: 38, y: 257))
    func containsTitle(_ rect: CGRect) -> Bool {
        (60...82).contains(rect.minX) && rect.maxX > 271 && rect.minY > 223 && rect.maxY < 273
    }
    let preview = ReadingReference.region(on: page, at: CGPoint(x: 38, y: 257), link: "4.2")
    test(
        containsTitle(box) && containsTitle(link) && containsTitle(preview.highlight ?? .zero),
        "outline and unlabelled links highlight the whole title, excluding margin number")
    capture(r, "Reading-heading", qa)
}

@MainActor func checkReaderGestures(_ desk: Desk, _ reader: Reader) {
    let bar = desk.header.first
    let empty = stride(from: CGFloat(84), to: bar.bounds.width, by: 4).first { x in
        desk.isWindowChrome(bar.convert(CGPoint(x: x, y: bar.bounds.midY), to: nil))
    }
    let scale = reader.scale
    test(
        empty != nil
            && !desk.isWindowChrome(scale.convert(CGPoint(x: scale.bounds.midX, y: scale.bounds.midY), to: nil))
            && !desk.isWindowChrome(bar.convert(CGPoint(x: 24, y: bar.bounds.midY), to: nil)),
        "desktop fill gesture targets empty title bar and skips controls")
    guard
        let event = CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 52, wheel2: 9, wheel3: 0)
    else {
        test(false, "create two-axis wheel event")
        return
    }
    event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 2)
    guard let original = NSEvent(cgEvent: event), let vertical = ReadingWheel.adjust(original, vertical: true),
        let spread = ReadingWheel.adjust(original, vertical: false)
    else {
        test(false, "translate wheel event")
        return
    }
    trace(
        "wheel \(original.scrollingDeltaX),\(original.scrollingDeltaY) -> \(vertical.scrollingDeltaX),\(vertical.scrollingDeltaY)"
    )
    test(
        vertical.scrollingDeltaX == 0 && abs(vertical.scrollingDeltaY - original.scrollingDeltaY * 1.95) < 1
            && original.scrollingDeltaX > 0 && spread.scrollingDeltaX == original.scrollingDeltaX
            && vertical.phase == original.phase && ReadingWheel.gain(2, precise: true) == 1,
        "single-page removes diagonal noise, fast wheel gains speed and precise movements stay intact")
}

@MainActor func checkDividerMotion(_ view: NSView, at point: CGPoint) {
    guard let window = view.window,
        let e = NSEvent.mouseEvent(
            with: .mouseMoved, location: view.convert(point, to: nil),
            modifierFlags: [], timestamp: 1, windowNumber: window.windowNumber, context: nil, eventNumber: 1,
            clickCount: 0, pressure: 0)
    else {
        test(false, "create divider hover event")
        return
    }
    view.mouseMoved(with: e)
    if let d = view as? PaneDivider {
        test(
            d.hover && d.cursor === (d.across ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown),
            "workspace divider shows matching cursor and hover")
        d.mouseExited(with: e)
        test(!d.hover, "workspace divider clears hover on exit")
    } else if let d = view as? SourceSplit {
        test(d.hot, "TeX source split hover shows feedback")
        d.mouseExited(with: e)
        test(!d.hot, "TeX source split hover clears")
    }
}

// Exercise real title-bar events and compare all four edges, including on displays with a Dock.
@MainActor func checkFullScreen(_ desk: Desk) {
    func doubleClick() {
        desk.root.layoutSubtreeIfNeeded()
        let bar = desk.header.first
        for x in stride(from: CGFloat(100), to: bar.bounds.width - 10, by: 6) {
            let point = bar.convert(CGPoint(x: x, y: bar.bounds.midY), to: nil)
            guard desk.isWindowChrome(point) else { continue }
            for clicks in [1, 2] {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let event = NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: desk.window.windowNumber, context: nil, eventNumber: clicks,
                        clickCount: clicks, pressure: type == .leftMouseDown ? 1 : 0)
                    {
                        NSApp.postEvent(event, atStart: false)
                    }
                }
            }
            return
        }
        test(false, "title bar has a blank draggable area")
    }
    let area = desk.window.screen!.visibleFrame
    let original = desk.window.frame
    guard let reader = desk.active?.visiblePDF else {
        test(false, "PDF reader available")
        endChecks()
    }
    reader.go(1)
    reader.fit("page")
    let page = reader.visiblePage
    let scale = reader.pdf.scaleFactor
    let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    var frames = [CGRect]()
    var scales = Set<CGFloat>()
    let zoomObserver = NotificationCenter.default.addObserver(
        forName: .PDFViewScaleChanged, object: reader.pdf, queue: .main
    ) { note in
        if let pdf = note.object as? PDFView { scales.insert(pdf.scaleFactor) }
    }
    let observer = NotificationCenter.default.addObserver(
        forName: NSWindow.didResizeNotification, object: desk.window, queue: .main
    ) { note in
        guard let frame = (note.object as? NSWindow)?.frame else { return }
        if frame != original && frame != area { frames.append(frame) }
    }
    func checkMotion(_ expanding: Bool) {
        trace(
            "Desktop \(expanding ? "fill" : "restore"): \(frames.count) intermediate frames, \(scales.count) scales"
        )
        let sign: CGFloat = expanding ? 1 : -1
        test(
            reduced
                ? frames.isEmpty
                : frames.count >= 3
                    && zip(frames, frames.dropFirst()).allSatisfy {
                        ($1.width - $0.width) * sign >= 0 && ($1.height - $0.height) * sign >= 0
                    }, "window moves progressively in one direction and respects Reduce Motion")
        frames.removeAll()
        test(reduced || scales.count >= 3, "PDF scales during the animation instead of jumping at its end")
        scales.removeAll()
        test(
            reader.visiblePage === page && desk.desktopFill == nil
                && abs(reader.pdf.scaleFactor - (reader.fitScale(for: "page") ?? 0)) < 0.001,
            "fit page follows the desktop transition and keeps the current page")
    }
    doubleClick()
    later(0.32) {
        checkMotion(true)
        test(
            !desk.window.styleMask.contains(.fullScreen) && desk.window.frame == area,
            "double-click fills visible desktop to all four edges without changing Spaces")
        doubleClick()
        later(0.32) {
            checkMotion(false)
            NotificationCenter.default.removeObserver(observer)
            NotificationCenter.default.removeObserver(zoomObserver)
            test(
                !desk.window.styleMask.contains(.fullScreen) && desk.window.frame == original
                    && abs(reader.pdf.scaleFactor - scale) < 0.001,
                "double-click restores original desktop window position and size")
            reader.zoom(1.4, absolute: true)
            desk.toggleDesktopFill()
            later(0.09) {
                desk.toggleDesktopFill()
                later(0.32) {
                    test(
                        desk.window.frame == original && desk.frameBeforeFill == nil
                            && reader.visiblePage === page && abs(reader.pdf.scaleFactor - 1.4) < 0.001,
                        "reversing desktop fill mid-animation restores the original frame and manual zoom")
                    endChecks()
                }
            }
        }
    }
}

/// Optional local regression fixture. Load only its bytes, never register or save its URL.
@MainActor func checkDocumentTargets(_ desk: Desk, _ qa: URL) {
    let env = ProcessInfo.processInfo.environment
    guard let path = env["CLIO_QA_DOCUMENT"] else { return }
    let r = Reader()
    r.frame = CGRect(x: 0, y: 0, width: 1260, height: 660)
    desk.root.addSubview(r)
    defer { r.removeFromSuperview() }
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), r.load(data), let doc = r.current else {
        test(false, "open local QA document in memory")
        return
    }
    r.layoutSubtreeIfNeeded()
    r.setNavigator(true, mode: .chapters)
    r.layoutSubtreeIfNeeded()
    r.zoom(1.75, absolute: true)
    guard let nav = r.nav,
        let table = nav.subviews.compactMap({ ($0 as? NSScrollView)?.documentView as? NSOutlineView }).first
    else {
        test(false, "open chapter navigator")
        return
    }
    table.expandItem(nil, expandChildren: true)
    var pages = Set((env["CLIO_QA_PAGES"] ?? "").split(separator: ",").compactMap { Int($0) })
    var checked = 0
    for i in 0..<table.numberOfRows {
        guard let node = table.item(atRow: i) as? PDFOutline, let dest = node.destination, let p = dest.page
        else { continue }
        let n = r.index(p) + 1
        let rect = ReadingTarget.line(on: p, near: dest.point, title: node.label)
        let link = ReadingTarget.line(on: p, near: dest.point)
        trace(
            "TARGET \(n) \(rect.minX) \(rect.minY) \(rect.maxX) \(rect.maxY) \(link.minX) \(link.minY) \(link.maxX) \(link.maxY)"
        )
        if p.bounds(for: .cropBox).contains(rect) && !rect.isEmpty { checked += 1 }
        guard pages.remove(n) != nil else { continue }
        table.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
        _ = table.sendAction(table.action, to: table.target)
        nav.syncChapter()
        table.scrollRowToVisible(i)
        r.layoutSubtreeIfNeeded()
        let width = table.tableColumns[0].width
        test(
            width >= table.bounds.width - 36 && width <= table.bounds.width,
            "outline uses the whole sidebar (\(width) of \(table.bounds.width))")
        test(
            table.selectedRow == i && r.focusRect?.0 === p && r.focusRect?.1 == rect
                && r.pdf.convert(rect, from: p).intersects(r.pdf.bounds),
            "chapter, page and highlight agree on page \(n)")
        capture(r, "Heading-\(n)", qa)
        let bounds = p.bounds(for: .cropBox).insetBy(dx: 36, dy: 20)
        if bounds.width > 30 && bounds.height > 120 {
            let region = CGRect(
                x: bounds.minX, y: min(bounds.maxY - 110, max(bounds.minY, rect.maxY + 6)), width: bounds.width,
                height: 110)
            r.pins.add(r.snapshot(p, region), page: n - 1, title: "截图", rect: region)
            r.layoutSubtreeIfNeeded()
            if let card = r.pins.cards.first {
                card.expand.performClick(nil)
                if let panel = r.panels.first, let content = panel.contentView {
                    let board = desk.window.convertToScreen(r.pins.convert(r.pins.bounds, to: nil))
                    test(
                        !card.isHidden && !r.pins.isHidden && !panel.frame.intersects(board),
                        "independent image avoids its original card")
                    capture(content.superview ?? content, "Clipping-\(n)", qa)
                    panel.close()
                } else {
                    test(false, "clicking the float button opens a window")
                }
                card.close.performClick(nil)
            }
        }
    }
    test(pages.isEmpty && checked > 0, "resolved \(checked) local destinations")
    guard let p = r.visiblePage else { return }
    r.toggleEditing()
    r.layoutSubtreeIfNeeded()
    let idx = r.index(p)
    let count = p.annotations.count
    let origin = r.clip?.bounds.origin
    let note = PDFAnnotation(
        bounds: CGRect(x: 60, y: 170, width: 65, height: 37), forType: .square, withProperties: nil)
    r.editSession.commitNewAnnotation(note, on: p)
    let savedPage = (try? r.completePDF()).flatMap { PDFDocument(data: $0) }?.page(at: idx)
    test(
        r.current === doc && r.pdf.document === doc && doc.page(at: idx) === p
            && r.clip?.bounds.origin == origin && savedPage?.annotations.count == count + 1,
        "adding a shape keeps the live page and serializes the mark")
    r.undo()
    test(r.bytes == data, "undo restores the local fixture byte-for-byte")
}
