import AppKit

@MainActor private func gripEvent(_ rim: SelectionRim, _ type: NSEvent.EventType, _ screen: CGPoint) -> NSEvent
{
    let window = rim.window!
    return NSEvent.mouseEvent(
        with: type, location: window.convertPoint(fromScreen: screen), modifierFlags: [],
        timestamp: 1, windowNumber: window.windowNumber, context: nil, eventNumber: 1,
        clickCount: 1, pressure: 1)!
}

@MainActor func checkShelfGrip(_ board: PinBoard, _ qa: URL, _ name: String) {
    guard let window = board.window, let stage = board.superview else { return }
    let rim = board.rim
    let base = board.frame
    let outside = CGPoint(x: -3, y: board.bounds.midY)
    test(stage.hitTest(board.convert(outside, to: stage.superview)) === rim, "shelf edge includes outer margin")
    for zone in SelectionRim.Zone.allCases {
        let p = CGPoint(
            x: zone.leftEdge ? 7 : zone.rightEdge ? board.bounds.maxX - 7 : board.bounds.midX,
            y: zone.topEdge ? 7 : zone.bottomEdge ? board.bounds.maxY - 7 : board.bounds.midY)
        let start = window.convertPoint(toScreen: board.convert(p, to: nil))
        let dx: CGFloat = zone.leftEdge ? 20 : zone.rightEdge ? -20 : 0
        let dy: CGFloat = zone.topEdge ? -18 : zone.bottomEdge ? 18 : 0
        let end = CGPoint(x: start.x + dx, y: start.y + dy)
        let selected = stage.hitTest(board.convert(p, to: stage.superview))
        rim.mouseDown(with: gripEvent(rim, .leftMouseDown, start))
        rim.mouseDragged(with: gripEvent(rim, .leftMouseDragged, end))
        let next = board.frame
        if zone == .topLeft { capture(board, name + "-resize", qa) }
        test(
            selected === rim && rim.hover == zone && next.width == base.width - abs(dx)
                && next.height == base.height - abs(dy) && next.minX == base.minX + max(dx, 0)
                && next.minY == base.minY + max(dy, 0),
            "\(name) shelf \(zone) follows pointer without moving opposite edges")
        rim.mouseDragged(with: gripEvent(rim, .leftMouseDragged, start))
        rim.mouseUp(with: gripEvent(rim, .leftMouseUp, start))
    }
    test(board.frame == base && !rim.resizing, "reversing shelf drag returns to its start")
    board.moveBoard(to: base.origin)
}

@MainActor func checkWindowGrip(_ panel: ClippingPanel, _ qa: URL, _ name: String) {
    let rim = panel.rim
    let base = panel.frame
    guard let host = panel.contentView?.superview else { return }
    for zone in SelectionRim.Zone.allCases {
        let p = CGPoint(
            x: zone.leftEdge ? 7 : zone.rightEdge ? rim.bounds.maxX - 7 : rim.bounds.midX,
            y: zone.topEdge ? 7 : zone.bottomEdge ? rim.bounds.maxY - 7 : rim.bounds.midY)
        let hit = host.hitTest(rim.convert(p, to: host.superview))
        test(hit === rim && rim.zone(at: p) == zone, "\(name) floating photo \(zone) accepts an inset grab")
    }
    let screen = CGRect(x: -1200, y: -240, width: 1160, height: 850)
    for size in [
        CGSize(width: 380, height: 192), CGSize(width: 94, height: 390),
        CGSize(width: 600, height: 38),
    ] {
        let start = CGRect(origin: CGPoint(x: -990, y: -120), size: size)
        let photo =
            size.height == 38
            ? CGSize(width: 1200, height: 25)
            : size.width == 94
                ? CGSize(width: 20, height: 800)
                : CGSize(width: size.width - 4, height: size.height - 4)
        let valid = SelectionRim.Zone.allCases.allSatisfy { zone in
            [-10000, -25, 0, 30, 10000].allSatisfy { (step: CGFloat) in
                let now = ClippingPanel.resized(
                    start, photo: photo, within: screen, from: zone,
                    dx: zone.leftEdge ? -step : step, dy: zone.bottomEdge ? -step : step)
                return screen.contains(now) && now.width >= ClippingPanel.minimum.width
                    && now.height >= ClippingPanel.minimum.height && (step != 0 || now == start)
                    && (!zone.leftEdge || now.maxX == start.maxX) && (!zone.rightEdge || now.minX == start.minX)
                    && (!zone.topEdge || now.minY == start.minY) && (!zone.bottomEdge || now.maxY == start.maxY)
            }
        }
        test(valid, "eight-way resize clamps on an offset display for \(size)")
    }
    let start = panel.convertPoint(toScreen: CGPoint(x: 7, y: base.height / 2))
    rim.mouseDown(with: gripEvent(rim, .leftMouseDown, start))
    for delta: CGFloat in [22, 64, 110, 72] {
        let p = CGPoint(x: start.x + delta, y: start.y)
        rim.mouseDragged(with: gripEvent(rim, .leftMouseDragged, p))
        panel.contentView?.layoutSubtreeIfNeeded()
        test(
            panel.frame.maxX == base.maxX && panel.frame.width == base.width - delta,
            "moving window origin does not feed back into drag at \(delta)")
    }
    rim.mouseDragged(with: gripEvent(rim, .leftMouseDragged, start))
    rim.mouseUp(with: gripEvent(rim, .leftMouseUp, start))
    test(panel.frame == base && !rim.resizing, "floating window returns without drift")
}
