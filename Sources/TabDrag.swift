import AppKit

struct TabDestination {
    let desk: Desk
    let group: TabGroup?
    let index: Int?
    let side: SplitSide?
    let highlight: CGRect
}

extension Desk {
    func dropTarget(at p: CGPoint, moving doc: Document?) -> TabDestination? {
        guard root.bounds.contains(p) else { return nil }
        if showingHome || tree == nil {
            // Hidden panes still have their old frames. Home is one drop target.
            return TabDestination(
                desk: self, group: group(of: active), index: nil, side: nil,
                highlight: root.bounds.insetBy(dx: 12, dy: 12))
        }
        guard let group = groups.first(where: { $0.frame.contains(p) }) else { return nil }
        let rect = group.frame
        if p.y >= rect.maxY - WorkspaceHeader.height, let bar = header.bar(for: group.selected) {
            let (index, x) = bar.insertion(at: p.x - rect.minX, in: group)
            return TabDestination(
                desk: self, group: group, index: index, side: nil,
                highlight: CGRect(x: rect.minX + x - 1, y: rect.maxY - 34, width: 3, height: 29))
        }
        let body = group.selected.body.frame
        var side: SplitSide?
        var preview = body
        if doc.map({ !group.contains($0) }) ?? true || group.documents.count > 1 {
            let dx = min(86, body.width * 0.20)
            let dy = min(76, body.height * 0.23)
            if p.x > body.maxX - dx {
                side = .right
            } else if p.x < body.minX + dx {
                side = .left
            } else if p.y < body.minY + dy {
                side = .down
            } else if p.y > body.maxY - dy {
                side = .up
            }
            if let dir = side {
                guard canSplit(group, to: dir) else { return nil }
                let edge: CGRectEdge =
                    dir.across ? (dir.first ? .minXEdge : .maxXEdge) : (dir.first ? .maxYEdge : .minYEdge)
                preview =
                    body.divided(atDistance: (dir.across ? body.width : body.height) / 2, from: edge).slice
            }
        }
        return TabDestination(
            desk: self, group: group, index: nil, side: side, highlight: preview.insetBy(dx: 5, dy: 5))
    }
    @discardableResult
    func receive(_ doc: Document, in group: TabGroup?, at index: Int? = nil, side: SplitSide? = nil) -> Bool {
        guard let original = doc.desk, original.group(of: doc) != nil,
            group.map({ g in groups.contains { $0 === g } }) ?? (tree == nil),
            active?.reader?.commitInlineIfNeeded() != false, doc.reader?.commitInlineIfNeeded() != false
        else { return false }
        if let side {
            guard let group, canSplit(group, to: side), !(group.contains(doc) && group.documents.count == 1)
            else { return false }
        }
        doc.keepTab()
        if original !== self {
            guard !tabs.contains(where: { d in doc.file.map { d.matches($0) } ?? false }),
                original.detach(doc)
            else { return false }
            doc.attach(to: self)
        }
        if let group, let side {
            if !divide(group, adding: doc, side: side) {
                if original !== self { original.adopt(doc) }
                return false
            }
        } else {
            if group?.contains(doc) == true {
                if let index { group?.insert(doc, at: index) } else { group?.selected = doc }
                active = doc
            } else {
                if original === self { removeTab(doc) }
                insertTab(doc, in: group, at: index)
            }
            showReading()
        }
        window.makeKeyAndOrderFront(nil)
        if original !== self && original.tabs.isEmpty { original.window.close() }
        return true
    }
}

// A window-local drag loop avoids sending document contents or paths through
// the pasteboard. Tracking stays in screen coordinates across displays.
final class TabButton: NSButton {
    weak var document: Document?
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) {
        guard let doc = document, let desk = doc.desk, let window else { return }
        if event.clickCount == 2 && doc.folderPreview {
            doc.keepTab()
            return
        }
        if event.modifierFlags.contains(.control), let menu {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
        let origin = event.locationInWindow
        var ghost: NSPanel?
        let marker = NSView()
        marker.wantsLayer = true
        marker.layer?.borderWidth = 2
        marker.layer?.borderColor = irisInk.cgColor
        marker.layer?.backgroundColor = irisInk.withAlphaComponent(0.12).cgColor
        defer {
            marker.removeFromSuperview()
            ghost?.orderOut(nil)
        }
        while let next = window.nextEvent(
            matching: [.leftMouseDragged, .leftMouseUp, .keyDown], until: .distantFuture,
            inMode: .eventTracking, dequeue: true)
        {
            if next.type == .keyDown {
                if next.keyCode == 53 { return }
                continue
            }
            let pt = next.locationInWindow
            if ghost == nil {
                if next.type == .leftMouseUp {
                    if bounds.contains(convert(pt, from: nil)) { _ = sendAction(action, to: target) }
                    return
                }
                if hypot(pt.x - origin.x, pt.y - origin.y) < 5 { continue }
                let panel = NSPanel(
                    contentRect: CGRect(x: 0, y: 0, width: 186, height: 32),
                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                panel.level = .floating
                panel.ignoresMouseEvents = true
                panel.backgroundColor = .clear
                panel.isOpaque = false
                panel.hasShadow = true
                let surface = Surface(headerTone)
                surface.radius = 8
                let caption = label(doc.title, 12.5, .semibold, doc.tabTone)
                caption.lineBreakMode = .byTruncatingMiddle
                caption.frame = CGRect(x: 10, y: 8, width: 166, height: 17)
                surface.addSubview(caption)
                panel.contentView = surface
                ghost = panel
            }
            let screen = window.convertPoint(toScreen: pt)
            ghost?.setFrameOrigin(CGPoint(x: screen.x + 12, y: screen.y - 38))
            ghost?.orderFrontRegardless()
            let hovered = NSApp.orderedWindows.first {
                $0.isVisible && $0.isOnActiveSpace && $0.delegate is Desk && $0.frame.contains(screen)
            }
            let destination = (hovered?.delegate as? Desk).flatMap {
                $0.dropTarget(at: $0.window.convertPoint(fromScreen: screen), moving: doc)
            }
            if next.type == .leftMouseUp {
                marker.removeFromSuperview()
                ghost?.orderOut(nil)
                if let t = destination {
                    t.desk.receive(doc, in: t.group, at: t.index, side: t.side)
                } else if hovered == nil && desk.tabs.count > 1 {
                    desk.onDetachToNewWindow?(doc)
                    if let target = doc.desk, target !== desk {
                        var f = target.window.frame
                        f.origin = CGPoint(x: screen.x - 125, y: screen.y - f.height + 20)
                        let area =
                            NSScreen.screens.first { $0.frame.contains(screen) }?.visibleFrame
                            ?? WindowLayout.visible
                        target.window.setFrame(WindowLayout.fitted(f, in: area), display: true)
                    }
                }
                return
            }
            if let t = destination {
                if marker.superview !== t.desk.root {
                    marker.removeFromSuperview()
                    t.desk.root.addSubview(marker)
                }
                marker.frame = t.highlight
                marker.layer?.cornerRadius = t.index == nil ? 9 : 1.5
            } else {
                marker.removeFromSuperview()
            }
        }
    }
}
