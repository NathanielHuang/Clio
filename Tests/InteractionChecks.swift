import AppKit
import PDFKit

@MainActor func checkInteraction(_ d: Desk, _ qa: URL, _ r: Reader, _ other: Document) {
    guard let doc = r.owner, let root = d.tree?.dividers.first, let a = d.group(of: doc),
        let b = d.group(of: other)
    else {
        test(false, "workspace split fixture")
        return
    }
    let tint = doc.tabTone
    let band = doc.bandTone
    test(d.header.first.bandTone == band && d.header.second.bandTone != band, "distinct document header bands")
    let rect = root.frame
    test(
        rect.width == 11 && rect.minX == doc.body.frame.maxX && rect.minX + 3 == other.body.frame.minX
            && d.root.hitTest(CGPoint(x: rect.maxX - 1, y: rect.midY)) === root
            && d.split.hitTest(CGPoint(x: rect.minX - 1, y: rect.midY)) !== root,
        "divider hit area excludes left scrollbar")
    checkDividerMotion(root, at: CGPoint(x: 2, y: 25))
    root.offset = rect.width / 2
    root.drag(to: CGPoint(x: rect.midX - 72, y: rect.midY))
    test(doc.body.frame.width < other.body.frame.width - 90, "divider tracks cursor without jumping")
    func doubleClick(_ view: NSView, at p: CGPoint) {
        if let e = NSEvent.mouseEvent(
            with: .leftMouseDown, location: view.convert(p, to: nil), modifierFlags: [], timestamp: 1,
            windowNumber: d.window.windowNumber, context: nil, eventNumber: 1, clickCount: 2, pressure: 1)
        {
            view.mouseDown(with: e)
        }
    }
    doubleClick(root, at: CGPoint(x: root.bounds.midX, y: 50))
    test(abs(doc.body.frame.width - other.body.frame.width) < 1.1, "double click recenters PDF panes")
    d.swapPanes()
    test(
        d.header.second.doc === doc && doc.tabTone == tint && d.header.second.bandTone == band,
        "tab tone travels with document after swap")
    d.swapPanes()
    d.addIntoPane("txt", replacing: other)
    guard let child = d.active, let group = d.group(of: child) else {
        test(false, "additional tab fixture")
        return
    }
    test(
        group === b && b.contains(other) && b.documents.count == 2 && d.left === doc,
        "opening in a pane preserves local siblings")
    d.activate(other)
    d.addForComparison("txt", side: .down)
    guard let third = d.active, let bottom = d.group(of: third), let y = d.tree?.dividers.last, y !== root
    else {
        test(false, "nested split fixture")
        return
    }
    d.root.layoutSubtreeIfNeeded()
    test(
        d.groups.count == 3 && !y.across && abs(y.frame.height - 11) < 0.5
            && abs(b.frame.minY - bottom.frame.maxY - 3) < 0.5
            && d.root.hitTest(CGPoint(x: y.frame.midX, y: y.frame.midY)) === y
            && a.frame.height > bottom.frame.height * 1.8 && b.frame.minY > bottom.frame.maxY,
        "nested horizontal split leaves first column full height")
    checkDividerMotion(y, at: CGPoint(x: 25, y: y.bounds.maxY - 2))
    y.offset = 5.5
    y.drag(to: CGPoint(x: y.frame.midX, y: y.frame.midY - 42))
    test(b.frame.height > bottom.frame.height + 30, "horizontal divider tracks pointer")
    doubleClick(y, at: CGPoint(x: 20, y: y.bounds.midY))
    test(abs(b.frame.height - bottom.frame.height) <= 1, "double click recenters mixed document rows")
    for (i, g) in d.groups.enumerated() {
        let bar = d.header.bars[i]
        let f = bar.convert(bar.bounds, to: d.root)
        test(
            abs(f.minX - g.frame.minX) < 1 && abs(f.maxY - g.frame.maxY) < 1 && bar.doc === g.selected,
            "pane title follows leaf \(i)")
    }
    if let reader = other.reader {
        d.root.layoutSubtreeIfNeeded()
        let canvas = reader.pdf
        let visible = (0..<(reader.current?.pageCount ?? 0)).contains { index in
            guard let page = reader.current?.page(at: index) else { return false }
            let rect = canvas.convert(page.bounds(for: canvas.displayBox), from: page)
            let overlap = rect.intersection(canvas.visibleRect)
            return overlap.width > 150 && overlap.height > 64
        }
        test(
            visible && canvas.bounds.width > 200 && canvas.bounds.height > 100,
            "PDF remains visible after nesting and recentering")
    }
    test(
        d.groups.enumerated().allSatisfy { i, group in d.header.bars[i].bandTone == group.selected.bandTone },
        "horizontal and vertical bands use the selected document")
    capture(d.root, "Nested-panes", qa)
    let appearance = d.window.appearance
    d.window.appearance = NSAppearance(named: .darkAqua)
    capture(d.root, "Nested-panes-dark", qa)
    d.window.appearance = appearance
    let target = d.dropTarget(at: CGPoint(x: a.frame.midX, y: a.frame.midY), moving: third)
    test(
        target?.group === a && target?.side == nil && d.receive(third, in: a) && d.groups.count == 2
            && a.documents.contains(where: { $0 === third }),
        "drop on pane center transfers tab and collapses empty row")
    let side = d.dropTarget(at: CGPoint(x: b.frame.midX, y: b.frame.minY + 3), moving: third)
    test(
        side?.side == .down && d.receive(third, in: b, side: side?.side) && d.groups.count == 3,
        "drop at lower edge creates a new row")
    d.close(third)
    d.activate(child)
    let originalCount = d.tabs.count
    d.onDetachToNewWindow?(child)
    guard let window = child.desk, window !== d else {
        test(false, "detach document to new window")
        return
    }
    test(
        window.tabs.count == 1 && d.tabs.count == originalCount - 1 && b.selected === other,
        "detaching restores neighbor in source group")
    let childEdit = child.editor
    window.window.setFrame(
        CGRect(x: d.window.frame.minX, y: d.window.frame.minY, width: 720, height: 470), display: true)
    window.root.layoutSubtreeIfNeeded()
    let source = window.header.first.subviews.flatMap(\.subviews).compactMap { $0 as? TabButton }.first
    let local = CGPoint(x: b.frame.minX + 18, y: b.frame.maxY - 19)
    let end = window.window.convertPoint(fromScreen: d.window.convertPoint(toScreen: local))
    if let source {
        let begin = source.convert(CGPoint(x: 25, y: 12), to: nil)
        func event(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: p, modifierFlags: [], timestamp: 1,
                windowNumber: window.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                pressure: 1)!
        }
        NSApp.postEvent(event(.leftMouseUp, end), atStart: true)
        NSApp.postEvent(event(.leftMouseDragged, end), atStart: true)
        source.mouseDown(with: event(.leftMouseDown, begin))
    }
    test(
        child.desk === d && child.editor === childEdit && d.tabs.count == originalCount
            && b.documents.first === child && window.tabs.isEmpty && !window.window.isVisible,
        "dragging a tab back through an AppKit mouse session preserves editor identity and closes empty window")
    if child.desk !== d { _ = d.receive(child, in: b, at: 0) }
    test(d.receive(child, in: b, at: 2) && b.documents.last === child, "drag reorders tabs inside a group")
    d.close(child)
    d.focus(doc)
    test(
        d.groups.count == 2 && d.left === doc && d.right === other,
        "closing background pane tabs leaves original pair intact")
    checkTabScrolling(d, b, qa)
}

@MainActor func checkTabScrolling(_ desk: Desk, _ group: TabGroup, _ qa: URL) {
    let selected = group.selected, focus = desk.active
    let first = group.documents[0]
    let name = desk.right == nil ? "Single-tab" : "Split-tab"
    var extras = [Document]()
    defer {
        for item in extras { desk.removeClosedDocument(item) }
        group.selected = selected
        desk.active = focus
        desk.layout()
    }
    do {
        try ProjectArchive.temporary { folder in
            let bytes = NSImage(size: CGSize(width: 20, height: 20), flipped: false) { rect in
                teal.setFill()
                rect.fill()
                return true
            }.tiffRepresentation!
            for i in 1...12 {
                let file = folder.appendingPathComponent("插图-\(i).tiff")
                try bytes.write(to: file)
                let item = try Document(desk, file)
                extras.append(item)
                desk.insertTab(item, in: group)
            }
            desk.layout()
            guard let bar = desk.header.bar(for: group.selected) else { return test(false, "overflowing header") }
            @MainActor func strip() -> NSScrollView? {
                desk.root.layoutSubtreeIfNeeded()
                return bar.subviews.compactMap { $0 as? NSScrollView }.first
            }
            @MainActor func button(_ item: Document) -> TabButton? {
                strip()?.documentView?.subviews.flatMap(\.subviews).compactMap { $0 as? TabButton }
                    .first { $0.document === item }
            }
            guard let last = extras.last, let tab = button(last), let scroll = strip() else {
                return test(false, "overflowing tabs expose the newest document")
            }
            let start = scroll.contentView.bounds.minX
            let point = tab.convert(CGPoint(x: 16, y: 15), to: desk.root)
            let left = desk.left
            capture(desk.header, name + "-last", qa)
            test(start > 0 && scroll.documentVisibleRect.contains(tab.superview!.frame) && desk.root.hitTest(point) === tab,
                "last tab is fully visible and clickable on open")
            wheel(tab, x: 50, y: 1)
            let offset = scroll.contentView.bounds.minX
            test(abs(start - offset - 50) < 1 && desk.active === last && desk.left === left,
                "horizontal trackpad motion over the tab scrolls only its own group")
            desk.toolbar()
            guard let refreshed = strip() else { return test(false, "tab strip after toolbar refresh") }
            test(abs(refreshed.contentView.bounds.minX - offset) < 1,
                "toolbar refresh preserves the user's tab scroll position")
            capture(desk.header, name + "-scroll", qa)
            guard let edge = button(last)?.convert(CGPoint(x: 1, y: 10), to: desk.root) else {
                return test(false, "last tab visible after short scroll")
            }
            let drop = desk.dropTarget(at: edge, moving: first)
            test(drop?.index == group.documents.count - 1 && drop?.group === group,
                "tab insertion uses scrolled document coordinates")
            wheel(refreshed, y: 100, units: .line)
            test(refreshed.contentView.bounds.minX == 0 && button(first) != nil && desk.active === last,
                "ordinary mouse wheel can reveal the first tab without activating it")
            desk.activate(last)
            let visible = button(last)?.superview?.frame ?? .null
            test(refreshed.documentVisibleRect.contains(visible) && group.tabOffset > 0,
                "reselecting the current document reveals its tab")
            desk.activate(first)
            test(button(first) != nil && group.tabOffset == 0,
                "switching to a hidden tab brings it into view")
            if let scroll = strip() { wheel(scroll, x: -6000) }
            button(last)?.performClick(nil)
            test(group.selected === last && desk.active === last, "a tab revealed by scrolling can be activated")
        }
    } catch { test(false, "tab scroll fixture \(error)") }
}
@MainActor func checkCropAndPages(_ r: Reader, _ qa: URL) {
    guard let p = r.current?.page(at: 1), let desk = r.owner?.desk else {
        test(false, "page workspace fixture")
        return
    }
    let raw = r.bytes
    let scale = r.pdf.scaleFactor
    r.go(1)
    r.fit("page")
    desk.root.layoutSubtreeIfNeeded()
    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { r.pdf.convert(CGPoint(x: x, y: y), from: p) }
    test(desk.header.first.cropButton?.image != nil, "screenshot has a direct toolbar button with a symbol")
    r.flashFocus(on: p, rect: CGRect(x: 100, y: 315, width: 160, height: 30))
    r.beginCrop()
    test(r.focusRect == nil && r.focusAlpha == 0, "capture clears the earlier navigation highlight")
    r.startCrop(point(98, 310))
    r.dragCrop(point(338, 408))
    r.finishCrop()
    test(
        r.cropMode && r.cropBar?.isHidden == false && r.cropBox != nil,
        "screenshot stays adjustable after mouse up")
    let edge = point(98, 335)
    let mouse = NSEvent.mouseEvent(
        with: .mouseMoved, location: r.pdf.convert(edge, to: nil), modifierFlags: [],
        timestamp: 1, windowNumber: desk.window.windowNumber, context: nil, eventNumber: 1, clickCount: 0,
        pressure: 0)!
    r.pdf.mouseMoved(with: mouse)
    test(
        r.cropGrip(at: edge)?.cursor === NSCursor.resizeLeftRight && r.cropHalo?.superlayer === r.overlay.layer
            && r.cropHalo != nil && r.cropGrip(at: point(210, 408))?.cursor === NSCursor.resizeUpDown,
        "mouse move over any screenshot border shows the correct resize handle")
    capture(r, "Crop-hover", qa)
    r.updateCropHover(at: point(180, 355))
    test(r.cropHalo == nil, "entering the screenshot clears the edge halo")
    let sourceBox = CGRect(x: 20, y: 40, width: 160, height: 80)
    let rotated = CropGrip.handles(sourceBox, flipped: true) { CGPoint(x: $0.y, y: 260 - $0.x) }
    let rotatedEdge = CropGrip.hit(CGPoint(x: 70, y: 246), in: rotated)
    test(rotatedEdge?.x == -1 && rotatedEdge?.y == 0 && rotatedEdge?.cursor === NSCursor.resizeUpDown,
         "quarter-turn crop uses the screen cursor but changes the source edge")
    let controls = CropTools.bar(canCopy: true, canQuote: true) { _ in }
    let tools = controls.subviews.compactMap { $0 as? Tool }
    for width: CGFloat in [100, 145, 360] {
        let viewport = CGRect(x: 6, y: 6, width: width, height: 162)
        CropTools.position(controls, CGRect(x: 10, y: 13, width: 60, height: 148), viewport)
        test(viewport.contains(controls.frame) && tools.count == 4
            && tools.allSatisfy { !$0.isHidden && controls.bounds.contains($0.frame) }
            && tools.first?.title.isEmpty == (width < 160),
            "all capture actions fit in a \(Int(width)) pt split and recover their captions")
    }
    capture(controls, "Crop-actions", qa)
    r.startCrop(point(180, 355))
    r.dragCrop(point(191, 361))
    r.finishCrop()
    test(
        abs((r.cropBox?.minX ?? 0) - 109) < 0.1 && abs((r.cropBox?.minY ?? 0) - 316) < 0.1,
        "move screenshot in page coordinates")
    r.startCrop(point(349, 414))
    r.dragCrop(point(361, 431))
    r.finishCrop()
    test(
        abs((r.cropBox?.width ?? 0) - 252) < 0.1 && abs((r.cropBox?.height ?? 0) - 115) < 0.1,
        "resize screenshot at corner")
    r.startCrop(point(109, 373.5))
    r.dragCrop(point(99, 381))
    r.finishCrop()
    test(
        abs((r.cropBox?.width ?? 0) - 262) < 0.1 && abs((r.cropBox?.height ?? 0) - 115) < 0.1,
        "edge grip changes one dimension")
    capture(r, "Crop-adjust", qa)
    r.startCrop(point(180, 355))
    r.dragCrop(point(-100, -100))
    r.finishCrop()
    test(
        r.cropBox.map { p.bounds(for: .cropBox).contains($0) } == true, "screenshot movement stays within page")
    r.cancel()
    test(
        !r.cropMode && r.cropBar == nil && r.bytes == raw, "escape dismisses screenshot without a document edit"
    )
    r.toggleOrganizer()
    guard let view = r.organizer else {
        test(false, "open organizer")
        return
    }
    r.layoutSubtreeIfNeeded()
    view.grid.displayIfNeeded()
    test(view.grid.renderedPages() == view.count, "overview loads a real thumbnail for each visible page")
    view.grid.needsDisplay = true
    view.grid.displayIfNeeded()
    var valid = true
    let original = view.frame
    for width in [308, 360, 420, 520, 530, 540, 590, 680, 880, 1040] {
        view.setFrameSize(CGSize(width: width, height: 406))
        view.layoutSubtreeIfNeeded()
        if !view.tools.allSatisfy({ t in
            (t.image != nil || !t.title.isEmpty) && t.frame.minX >= 0 && t.frame.maxX <= CGFloat(width)
                && !view.tools.contains { $0 !== t && $0.frame.intersects(t.frame) }
        }) {
            valid = false
            trace("page toolbar overlap at \(width)")
        }
    }
    view.frame = original
    view.layoutSubtreeIfNeeded()
    test(
        (view.title.isHidden || view.title.frame.maxX < (view.tools.first?.frame.minX ?? 0))
            && view.tools.first?.identifier?.rawValue == "undo"
            && view.tools.dropFirst().first?.identifier?.rawValue == "redo"
            && view.tools.last?.identifier?.rawValue == "done"
            && view.tools.last?.title == "完成" && view.tools.last?.strong == true,
        "organizer places title at far left, undo/redo at start of tools, and styled done pill at far right")
    test(valid, "organizer controls fit narrow and wide panes")
    capture(r, "Page-organizer", qa)
    if let window = r.window?.contentView { capture(window, "Organizer-window", qa) }
    test(
        view.count == 3 && view.selected == IndexSet(integer: 1) && view.sizeMenu().items.count >= 2,
        "page overview opens at reading location with size choices")
    let keys = r.pageKeys
    view.perform("move", from: nil)
    if let move = view.movePopup.contentViewController as? PageMoveChooser,
        let editor = move.field.currentEditor() as? NSTextView
    {
        move.field.stringValue = "1"
        let cancelled = move.control(
            move.field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        test(
            cancelled && !view.movePopup.isShown && r.pageKeys == keys && r.bytes == raw,
            "Escape dismisses page movement without changing the PDF")
    } else {
        test(false, "page movement focuses its page number field")
        view.movePopup.close()
    }
    view.perform("move", from: nil)
    if let move = view.movePopup.contentViewController as? PageMoveChooser {
        test(
            view.movePopup.isShown && move.field.stringValue == "2" && !move.submit.isEnabled
                && move.view.bounds.height < 100,
            "page movement opens at the selected page in a compact popover")
        move.field.stringValue = "4"
        move.commit()
        test(
            !move.submit.isEnabled && view.movePopup.isShown && r.bytes == raw,
            "invalid move stays in place without changing the PDF")
        move.field.stringValue = "2"
        move.plus.performClick(nil)
        capture(move.view, "Move-page", qa)
        test(
            move.field.stringValue == "3" && move.submit.isEnabled && !move.plus.isEnabled,
            "stepper stops at last available page")
        move.submit.performClick(nil)
        test(
            !view.movePopup.isShown && r.pageKeys == [keys[0], keys[2], keys[1]]
                && view.selected == IndexSet(integer: 2), "page moves to the requested final position")
        r.undo()
    } else {
        test(false, "page movement popover")
    }
    view.selected = IndexSet([0, 2])
    view.perform("move", from: nil)
    if let move = view.movePopup.contentViewController as? PageMoveChooser {
        move.field.stringValue = "3"
        move.commit()
        test(
            !move.submit.isEnabled && view.movePopup.isShown,
            "multiple pages have a reduced range of destinations")
        move.field.stringValue = "2"
        move.commit()
        test(
            r.pageKeys == [keys[1], keys[0], keys[2]] && view.selected == IndexSet([1, 2]),
            "noncontiguous pages move to the final start index")
        r.undo()
    }
    view.selected = IndexSet([0, 2])
    view.apply("reorder", destination: 3)
    test(
        r.pageKeys == [keys[1], keys[0], keys[2]] && view.selected == IndexSet([1, 2]),
        "noncontiguous pages move together in source order")
    r.undo()
    view.selected = IndexSet([0, 2])
    view.apply("rotate")
    test(
        r.current?.page(at: 0)?.rotation == 90 && r.current?.page(at: 1)?.rotation == 0
            && r.current?.page(at: 2)?.rotation == 90,
        "overview rotates only the selected pages")
    r.undo()
    view.selected = IndexSet([0, 1])
    view.apply("duplicate")
    test(view.count == 5 && view.selected == IndexSet([2, 3]), "overview duplicates a contiguous range")
    view.apply("remove")
    test(view.count == 3 && r.pageKeys == keys, "overview deletes selected copies without losing original IDs")
    r.undo()
    r.undo()
    r.closeOrganizer(page: 1)
    test(
        r.organizer == nil && r.bytes == raw && r.pageKeys == keys,
        "all organizer actions undo to original bytes")
    r.zoom(scale, absolute: true)
    r.fit("reading")
    checkPaper(raw, qa)
}
@MainActor private func checkPaper(_ data: Data, _ qa: URL) {
    guard let pdf = PDFDocument(data: data), let second = pdf.page(at: 1), let third = pdf.page(at: 2) else {
        return
    }
    let ink = PDFAnnotation(
        bounds: CGRect(x: 90, y: 230, width: 180, height: 23), forType: .square, withProperties: nil)
    ink.color = .red
    second.addAnnotation(ink)
    let line = PDFAnnotation(
        bounds: CGRect(x: 92, y: 115, width: 160, height: 44), forType: .line, withProperties: nil)
    line.startPoint = CGPoint(x: 3, y: 6)
    line.endPoint = CGPoint(x: 150, y: 40)
    second.addAnnotation(line)
    let drawing = PDFAnnotation(
        bounds: CGRect(x: 198, y: 85, width: 135, height: 30), forType: .ink, withProperties: nil)
    let stroke = NSBezierPath()
    stroke.move(to: CGPoint(x: 2, y: 2))
    stroke.line(to: CGPoint(x: 90, y: 26))
    stroke.line(to: CGPoint(x: 130, y: 2))
    drawing.add(stroke)
    second.addAnnotation(drawing)
    let high = PDFAnnotation(
        bounds: CGRect(x: 93, y: 310, width: 115, height: 27), forType: .highlight, withProperties: nil)
    high.quadrilateralPoints = [
        CGPoint(x: 4, y: 23), CGPoint(x: 110, y: 23), CGPoint(x: 4, y: 3), CGPoint(x: 110, y: 3),
    ].map { NSValue(point: $0) }
    second.addAnnotation(high)
    third.rotation = 90
    let firstSize = Paper(pdf.page(at: 0)!).size
    let sizes = (0..<pdf.pageCount).map { Paper(pdf.page(at: $0)!).size }
    test(
        Paper.common(sizes)?.size == firstSize && Paper.common(sizes)?.count == 2
            && Paper.common([sizes[0], sizes[2]]) == nil,
        "most common page size handles rotated outliers and ties")
    guard let raw = pdf.dataRepresentation() else { return }
    let reader = Reader()
    reader.frame = CGRect(x: 0, y: 0, width: 880, height: 540)
    guard reader.load(raw, page: 1), let old = reader.current?.page(at: 1) else { return }
    reader.go(1)
    let rect = ink.bounds
    reader.pins.add(reader.snapshot(old, rect), page: 1, title: "图", rect: rect)
    let beforeText = old.string?.filter { !$0.isWhitespace }
    let expected = rect.applying(Paper(old).fit(to: Paper.a4))
    let ok = reader.unifyPaper(Paper.a4)
    let after = reader.current?.page(at: 1)
    let actual = after?.annotations.first(where: { $0.type == "Square" })?.bounds ?? .zero
    let factor = Paper(old).fit(to: Paper.a4).a
    func matchesMark(_ type: String, _ point: (PDFAnnotation) -> CGPoint) -> Bool {
        guard let src = old.annotations.first(where: { $0.type == type }),
            let dst = after?.annotations.first(where: { $0.type == type })
        else { return false }
        let a = point(src)
        let b = point(dst)
        let ok = a != .zero && abs(a.x * factor - b.x) < 0.15 && abs(a.y * factor - b.y) < 0.15
        if !ok { trace("\(type) before \(a) after \(b) scale \(factor)") }
        return ok
    }
    test(matchesMark("Line", { $0.endPoint }), "line endpoints scale with paper size")
    test(
        matchesMark(
            "Ink", { CGPoint(x: $0.paths?.first?.bounds.maxX ?? 0, y: $0.paths?.first?.bounds.maxY ?? 0) }),
        "ink strokes scale with paper size")
    test(
        matchesMark("Highlight", { $0.quadrilateralPoints?.first?.pointValue ?? .zero }),
        "highlight corners scale with paper size")
    func destinationMatches(_ old: PDFDestination?, _ next: PDFDestination?, size: CGSize) -> Bool {
        guard let old, let page = old.page, let next, let target = next.page,
            page.document?.index(for: page) == target.document?.index(for: target)
        else { return false }
        let p = old.point.applying(Paper(page).fit(to: size))
        return abs(p.x - next.point.x) < 0.15 && abs(p.y - next.point.y) < 0.15
    }
    func links(_ page: PDFPage?) -> [PDFDestination] {
        page?.annotations.compactMap { ($0.action as? PDFActionGoTo)?.destination ?? $0.destination } ?? []
    }
    let beforeLinks = links(second)
    let afterLinks = links(after)
    test(
        beforeLinks.count == 2 && afterLinks.count == 2
            && zip(beforeLinks, afterLinks).allSatisfy {
                destinationMatches($0, $1, size: Paper.a4)
            }, "links still land on the same content in upright and rotated pages")
    var entries: CGPDFArrayRef?
    var targets = 0
    if let dict = after?.pageRef?.dictionary, CGPDFDictionaryGetArray(dict, "Annots", &entries), let entries {
        for i in 0..<CGPDFArrayGetCount(entries) {
            var item: CGPDFDictionaryRef?
            var action: CGPDFDictionaryRef?
            var dest: CGPDFObjectRef?
            if CGPDFArrayGetDictionary(entries, i, &item), let item,
                CGPDFDictionaryGetDictionary(item, "A", &action),
                !CGPDFDictionaryGetObject(item, "Dest", &dest)
            {
                targets += 1
            }
        }
    }
    test(targets == 2, "serialized links contain a single destination for other PDF readers")
    test(
        destinationMatches(
            pdf.outlineRoot?.child(at: 2)?.destination, reader.current?.outlineRoot?.child(at: 2)?.destination,
            size: Paper.a4),
        "outline navigation follows the new paper geometry")
    if !ok { trace("paper normalization returned false") }
    test(
        ok
            && (0..<pdf.pageCount).allSatisfy { i in
                reader.current?.page(at: i).map { Paper.matches(Paper($0).size, Paper.a4) } == true
            }, "A4 unifies physical page size including rotated pages")
    test(
        ok && after?.string?.filter({ !$0.isWhitespace }) == beforeText && beforeText?.isEmpty == false,
        "sizing preserves selectable PDF text")
    test(
        ok && abs(actual.minX - expected.minX) < 0.15 && abs(actual.maxY - expected.maxY) < 0.15
            && abs((reader.pins.cards.first?.rect.width ?? 0) - expected.width) < 0.1,
        "annotations and pinned selections follow the content scaling")
    try? reader.bytes.write(to: qa.appendingPathComponent("Paper-A4.pdf"))
    try? raw.write(to: qa.appendingPathComponent("Paper-original.pdf"))
    reader.undo()
    test(
        reader.bytes == raw && reader.pins.cards.first?.rect == rect,
        "a single undo restores page sizes and pin coordinates")
    test(
        reader.unifyPaper(firstSize)
            && (0..<3).allSatisfy { i in
                reader.current?.page(at: i).map { Paper.matches(Paper($0).size, firstSize) } == true
            }, "common-size operation corrects the odd page")
    test(
        destinationMatches(beforeLinks.last, links(reader.current?.page(at: 1)).last, size: firstSize),
        "a link from an unchanged page follows a resized target")
}

@MainActor func checkNestedEditors(_ desk: Desk, _ tex: Editor, _ markdown: Document, _ qa: URL) {
    guard let md = markdown.editor else {
        test(false, "Markdown split fixture")
        return
    }
    let bars = [desk.header.first, desk.header.second]
    let size = desk.root.bounds.size
    func choose(_ id: Int, _ bar: PaneBar) {
        if let segment = bar.modeControl as? Segment {
            segment.selectedSegment = id
            segment.go()
        } else if bar.modeControl is Tool, let editor = bar.doc?.editor {
            (bar.modeMenu(editor).items[id] as? Choice)?.fire()
        } else {
            test(false, "missing nested mode chooser")
        }
        desk.root.layoutSubtreeIfNeeded()
    }
    choose(1, bars[0])
    test(
        tex.mode == 1 && md.mode != 1 && !tex.web.isHidden && !tex.right.isHidden
            && bars[0].navigatorButton != nil, "only the chosen TeX pane opens in parallel")
    choose(1, bars[1])
    test(
        tex.mode == 1 && md.mode == 1 && tex.reader?.scale.splitEditor === tex && md.scale.splitEditor === md,
        "both panes can display source, preview and independent zoom")
    guard let parent = desk.tree?.dividers.first else {
        test(false, "nested editor split is present")
        return
    }
    let initial = parent.frame
    tex.split.setPosition(tex.split.bounds.width * 0.45, ofDividerAt: 0)
    test(
        parent.frame == initial && desk.groups.count == 2, "inner editor divider leaves outer split undisturbed"
    )
    var fits = true
    for width in [720, 840, 1010, 1180, 1250, 1430, 1660] {
        desk.window.setContentSize(CGSize(width: width, height: 520))
        parent.branch?.ratio = width == 720 ? 0.1 : 0.5
        desk.placeViews()
        desk.root.layoutSubtreeIfNeeded()
        for mode in [0, 2, 1] {
            choose(mode, bars[0])
            choose(mode, bars[1])
            if md.mode != mode || tex.mode != mode || (mode != 0 && bars[0].navigatorButton == nil) {
                fits = false
            }
            if width == 720, mode == 1, let r = tex.reader {
                bars[0].navigatorButton?.performClick(nil)
                desk.root.layoutSubtreeIfNeeded()
                test(
                    r.stage.railFloats && r.navigatorVisible
                        && (r.nav?.frame.width ?? 0) <= r.stage.bounds.width + 0.5,
                    "very narrow TeX sidebar fits within preview")
                bars[0].navigatorButton?.performClick(nil)
                desk.root.layoutSubtreeIfNeeded()
            }
            for b in bars {
                let controls = b.subviews.filter { !$0.isHidden }
                if !controls.allSatisfy({ ctrl in
                    ctrl.frame.minX >= 0 && ctrl.frame.maxX <= b.bounds.width
                        && !controls.contains { $0 !== ctrl && ctrl.frame.intersects($0.frame) }
                }) {
                    trace("mode collision \(width) \(mode) \(b.doc?.kind ?? "") \(controls.map{$0.frame})")
                    fits = false
                }
            }
        }
    }
    test(fits, "mode picker and PDF sidebar remain reachable at narrow and wide split sizes")
    desk.window.setContentSize(size)
    desk.root.layoutSubtreeIfNeeded()
    if let first = desk.left, let another = desk.focusedTabs.first(where: { $0 !== first }) {
        desk.activate(another)
        desk.activate(first)
        test(tex.mode == 1 && md.mode == 1, "changing tabs preserves nested preview selection")
    }
}

@MainActor func checkPrompts(_ qa: URL, in host: NSWindow) {
    let confirm = WindowLayout.dialog(
        "统一页面尺寸", "将3页调整为210 × 297 mm。\n内容等比缩放并居中，多余区域留白。", buttons: ["统一尺寸", "取消"])
    let input = NSTextField()
    input.stringValue = "15"
    let edit = PromptDialog(
        "逆时针旋转角度（°）", "", buttons: ["旋转", "取消"], visible: WindowLayout.visible, field: input,
        valid: { Double($0)?.isFinite == true })
    func run(_ panel: PromptDialog, action: @escaping () -> Void) -> Int {
        let actionTimer = Timer(timeInterval: 0.08, repeats: false) { _ in
            MainActor.assumeIsolated { action() }
        }
        RunLoop.main.add(actionTimer, forMode: .modalPanel)
        let safety = Timer(timeInterval: 2, repeats: false) { _ in
            MainActor.assumeIsolated {
                test(false, "modal action timeout")
                NSApp.abortModal()
            }
        }
        RunLoop.main.add(safety, forMode: .modalPanel)
        let result = panel.runModal()
        safety.invalidate()
        return result
    }
    let save = PromptDialog.saveChanges("manuscript_zh.pdf", in: host)
    let discard = run(save) {
        let frame = host.frame
        test(
            abs(save.window.frame.midX - frame.midX) < 1
                && abs(save.window.frame.midY - (frame.maxY - frame.height * 0.38)) < 1
                && save.accessoryView == nil,
            "save prompt is one line at the upper visual center of the document")
        capture(save.window.contentView!, "Prompt-save", qa)
        save.buttons[2].performClick(nil)
    }
    test(
        discard == 2 && Set(save.buttons.map { $0.frame.size.width }).count == 1
            && Set(save.buttons.map { $0.frame.midY }).count == 1 && save.window.frame.width <= 330,
        "save dialog keeps equal button widths and a shared baseline")
    let cancelled = run(confirm) {
        capture(confirm.window.contentView!, "Prompt-confirm", qa)
        confirm.buttons[1].performClick(nil)
    }
    test(
        cancelled == 1 && !confirm.window.isVisible && confirm.window.frame.height < 180,
        "compact confirmation returns the original cancel index")
    let result = run(edit) {
        capture(edit.window.contentView!, "Prompt-input", qa)
        test(input.currentEditor() != nil, "prompt starts with focused field")
        input.stringValue = "invalid"
        edit.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        test(!edit.buttons[0].isEnabled, "invalid angle cannot be submitted")
        input.stringValue = "30"
        edit.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        input.sendAction(input.action, to: input.target)
    }
    test(
        result == 0 && input.stringValue == "30" && !edit.window.isVisible,
        "enter in a prompt submits the validated value")
    let secret = NSSecureTextField()
    let unlock = PromptDialog("解锁PDF", "", buttons: ["解锁", "取消"], visible: WindowLayout.visible, field: secret)
    let dismissed = run(unlock) {
        guard let tv = secret.currentEditor() as? NSTextView else {
            test(false, "secure editor focus")
            unlock.buttons[1].performClick(nil)
            return
        }
        _ = unlock.control(secret, textView: tv, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
    }
    test(dismissed == 1 && !unlock.window.isVisible, "Escape cancels secure entry")
}
