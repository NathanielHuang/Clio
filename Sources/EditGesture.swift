import AppKit
import PDFKit

extension CGRect {
    fileprivate var editCorners: [CGPoint] {
        [
            CGPoint(x: minX, y: minY), CGPoint(x: maxX, y: minY),
            CGPoint(x: maxX, y: maxY), CGPoint(x: minX, y: maxY),
        ]
    }
    fileprivate var editEdges: [CGPoint] {
        [
            CGPoint(x: midX, y: minY), CGPoint(x: maxX, y: midY),
            CGPoint(x: midX, y: maxY), CGPoint(x: minX, y: midY),
        ]
    }
    fileprivate var xs: [CGFloat] { [minX, midX, maxX] }
    fileprivate var ys: [CGFloat] { [minY, midY, maxY] }
}

extension EditSession {
    func addSelectionCursors() {
        let pdf = reader.pdf
        guard reader.tool == "select", !reader.marquee, draft == nil,
            let selection = reader.selected, selection.page.document === reader.current
        else { return }
        let box = pdf.convert(selection.box, from: selection.page)
        guard box.intersects(pdf.bounds) else { return }
        func mark(_ point: CGPoint, _ cursor: NSCursor, radius: CGFloat = 6) {
            let rect = CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius)
                .intersection(pdf.bounds)
            if !rect.isEmpty { pdf.addCursorRect(rect, cursor: cursor) }
        }
        if parts.count == 1, let note = selection.note, note.type == "Line" {
            for point in [note.startPoint, note.endPoint] {
                let end = CGPoint(x: selection.box.minX + point.x, y: selection.box.minY + point.y)
                mark(pdf.convert(end, from: selection.page), .crosshair, radius: 7)
            }
            return
        }
        let edges = hasEdgeHandles(selection, at: pdf.scaleFactor)
        if edges || parts.count > 1 || selection.isParagraph {
            pdf.addCursorRect(box.intersection(pdf.bounds), cursor: .openHand)
        }
        if selection.isParagraph && parts.count == 1 {
            if edges {
                mark(CGPoint(x: box.maxX, y: box.midY), .resizeLeftRight)
                mark(CGPoint(x: box.minX, y: box.midY), .resizeLeftRight)
            }
            return
        }
        let positions: [NSCursor.FrameResizePosition] =
            pdf.isFlipped
            ? [.topLeft, .topRight, .bottomRight, .bottomLeft, .top, .right, .bottom, .left]
            : [.bottomLeft, .bottomRight, .topRight, .topLeft, .bottom, .right, .top, .left]
        let points = box.editCorners + (edges ? box.editEdges : [])
        for (point, position) in zip(points, positions) {
            mark(point, .frameResize(position: position, directions: .all))
        }
    }

    private func noteHit(_ a: PDFAnnotation, _ point: CGPoint, _ slop: CGFloat) -> Bool {
        let type = (a.type ?? "").replacingOccurrences(of: "/", with: "")
        guard
            [
                "FreeText", "Square", "Circle", "Line", "Text", "Stamp", "Highlight", "Underline",
                "StrikeOut", "Ink",
            ].contains(type)
        else { return false }
        let bounds = a.bounds
        guard bounds.insetBy(dx: -slop, dy: -slop).contains(point) else { return false }
        if type == "Square" || type == "Circle" {
            let lineInset = min((a.border?.lineWidth ?? 1) / 2, min(bounds.width, bounds.height) / 2)
            let hitBounds = bounds.insetBy(dx: lineInset, dy: lineInset)
            let path =
                type == "Circle"
                ? CGPath(ellipseIn: hitBounds, transform: nil) : CGPath(rect: hitBounds, transform: nil)
            if (a.interiorColor?.alphaComponent ?? 0) > 0 && path.contains(point) { return true }
            return path.copy(
                strokingWithWidth: 2 * slop + (a.border?.lineWidth ?? 1), lineCap: .round,
                lineJoin: .round, miterLimit: 4
            ).contains(point)
        }
        if type == "Line" {
            let p1 = CGPoint(x: bounds.minX + a.startPoint.x, y: bounds.minY + a.startPoint.y)
            let p2 = CGPoint(x: bounds.minX + a.endPoint.x, y: bounds.minY + a.endPoint.y)
            if a.endLineStyle != .none && hypot(point.x - p2.x, point.y - p2.y) <= slop + 8 {
                return true
            }
            let path = CGMutablePath()
            path.move(to: p1)
            path.addLine(to: p2)
            return path.copy(
                strokingWithWidth: 2 * slop + max(2, a.border?.lineWidth ?? 1.8), lineCap: .round,
                lineJoin: .round, miterLimit: 4
            ).contains(point)
        }
        if type == "Ink" {
            guard let paths = a.paths, !paths.isEmpty else { return true }
            let width = 2 * slop + max(2, a.border?.lineWidth ?? 1.8)
            var translate = CGAffineTransform(translationX: bounds.minX, y: bounds.minY)
            for bezier in paths {
                if let pagePath = bezier.cgPath.copy(using: &translate),
                    pagePath.copy(
                        strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 4
                    ).contains(point)
                {
                    return true
                }
            }
            return false
        }
        return true
    }

    @discardableResult
    func popPolygonVertex() -> Bool {
        guard !polygonPoints.isEmpty else { return false }
        polygonPoints.removeLast()
        if polygonPoints.isEmpty {
            polygonPage = nil
            polygonHover = nil
        }
        reader.updateTools()
        reader.overlay.needsDisplay = true
        return true
    }

    func cancelPolygon() {
        guard !polygonPoints.isEmpty || polygonPage != nil else { return }
        polygonPoints.removeAll()
        polygonPage = nil
        polygonHover = nil
        reader.updateTools()
        reader.overlay.needsDisplay = true
    }

    @discardableResult
    func finishPolygon() -> Bool {
        guard let page = polygonPage, polygonPoints.count >= 3 else {
            if !polygonPoints.isEmpty {
                reader.objectTitle.stringValue = "至少需要3个顶点才能闭合"
                NSSound.beep()
            }
            return false
        }
        let pts = polygonPoints
        polygonPoints.removeAll()
        polygonPage = nil
        polygonHover = nil
        let lw = lineWidth
        let pad = ceil(lw / 2) + 1
        let raw = pts.dropFirst().reduce(CGRect(origin: pts[0], size: .zero)) {
            $0.union(CGRect(origin: $1, size: .zero))
        }
        let bounds = raw.insetBy(dx: -pad, dy: -pad)
        let bezier = NSBezierPath()
        bezier.move(to: CGPoint(x: pts[0].x - bounds.minX, y: pts[0].y - bounds.minY))
        for p in pts.dropFirst() {
            bezier.line(to: CGPoint(x: p.x - bounds.minX, y: p.y - bounds.minY))
        }
        bezier.line(to: CGPoint(x: pts[0].x - bounds.minX, y: pts[0].y - bounds.minY))
        let note = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
        note.color = shapeColor
        let border = PDFBorder()
        border.lineWidth = lw
        note.border = border
        note.add(bezier)
        commitNewAnnotation(note, on: page)
        return true
    }

    func hit(
        _ point: CGPoint, on page: PDFPage, tolerance: CGFloat, promoteParagraph: Bool = true
    ) -> ObjectSelection? {
        if let a = page.annotations.reversed().first(where: { noteHit($0, point, tolerance) }) {
            return ObjectSelection(page: page, item: nil, note: a, box: a.bounds)
        }
        guard
            let i = reader.engine?.pick(
                point, among: reader.objects, on: page.bounds(for: .mediaBox), tolerance: tolerance)
        else { return nil }
        if promoteParagraph, i.kind == 1, let layout = pageLayout(for: page),
            let block = layout.block(forRun: i.id), block.isTextEditable
        {
            return ObjectSelection(
                page: page, item: i, runs: block.allItems, blockID: block.id,
                note: nil, box: block.bounds)
        }
        return ObjectSelection(page: page, item: i, note: nil, box: i.rect)
    }

    func regionSelection(_ box: CGRect, page: PDFPage) -> [ObjectSelection] {
        let existingIDs = Set(items.map(\.id))
        let existingBlocks = Set(parts.compactMap(\.blockID))
        let usable = box.insetBy(dx: -1, dy: -1)
        var selected = parts
        var coveredRunIDs = Set<Int32>()
        if let layout = pageLayout(for: page) {
            for block in layout.blocks where block.isTextEditable && usable.contains(block.bounds) {
                if !existingBlocks.contains(block.id) {
                    selected.append(
                        ObjectSelection(
                            page: page, item: block.allItems.first, runs: block.allItems,
                            blockID: block.id, note: nil, box: block.bounds))
                }
                coveredRunIDs.formUnion(block.runIDs)
            }
        }
        for item in reader.objects
        where !existingIDs.contains(item.id) && !coveredRunIDs.contains(item.id) && usable.contains(item.rect) {
            selected.append(ObjectSelection(page: page, item: item, note: nil, box: item.rect))
        }
        for note in page.annotations
        where usable.contains(note.bounds)
            && ["Square", "Circle", "Line", "Ink", "Text", "FreeText", "Stamp"].contains(note.type ?? "")
            && !parts.contains(where: { $0.note === note })
        {
            selected.append(ObjectSelection(page: page, item: nil, note: note, box: note.bounds))
        }
        return selected
    }

    func prepareDrag(_ s: ObjectSelection) {
        let r = reader
        let area = s.page.bounds(for: .cropBox)
        let ids = Set(items.map(\.id))
        targetsX = area.xs
        targetsY = area.ys
        if let layout = pageLayout(for: s.page) {
            for col in layout.columns {
                targetsX += col.bounds.xs
            }
            for block in layout.blocks where block.objectIDs.isDisjoint(with: ids) {
                targetsX += block.bounds.xs
                targetsY += block.bounds.ys
            }
        } else if r.objects.count < 2500 {
            for other in r.objects where !ids.contains(other.id) && (other.kind != 2 || other.rect.width < 120)
            {
                targetsX += other.rect.xs
                targetsY += other.rect.ys
            }
        }
        for note in s.page.annotations where !parts.contains(where: { $0.note === note }) {
            targetsX += note.bounds.xs
            targetsY += note.bounds.ys
        }
        let rect = r.pdf.convert(s.box, from: s.page)
        let isVectorShape =
            parts.count == 1 && ["Square", "Circle", "Line", "Ink"].contains(s.note?.type ?? "")
        // Complex artwork is drawn from the vector paths, never from the
        // pixels under a path's (often very large) bounding rectangle.
        guard parts.count == 1, s.item?.kind != 2 || s.isParagraph, !isVectorShape,
            rect.width > 2, rect.height > 2,
            rect.width * rect.height < 800_000, r.pdf.bounds.contains(rect),
            let rep = r.pdf.bitmapImageRepForCachingDisplay(in: rect)
        else { return }
        r.pdf.cacheDisplay(in: rect, to: rep)
        let img = NSImage(size: rect.size)
        img.addRepresentation(rep)
        r.ghost = img
    }

    func snapped(_ rect: CGRect) -> CGRect {
        let delta = 3.5 / max(0.1, reader.pdf.scaleFactor)
        func nearest(_ points: [CGFloat], targets: [CGFloat]) -> (CGFloat, CGFloat?) {
            var displacement = delta
            var target: CGFloat?
            for v in points {
                for t in targets where abs(t - v) < abs(displacement) {
                    displacement = t - v
                    target = t
                }
            }
            return (target == nil ? 0 : displacement, target)
        }
        let (dx, gx) = nearest(rect.xs, targets: targetsX)
        let (dy, gy) = nearest(rect.ys, targets: targetsY)
        guideX = gx
        guideY = gy
        return rect.offsetBy(dx: dx, dy: dy)
    }

    func scaleBox(_ box: CGRect, x: CGFloat, y: CGFloat, proportional: Bool, within area: CGRect) -> CGRect {
        let minSize = 3.0 / max(0.1, reader.pdf.scaleFactor)
        let bounded = area.contains(box)
        if corner >= 4 {
            var next = box
            switch corner {
            case 4:
                next.size.height = max(minSize, box.height - y)
                next.origin.y = box.maxY - next.height
            case 5: next.size.width = max(minSize, box.width + x)
            case 6: next.size.height = max(minSize, box.height + y)
            default:
                next.size.width = max(minSize, box.width - x)
                next.origin.x = box.maxX - next.width
            }
            return bounded ? next.intersection(area) : next
        }
        let anchor = box.editCorners[(corner + 2) % 4]
        let left = corner == 0 || corner == 3
        let lower = corner < 2
        var width = max(minSize, box.width + (left ? -x : x))
        var height = max(minSize, box.height + (lower ? -y : y))
        if proportional {
            let norm = max(0.01, box.width * box.width + box.height * box.height)
            var ratio = max(
                minSize / max(0.1, max(box.width, box.height)),
                (box.width * width + box.height * height) / norm)
            if bounded && box.width > 0 && box.height > 0 {
                let limitX = left ? anchor.x - area.minX : area.maxX - anchor.x
                let limitY = lower ? anchor.y - area.minY : area.maxY - anchor.y
                ratio = min(ratio, limitX / box.width, limitY / box.height)
            }
            width = box.width * ratio
            height = box.height * ratio
        } else if bounded {
            width = min(width, left ? anchor.x - area.minX : area.maxX - anchor.x)
            height = min(height, lower ? anchor.y - area.minY : area.maxY - anchor.y)
        }
        return CGRect(
            x: left ? anchor.x - width : anchor.x, y: lower ? anchor.y - height : anchor.y, width: width,
            height: height)
    }
}

private func snapAngle(from a: CGPoint, to b: CGPoint) -> CGPoint {
    let dx = b.x - a.x
    let dy = b.y - a.y
    let len = hypot(dx, dy)
    guard len > 0.01 else { return b }
    let angle = round(atan2(dy, dx) / (.pi / 4)) * (.pi / 4)
    return CGPoint(x: a.x + cos(angle) * len, y: a.y + sin(angle) * len)
}

private func smoothedFlattenedInkPath(from points: [CGPoint]) -> NSBezierPath {
    let path = NSBezierPath()
    guard let first = points.first else { return path }
    path.move(to: first)
    if points.count == 2 {
        path.line(to: points[1])
    } else if points.count > 2 {
        for i in 1..<(points.count - 1) {
            let cur = points[i]
            let next = points[i + 1]
            let mid = CGPoint(x: (cur.x + next.x) / 2, y: (cur.y + next.y) / 2)
            path.curve(to: mid, controlPoint1: cur, controlPoint2: cur)
        }
        path.line(to: points[points.count - 1])
    }
    path.flatness = 0.5
    return path.flattened
}

extension Reader {
    func clearEditHover() {
        guard editSession.hoveredBlock != nil || editSession.eraserTarget != nil else { return }
        editSession.eraserTarget = nil
        editSession.hoveredBlock = nil
        overlay.needsDisplay = true
    }

    func updateEditHover(at pos: CGPoint, flags: NSEvent.ModifierFlags = []) {
        let session = editSession
        if editing, tool == "erase", let page = pdf.page(for: pos, nearest: false) {
            let target = eraserHit(pdf.convert(pos, to: page), on: page)
            let old = session.eraserTarget
            if old?.page === target?.page && old?.note === target?.note
                && old?.item?.id == target?.item?.id && old?.blockID == target?.blockID { return }
            if target != nil { eraseFrame = nil }
            session.eraserTarget = target
            overlay.needsDisplay = true
            return
        }
        if session.polygonPage != nil && !session.polygonPoints.isEmpty {
            moveHover(pos, flags: flags)
            return
        }
        guard editing, session.draft == nil, rubber == nil, session.regionStart == nil,
            tool == "select" || tool == "text",
            let page = pdf.page(for: pos, nearest: false),
            let layout = session.pageLayout(for: page)
        else {
            clearEditHover()
            return
        }
        let pt = pdf.convert(pos, to: page)
        let found = layout.block(at: pt, tolerance: 3 / max(0.25, pdf.scaleFactor), editableOnly: true)
        if session.hoveredBlock?.page === page && session.hoveredBlock?.block.id == found?.id { return }
        session.hoveredBlock = found.map { (page, $0) }
        overlay.needsDisplay = true
    }

    private func eraserHit(_ point: CGPoint, on page: PDFPage) -> ObjectSelection? {
        guard page.document === current, pageEngine(index(page)) != nil else { return nil }
        return editSession.hit(point, on: page, tolerance: 3.25 / max(0.1, pdf.scaleFactor))
    }

    func moveHover(_ pos: CGPoint, flags: NSEvent.ModifierFlags = []) {
        let session = editSession
        guard editing, let page = session.polygonPage, !session.polygonPoints.isEmpty else { return }
        var pt = pdf.convert(pos, to: page)
        if flags.contains(.shift), let prev = session.polygonPoints.last {
            pt = snapAngle(from: prev, to: pt)
        }
        session.polygonHover = pt
        overlay.needsDisplay = true
    }

    func start(_ pos: CGPoint, _ count: Int, flags: NSEvent.ModifierFlags = []) {
        let session = editSession
        let wasTyping = session.draft != nil
        guard commitInlineIfNeeded(finishPolygon: tool != "polygon") else { return }
        guard let p = pdf.page(for: pos, nearest: false) else {
            editSession.cancelPolygon()
            clearSelection()
            return
        }
        let n = index(p)
        let at = pdf.convert(pos, to: p)
        guard canChange(n, drawingOnly: true) else { return }
        let currentTool = tool
        if wasTyping && currentTool == "select" {
            let slop: CGFloat = 2.6 / max(0.1, pdf.scaleFactor)
            if session.hit(at, on: p, tolerance: slop) == nil {
                clearSelection()
                session.hoveredBlock = nil
                overlay.needsDisplay = true
                return
            }
        }
        if currentTool == "erase" {
            eraseFrame = nil
            clearEditHover()
            if let target = eraserHit(at, on: p) {
                session.select([target], refresh: false)
                session.removeParts()
            }
            return
        }
        if currentTool == "polygon" {
            if session.polygonPage !== p { session.cancelPolygon() }
            if session.polygonPoints.isEmpty { clearSelection() }
            var pt = at
            if flags.contains(.shift), let prev = session.polygonPoints.last {
                pt = snapAngle(from: prev, to: pt)
            }
            if session.polygonPoints.count >= 3, let first = session.polygonPoints.first,
                hypot(pt.x - first.x, pt.y - first.y) * max(0.25, pdf.scaleFactor) <= 8
            {
                _ = session.finishPolygon()
                return
            }
            if count >= 2 && session.polygonPoints.count >= 2 {
                if let last = session.polygonPoints.last, hypot(pt.x - last.x, pt.y - last.y) > 2 {
                    session.polygonPoints.append(pt)
                }
                if session.polygonPoints.count >= 3 { _ = session.finishPolygon() }
                return
            }
            session.polygonPage = p
            session.polygonPoints.append(pt)
            session.polygonHover = pt
            updateTools()
            overlay.needsDisplay = true
            return
        }
        if currentTool != "select" {
            if !session.parts.isEmpty { clearSelection() }
            if currentTool == "text" {
                if !flags.contains(.option),
                    let target = session.hit(at, on: p, tolerance: 0.8 / max(1, pdf.scaleFactor)),
                    target.item?.kind == 1 || ["FreeText", "Text"].contains(target.note?.type ?? "")
                {
                    session.select([target])
                    session.beginText(click: pos)
                } else {
                    session.addText(p, at)
                }
                return
            }
            if currentTool == "image" {
                image(p, at)
                return
            }
            if currentTool == "ink" {
                session.inkPage = p
                session.inkPoints = [at]
                origin = at
                overlay.needsDisplay = true
                return
            }
            if currentTool == "line" || currentTool == "arrow" {
                let rect = CGRect(origin: at, size: .zero)
                let a = PDFAnnotation(bounds: rect, forType: .line, withProperties: nil)
                a.color = session.shapeColor
                let edge = PDFBorder()
                edge.lineWidth = session.lineWidth
                a.border = edge
                if currentTool == "arrow" { a.endLineStyle = .openArrow }
                session.select([ObjectSelection(page: p, item: nil, note: a, box: rect)], drawing: true)
                session.lineDraft = (at, at)
                origin = at
                return
            }
            let rect = CGRect(origin: at, size: .zero)
            let a = PDFAnnotation(
                bounds: rect, forType: currentTool == "circle" ? .circle : .square, withProperties: nil)
            a.color = session.shapeColor
            a.interiorColor = session.fillColor
            let edge = PDFBorder()
            edge.lineWidth = session.outlineWidth
            a.border = edge
            session.select([ObjectSelection(page: p, item: nil, note: a, box: rect)], drawing: true)
            origin = at
            return
        }
        if session.parts.count == 1, let s = selected, s.page === p, count == 1,
            let note = s.note, note.type == "Line"
        {
            let p1 = CGPoint(x: s.box.minX + note.startPoint.x, y: s.box.minY + note.startPoint.y)
            let p2 = CGPoint(x: s.box.minX + note.endPoint.x, y: s.box.minY + note.endPoint.y)
            for (i, ep) in [p1, p2].enumerated() {
                let pt = pdf.convert(ep, from: p)
                if hypot(pos.x - pt.x, pos.y - pt.y) <= 7 {
                    session.lineEndpoint = i
                    session.lineDraft = (p1, p2)
                    origin = at
                    resizing = true
                    session.position()
                    overlay.needsDisplay = true
                    return
                }
            }
        }
        if let s = selected, s.page === p, count == 1,
            !(session.parts.count == 1 && s.note?.type == "Line")
        {
            let canStretch = session.hasEdgeHandles(s, at: pdf.scaleFactor)
            let isSingleParagraph = session.parts.count == 1 && s.isParagraph
            let handles: [(Int, CGPoint)]
            if isSingleParagraph {
                handles = canStretch ? [(5, s.box.editEdges[1]), (7, s.box.editEdges[3])] : []
            } else {
                handles = (s.box.editCorners + (canStretch ? s.box.editEdges : [])).enumerated().map {
                    ($0.offset, $0.element)
                }
            }
            for (handleID, corner) in handles {
                let pt = pdf.convert(corner, from: p)
                if hypot(pos.x - pt.x, pos.y - pt.y) <= 6 {
                    session.corner = handleID
                    origin = at
                    resizing = true
                    session.prepareDrag(s)
                    return
                }
            }
        }
        let multi = flags.contains(.shift) || flags.contains(.command)
        let slop: CGFloat = 2.6 / max(0.1, pdf.scaleFactor)
        let promote = !flags.contains(.option) || count >= 2
        let hit = session.hit(at, on: p, tolerance: slop, promoteParagraph: promote)
        let existing = selected?.page === p ? session.parts : []
        if let hit {
            let match = existing.firstIndex { part in
                if let note = part.note { return note === hit.note }
                if let bid = part.blockID, let hbid = hit.blockID { return bid == hbid }
                return part.item?.id == hit.item?.id
            }
            if count >= 2 {
                session.select([hit])
                if hit.isParagraph || hit.item?.kind == 1 {
                    session.beginText(click: pos)
                } else if hit.item?.kind == 2 || hit.item?.kind == 5 {
                    session.expandSelection()
                } else {
                    rewrite()
                }
                return
            }
            if multi {
                var list = existing
                if let i = match { list.remove(at: i) } else { list.append(hit) }
                session.select(list)
                if match != nil { return }
            } else if flags.contains(.option), hit.item != nil {
                session.select([hit])
                session.expandSelection()
            } else if match == nil {
                session.select(session.grouped(hit))
            }
        } else if !(selected?.box.contains(at) == true && !multi
            && (existing.count > 1 || existing.first?.isParagraph == true
                || existing.first?.item?.kind == 2
                || ["Square", "Circle", "Ink"].contains(existing.first?.note?.type ?? "")))
        {
            if !multi || existing.isEmpty { clearSelection() }
            session.regionPage = p
            session.regionStart = at
            session.position()
            return
        }
        guard let s = selected else { return }
        session.prepareDrag(s)
        origin = at
    }

    func drag(_ pos: CGPoint, flags: NSEvent.ModifierFlags = []) {
        let session = editSession
        if tool == "polygon" && !session.polygonPoints.isEmpty {
            moveHover(pos, flags: flags)
            return
        }
        if let page = session.inkPage {
            let pt = pdf.convert(pos, to: page)
            if let last = session.inkPoints.last,
                hypot(pt.x - last.x, pt.y - last.y) * max(0.25, pdf.scaleFactor) >= 1.5
            {
                session.inkPoints.append(pt)
                overlay.needsDisplay = true
            }
            return
        }
        if let p = session.regionPage, let a = session.regionStart {
            let b = pdf.convert(pos, to: p)
            session.regionRect = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized
            overlay.needsDisplay = true
            return
        }
        guard let s = selected, let a = origin else { return }
        let b = pdf.convert(pos, to: s.page)
        if let ep = session.lineEndpoint, let note = s.note, note.type == "Line" {
            let p1Orig = CGPoint(x: s.box.minX + note.startPoint.x, y: s.box.minY + note.startPoint.y)
            let p2Orig = CGPoint(x: s.box.minX + note.endPoint.x, y: s.box.minY + note.endPoint.y)
            let fixed = ep == 0 ? p2Orig : p1Orig
            let moved = flags.contains(.shift) ? snapAngle(from: fixed, to: b) : b
            session.lineDraft = ep == 0 ? (moved, p2Orig) : (p1Orig, moved)
            session.position()
            overlay.needsDisplay = true
            return
        }
        var dx = b.x - a.x
        var dy = b.y - a.y
        guard hypot(dx, dy) * pdf.scaleFactor >= 2 else {
            rubber = nil
            overlay.needsDisplay = true
            return
        }
        session.guideX = nil
        session.guideY = nil
        if marquee {
            if s.note?.type == "Line", let note = s.note {
                let endPt = flags.contains(.shift) ? snapAngle(from: a, to: b) : b
                session.lineDraft = (a, endPt)
                let lw = note.border?.lineWidth ?? 1.8
                let hasArrow = note.endLineStyle != .none || note.startLineStyle != .none
                let pad = max(3, ceil(lw * (hasArrow ? 2.6 : 0.75)) + 2)
                rubber = CGRect(
                    x: min(a.x, endPt.x), y: min(a.y, endPt.y),
                    width: abs(endPt.x - a.x), height: abs(endPt.y - a.y)
                ).insetBy(dx: -pad, dy: -pad)
            } else {
                if flags.contains(.shift) {
                    let side = max(abs(dx), abs(dy))
                    dx = dx < 0 ? -side : side
                    dy = dy < 0 ? -side : side
                }
                rubber = CGRect(x: a.x, y: a.y, width: dx, height: dy).standardized
            }
        } else if resizing {
            if session.parts.count == 1 && s.isParagraph && (session.corner == 5 || session.corner == 7),
                let bid = s.blockID, let layout = session.pageLayout(for: s.page),
                layout.blocks.indices.contains(bid),
                let engine = pageEngine(index(s.page)),
                let para = session.paragraphWidthPreview?.paragraph
                    ?? PDFParagraph(block: layout.blocks[bid], layout: layout, engine: engine, objects: objects, page: s.page)
            {
                let targetW = para.clampedWidth(para.width + (session.corner == 5 ? dx : -dx))
                let font = para.pieces.first(where: { $0.format.baseName == para.face.baseName })?.style.font
                    ?? para.face.resolveFont(for: para.text).font
                let plan = PDFReflow.plan(
                    paragraph: para, text: para.text, font: font, color: para.ink,
                    alignment: para.isJustified ? .justified : .left,
                    richAttributes: para.originalAttributes(font: font), useCalibratedKern: false,
                    orderedAtomIDs: para.atomSpans.map(\.atom.id),
                    pageLayout: layout, mode: session.reflowMode, customWidth: targetW)
                session.paragraphWidthPreview = (para, font, targetW, plan)
                let top = para.baseline + para.face.size
                let height = max(para.leading, plan.editedLayout.height)
                rubber = CGRect(x: para.left, y: top - height, width: targetW, height: height)
            } else {
                let proportional = !flags.contains(.shift)
                var proposed = session.scaleBox(
                    s.box, x: dx, y: dy, proportional: proportional,
                    within: s.page.bounds(for: .cropBox)
                )
                if !proportional && !flags.contains(.option) && session.corner >= 4 {
                    let sRect = session.snapped(proposed)
                    if session.guideX != nil && (session.corner == 5 || session.corner == 7) {
                        if session.corner == 7 {
                            proposed.size.width += proposed.minX - sRect.minX
                            proposed.origin.x = sRect.minX
                        } else {
                            proposed.size.width = sRect.maxX - proposed.minX
                        }
                    }
                    if session.guideY != nil && (session.corner == 4 || session.corner == 6) {
                        if session.corner == 4 {
                            proposed.size.height += proposed.minY - sRect.minY
                            proposed.origin.y = sRect.minY
                        } else {
                            proposed.size.height = sRect.maxY - proposed.minY
                        }
                    }
                }
                rubber = proposed
            }
        } else {
            if flags.contains(.shift) {
                if abs(dx) > abs(dy) { dy = 0 } else { dx = 0 }
            }
            let proposed = s.box.offsetBy(dx: dx, dy: dy)
            var moved = flags.contains(.option) || flags.contains(.shift) ? proposed : session.snapped(proposed)
            let area = s.page.bounds(for: .cropBox)
            if area.contains(s.box) {
                moved.origin.x = min(max(area.minX, moved.minX), area.maxX - moved.width)
                moved.origin.y = min(max(area.minY, moved.minY), area.maxY - moved.height)
            }
            rubber = moved
        }
        session.position()
        overlay.needsDisplay = true
    }

    func end() {
        let session = editSession
        if tool == "erase" || (tool == "polygon" && !session.polygonPoints.isEmpty) { return }
        if let page = session.inkPage {
            let pts = session.inkPoints
            session.resetGesture()
            guard pts.count >= 2 else { return }
            let path = smoothedFlattenedInkPath(from: pts)
            let raw = path.bounds
            guard max(raw.width, raw.height) >= 3 else { return }
            let lw = session.lineWidth
            let pad = ceil(lw / 2) + 1
            let bounds = raw.insetBy(dx: -pad, dy: -pad)
            let shift = AffineTransform(translationByX: -bounds.minX, byY: -bounds.minY)
            path.transform(using: shift)
            let note = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
            note.color = session.shapeColor
            let border = PDFBorder()
            border.lineWidth = lw
            note.border = border
            note.add(path)
            session.commitNewAnnotation(note, on: page)
            return
        }
        if let p = session.regionPage, let rect = session.regionRect, rect.width > 2, rect.height > 2 {
            session.select(session.regionSelection(rect, page: p))
            return
        }
        if let preview = session.paragraphWidthPreview, let s = selected, s.isParagraph {
            let para = preview.paragraph
            let width = preview.width
            let plan = preview.plan
            session.resetGesture()
            guard let engine = pageEngine(index(s.page)), let block = para.block
            else { return }
            if plan.mode == .linked && !plan.fits, let msg = plan.blockedMessage {
                objectTitle.stringValue = msg
                objectTitle.textColor = amberInk
                NSSound.beep()
                return
            }
            let font = preview.font
            let tempDraft = InlineDraft(
                s.page, block.bounds, para.text, font, para.ink,
                alignment: para.isJustified ? .justified : .left,
                runs: block.allItems, wrapsToColumn: true, paragraph: para)
            tempDraft.customWidth = width
            do {
                let data = try para.replace(tempDraft, reader: self, engine: engine, plan: plan)
                let n = index(s.page)
                if commit(data, page: n), let freshPage = current?.page(at: n) {
                    session.clearLayoutCache()
                    if let layout = session.pageLayout(for: freshPage, forceRefresh: true),
                        let match = layout.blocks.first(where: {
                            $0.isTextEditable && abs($0.bounds.minX - para.left) < 6
                                && abs($0.bounds.maxY - block.bounds.maxY) < 6
                        })
                    {
                        session.select([
                            ObjectSelection(
                                page: freshPage, item: match.allItems.first, runs: match.allItems,
                                blockID: match.id, note: nil, box: match.bounds)
                        ])
                    }
                }
            } catch {
                objectTitle.stringValue = "调整宽度后空间不足，请开启“联动排版”或减小字号"
                objectTitle.textColor = amberInk
                NSSound.beep()
            }
            return
        }
        defer { session.resetGesture() }
        if session.lineEndpoint != nil, let draft = session.lineDraft {
            if let note = selected?.note, note.type == "Line" {
                let origStart = CGPoint(
                    x: note.bounds.minX + note.startPoint.x, y: note.bounds.minY + note.startPoint.y)
                let origEnd = CGPoint(
                    x: note.bounds.minX + note.endPoint.x, y: note.bounds.minY + note.endPoint.y)
                guard hypot(draft.start.x - origStart.x, draft.start.y - origStart.y) > 0.25
                    || hypot(draft.end.x - origEnd.x, draft.end.y - origEnd.y) > 0.25
                else { return }
            }
            session.moveLine(toStart: draft.start, end: draft.end)
            return
        }
        guard let s = selected, let target = rubber else {
            if marquee { clearSelection() }
            return
        }
        if marquee, s.note?.type == "Line", let note = s.note, let draft = session.lineDraft {
            if hypot(draft.end.x - draft.start.x, draft.end.y - draft.start.y) < 4 {
                clearSelection()
                return
            }
            let lw = note.border?.lineWidth ?? 1.8
            let hasArrow = note.endLineStyle != .none || note.startLineStyle != .none
            let pad = max(3, ceil(lw * (hasArrow ? 2.6 : 0.75)) + 2)
            let raw = CGRect(
                x: min(draft.start.x, draft.end.x), y: min(draft.start.y, draft.end.y),
                width: abs(draft.end.x - draft.start.x), height: abs(draft.end.y - draft.start.y))
            let bounds = raw.insetBy(dx: -pad, dy: -pad)
            note.bounds = bounds
            note.startPoint = CGPoint(x: draft.start.x - bounds.minX, y: draft.start.y - bounds.minY)
            note.endPoint = CGPoint(x: draft.end.x - bounds.minX, y: draft.end.y - bounds.minY)
            session.move(to: bounds)
            return
        }
        if marquee && (target.width < 4 || target.height < 4) {
            clearSelection()
            return
        }
        if s.box == target { return }
        session.move(to: target)
    }

    func shift(x: CGFloat, y: CGFloat) {
        guard let s = selected, editSession.draft == nil else { return }
        let angle = ((s.page.rotation % 360) + 360) % 360
        let dx: CGFloat
        let dy: CGFloat
        switch angle {
        case 90: (dx, dy) = (-y, x)
        case 180: (dx, dy) = (-x, -y)
        case 270: (dx, dy) = (y, -x)
        default: (dx, dy) = (x, y)
        }
        if let event = NSApp.currentEvent, event.type == .keyDown, [123, 124, 125, 126].contains(event.keyCode)
        {
            editSession.nudge(dx, dy)
            return
        }
        editSession.move(to: s.box.offsetBy(dx: dx, dy: dy))
    }

    func paintEdits() {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        let session = editSession
        let tint = teal
        cg.saveGState()
        defer { cg.restoreGState() }

        func drawReflowPreview(_ plan: ReflowPlan, on page: PDFPage) {
            guard plan.mode == .linked else { return }
            cg.saveGState()
            for entry in plan.shifts where abs(entry.dy) > 0.5 {
                let shifted = entry.block.bounds.offsetBy(dx: 0, dy: entry.dy)
                let v = pdf.convert(shifted, from: page)
                cg.setFillColor(tint.withAlphaComponent(plan.fits ? 0.05 : 0.06).cgColor)
                cg.setStrokeColor((plan.fits ? tint : amberInk).withAlphaComponent(0.55).cgColor)
                cg.setLineWidth(0.9)
                cg.setLineDash(phase: 0, lengths: [3, 2])
                let p = CGPath(roundedRect: v, cornerWidth: 2, cornerHeight: 2, transform: nil)
                cg.addPath(p)
                cg.drawPath(using: .fillStroke)
            }
            if let barrier = plan.blockedBy {
                let leftPt = pdf.convert(CGPoint(x: page.bounds(for: .cropBox).minX + 24, y: barrier.barrierY), from: page)
                let rightPt = pdf.convert(CGPoint(x: page.bounds(for: .cropBox).maxX - 24, y: barrier.barrierY), from: page)
                cg.setStrokeColor(amberInk.withAlphaComponent(0.85).cgColor)
                cg.setLineWidth(1.2)
                cg.setLineDash(phase: 0, lengths: [5, 3])
                cg.strokeLineSegments(between: [leftPt, rightPt])
            }
            cg.restoreGState()
        }

        if let draft = session.draft {
            // Draw transparent backdrop image so original glyphs vanish seamlessly over any paper background.
            if draft.isTransparentBody, let bg = draft.backdropImage, !draft.backdropRect.isNull {
                let dest = pdf.convert(draft.backdropRect, from: draft.page)
                cg.draw(bg, in: dest)
            }
            // Delicate grey-green active frame + side resize pill handles around the editing paragraph.
            if draft.paragraph != nil {
                let f = scrollHost.convert(draft.scroll.frame, to: overlay).insetBy(dx: -2, dy: -1)
                let path = CGPath(roundedRect: f, cornerWidth: 3, cornerHeight: 3, transform: nil)
                cg.setStrokeColor(tint.withAlphaComponent(0.52).cgColor)
                cg.setLineWidth(1.0)
                cg.addPath(path)
                cg.strokePath()
                for x in [f.minX, f.maxX] {
                    let pill = CGRect(x: x - 2, y: f.midY - 9, width: 4, height: 18)
                    let pp = CGPath(roundedRect: pill, cornerWidth: 2, cornerHeight: 2, transform: nil)
                    cg.setFillColor(NSColor.white.cgColor)
                    cg.setStrokeColor(tint.withAlphaComponent(0.75).cgColor)
                    cg.setLineWidth(1.0)
                    cg.addPath(pp)
                    cg.drawPath(using: .fillStroke)
                }
            }
            if let plan = draft.lastReflowPlan, plan.mode == .linked {
                drawReflowPreview(plan, on: draft.page)
            }
            return
        }

        // Ultra-light grey-green hover outline over the editable paragraph under pointer.
        if let hover = session.hoveredBlock, hover.page.document === current,
            rubber == nil && session.regionRect == nil,
            !(selected?.page === hover.page && selected?.blockID == hover.block.id && session.parts.count == 1)
        {
            let hv = pdf.convert(hover.block.bounds, from: hover.page).insetBy(dx: -3, dy: -2)
            let hp = CGPath(roundedRect: hv, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)
            cg.setFillColor(tint.withAlphaComponent(0.024).cgColor)
            cg.setStrokeColor(tint.withAlphaComponent(0.34).cgColor)
            cg.setLineWidth(1.0)
            cg.addPath(hp)
            cg.drawPath(using: .fillStroke)
        }
        func pageToView(_ page: PDFPage) -> CGAffineTransform {
            let o = pdf.convert(CGPoint.zero, from: page)
            let px = pdf.convert(CGPoint(x: 1, y: 0), from: page)
            let py = pdf.convert(CGPoint(x: 0, y: 1), from: page)
            return CGAffineTransform(
                a: px.x - o.x, b: px.y - o.y, c: py.x - o.x, d: py.y - o.y, tx: o.x, ty: o.y)
        }
        if let inkPage = session.inkPage, session.inkPoints.count >= 2 {
            let liveBezier = smoothedFlattenedInkPath(from: session.inkPoints)
            var t = pageToView(inkPage)
            if let viewPath = liveBezier.cgPath.copy(using: &t) {
                cg.setStrokeColor(session.shapeColor.withAlphaComponent(0.92).cgColor)
                cg.setLineWidth(max(1, session.lineWidth * pdf.scaleFactor))
                cg.setLineCap(.round)
                cg.setLineJoin(.round)
                cg.addPath(viewPath)
                cg.strokePath()
            }
            return
        }
        if let polyPage = session.polygonPage, !session.polygonPoints.isEmpty {
            let pts = session.polygonPoints.map { pdf.convert($0, from: polyPage) }
            cg.setStrokeColor(session.shapeColor.withAlphaComponent(0.92).cgColor)
            cg.setLineWidth(max(1, session.lineWidth * pdf.scaleFactor))
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            if pts.count >= 2 {
                cg.move(to: pts[0])
                for pt in pts.dropFirst() { cg.addLine(to: pt) }
                cg.strokePath()
            }
            if let hoverPage = session.polygonHover {
                let hoverView = pdf.convert(hoverPage, from: polyPage)
                let snapClose =
                    session.polygonPoints.count >= 3
                    && hypot(hoverView.x - pts[0].x, hoverView.y - pts[0].y) <= 8
                let endView = snapClose ? pts[0] : hoverView
                cg.saveGState()
                cg.setStrokeColor(tint.withAlphaComponent(0.8).cgColor)
                cg.setLineWidth(1.3)
                cg.setLineDash(phase: 0, lengths: [4, 3])
                cg.move(to: pts[pts.count - 1])
                cg.addLine(to: endView)
                cg.strokePath()
                cg.restoreGState()
                if snapClose {
                    let snapRing = CGRect(x: pts[0].x - 7, y: pts[0].y - 7, width: 14, height: 14)
                    cg.setFillColor(tint.withAlphaComponent(0.18).cgColor)
                    cg.fillEllipse(in: snapRing)
                    cg.setStrokeColor(tint.cgColor)
                    cg.setLineWidth(1.5)
                    cg.strokeEllipse(in: snapRing)
                }
            }
            for (i, pt) in pts.enumerated() {
                let r: CGFloat = i == 0 && pts.count >= 3 ? 4 : 3
                let handle = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
                cg.setFillColor(NSColor.white.cgColor)
                cg.fillEllipse(in: handle)
                cg.setStrokeColor((i == 0 ? tint : session.shapeColor).cgColor)
                cg.setLineWidth(1.4)
                cg.strokeEllipse(in: handle)
            }
            return
        }
        if let box = session.regionRect, let p = session.regionPage {
            let rect = pdf.convert(box, from: p)
            cg.setFillColor(tint.withAlphaComponent(0.09).cgColor)
            cg.fill(rect)
            cg.setStrokeColor(tint.cgColor)
            cg.setLineDash(phase: 0, lengths: [4, 3])
            cg.stroke(rect)
            return
        }
        let erasing = tool == "erase"
        guard let s = erasing ? session.eraserTarget : selected, current === s.page.document else { return }
        func showEraserTarget(_ path: CGPath, width: CGFloat, filled: Bool) {
            let ink = EditColorWell.vermilion
            if filled {
                cg.setFillColor(ink.withAlphaComponent(0.12).cgColor)
                cg.addPath(path)
                cg.fillPath()
            }
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            if width > 0 {
                cg.setStrokeColor(ink.withAlphaComponent(0.24).cgColor)
                cg.setLineWidth(width + 5)
                cg.addPath(path)
                cg.strokePath()
            }
            cg.setStrokeColor(ink.withAlphaComponent(0.9).cgColor)
            cg.setLineWidth(max(1.25, width))
            cg.addPath(path)
            cg.strokePath()
        }
        func drawVectorShape(
            _ note: PDFAnnotation, in box: CGRect, on page: PDFPage,
            endpoints: (CGPoint, CGPoint)?, veilOriginal: Bool
        ) {
            let type = note.type ?? ""
            let pageLw = max(0, note.border?.lineWidth ?? (type == "Line" || type == "Ink" ? 1.8 : 1.6))
            let viewLw = pageLw * pdf.scaleFactor
            var pageTransform = pageToView(page)
            func paintPath(_ cgPath: CGPath, filled: Bool) {
                guard let viewPath = cgPath.copy(using: &pageTransform) else { return }
                if erasing {
                    showEraserTarget(viewPath, width: viewLw, filled: filled && (note.interiorColor?.alphaComponent ?? 0) > 0)
                    return
                }
                if veilOriginal {
                    if filled, let fill = note.interiorColor, fill.alphaComponent > 0 {
                        cg.saveGState()
                        cg.setFillColor(NSColor.white.withAlphaComponent(0.52).cgColor)
                        cg.addPath(viewPath)
                        cg.fillPath()
                        cg.restoreGState()
                    }
                    cg.saveGState()
                    cg.setLineCap(.round)
                    cg.setLineJoin(.round)
                    cg.setLineWidth(viewLw + 2.0)
                    cg.setStrokeColor(NSColor.white.withAlphaComponent(0.66).cgColor)
                    cg.addPath(viewPath)
                    cg.strokePath()
                    cg.setStrokeColor(NSColor.secondaryLabelColor.withAlphaComponent(0.34).cgColor)
                    cg.setLineWidth(0.9)
                    cg.setLineDash(phase: 0, lengths: [3, 3])
                    cg.addPath(viewPath)
                    cg.strokePath()
                    cg.restoreGState()
                } else {
                    if filled, let fill = note.interiorColor, fill.alphaComponent > 0 {
                        cg.saveGState()
                        cg.setFillColor(fill.cgColor)
                        cg.addPath(viewPath)
                        cg.fillPath()
                        cg.restoreGState()
                    }
                    guard pageLw > 0 else { return }
                    cg.saveGState()
                    cg.setLineCap(.round)
                    cg.setLineJoin(.round)
                    cg.setLineWidth(viewLw)
                    cg.setStrokeColor(note.color.withAlphaComponent(0.96).cgColor)
                    cg.addPath(viewPath)
                    cg.strokePath()
                    cg.restoreGState()
                }
            }
            if type == "Square" || type == "Circle" {
                let inset = min(pageLw / 2, min(box.width, box.height) / 2)
                let strokeBox = box.insetBy(dx: inset, dy: inset)
                let path =
                    type == "Circle"
                    ? CGPath(ellipseIn: strokeBox, transform: nil) : CGPath(rect: strokeBox, transform: nil)
                paintPath(path, filled: true)
            } else if type == "Line" {
                let p1: CGPoint
                let p2: CGPoint
                if let endpoints {
                    p1 = endpoints.0
                    p2 = endpoints.1
                } else if abs(box.width - s.box.width) < 0.05 && abs(box.height - s.box.height) < 0.05 {
                    let dx = box.minX - s.box.minX
                    let dy = box.minY - s.box.minY
                    p1 = CGPoint(x: s.box.minX + note.startPoint.x + dx, y: s.box.minY + note.startPoint.y + dy)
                    p2 = CGPoint(x: s.box.minX + note.endPoint.x + dx, y: s.box.minY + note.endPoint.y + dy)
                } else {
                    let sx = s.box.width > 0.01 ? box.width / s.box.width : 1
                    let sy = s.box.height > 0.01 ? box.height / s.box.height : 1
                    p1 = CGPoint(x: box.minX + note.startPoint.x * sx, y: box.minY + note.startPoint.y * sy)
                    p2 = CGPoint(x: box.minX + note.endPoint.x * sx, y: box.minY + note.endPoint.y * sy)
                }
                let path = CGMutablePath()
                path.move(to: p1)
                path.addLine(to: p2)
                if note.endLineStyle != .none {
                    let ang = atan2(p2.y - p1.y, p2.x - p1.x)
                    let wing = max(6, pageLw * 4.5)
                    let spread: CGFloat = 0.52
                    path.move(to: p2)
                    path.addLine(
                        to: CGPoint(x: p2.x - wing * cos(ang - spread), y: p2.y - wing * sin(ang - spread)))
                    path.move(to: p2)
                    path.addLine(
                        to: CGPoint(x: p2.x - wing * cos(ang + spread), y: p2.y - wing * sin(ang + spread)))
                }
                paintPath(path, filled: false)
            } else if type == "Ink", let paths = note.paths {
                let inkPath = CGMutablePath()
                if abs(box.width - s.box.width) < 0.05 && abs(box.height - s.box.height) < 0.05 {
                    let t = CGAffineTransform(translationX: box.minX, y: box.minY)
                    for p in paths { inkPath.addPath(p.cgPath, transform: t) }
                } else {
                    let srcRect = paths.reduce(CGRect.null) { $0.union($1.bounds) }
                    if !srcRect.isNull {
                        let pad = min(ceil(pageLw / 2) + 1, min(box.width, box.height) / 4)
                        let dstInner = CGRect(
                            x: pad, y: pad, width: max(1, box.width - pad * 2),
                            height: max(1, box.height - pad * 2))
                        let sx = srcRect.width > 0.01 ? dstInner.width / srcRect.width : 1
                        let sy = srcRect.height > 0.01 ? dstInner.height / srcRect.height : 1
                        let tx =
                            box.minX
                            + (srcRect.width > 0.01
                                ? dstInner.minX - srcRect.minX * sx : dstInner.midX - srcRect.midX)
                        let ty =
                            box.minY
                            + (srcRect.height > 0.01
                                ? dstInner.minY - srcRect.minY * sy : dstInner.midY - srcRect.midY)
                        let t = CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: tx, ty: ty)
                        for p in paths { inkPath.addPath(p.cgPath, transform: t) }
                    }
                }
                paintPath(inkPath, filled: false)
            }
        }
        if erasing {
            if let note = s.note, ["Square", "Circle", "Line", "Ink"].contains(note.type ?? "") {
                drawVectorShape(note, in: s.box, on: s.page, endpoints: nil, veilOriginal: false)
            } else if let item = s.item, item.kind == 2, engine?.index == index(s.page),
                let vector = engine?.vector(item)
            {
                var transform = pageToView(s.page)
                if let path = vector.path.copy(using: &transform) {
                    showEraserTarget(path, width: vector.lineWidth * pdf.scaleFactor, filled: vector.fill != nil)
                }
            } else {
                let rect = pdf.convert(s.box, from: s.page).insetBy(dx: -2, dy: -2)
                let path = CGPath(roundedRect: rect, cornerWidth: 3, cornerHeight: 3, transform: nil)
                showEraserTarget(path, width: 0, filled: true)
            }
            return
        }
        let isSingleVectorShape =
            session.parts.count == 1
            && ["Square", "Circle", "Line", "Ink"].contains(s.note?.type ?? "")
        let isSingleLine = session.parts.count == 1 && s.note?.type == "Line"
        let activeLineDraft = session.lineEndpoint != nil ? session.lineDraft : nil
        let box: CGRect
        if let draft = activeLineDraft, let note = s.note {
            let pad: CGFloat = note.endLineStyle != .none ? 8 : 3
            box = CGRect(
                x: min(draft.start.x, draft.end.x), y: min(draft.start.y, draft.end.y),
                width: abs(draft.end.x - draft.start.x), height: abs(draft.end.y - draft.start.y)
            ).insetBy(dx: -pad, dy: -pad)
        } else {
            box = rubber ?? s.box
        }
        let rect = pdf.convert(box, from: s.page)
        if marquee {
            guard rubber != nil else { return }
            if let note = s.note {
                drawVectorShape(note, in: box, on: s.page, endpoints: session.lineDraft, veilOriginal: false)
            } else {
                cg.setStrokeColor(tint.cgColor)
                cg.setLineWidth(1.6 * pdf.scaleFactor)
                cg.stroke(rect)
            }
            return
        }
        if rubber != nil || activeLineDraft != nil {
            if isSingleVectorShape, let note = s.note {
                let origEndpoints =
                    note.type == "Line"
                    ? (
                        CGPoint(x: s.box.minX + note.startPoint.x, y: s.box.minY + note.startPoint.y),
                        CGPoint(x: s.box.minX + note.endPoint.x, y: s.box.minY + note.endPoint.y)
                    ) : nil
                drawVectorShape(note, in: s.box, on: s.page, endpoints: origEndpoints, veilOriginal: true)
                drawVectorShape(
                    note, in: box, on: s.page, endpoints: activeLineDraft, veilOriginal: false)
            } else if rubber != nil {
                ghost?.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.82)
            }
        }
        let media = pdf.convert(s.page.bounds(for: .cropBox), from: s.page)
        cg.setLineWidth(0.8)
        cg.setStrokeColor(NSColor.systemPink.withAlphaComponent(0.8).cgColor)
        if let x = session.guideX {
            let pt = pdf.convert(CGPoint(x: x, y: 0), from: s.page)
            if s.page.rotation % 180 == 0 {
                cg.strokeLineSegments(between: [
                    CGPoint(x: pt.x, y: media.minY), CGPoint(x: pt.x, y: media.maxY),
                ])
            } else {
                cg.strokeLineSegments(between: [
                    CGPoint(x: media.minX, y: pt.y), CGPoint(x: media.maxX, y: pt.y),
                ])
            }
        }
        if let y = session.guideY {
            let pt = pdf.convert(CGPoint(x: 0, y: y), from: s.page)
            if s.page.rotation % 180 == 0 {
                cg.strokeLineSegments(between: [
                    CGPoint(x: media.minX, y: pt.y), CGPoint(x: media.maxX, y: pt.y),
                ])
            } else {
                cg.strokeLineSegments(between: [
                    CGPoint(x: pt.x, y: media.minY), CGPoint(x: pt.x, y: media.maxY),
                ])
            }
        }
        cg.setStrokeColor(tint.cgColor)
        cg.setFillColor(tint.withAlphaComponent(0.075).cgColor)
        if isSingleLine, let note = s.note {
            let p1: CGPoint
            let p2: CGPoint
            if let activeLineDraft {
                p1 = activeLineDraft.start
                p2 = activeLineDraft.end
            } else {
                let dx = box.minX - s.box.minX
                let dy = box.minY - s.box.minY
                p1 = CGPoint(x: s.box.minX + note.startPoint.x + dx, y: s.box.minY + note.startPoint.y + dy)
                p2 = CGPoint(x: s.box.minX + note.endPoint.x + dx, y: s.box.minY + note.endPoint.y + dy)
            }
            for pt in [pdf.convert(p1, from: s.page), pdf.convert(p2, from: s.page)] {
                let handle = CGRect(x: pt.x - 4, y: pt.y - 4, width: 8, height: 8)
                cg.setFillColor(NSColor.white.cgColor)
                cg.fillEllipse(in: handle)
                cg.setLineWidth(1.5)
                cg.strokeEllipse(in: handle)
            }
            return
        }
        let sx = box.width / max(s.box.width, 0.01)
        let sy = box.height / max(s.box.height, 0.01)
        func viewPoint(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            pdf.convert(
                CGPoint(x: box.minX + (x - s.box.minX) * sx, y: box.minY + (y - s.box.minY) * sy), from: s.page)
        }
        let o = viewPoint(0, 0)
        let x = viewPoint(1, 0)
        let y = viewPoint(0, 1)
        var matrix = CGAffineTransform(a: x.x - o.x, b: x.y - o.y, c: y.x - o.x, d: y.y - o.y, tx: o.x, ty: o.y)
        let hasVector = session.parts.contains { $0.item?.kind == 2 && !$0.isParagraph }
        let isSingleParagraph = session.parts.count == 1 && s.isParagraph
        if let preview = session.paragraphWidthPreview {
            drawReflowPreview(preview.plan, on: s.page)
            cg.setFillColor(tint.withAlphaComponent(0.045).cgColor)
            cg.setStrokeColor((preview.plan.fits ? tint : amberInk).withAlphaComponent(0.75).cgColor)
            cg.setLineWidth(1.1)
            cg.fill(rect)
            cg.stroke(rect)
            return
        }
        if hasVector || (session.parts.count > 1 && !session.parts.allSatisfy(\.isParagraph)) {
            for part in session.parts.prefix(700) {
                if !part.isParagraph, let item = part.item, item.kind == 2, engine?.index == index(s.page),
                    let vector = engine?.vector(item), let curve = vector.path.copy(using: &matrix)
                {
                    cg.setLineWidth(session.parts.count > 1 ? 1 : 2)
                    cg.addPath(curve)
                    cg.strokePath()
                } else {
                    let origin = viewPoint(part.box.minX, part.box.minY)
                    let corner = viewPoint(part.box.maxX, part.box.maxY)
                    cg.fill(
                        CGRect(
                            x: origin.x, y: origin.y, width: corner.x - origin.x, height: corner.y - origin.y
                        ).standardized)
                }
            }
        } else if rubber == nil {
            cg.fill(rect)
        }
        cg.setLineWidth(1)
        cg.stroke(rect)
        if isSingleParagraph {
            if session.hasEdgeHandles(s, at: pdf.scaleFactor) {
                for x in [rect.minX, rect.maxX] {
                    let pill = CGRect(x: x - 2.5, y: rect.midY - 9, width: 5, height: 18)
                    cg.setFillColor(NSColor.white.cgColor)
                    cg.addPath(CGPath(roundedRect: pill, cornerWidth: 2, cornerHeight: 2, transform: nil))
                    cg.drawPath(using: .fillStroke)
                }
            }
            return
        }
        if session.hasEdgeHandles(s, at: pdf.scaleFactor) {
            for (index, point) in rect.editEdges.enumerated() {
                let horizontal = index.isMultiple(of: 2)
                let handle = CGRect(
                    x: point.x - (horizontal ? 5 : 2.5), y: point.y - (horizontal ? 2.5 : 5),
                    width: horizontal ? 10 : 5, height: horizontal ? 5 : 10)
                cg.setFillColor(NSColor.white.cgColor)
                cg.addPath(CGPath(roundedRect: handle, cornerWidth: 2, cornerHeight: 2, transform: nil))
                cg.drawPath(using: .fillStroke)
            }
        }
        let corners = rect.editCorners
        for (i, pt) in corners.enumerated() {
            if (rect.width < 13 || rect.height < 13) && i != 1 { continue }
            let handle = CGRect(x: pt.x - 3.5, y: pt.y - 3.5, width: 7, height: 7)
            cg.setFillColor(NSColor.white.cgColor)
            cg.fillEllipse(in: handle)
            cg.setLineWidth(1.35)
            cg.strokeEllipse(in: handle)
        }
    }
}
