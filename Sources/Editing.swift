import AppKit
import PDFKit
import UniformTypeIdentifiers

extension Reader {
    func canChange(_ n: Int, drawingOnly: Bool = false) -> Bool {
        if preview {
            alert("请先导出PDF副本", "编译产生的预览会随源码更新。导出后即可独立编辑。")
            return false
        }
        if !drawingOnly {
            do { try mergeDrawings() } catch {
                pretty(error)
                return false
            }
        }
        guard permission, let e = pageEngine(n), e.editable else {
            alert("当前文档以只读方式打开", "签名、加密或受限制的文档保留原样。")
            return false
        }
        return true
    }
    func pageEngine(_ n: Int) -> PDFObjects? {
        if engine?.index != n {
            if let previous = engine { engine = previous.anotherPage(n) } else { engine = PDFObjects(bytes, n) }
            objects = engine?.items() ?? []
        }
        return engine
    }
    var revision: Revision { Revision(self) }
    func boundUndo(memoryLimit: Int = 120_000_000, diskLimit: Int = 640_000_000) {
        func evict() {
            if history.count >= future.count {
                history.removeFirst()
            } else {
                future.removeFirst()
            }
        }
        while history.count + future.count > 40 { evict() }
        while history.count + future.count > 0 {
            var seen = Set<UUID>()
            var memory = 0, disk = 0
            var cold = [(UndoStorage,Int)]()
            for rev in history + future {
                memory += rev.marks.count * 256
                guard seen.insert(rev.baseID).inserted else { continue }
                let footprint = rev.storage.footprint
                if footprint.onDisk { disk += footprint.size }
                else if rev.baseID != drawing.baseID {
                    memory += footprint.size
                    cold.append((rev.storage,footprint.size))
                }
            }
            if memory + disk <= memoryLimit + diskLimit {
                for (store,size) in cold where memory > memoryLimit && disk + size <= diskLimit {
                    if store.moveToDisk(onFailure: { [weak self] in
                        self?.boundUndo(memoryLimit: memoryLimit, diskLimit: diskLimit)
                    }) {
                        memory -= size
                        disk += size
                    }
                }
            }
            if (memory <= memoryLimit && disk <= diskLimit) || history.count + future.count == 1 { return }
            evict()
        }
    }
    func undo(_ redo: Bool = false) {
        if annotationPopover.isShown { annotationPopover.close() }
        editSession.cancelPolygon()
        if editing { editSession.flushNudge() }
        if editing, let t = editSession.editor {
            if redo { t.undoManager?.redo() } else { t.undoManager?.undo() }
            return
        }
        guard let to = redo ? future.last : history.last else {
            NSSound.beep()
            return
        }
        let old = revision
        // Manual paragraph boundaries change only the edit model. Keep the page,
        // scroll position and saved-document identity intact on undo and redo.
        let layoutOnly = to.identity == identity
        let touched = layoutOnly ? nil : restoreDrawing(to)
        if layoutOnly {
            clearSelection()
        } else if touched == nil {
            guard let restored = to.data,
                install(restored, page: to.page, keep: true, marks: to.marks, baseID: to.baseID)
            else {
                NSSound.beep()
                return
            }
        }
        if redo {
            future.removeLast()
            history.append(old)
        } else {
            history.removeLast()
            future.append(old)
        }
        if old.baseID != drawing.baseID { old.compress() }
        boundUndo()
        identity = to.identity
        groups = to.groups
        paragraphBreaks = to.paragraphBreaks
        editSession.clearLayoutCache()
        pageKeys = to.pageKeys
        for panel in panels {
            if let box = to.clips[panel.panelID] { panel.clip = Clipping(page: panel.clip.page, rect: box) }
        }
        if let touched { redrawAnnotations(on: [touched]) } else { refreshClippings() }
        organizer?.reload(selecting: IndexSet(integer: to.page))
        if pageOrder != to.pageOrder {
            pageOrder = to.pageOrder
            bookmarks = to.bookmarks
            pins.restore(to.pins, in: self)
            if nav?.mode == .bookmarks { nav?.show(.bookmarks) }
            persistBookmarks()
            pinsChanged?()
            trail.reset()
        }
        changed?()
        updateTools()
    }
    @discardableResult func commit(_ data: Data?, page n: Int? = nil, order: [Int?]? = nil) -> Bool {
        let old = revision
        guard let data, install(data, page: n ?? old.page, keep: true) else {
            if let data = old.data { _ = install(data, page: old.page, keep: true) }
            alert("本次编辑未能保存到文档", "已还原至上一步。")
            return false
        }
        history.append(old)
        old.compress()
        future = []
        boundUndo()
        identity = UUID()
        if let order {
            pageKeys = order.map { source in source.map { old.pageKeys[$0] } ?? UUID() }
            pageOrder = UUID()
        }
        refreshClippings()
        changed?()
        updateTools()
        return true
    }
    func objectChange(_ n: Int, _ op: (PDFObjects) -> Bool) {
        guard canChange(n), let e = pageEngine(n), op(e) else {
            engine = nil
            return
        }
        _ = commit(e.result(), page: n)
    }
    @discardableResult
    func commitAnnotationsInPlace(previous: Revision, touched: [PDFPage]) -> Bool {
        guard let updated = current?.dataRepresentation() else { return false }
        drawing = DrawingSnapshot(base: updated)
        engine = nil
        objects = []
        recordAnnotations(previous: previous, touched: touched)
        return true
    }

    func recordAnnotations(previous: Revision, touched: [PDFPage]) {
        history.append(previous)
        if previous.baseID != drawing.baseID { previous.compress() }
        future = []
        boundUndo()
        identity = UUID()
        redrawAnnotations(on: touched)
        changed?()
        updateTools()
    }

    private func redrawAnnotations(on touched: [PDFPage]) {
        var seen = Set<ObjectIdentifier>()
        for p in touched where seen.insert(ObjectIdentifier(p)).inserted {
            pdf.annotationsChanged(on: p)
            let rect = pdf.convert(p.bounds(for: pdf.displayBox), from: p)
            if !rect.isNull && !rect.isInfinite { pdf.setNeedsDisplay(rect) }
        }
        nav?.reloadNotes()
        if !panels.isEmpty { refreshClippings(on: Set(touched.map { index($0) })) }
    }
    func editAnnotation(_ mark: PDFAnnotation, on page: PDFPage) {
        guard permission, !editing, !cropMode, window != nil, page.document === current,
            AnnotationPalette.isEditableType(mark.type)
        else { return }
        if annotationPopover.isShown { annotationPopover.close() }
        editingAnnotation = mark
        let editorVC = AnnotationEditorPopover(mark)
        editorVC.onDraft = { [weak self] in self?.changed?() }
        editorVC.onUpdate = { [weak self, weak mark, weak page] color, subtype, contents in
            guard let self, let target = self.editingAnnotation ?? mark, let page else { return }
            self.updateAnnotation(target, on: page, color: color, subtype: subtype, contents: contents)
        }
        editorVC.onDelete = { [weak self, weak mark, weak page] in
            guard let self, let target = self.editingAnnotation ?? mark, let page else { return }
            self.deleteAnnotation(target, on: page)
        }
        editorVC.onClose = { [weak self] in
            self?.annotationPopover.close()
        }
        annotationPopover.contentViewController = editorVC
        annotationPopover.contentSize = editorVC.view.frame.size
        let viewRect = pdf.convert(mark.bounds, from: page)
        if !viewRect.intersects(pdf.bounds) {
            scrollTo(page: page, rect: mark.bounds, flash: false, recordTrail: false)
        }
        let anchor = pdf.convert(mark.bounds, from: page).intersection(pdf.bounds)
        guard !anchor.isEmpty else { return }
        let isNote = (mark.type ?? "").replacingOccurrences(of: "/", with: "") == "Text"
        let edge: NSRectEdge =
            isNote && anchor.maxX > pdf.bounds.width * 0.72
            ? .minX : (anchor.minY > pdf.bounds.height * 0.35 ? .minY : .maxY)
        annotationPopover.show(relativeTo: anchor, of: pdf, preferredEdge: edge)
        if isNote { editorVC.focusNote() }
    }
    func updateAnnotation(
        _ mark: PDFAnnotation, on page: PDFPage, color: NSColor, subtype: PDFAnnotationSubtype,
        contents: String
    ) {
        guard page.document === current, canChange(index(page)) else { return }
        let old = revision
        let rawType = (mark.type ?? "").replacingOccurrences(of: "/", with: "")
        let targetType = subtype.rawValue.replacingOccurrences(of: "/", with: "")
        if AnnotationPalette.isMarkupType(rawType), targetType != rawType {
            let replacement = PDFAnnotation(bounds: mark.bounds, forType: subtype, withProperties: nil)
            replacement.quadrilateralPoints = mark.quadrilateralPoints
            replacement.color = color
            replacement.contents = contents
            replacement.modificationDate = Date()
            page.removeAnnotation(mark)
            page.addAnnotation(replacement)
            editingAnnotation = replacement
            _ = commitAnnotationsInPlace(previous: old, touched: [page])
            return
        }
        mark.removeValue(forAnnotationKey: .appearanceDictionary)
        mark.color = color
        mark.contents = contents
        mark.modificationDate = Date()
        _ = commitAnnotationsInPlace(previous: old, touched: [page])
    }
    func deleteAnnotation(_ mark: PDFAnnotation, on page: PDFPage) {
        guard page.document === current, canChange(index(page)) else { return }
        let old = revision
        if editingAnnotation === mark { editingAnnotation = nil }
        page.removeAnnotation(mark)
        _ = commitAnnotationsInPlace(previous: old, touched: [page])
    }
    func comment() {
        guard let selection = pdf.currentSelection, let p = selection.pages.first,
            p.document === current, canChange(index(p))
        else {
            return
        }
        let old = revision
        let box = selection.bounds(for: p)
        let paper = p.bounds(for: .cropBox)
        let size: CGFloat = 14
        let preferredX = max(box.maxX + 6, paper.maxX - 24)
        let x = min(paper.maxX - size - 4, preferredX)
        let y = max(paper.minY + 4, min(paper.maxY - size - 4, box.maxY - size))
        let mark = ClioNoteAnnotation(
            bounds: CGRect(x: x, y: y, width: size, height: size), forType: .text, withProperties: nil)
        mark.color = AnnotationPalette.defaultColor(for: .text)
        mark.contents = ""
        mark.popup = nil
        mark.modificationDate = Date()
        p.addAnnotation(mark)
        clearPDFSelection()
        if commitAnnotationsInPlace(previous: old, touched: [p]) {
            editAnnotation(mark, on: p)
        }
    }
    func highlight(_ kind: PDFAnnotationSubtype = .highlight, color: NSColor? = nil) {
        guard let selection = pdf.currentSelection, canChange(number) else { return }
        let old = revision
        let chosenColor = color ?? AnnotationPalette.defaultColor(for: kind)
        var byPage = [(PDFPage, [CGRect])]()
        var pageOrderMap = [ObjectIdentifier: Int]()
        for line in selection.selectionsByLine() {
            for page in line.pages {
                let r = line.bounds(for: page)
                guard !r.isEmpty && !r.isInfinite else { continue }
                let id = ObjectIdentifier(page)
                if let idx = pageOrderMap[id] {
                    byPage[idx].1.append(r)
                } else {
                    pageOrderMap[id] = byPage.count
                    byPage.append((page, [r]))
                }
            }
        }
        var touched = [PDFPage]()
        for (page, rects) in byPage {
            guard !rects.isEmpty else { continue }
            let union = rects.dropFirst().reduce(rects[0]) { $0.union($1) }
            let a = PDFAnnotation(bounds: union, forType: kind, withProperties: nil)
            a.color = chosenColor
            a.modificationDate = Date()
            var quads = [NSValue]()
            for r in rects {
                let minX = r.minX - union.minX
                let maxX = r.maxX - union.minX
                let minY = r.minY - union.minY
                let maxY = r.maxY - union.minY
                quads += [
                    NSValue(point: CGPoint(x: minX, y: maxY)),
                    NSValue(point: CGPoint(x: maxX, y: maxY)),
                    NSValue(point: CGPoint(x: minX, y: minY)),
                    NSValue(point: CGPoint(x: maxX, y: minY)),
                ]
            }
            a.quadrilateralPoints = quads
            page.addAnnotation(a)
            touched.append(page)
        }
        clearPDFSelection()
        if !touched.isEmpty { _ = commitAnnotationsInPlace(previous: old, touched: touched) }
    }
    func toggleEditing() {
        if organizer != nil { closeOrganizer() }
        if annotationPopover.isShown { annotationPopover.close() }
        guard commitInlineIfNeeded(), editing || canChange(number, drawingOnly: true) else { return }
        if cropMode { beginCrop() }
        editing.toggle()
        eraseFrame = nil
        endHover()
        clearPDFSelection()
        toolbar.isHidden = !editing
        editFooter.isHidden = !editing
        editSession.lastMark = nil
        window?.invalidateCursorRects(for: pdf)
        tool = "select"
        editSession.cancelPolygon()
        editSession.hoveredBlock = nil
        editSession.hideLocalFormatBar()
        editSession.clearLayoutCache()
        clearSelection()
        pdf.updateTrackingAreas()
        if !editing {
            editSession.bubble?.removeFromSuperview()
            editSession.bubble = nil
            engine = nil
            objects = []
        }
        window?.makeFirstResponder(pdf)
        refresh?()
    }
    func deleteObject() {
        editSession.flushNudge()
        if editSession.popPolygonVertex() { return }
        editSession.removeParts()
    }
    @objc func changeColor() {
        editSession.flushNudge()
        editSession.chooseColor(palette.color)
    }
    func rewrite() {
        if editSession.finishPolygon() { return }
        guard let s = selected, canChange(index(s.page)) else { return }
        if editSession.parts.count == 1, let item = s.item, item.kind == 3 {
            image(s.page, s.box.origin, replace: item)
        } else {
            editSession.beginText()
        }
    }
    @discardableResult
    func commitInlineIfNeeded(finishPolygon: Bool = true) -> Bool {
        if annotationPopover.isShown { annotationPopover.close() }
        if !editing { return true }
        editSession.flushNudge()
        if finishPolygon && !editSession.polygonPoints.isEmpty {
            if editSession.polygonPoints.count >= 3 {
                _ = editSession.finishPolygon()
            } else {
                editSession.cancelPolygon()
            }
        }
        return editSession.commitText()
    }
    func replaceText(_ item: PDFObjects.Item, on page: PDFPage, with new: String) {
        choose(page, item, nil, item.rect)
        editSession.beginText(asParagraph: false)
        editSession.editor?.string = new
        commitInlineIfNeeded()
    }
    func image(_ p: PDFPage, _ point: CGPoint, replace: PDFObjects.Item? = nil) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let file = panel.url, let photo = NSImage(contentsOf: file),
            let cg = photo.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return }
        let area = p.bounds(for: .cropBox)
        let factor = min(190 / CGFloat(cg.width), area.height * 0.45 / CGFloat(cg.height))
        let w = CGFloat(cg.width) * factor
        let h = CGFloat(cg.height) * factor
        let box =
            replace?.rect
            ?? CGRect(x: min(area.maxX - w, point.x), y: max(area.minY, point.y - h), width: w, height: h)
        objectChange(index(p)) { e in
            if let old = replace, !e.remove(old) { return false }
            return e.insert(cg, at: box)
        }
    }
}
