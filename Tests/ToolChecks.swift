import AppKit
import PDFKit
import WebKit

@MainActor func capture(_ view: NSView, _ name: String, _ qa: URL) {
    view.layoutSubtreeIfNeeded()
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: qa.appendingPathComponent(name + ".png"))
}

@MainActor func wheel(_ view: NSView, x: Int32 = 0, y: Int32 = 0, units: CGScrollEventUnit = .pixel) {
    guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: units, wheelCount: 2,
        wheel1: y, wheel2: x, wheel3: 0) else { return test(false, "create wheel event") }
    cg.flags = []
    guard let event = NSEvent(cgEvent: cg) else { return test(false, "translate wheel event") }
    view.scrollWheel(with: event)
}

@MainActor private func checkHeader(_ desk: Desk, _ qa: URL, _ r: Reader, _ name: String) {
    desk.root.layoutSubtreeIfNeeded()
    guard let button = desk.window.standardWindowButton(.closeButton),
        let frame = desk.root.superview,
        let tab = desk.header.first.subviews.flatMap({ $0.subviews }).first(where: { $0 is CloseButton })
    else {
        test(false, "window controls exist")
        return
    }
    let lights = button.convert(button.bounds, to: desk.root)
    let title = tab.convert(tab.bounds, to: desk.root)
    let zoom = r.scale.convert(r.scale.bounds, to: desk.root)
    let target = r.scale.convert(r.scale.bounds, to: frame)
    let hit = frame.hitTest(CGPoint(x: target.midX, y: target.midY))
    trace("\(name) lights \(lights), tab \(title), zoom \(zoom), hit \(String(describing:hit))")
    test(
        abs(title.midY - lights.midY) <= 1 && abs(zoom.midY - title.midY) <= 1,
        "\(name) aligned system buttons, tabs and tools")
    test(r.scale.window === desk.window && hit === r.scale, "\(name) visible and clickable PDF scale")
    test(
        frame.hitTest(button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: frame))
            === button,
        "\(name) native traffic light receives clicks")
    test(
        frame.hitTest(tab.convert(CGPoint(x: tab.bounds.midX, y: tab.bounds.midY), to: frame)) === tab,
        "\(name) tab close receives clicks")
    capture(desk.header, name + "-bar", qa)
}

@MainActor func checkPinPreview(_ card: PinCard, _ qa: URL, _ name: String) {
    guard let window = card.window, let host = window.contentView else {
        test(false, "\(name) pin card has a window")
        return
    }
    host.layoutSubtreeIfNeeded()
    let paper = card.paper
    let center = paper.convert(CGPoint(x: paper.bounds.midX, y: paper.bounds.midY), to: nil)
    let blank = host.convert(CGPoint(x: 16, y: host.bounds.midY), to: nil)
    let image = host.convert(CGPoint(x: host.bounds.midX, y: host.bounds.midY), to: nil)
    func send(_ event: NSEvent) {
        // Match AppKit's per-event lifetime. Retaining a dismissed preview
        // through mouseUp would hide an accidental second activation.
        autoreleasepool { NSApp.sendEvent(event) }
    }
    func mouse(_ type: NSEvent.EventType, _ p: CGPoint) {
        send(NSEvent.mouseEvent(
            with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
            pressure: type == .leftMouseDown ? 1 : 0)!)
    }
    func click(_ p: CGPoint) {
        mouse(.leftMouseDown, p)
        mouse(.leftMouseUp, p)
    }
    var showing: Bool { card.preview?.superview === host }
    defer { card.preview?.dismiss() }
    click(center)
    test(showing, "\(name) clicking a pin shows a temporary preview")
    guard showing else { return }
    autoreleasepool { capture(host, name + "-peek", qa) }
    mouse(.leftMouseDown, blank)
    test(!showing, "\(name) clicking outside the image dismisses the pin preview on mouse down")
    mouse(.leftMouseUp, blank)
    test(!showing, "\(name) releasing the blank click keeps the pin preview closed")
    guard !showing else { return }

    for (point, target) in [(image, "enlarged image"), (center, "original pin position")] {
        click(center)
        let reopened = showing
        click(point)
        test(reopened && !showing, "\(name) clicking the \(target) closes the reopened preview")
    }
    click(center)
    let opened = showing
    send(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
        charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
    test(opened && !showing, "\(name) Escape closes the pin preview")
    mouse(.leftMouseDown, center)
    mouse(.leftMouseUp, blank)
    test(!showing, "\(name) releasing outside the pin cancels its click")
}

@MainActor private func checkPins(_ r: Reader, _ qa: URL, _ name: String) {
    guard let doc = r.current, let first = doc.page(at: 0), let second = doc.page(at: 1) else { return }
    let a = first.selection(for: first.bounds(for: .cropBox))?.selectionsByLine() ?? []
    let b = second.selection(for: second.bounds(for: .cropBox))?.selectionsByLine() ?? []
    for list in [a, b, b] {
        guard let selection = list.max(by: { ($0.string?.count ?? 0) < ($1.string?.count ?? 0) }) else {
            continue
        }
        r.layoutSubtreeIfNeeded()
        if let page = selection.pages.first { r.show(page, selection.bounds(for: page)) }
        r.pdf.setCurrentSelection(selection, animate: false)
        r.selectText()
        test(
            !r.floatBar.isHidden && r.scrollHost.bounds.contains(r.floatBar.frame),
            "\(name) selection tools remain accessible")
        if !r.floatBar.isHidden && list.first?.pages.first === first {
            capture(r.floatBar, name + "-selection", qa)
        }
        let start = r.pdf.convert(r.pdf.convert(first.bounds(for: .cropBox), from: first), to: nil).maxY
        r.floatBar.pin.performClick(nil)
        r.layoutSubtreeIfNeeded()
        if r.preview && r.pins.cards.count == 1 {
            let end = r.pdf.convert(r.pdf.convert(first.bounds(for: .cropBox), from: first), to: nil).maxY
            trace("TeX pin position before \(start) after \(end)")
            test(abs(start - end) < 2, "opening the pin shelf keeps the page at the same height")
        }
    }
    r.layoutSubtreeIfNeeded()
    let board = r.pins
    test(board.cards.map(\.page) == [1, 0], "\(name) two different selections pinned once each")
    test(
        !board.isHidden && r.stage.bounds.contains(board.frame)
            && board.frame.height < r.stage.bounds.height * 0.78 && board.frame.width <= 320,
        "\(name) pins stay compact inside the reading stage")
    test(
        abs(board.frame.maxX - (r.stage.bounds.maxX - 16)) < 2
            && abs(board.frame.maxY - (r.stage.bounds.maxY - 12)) < 2,
        "\(name) pins anchor to the top-right corner")
    test(
        !board.rim.isHidden && SelectionRim.Zone.allCases.count == 8
            && board.cursor(at: CGPoint(x: board.bounds.maxX - 7, y: board.bounds.midY))
                === NSCursor.resizeLeftRight
            && board.cursor(at: CGPoint(x: board.bounds.midX, y: 7)) === NSCursor.resizeUpDown,
        "\(name) pin edges and corners expose resize handles")
    test(
        board.cursor(at: CGPoint(x: 3, y: board.bounds.midY)) === NSCursor.resizeLeftRight
            && board.cursor(at: CGPoint(x: board.bounds.midX, y: board.bounds.height - 3))
                === NSCursor.resizeUpDown
            && board.cursor(at: CGPoint(x: 4, y: 4)) == SelectionRim.Zone.topLeft.cursor
            && board.cursor(at: CGPoint(x: board.bounds.width - 4, y: 4)) == SelectionRim.Zone.topRight.cursor
            && board.cursor(at: CGPoint(x: 60, y: 18)) === NSCursor.openHand,
        "\(name) pin hover resolves edge, corner, and hand cursors without clicking")
    guard board.cards.count == 2 else { return }
    let newest = board.cards[0]
    test(
        !newest.frame.intersects(board.cards[1].frame) && newest.paper.frame.width > 100,
        "\(name) individual pin controls and previews fit")
    board.resizeWidth(to: 155)
    let narrowW = board.frame.width
    board.resizeHeight(to: 60)
    board.layoutSubtreeIfNeeded()
    if let scroll = newest.enclosingScrollView {
        test(
            newest.visibleRect == newest.bounds && newest.bounds.contains(newest.close.frame)
                && newest.bounds.contains(newest.paper.frame)
                && !newest.jump.frame.intersects(newest.expand.frame),
            "compact shelf leaves one complete, operable card in view")
        capture(board, name + "-compact", qa)
        let next = board.cards[1]
        wheel(scroll, y: -42)
        test(scroll.contentView.bounds.minY > 0 && next.visibleRect.height > 0,
            "compact shelf can scroll to later selections")
        wheel(next.paper, y: -120)
        test(next.visibleRect == next.bounds, "scrolling over a card reaches the last complete selection")
        wheel(next.paper, y: 120)
        test(scroll.contentView.bounds.minY == 0 && newest.visibleRect == newest.bounds,
            "scrolling back stops at the newest selection")
    } else { test(false, "compact shelf has a scroll view") }
    board.resizeWidth(to: 320)
    let wideRect = newest.convert(newest.bounds, to: board)
    let wideLeft = wideRect.minX
    let wideRight = board.bounds.width - wideRect.maxX
    test(
        narrowW <= 162 && board.frame.width >= 300 && abs(wideLeft - wideRight) <= 1.5
            && abs(newest.frame.width - (board.bounds.width - 20)) <= 1.5,
        "\(name) pin cards resize freely down to compact widths with symmetric margins")
    board.resizeHeight(to: 360)
    let tallH = board.frame.height
    board.resizeHeight(to: 190)
    test(
        tallH >= 340 && board.frame.height >= 180 && board.frame.height <= 200
            && r.stage.bounds.contains(board.frame)
            && abs(board.frame.maxX - (r.stage.bounds.maxX - 16)) < 2
            && abs(board.frame.maxY - (r.stage.bounds.maxY - 12)) < 2,
        "\(name) pin height resizes freely without artificial caps while keeping top-right anchor")
    capture(board, name + "-pins", qa)
    let expandedMaxX = board.frame.maxX
    let expandedMaxY = board.frame.maxY
    let expandedWidth = board.frame.width
    board.toggle()
    test(
        board.collapsed && board.cards.count == 2
            && abs(board.frame.maxX - expandedMaxX) < 1 && abs(board.frame.maxY - expandedMaxY) < 1
            && board.frame.height <= 36 && board.frame.width < expandedWidth
            && board.rim.isHidden,
        "\(name) folding collapses in place at top-right")
    board.toggle()
    test(
        !board.collapsed && abs(board.frame.maxX - expandedMaxX) < 1
            && abs(board.frame.maxY - expandedMaxY) < 1,
        "\(name) expanding restores in place at top-right")
    let stageBounds = r.stage.bounds
    let liveOffsetOrigin = CGPoint(
        x: stageBounds.maxX - 16 - board.frame.width - 8,
        y: stageBounds.maxY - 12 - board.frame.height - 8)
    board.dragBoard(to: liveOffsetOrigin)
    let liveDraggedX = board.frame.minX
    board.finishDrag(snap: true, animated: false)
    test(
        abs(liveDraggedX - liveOffsetOrigin.x) <= 1 && board.anchorH == .right && board.anchorV == .top
            && abs(board.frame.maxX - (stageBounds.maxX - 16)) < 2
            && abs(board.frame.maxY - (stageBounds.maxY - 12)) < 2,
        "\(name) drag tracks 1:1 without sticking and snaps cleanly on release")
    let freeTarget = CGPoint(x: stageBounds.minX + 90, y: stageBounds.midY - 40)
    board.dragBoard(to: freeTarget)
    board.finishDrag(snap: true, animated: false)
    let freeFrame = board.frame
    test(
        board.anchorH == .free && board.anchorV == .free
            && abs(freeFrame.minX - freeTarget.x) < 2,
        "\(name) pins can drag freely to a chosen position")
    board.toggle()
    test(
        board.collapsed && abs(board.frame.minX - freeFrame.minX) < 1
            && abs(board.frame.maxY - freeFrame.maxY) < 1,
        "\(name) folding at free position keeps header stationary")
    board.toggle()
    test(
        !board.collapsed && abs(board.frame.minX - freeFrame.minX) < 1
            && abs(board.frame.maxY - freeFrame.maxY) < 1,
        "\(name) expanding at free position restores in place")
    board.moveBoard(to: CGPoint(x: stageBounds.minX + 20, y: stageBounds.minY + 20), snap: true)
    test(
        board.anchorH == .left && board.anchorV == .bottom
            && abs(board.frame.minX - (stageBounds.minX + 12)) < 2
            && abs(board.frame.minY - (stageBounds.minY + 12)) < 2,
        "\(name) pins snap gently near bottom-left viewport edge")
    board.moveBoard(
        to: CGPoint(
            x: stageBounds.maxX - 24 - board.frame.width, y: stageBounds.maxY - 20 - board.frame.height),
        snap: true)
    test(
        board.anchorH == .right && board.anchorV == .top
            && abs(board.frame.maxX - (stageBounds.maxX - 16)) < 2
            && abs(board.frame.maxY - (stageBounds.maxY - 12)) < 2,
        "\(name) pins snap back gently near top-right edge")
    checkShelfGrip(board, qa, name)
    checkPinPreview(newest, qa, name)
    test(r.panels.isEmpty && board.cards.first === newest, "\(name) temporary preview leaves the pin in place")
    newest.expand.performClick(nil)
    newest.expand.performClick(nil)
    test(
        r.panels.count == 1 && !board.isHidden && !newest.isHidden && !board.cards[1].isHidden,
        "\(name) floating window leaves its original pin visible")
    if let panel = r.panels.first, let content = panel.contentView {
        content.layoutSubtreeIfNeeded()
        func pointAt(_ offset: CGFloat) {
            let event = NSEvent.mouseEvent(
                with: .mouseMoved,
                location: content.convert(CGPoint(x: 45, y: content.bounds.maxY - offset), to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 2,
                clickCount: 0, pressure: 0)!
            content.mouseMoved(with: event)
        }
        checkWindowGrip(panel, qa, name)
        pointAt(content.bounds.height - 2)
        capture(content.superview ?? content, name + "-floating", qa)
        let tools = content.subviews.compactMap { $0 as? Tool }
        test(
            NSWorkspace.shared.isVoiceOverEnabled || tools.allSatisfy(\.isHidden),
            "resting panel has no toolbar")
        pointAt(14)
        capture(content.superview ?? content, name + "-floating-tools", qa)
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
        test(
            buttons.allSatisfy { panel.standardWindowButton($0)?.isHiddenOrHasHiddenAncestor != false },
            "native window buttons cannot overlap the page label")
        if let zoom = content.subviews.compactMap({ $0 as? NSScrollView }).first,
            let image = zoom.documentView?.subviews.compactMap({ $0 as? NSImageView }).first
        {
            test(
                zoom.frame == content.bounds.insetBy(dx: 2, dy: 2) && image.frame.size == zoom.bounds.size
                    && image.image === newest.image && image.menu?.items.count ?? 0 >= 3,
                "floating selection reuses pin at full size within 2pt frame")
            let e = NSEvent.mouseEvent(
                with: .leftMouseDown, location: image.convert(CGPoint(x: 80, y: 22), to: nil),
                modifierFlags: [], timestamp: 1, windowNumber: panel.windowNumber, context: nil, eventNumber: 1,
                clickCount: 2, pressure: 1)!
            image.mouseDown(with: e)
            let enlarged = zoom.magnification > 1.5
            image.mouseDown(with: e)
            test(enlarged && zoom.magnification == 1, "double click zooms and restores the floating selection")
        }
        let back = content.subviews.compactMap { $0 as? Tool }.first { $0.toolTip == "关闭浮窗" }
        let hit = back.flatMap { b in
            panel.contentView?.superview?.hitTest(
                b.convert(CGPoint(x: b.bounds.midX, y: b.bounds.midY), to: panel.contentView?.superview))
        }
        test(back != nil && hit === back, "\(name) floating window close control is clickable")
        back?.performClick(nil)
    }
    test(
        r.panels.isEmpty && !newest.isHidden && board.cards.first === newest,
        "\(name) closing the independent window keeps its card")
    newest.close.performClick(nil)
    test(board.cards.count == 1 && board.cards[0].page == 0, "\(name) remove one pin independently")
    if let card = board.cards.first {
        card.expand.performClick(nil)
        test(
            !board.isHidden && !card.isHidden && r.panels.first?.isVisible == true,
            "\(name) a single pin stays in place while floating")
        r.panels.first?.close()
        test(
            r.panels.isEmpty && !board.isHidden && board.cards.first === card,
            "\(name) native window close keeps the only pin")
    }
    board.cards.first?.jump.performClick(nil)
    test(r.focusRect?.0 === first, "\(name) pin leads back to its source page")
    board.cards.first?.close.performClick(nil)
    test(board.isHidden && r.stage.bounds == r.scrollHost.frame, "\(name) removing last pin restores canvas")
    r.go(0)
    r.clearPDFSelection()
    r.pin()
    test(board.isHidden, "\(name) empty selection does not pin current page")
    if let text = doc.findString("圆柱", withOptions: []).first {
        r.pdf.setCurrentSelection(text, animate: false)
        r.pin()
    }
    board.resizeHeight(to: 160)
    let compactTallH = board.frame.height
    board.resizeHeight(to: 420)
    test(
        compactTallH <= 165 && board.frame.height >= 300,
        "\(name) tall pin card grows cleanly when resized taller")
    board.cards.first?.close.performClick(nil)
    for phrase in ["圆心为原点", "均匀来流"] {
        if let text = doc.findString(phrase, withOptions: []).first {
            r.pdf.setCurrentSelection(text, animate: false)
            r.pin()
        }
    }
    r.layoutSubtreeIfNeeded()
    test(board.cards.map(\.page) == [0, 0], "\(name) two short selections on the same page stay independent")
    capture(board, name + "-short", qa)
    for card in board.cards { card.close.performClick(nil) }
}

@MainActor private func checkZoom(_ r: Reader, _ qa: URL, _ name: String) {
    let scale = r.scale
    test(
        scale.minusButton.superview === scale.superview && scale.plusButton.superview === scale.superview
            && abs(scale.minusButton.frame.maxX - scale.frame.minX) <= 1
            && abs(scale.frame.maxX - scale.plusButton.frame.minX) <= 1
            && abs(scale.minusButton.frame.midY - scale.frame.midY) <= 1,
        "\(name) compact minus and plus zoom buttons flank the percentage")
    if let fitPage = r.fitScale(for: "page") {
        scale.setFactor(max(scale.limits.lowerBound, fitPage * 0.90))
        scale.step(1)
        test(
            r.fitting == "page" && abs(r.pdf.scaleFactor - fitPage) < 0.002,
            "\(name) zoom stepping includes exact fit-to-window stop")
        r.fit("reading")
    }
    scale.open()
    guard let menu = scale.popup.contentViewController as? ZoomMenu, let popup = menu.view.window,
        let window = scale.window
    else {
        test(false, "\(name) opens zoom panel")
        return
    }
    let button = window.convertToScreen(scale.convert(scale.bounds, to: nil))
    trace("zoom rect \(button), panel \(popup.frame)")
    test(scale.popup.isShown && popup.frame.maxY <= button.minY + 1, "\(name) zoom popover below the number")
    test(
        menu.field.currentEditor() != nil && scale.limits == 0.1...12,
        "\(name) zoom field is focused with PDF limits")
    test(
        menu.fitToggleButton?.alignment == .center && menu.fitToggleButton?.title == "适合宽度"
            && menu.wholeButton?.title == "整页显示"
            && menu.wholeButton?.frame.size == menu.fitToggleButton?.frame.size
            && menu.wholeButton?.image?.size == NSSize(width: 16, height: 16)
            && menu.fitToggleButton?.image?.size == menu.wholeButton?.image?.size
            && menu.view.subviews.filter({ $0 is Surface }).count == 1,
        "\(name) zoom popover centers fit-width toggle without top separator")
    test(
        menu.layoutButtons.map(\.0) == [.singlePage, .twoUp, .singlePageContinuous, .twoUpContinuous],
        "\(name) zoom popover exposes four PDF layout icons")
    test(
        menu.layoutButtons.allSatisfy {
            $0.1.title.isEmpty && $0.1.image != nil
                && abs($0.1.frame.minY - menu.layoutButtons[0].1.frame.minY) < 0.5
        },
        "\(name) four layout icons sit horizontally without text")
    capture(menu.view, name + "-zoom", qa)
    let initial = scale.factor
    menu.field.stringValue = "137"
    if let bar = scale.superview as? PaneBar {
        bar.desk?.toolbar()
        bar.desk?.root.layoutSubtreeIfNeeded()
    }
    test(
        scale.popup.isShown && menu.field.stringValue == "137", "\(name) refreshing toolbar keeps a typed zoom")
    menu.field.stringValue = "NaN"
    menu.apply()
    test(scale.popup.isShown && scale.factor == initial, "\(name) invalid zoom is rejected")
    menu.field.stringValue = "137.5%"
    menu.apply()
    test(
        abs(r.pdf.scaleFactor - 1.375) < 0.001 && !scale.popup.isShown && scale.title == "137.5%",
        "\(name) typed fractional percentage applies to the correct PDF")
    scale.open()
    if let opened = scale.popup.contentViewController as? ZoomMenu, opened.layoutButtons.count == 4 {
        opened.fitToggleButton?.performClick(nil)
        test(
            r.fitting == "width" && opened.fitToggleButton?.title == "实际大小",
            "\(name) toggle button switches to fit-width and flips label to actual size")
        let singleWidthScale = r.pdf.scaleFactor
        opened.fitToggleButton?.performClick(nil)
        test(
            r.fitting == "manual" && abs(r.pdf.scaleFactor - 1.0) < 0.005
                && opened.fitToggleButton?.title == "适合宽度",
            "\(name) clicking toggle button again switches back to 100% actual size")
        opened.fitToggleButton?.performClick(nil)
        opened.layoutButtons[0].1.performClick(nil)
        test(r.pdf.displayMode == .singlePage, "\(name) single-page layout button switches mode")
        opened.layoutButtons[1].1.performClick(nil)
        test(
            r.pdf.displayMode == .twoUp && r.pdf.scaleFactor < singleWidthScale * 0.65,
            "\(name) two-up layout button switches mode and fits two pages")
        opened.layoutButtons[2].1.performClick(nil)
        test(r.pdf.displayMode == .singlePageContinuous, "\(name) single-page continuous button switches mode")
        opened.layoutButtons[3].1.performClick(nil)
        test(r.pdf.displayMode == .twoUpContinuous, "\(name) two-up continuous button switches mode")
        scale.popup.close()
    } else {
        test(false, "\(name) reopens zoom menu with toggle and four layout buttons")
    }
    r.zoom(1.375, absolute: true)
    r.setPageLayout(.twoUpContinuous)
    test(
        r.pdf.displayMode == .twoUpContinuous && abs(r.pdf.scaleFactor - 1.375) < 0.001,
        "\(name) two-page mode retains manual zoom")
    r.setPageLayout(.singlePageContinuous)
    r.fit("reading")
}

@MainActor func checkPreviewTools(_ desk: Desk, _ qa: URL, _ t: Editor, then done: @escaping () -> Void) {
    guard let r = t.reader else {
        done()
        return
    }
    checkHeader(desk, qa, r, "TeX")
    checkDividerMotion(t.split, at: CGPoint(x: t.split.arrangedSubviews[0].frame.maxX + 2, y: 28))
    let bar = desk.header.first
    bar.navigatorButton?.performClick(nil)
    desk.root.layoutSubtreeIfNeeded()
    test(
        r.navigatorVisible && bar.navigatorButton?.chosen == true && r.nav?.frame.minX == 0
            && r.nav?.superview === r.stage && !t.projectTreeVisible,
        "TeX shows PDF navigation inside the preview independently from project files")
    test(
        !r.stage.railFloats && r.nav?.frame.maxX == r.scrollHost.frame.minX && r.pdf.bounds.width > 300,
        "a medium TeX preview makes room beside navigation")
    r.fit("reading")
    r.nav?.show(.pages)
    test(
        r.thumbs.pdfView === r.pdf && !r.thumbs.isHidden, "TeX sidebar thumbnails use the current compiled PDF")
    r.nav?.show(.chapters)
    capture(desk.root, "TeX-sidebar", qa)
    bar.navigatorButton?.performClick(nil)
    desk.root.layoutSubtreeIfNeeded()
    test(!r.navigatorVisible && r.nav?.isHidden == true, "TeX preview sidebar closes with the same control")
    t.setMode(2)
    desk.root.layoutSubtreeIfNeeded()
    bar.navigatorButton?.performClick(nil)
    desk.root.layoutSubtreeIfNeeded()
    test(
        r.navigatorVisible && !r.stage.railFloats && r.scrollHost.frame.minX > 150,
        "TeX preview-only sidebar docks on the left")
    bar.navigatorButton?.performClick(nil)
    desk.root.layoutSubtreeIfNeeded()
    checkZoom(r, qa, "TeX")
    t.setMode(1)
    desk.root.layoutSubtreeIfNeeded()
    t.setSourceZoom(1.25)
    let pdfBeforeSource = r.pdf.scaleFactor
    r.zoom(1.5, absolute: true)
    test(
        abs(t.sourceZoom - 1.25) < 0.001 && abs(r.pdf.scaleFactor - 1.5) < 0.001
            && abs(pdfBeforeSource - r.pdf.scaleFactor) > 0.05,
        "TeX source and PDF preview zoom independently")
    t.setSourceZoom(1)
    r.fit("reading")
    t.texStage.layoutSubtreeIfNeeded()
    r.scale.open()
    if let panel = r.scale.popup.contentViewController as? ZoomMenu, panel.splitRows.count == 2 {
        test(
            panel.splitRows.map(\.title) == ["源码", "预览"] && panel.layoutButtons.count == 4,
            "TeX uses the Markdown zoom rows above PDF layouts")
        let original = r.pdf.scaleFactor
        panel.splitRows[0].plus.performClick(nil)
        test(
            abs(t.sourceZoom - 1.15) < 0.001 && r.pdf.scaleFactor == original,
            "TeX source row only adjusts code")
        panel.splitRows[0].value.performClick(nil)
        panel.field.stringValue = "450%"
        panel.apply()
        test(panel.field.superview != nil && t.sourceZoom == 1.15, "TeX source rejects a PDF-only factor")
        panel.field.stringValue = "137.5%"
        panel.apply()
        panel.splitRows[1].value.performClick(nil)
        panel.field.stringValue = "450%"
        panel.apply()
        test(
            abs(t.sourceZoom - 1.375) < 0.001 && abs(r.pdf.scaleFactor - 4.5) < 0.001,
            "TeX source and PDF accept independent custom values and limits")
        panel.fitToggleButton?.performClick(nil)
        test(r.fitting == "width" && t.sourceZoom == 1.375, "fit width only affects PDF in split mode")
        capture(panel.view, "TeX-split-zoom", qa)
        r.scale.popup.close()
    } else {
        test(false, "TeX opens shared split zoom popover")
    }
    t.setSourceZoom(1)
    r.fit("reading")
    t.setMode(0)
    desk.root.layoutSubtreeIfNeeded()
    test(t.scale.window != nil && r.scale.window == nil, "TeX code-only header exposes source zoom")
    t.setMode(1)
    desk.root.layoutSubtreeIfNeeded()
    checkPins(r, qa, "TeX")
    t.jump(41)
    let script = """
        (() => {
           const target = Array.from(document.querySelectorAll('.cm-line')).find(e=>e.textContent.includes('沿用'))
           if(!target) return false
           const rect=target.getBoundingClientRect()
           target.dispatchEvent(new MouseEvent('dblclick',{bubbles:true,clientX:rect.left+10,clientY:rect.top+8,detail:2}))
           return true
        })()
        """
    later(0.26) {
        r.focusRect = nil
        t.web.evaluateJavaScript(script) { result, _ in
            test(result as? Bool == true, "source text ready for double-click")
        }
        later(0.45) {
            test(r.focusRect?.0 === r.current?.page(at: 1), "double-click in source locates PDF text")
            guard let text = r.current?.findString("理想势流", withOptions: []).first,
                let page = text.pages.first, let window = r.pdf.window
            else {
                test(false, "PDF double-click fixture")
                done()
                return
            }
            let box = text.bounds(for: page)
            r.show(page, box)
            later(0.12) {
                let pt = CGPoint(x: box.minX + box.width / 8, y: box.midY)
                let pos = r.pdf.convert(pt, from: page)
                guard r.pdf.bounds.contains(pos), page.selectionForWord(at: pt) != nil,
                    let event = NSEvent.mouseEvent(
                        with: .leftMouseDown, location: r.pdf.convert(pos, to: nil), modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 2, pressure: 1)
                else {
                    test(false, "visible PDF double-click target")
                    done()
                    return
                }
                test(desk.handlePreviewClick(event), "PDFKit double-click routed before native selection")
                later(0.44) {
                    t.web.evaluateJavaScript("String(window.getSelection())") { value, _ in
                        trace("PDF jump target \(value as? String ?? "")")
                        test(
                            (value as? String)?.contains("压力系数") == true,
                            "double-click on PDF text locates source")
                        checkTeXProjectTools(qa, t)
                        done()
                    }
                }
            }
        }
    }
}

@MainActor private func checkTeXProjectTools(_ qa: URL, _ t: Editor) {
    t.toggleProjectTree()
    t.layoutSubtreeIfNeeded()
    test(
        t.projectTreeVisible && t.projectTree != nil && t.projectTree?.isHidden == false,
        "TeX project file tree opens cleanly")
    let initialTreeWidth = t.projectTree?.frame.width ?? 0
    t.resizeProjectTree(to: 288)
    t.layoutSubtreeIfNeeded()
    test(
        t.projectTree?.resizeHandle.cursor === NSCursor.resizeLeftRight
            && (t.projectTree?.frame.width ?? 0) > initialTreeWidth,
        "TeX project file tree resizes with horizontal cursor")
    t.toggleProjectTree()
    t.preferredTreeWidth = nil
    t.layoutSubtreeIfNeeded()
    test(!t.projectTreeVisible && t.projectTree?.isHidden == true, "TeX project file tree collapses cleanly")
    if let file = t.file {
        let index = TeXCompletions().scan(rootFolder: file.folder, buffers: [file.normalized: t.text])
        let labels = (index["labels"] as? [[String: Any]]) ?? []
        let keys = Set(labels.compactMap { $0["key"] as? String })
        test(
            keys.contains("fig:geometry") && keys.contains("fig:flow") && keys.contains("sec:pressure"),
            "TeX label scanner indexes bundled project labels")
    } else {
        test(false, "TeX label scanner file")
    }
    let dir = qa.appendingPathComponent("tex-index-fixture", isDirectory: true)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let texFile = dir.appendingPathComponent("main.tex")
    let bibFile = dir.appendingPathComponent("refs.bib")
    try? "\\section{Intro}\\label{sec:intro}\n".write(to: texFile, atomically: true, encoding: .utf8)
    try?
        "@article{einstein1905,\n  author = {Albert Einstein},\n  title = {Zur Elektrodynamik},\n  year = {1905}\n}\n"
        .write(to: bibFile, atomically: true, encoding: .utf8)
    let scanned = TeXCompletions().scan(rootFolder: dir, buffers: [:])
    let cites = (scanned["cites"] as? [[String: Any]]) ?? []
    let hit = cites.first { ($0["key"] as? String) == "einstein1905" }
    test(
        (hit?["author"] as? String) == "Einstein" && (hit?["year"] as? String) == "1905",
        "TeX completion index parses BibTeX entries")
}

@MainActor private func checkPinPersistenceAndWindows(_ desk: Desk, _ qa: URL, _ activeDoc: Document) {
    let defaults = UserDefaults.standard
    let prevRecent = defaults.object(forKey: "clioRecent")
    let prevDates = defaults.object(forKey: "clioRecentDates")
    let pinDir = qa.deletingLastPathComponent().appendingPathComponent("LibraryChecks", isDirectory: true)
    try? fm.createDirectory(at: pinDir, withIntermediateDirectories: true)
    let pinFile = pinDir.appendingPathComponent("pin-persist.pdf").normalized
    try? fm.removeItem(at: pinFile)
    try? Data(contentsOf: desk.examples.appendingPathComponent("圆柱绕流.pdf")).write(to: pinFile, options: .atomic)
    let pinKey = "pins:" + pinFile.path
    let pageKey = "page:" + pinFile.path
    defaults.removeObject(forKey: pinKey)
    defaults.removeObject(forKey: pageKey)
    defer {
        try? fm.removeItem(at: pinFile)
        defaults.removeObject(forKey: pinKey)
        defaults.removeObject(forKey: pageKey)
        defaults.set(prevRecent, forKey: "clioRecent")
        defaults.set(prevDates, forKey: "clioRecentDates")
    }
    guard let pinDoc = desk.open(pinFile), let pinReader = pinDoc.reader else {
        test(false, "open temp PDF for pin persistence")
        return
    }
    pinReader.go(1)
    if let sel = pinReader.current?.findString("圆柱", withOptions: []).first(where: {
        $0.pages.first.map(pinReader.index) == 1
    }) {
        pinReader.pdf.setCurrentSelection(sel, animate: false)
        pinReader.pin()
    }
    pinReader.layoutSubtreeIfNeeded()
    let persistedPos = CGPoint(
        x: pinReader.stage.bounds.minX + 84, y: pinReader.stage.bounds.midY - 30)
    pinReader.pins.moveBoard(to: persistedPos, snap: true)
    pinReader.pins.toggle()
    test(
        pinReader.pins.cards.count == 1 && pinReader.pins.collapsed
            && pinReader.pins.anchorH == .free,
        "pin card, free position, and collapsed state saved")
    let savedMinX = pinReader.pins.frame.minX
    let appDelegate = NSApp.delegate as? App
    let countBefore = appDelegate?.desks.count ?? 0
    desk.onDetachToNewWindow?(pinDoc)
    let secondDesk = appDelegate?.desks.last
    test(
        countBefore == 1 && appDelegate?.desks.count == 2 && secondDesk !== desk
            && secondDesk?.active === pinDoc
            && (desk.allTabs?().count ?? 0) >= 2,
        "detach tab creates independent second window")
    secondDesk?.window.performClose(nil)
    test(appDelegate?.desks.count == 1, "closing secondary window removes desk cleanly")
    if let reopened = desk.open(pinFile), let rr = reopened.reader {
        test(
            rr.pins.cards.count == 1 && rr.pins.collapsed && rr.pins.cards.first?.page == 1
                && rr.pins.anchorH == .free && abs(rr.pins.frame.minX - savedMinX) < 2,
            "reopening PDF restores pinned selections, custom position, and collapsed state")
        rr.pins.cards.first?.close.performClick(nil)
        desk.close(reopened)
        if let cleared = desk.open(pinFile) {
            test(cleared.reader?.pins.cards.isEmpty == true, "removing pins clears persisted pin state")
            desk.close(cleared)
        } else {
            test(false, "reopen after clearing pins")
        }
    } else {
        test(false, "reopen temp PDF for pin restoration")
    }
    desk.activate(activeDoc)
}

@MainActor func checkReadingTools(_ desk: Desk, _ qa: URL, _ reader: Reader, then done: @escaping () -> Void) {
    checkHeader(desk, qa, reader, "PDF")
    checkReaderGestures(desk, reader)
    checkDocumentTargets(desk, qa)
    checkNumberedNavigation(desk, qa)
    capture(desk.root, "Reading-window", qa)
    checkZoom(reader, qa, "PDF")
    checkPins(reader, qa, "PDF")
    if let activeDoc = desk.active {
        checkPinPersistenceAndWindows(desk, qa, activeDoc)
    }
    reader.trail.reset()
    reader.go(1)
    checkReadingSelection(desk) { later(0.12) { done() } }
}
