import AppKit
import PDFKit

extension EditSession {
    private enum Change {
        case move([CGRect])
        case color(NSColor)
        case remove
    }

    private func invalidateAppearance(_ note: PDFAnnotation) {
        guard let type = note.type,
            ["Square", "Circle", "FreeText", "Line", "Ink", "Highlight", "Underline", "StrikeOut",
                "Squiggly", "Text"].contains(type)
        else {
            return
        }
        note.removeValue(forAnnotationKey: .appearanceDictionary)
        if type == "Square" || type == "Circle" {
            note.removeValue(forAnnotationKey: PDFAnnotationKey(rawValue: "/RD"))
        }
    }

    func commitNewAnnotation(_ note: PDFAnnotation, on page: PDFPage) {
        let r = reader
        let n = r.index(page)
        guard page.document === r.current, r.canChange(n, drawingOnly: true),
            let mark = PDFDrawing(note, page: n)
        else { return }
        let previous = r.revision
        page.addAnnotation(note)
        if r.marquee { r.clearSelection() }
        guard note.page === page else { return }
        r.drawing.append(mark)
        r.liveMarks.append(note)
        r.recordAnnotations(previous: previous, touched: [page])
        r.window?.makeFirstResponder(r.pdf)
        created(note, on: page)
    }

    // A standalone annotation doesn't change the page's content stream.
    // Remove the live object without cycling through PDFView.document.
    private func removeAnnotation(_ note: PDFAnnotation, from part: ObjectSelection) {
        let r = reader
        let page = part.page
        let n = r.index(page)
        guard r.canChange(n, drawingOnly: true), note.page === page,
            let index = page.annotations.firstIndex(where: { $0 === note })
        else { return }
        let previous = r.revision
        let pending = r.liveMarks.firstIndex { $0 === note }
        page.removeAnnotation(note)
        guard !page.annotations.contains(where: { $0 === note }) else { return }
        select([], refresh: false)
        remapGroups([part], [], on: n)
        if let pending {
            r.liveMarks.remove(at: pending)
            r.drawing.remove(at: pending)
            r.recordAnnotations(previous: previous, touched: [page])
        } else if !r.commitAnnotationsInPlace(previous: previous, touched: [page]) {
            let above = page.annotations.dropFirst(index)
            for other in above { page.removeAnnotation(other) }
            page.addAnnotation(note)
            for other in above { page.addAnnotation(other) }
            r.groups = previous.groups
            r.updateTools()
            r.objectTitle.stringValue = "擦除未完成，已保留原稿"
        }
    }

    func moveLine(toStart start: CGPoint, end: CGPoint) {
        let r = reader
        guard parts.count == 1, let s = r.selected, let src = s.note, src.type == "Line",
            s.page.document === r.current
        else { return }
        let n = r.index(s.page)
        guard r.canChange(n) else { return }
        let crop = s.page.bounds(for: .cropBox).insetBy(dx: -1, dy: -1)
        guard crop.contains(start) || crop.contains(end) else {
            r.objectTitle.stringValue = "请将对象保留在页面内"
            return
        }
        guard let idx = s.page.annotations.firstIndex(where: { $0 === src }),
            let doc = PDFDocument(data: r.bytes), let page = doc.page(at: n),
            page.annotations.indices.contains(idx), page.annotations[idx].type == "Line"
        else { return }
        let note = page.annotations[idx]
        let lw = note.border?.lineWidth ?? 1.8
        let hasArrow = note.endLineStyle != .none || note.startLineStyle != .none
        let pad = max(3, ceil(lw * (hasArrow ? 2.6 : 0.75)) + 2)
        let raw = CGRect(
            x: min(start.x, end.x), y: min(start.y, end.y),
            width: abs(end.x - start.x), height: abs(end.y - start.y))
        let bounds = raw.insetBy(dx: -pad, dy: -pad)
        invalidateAppearance(note)
        note.bounds = bounds
        note.startPoint = CGPoint(x: start.x - bounds.minX, y: start.y - bounds.minY)
        note.endPoint = CGPoint(x: end.x - bounds.minX, y: end.y - bounds.minY)
        guard let data = doc.dataRepresentation(), r.commit(data, page: n),
            let freshPage = r.current?.page(at: n)
        else { return }
        r.window?.makeFirstResponder(r.pdf)
        let candidate = freshPage.annotations.indices.contains(idx) ? freshPage.annotations[idx] : nil
        if let found = (candidate?.type == "Line" ? candidate : nil)
            ?? freshPage.annotations.last(where: {
                $0.type == "Line" && abs($0.bounds.midX - bounds.midX) < 4
                    && abs($0.bounds.midY - bounds.midY) < 4
            })
        {
            select([ObjectSelection(page: freshPage, item: nil, note: found, box: found.bounds)])
        }
    }

    // A group is one transaction, including selections that combine authored
    // PDF content and PDFKit annotations. Work against detached copies until
    // the entire operation has succeeded.
    private func apply(_ change: Change) {
        flushNudge()
        let r = reader
        let before = parts
        guard let s = r.selected, !before.isEmpty, draft == nil, s.page.document === r.current else { return }
        if case .remove = change, before.count == 1, let note = s.note {
            removeAnnotation(note, from: s)
            return
        }
        let n = r.index(s.page)
        guard r.canChange(n), let engine = r.pageEngine(n) else { return }
        let targets: [CGRect]
        switch change {
        case .move(let boxes): targets = boxes
        default: targets = before.map(\.box)
        }
        guard targets.count == before.count,
            targets.allSatisfy({ rect in
                !rect.isInfinite && !rect.isNull
                    && s.page.bounds(for: .cropBox).intersects(rect.insetBy(dx: -1, dy: -1))
            })
        else {
            r.objectTitle.stringValue = "请将对象保留在页面内"
            return
        }

        func fail() {
            r.engine = nil
            r.objectTitle.stringValue = "操作未完成，已保留原稿"
            NSSound.beep()
        }

        var data = r.bytes
        var linkMoves = [(from: CGRect, to: CGRect)]()
        if !items.isEmpty {
            // Collect unique underlying object IDs in reverse paint order so removals stay valid.
            var entries = [(item: PDFObjects.Item, target: CGRect, dx: CGFloat, dy: CGFloat, rigid: Bool)]()
            var seenIDs = Set<Int32>()
            for (i, part) in before.enumerated() {
                if part.isParagraph {
                    let target = targets[i]
                    let dx = target.minX - part.box.minX
                    let dy = target.minY - part.box.minY
                    let rigid = abs(target.width - part.box.width) < 0.05
                        && abs(target.height - part.box.height) < 0.05
                    if case .move = change, part.box != target { linkMoves.append((part.box, target)) }
                    let sx = part.box.width > 0.01 ? target.width / part.box.width : 1
                    let sy = part.box.height > 0.01 ? target.height / part.box.height : 1
                    for item in part.allItems where seenIDs.insert(item.id).inserted {
                        let mapped = CGRect(
                            x: target.minX + (item.rect.minX - part.box.minX) * sx,
                            y: target.minY + (item.rect.minY - part.box.minY) * sy,
                            width: item.rect.width * sx, height: item.rect.height * sy)
                        entries.append((item, mapped, dx, dy, rigid))
                    }
                } else if let item = part.item, seenIDs.insert(item.id).inserted {
                    let target = targets[i]
                    let dx = target.minX - part.box.minX
                    let dy = target.minY - part.box.minY
                    let rigid = abs(target.width - part.box.width) < 0.05
                        && abs(target.height - part.box.height) < 0.05
                    entries.append((item, target, dx, dy, rigid))
                }
            }
            // A group resize must not merge its text into an unrelated paragraph.
            // Graphic overlaps and existing text overlaps remain permissible.
            if case .move = change, before.count > 1, before.contains(where: \.isParagraph) {
                let area = targets.reduce(CGRect.null) { $0.union($1) }
                let outside = r.objects.filter { $0.kind == 1 && !seenIDs.contains($0.id) && area.intersects($0.rect) }
                for entry in entries where !entry.rigid && entry.item.kind == 1 {
                    let box = entry.target.insetBy(dx: 0.75, dy: 0.75)
                    if !box.isEmpty && outside.contains(where: {
                        box.intersects($0.rect) && !entry.item.rect.intersects($0.rect)
                    }) {
                        r.objectTitle.stringValue = "缩放后会覆盖其他文字，请调整位置"
                        return
                    }
                }
            }
            entries.sort { $0.item.id > $1.item.id }
            for entry in entries {
                let success: Bool
                switch change {
                case .move:
                    success =
                        entry.rigid
                        ? engine.translate(entry.item, dx: entry.dx, dy: entry.dy)
                        : engine.transform(entry.item, to: entry.target)
                case .color(let c): success = engine.color(entry.item, c)
                case .remove: success = engine.remove(entry.item)
                }
                guard success else {
                    fail()
                    return
                }
            }
            guard engine.updateLinks(on: s.page, moves: linkMoves), let modified = engine.result() else {
                fail()
                return
            }
            data = modified
        }

        if before.contains(where: { $0.note != nil }) {
            guard let doc = PDFDocument(data: data), let page = doc.page(at: n) else {
                fail()
                return
            }
            let original = s.page.annotations
            let notes = page.annotations
            for (i, part) in before.enumerated() {
                guard let src = part.note else { continue }
                guard let idx = original.firstIndex(where: { $0 === src }), notes.indices.contains(idx),
                    notes[idx].type == src.type
                else {
                    fail()
                    return
                }
                let matched: Bool
                if src.type == "Line" {
                    let s1 = CGPoint(x: src.bounds.minX + src.startPoint.x, y: src.bounds.minY + src.startPoint.y)
                    let e1 = CGPoint(x: src.bounds.minX + src.endPoint.x, y: src.bounds.minY + src.endPoint.y)
                    let s2 = CGPoint(
                        x: notes[idx].bounds.minX + notes[idx].startPoint.x,
                        y: notes[idx].bounds.minY + notes[idx].startPoint.y)
                    let e2 = CGPoint(
                        x: notes[idx].bounds.minX + notes[idx].endPoint.x,
                        y: notes[idx].bounds.minY + notes[idx].endPoint.y)
                    matched = hypot(s1.x - s2.x, s1.y - s2.y) < 0.8 && hypot(e1.x - e2.x, e1.y - e2.y) < 0.8
                } else {
                    matched =
                        abs(notes[idx].bounds.midX - src.bounds.midX) < 0.5
                        && abs(notes[idx].bounds.midY - src.bounds.midY) < 0.5
                }
                guard matched else {
                    fail()
                    return
                }
                let note = notes[idx]
                switch change {
                case .move:
                    invalidateAppearance(note)
                    let target = targets[i]
                    if note.type == "FreeText", let f = note.font, part.box.width > 0.1,
                        part.box.height > 0.1
                    {
                        let sx = target.width / part.box.width
                        let sy = target.height / part.box.height
                        if abs(sx - sy) <= 0.05 && abs(sy - 1) > 0.005 {
                            note.font = NSFontManager.shared.convert(
                                f, toSize: max(3, min(512, f.pointSize * sy)))
                        }
                    } else if note.type == "Line",
                        abs(target.width - part.box.width) > 0.05
                            || abs(target.height - part.box.height) > 0.05
                    {
                        let sp = note.startPoint
                        let ep = note.endPoint
                        let p1 = CGPoint(
                            x: target.minX
                                + (part.box.width > 0.01
                                    ? sp.x / part.box.width * target.width : target.width / 2),
                            y: target.minY
                                + (part.box.height > 0.01
                                    ? sp.y / part.box.height * target.height : target.height / 2))
                        let p2 = CGPoint(
                            x: target.minX
                                + (part.box.width > 0.01
                                    ? ep.x / part.box.width * target.width : target.width / 2),
                            y: target.minY
                                + (part.box.height > 0.01
                                    ? ep.y / part.box.height * target.height : target.height / 2))
                        note.startPoint = CGPoint(x: p1.x - target.minX, y: p1.y - target.minY)
                        note.endPoint = CGPoint(x: p2.x - target.minX, y: p2.y - target.minY)
                    } else if note.type == "Ink",
                        abs(target.width - part.box.width) > 0.05
                            || abs(target.height - part.box.height) > 0.05
                    {
                        let oldPaths = note.paths ?? []
                        let srcRect = oldPaths.reduce(CGRect.null) { $0.union($1.bounds) }
                        if !srcRect.isNull {
                            let pad = min(
                                ceil((note.border?.lineWidth ?? 1.8) / 2) + 1,
                                min(target.width, target.height) / 4)
                            let dstInner = CGRect(
                                x: pad, y: pad, width: max(1, target.width - pad * 2),
                                height: max(1, target.height - pad * 2))
                            let sx = srcRect.width > 0.01 ? dstInner.width / srcRect.width : 1
                            let sy = srcRect.height > 0.01 ? dstInner.height / srcRect.height : 1
                            let tx =
                                srcRect.width > 0.01
                                ? dstInner.minX - srcRect.minX * sx : dstInner.midX - srcRect.midX
                            let ty =
                                srcRect.height > 0.01
                                ? dstInner.minY - srcRect.minY * sy : dstInner.midY - srcRect.midY
                            var xform = AffineTransform()
                            xform.translate(x: tx, y: ty)
                            xform.scale(x: sx, y: sy)
                            for p in oldPaths { note.remove(p) }
                            for p in oldPaths {
                                if let copy = p.copy() as? NSBezierPath {
                                    copy.transform(using: xform)
                                    note.add(copy)
                                }
                            }
                        }
                    } else if let quads = note.quadrilateralPoints, !quads.isEmpty,
                        part.box.width > 0.1, part.box.height > 0.1,
                        abs(target.width - part.box.width) > 0.05
                            || abs(target.height - part.box.height) > 0.05
                    {
                        let sx = target.width / part.box.width
                        let sy = target.height / part.box.height
                        note.quadrilateralPoints = quads.map {
                            let pt = $0.pointValue
                            return NSValue(point: CGPoint(x: pt.x * sx, y: pt.y * sy))
                        }
                    }
                    note.bounds = target
                case .color(let color):
                    invalidateAppearance(note)
                    if note.type == "FreeText" { note.fontColor = color } else { note.color = color }
                case .remove: page.removeAnnotation(note)
                }
            }
            guard let updated = doc.dataRepresentation() else {
                fail()
                return
            }
            data = updated
        }
        let focus = r.tool == "erase" ? r.number : n
        guard r.commit(data, page: focus), let page = r.current?.page(at: n) else { return }
        r.window?.makeFirstResponder(r.pdf)
        if case .remove = change {
            remapGroups(before, [], on: n)
            return
        }
        guard r.pageEngine(n) != nil else { return }
        // PDFium may regenerate a content stream in a different order. Use
        // both identity and geometry when restoring the live selection.
        var refreshed = [ObjectSelection]()
        var seen = Set<Int32>()
        var seenNotes = Set<ObjectIdentifier>()
        let available = Dictionary(uniqueKeysWithValues: r.objects.map { ($0.id, $0) })
        let notes = page.annotations
        let freshLayout = before.contains(where: \.isParagraph) ? pageLayout(for: page, forceRefresh: true) : nil
        for (i, old) in before.enumerated() {
            let box = targets[i]
            let isLine = old.note?.type == "Line"
            let midTol: CGFloat = isLine ? 3 : 1.5
            let sizeTol: CGFloat = isLine ? 6 : 2.5
            func matches(_ b: CGRect) -> Bool {
                abs(b.midX - box.midX) < midTol && abs(b.midY - box.midY) < midTol
                    && abs(b.width - box.width) < sizeTol && abs(b.height - box.height) < sizeTol
            }
            if old.isParagraph, let layout = freshLayout,
                let found = layout.blocks.first(where: { $0.isTextEditable && matches($0.bounds) })
                    ?? layout.blocks.first(where: {
                        $0.isTextEditable && abs($0.bounds.midX - box.midX) < 8
                            && abs($0.bounds.midY - box.midY) < 8
                    })
            {
                refreshed.append(
                    ObjectSelection(
                        page: page, item: found.allItems.first, runs: found.allItems,
                        blockID: found.id, note: nil, box: found.bounds))
            } else if let item = old.item {
                func fits(_ candidate: PDFObjects.Item) -> Bool {
                    candidate.kind == item.kind && !seen.contains(candidate.id) && matches(candidate.rect)
                }
                let exact = available[item.id].flatMap { fits($0) ? $0 : nil }
                if let found = exact ?? r.objects.first(where: fits) {
                    seen.insert(found.id)
                    refreshed.append(ObjectSelection(page: page, item: found, note: nil, box: found.rect))
                }
            } else if let src = old.note,
                let found = notes.last(where: {
                    $0.type == src.type && !seenNotes.contains(ObjectIdentifier($0)) && matches($0.bounds)
                })
            {
                seenNotes.insert(ObjectIdentifier(found))
                refreshed.append(ObjectSelection(page: page, item: nil, note: found, box: found.bounds))
            }
        }
        if refreshed.count == before.count {
            remapGroups(before, refreshed, on: n)
            select(refreshed)
        }
    }

    func move(to box: CGRect) {
        guard let src = reader.selected?.box else { return }
        if reader.marquee, let part = parts.first, let note = part.note {
            guard !box.isNull, !box.isInfinite, part.page.bounds(for: .cropBox).intersects(box) else {
                reader.clearSelection()
                return
            }
            note.bounds = box
            commitNewAnnotation(note, on: part.page)
            return
        }
        guard parts.count > 1 else {
            apply(.move([box]))
            return
        }
        let sx = box.width / max(0.001, src.width)
        let sy = box.height / max(0.001, src.height)
        apply(
            .move(
                parts.map {
                    let rect = $0.box
                    return CGRect(
                        x: box.minX + (rect.minX - src.minX) * sx,
                        y: box.minY + (rect.minY - src.minY) * sy,
                        width: rect.width * sx, height: rect.height * sy)
                }))
    }

    func align(_ operation: Int) {
        guard let bounds = reader.selected?.box, parts.count > 1 else { return }
        var targets = parts.map(\.box)
        if operation < 6 {
            for (i, box) in targets.enumerated() {
                switch operation {
                case 0: targets[i].origin.x += bounds.minX - box.minX
                case 1: targets[i].origin.x += bounds.midX - box.midX
                case 2: targets[i].origin.x += bounds.maxX - box.maxX
                case 3: targets[i].origin.y += bounds.maxY - box.maxY
                case 4: targets[i].origin.y += bounds.midY - box.midY
                case 5: targets[i].origin.y += bounds.minY - box.minY
                default: return
                }
            }
        } else if parts.count > 2 {
            let alongX = operation == 6
            let indices = targets.indices.sorted { a, b in
                alongX ? targets[a].midX < targets[b].midX : targets[a].midY < targets[b].midY
            }
            let total = targets.reduce(CGFloat(0)) { n, rect in n + (alongX ? rect.width : rect.height) }
            let gap = ((alongX ? bounds.width : bounds.height) - total) / CGFloat(parts.count - 1)
            var cursor = alongX ? bounds.minX : bounds.minY
            for i in indices {
                if alongX {
                    targets[i].origin.x = cursor
                    cursor += targets[i].width + gap
                } else {
                    targets[i].origin.y = cursor
                    cursor += targets[i].height + gap
                }
            }
        }
        if targets != parts.map(\.box) { apply(.move(targets)) }
    }

    func removeParts() { apply(.remove) }
    func chooseColor(_ color: NSColor) {
        if let d = draft {
            if d.view.isRichText, d.view.selectedRange().length > 0 {
                d.view.textStorage?.addAttribute(.foregroundColor, value: color, range: d.view.selectedRange())
                d.stylesEdited = true
                d.restoredChanges = true
                positionLocalFormatBar()
            } else {
                d.color = color
                d.view.textColor = color
            }
            reader.changed?()
            reader.window?.makeFirstResponder(d.view)
        } else if parts.isEmpty {
            if reader.tool == "text" {
                textColor = color

            } else {
                shapeColor = color
            }
        } else {
            apply(.color(color))
        }
    }
}
