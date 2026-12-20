import AppKit
import PDFKit

struct Paper {
    static let a4 = CGSize(width: 210 * 72 / 25.4, height: 297 * 72 / 25.4)
    let crop: CGRect
    let sideways: Bool
    init(_ page: PDFPage) {
        crop =
            page.pageRef.map { $0.getBoxRect(.cropBox).intersection($0.getBoxRect(.mediaBox)) }
            ?? page.bounds(for: .cropBox)
        sideways = page.rotation % 180 != 0
    }
    var size: CGSize { orient(crop.size) }
    func orient(_ s: CGSize) -> CGSize { sideways ? CGSize(width: s.height, height: s.width) : s }
    static func label(_ size: CGSize) -> String {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
            size.width < 1e12, size.height < 1e12
        else { return "尺寸未知" }
        let w = Int((size.width * 25.4 / 72).rounded())
        let h = Int((size.height * 25.4 / 72).rounded())
        return "\(w) × \(h) mm"
    }
    static func matches(_ a: CGSize, _ b: CGSize, tolerance: CGFloat = 0.12) -> Bool {
        abs(a.width - b.width) < tolerance && abs(a.height - b.height) < tolerance
    }
    static func common(_ list: [CGSize]) -> (size: CGSize, count: Int)? {
        var variants = [(size: CGSize, count: Int)]()
        for s in list {
            if let i = variants.firstIndex(where: { matches($0.size, s, tolerance: 1) }) {
                variants[i].count += 1
            } else {
                variants.append((s, 1))
            }
        }
        let sorted = variants.sorted { $0.count > $1.count }
        guard let first = sorted.first, first.count > (sorted.dropFirst().first?.count ?? 0) else { return nil }
        return first
    }
    func fit(to displayed: CGSize) -> CGAffineTransform {
        let page = orient(displayed)
        let factor = min(page.width / crop.width, page.height / crop.height)
        return CGAffineTransform(
            a: factor, b: 0, c: 0, d: factor, tx: page.width / 2 - factor * crop.midX,
            ty: page.height / 2 - factor * crop.midY)
    }
}

extension PDFObjects {
    // Wrap the existing content stream in a transform. Do not rasterize
    // the page or regenerate the stream from individual text objects.
    func resize(_ paper: Paper, to target: CGSize) -> Bool {
        guard editable, !paper.crop.isEmpty else { return false }
        let t = paper.fit(to: target)
        let canvas = paper.orient(target)
        let w = Float(canvas.width)
        let h = Float(canvas.height)
        let rect = paper.crop.applying(t)
        var m = ClioMatrix(a: Float(t.a), b: 0, c: 0, d: Float(t.d), e: Float(t.tx), f: Float(t.ty))
        var clip = ClioBounds(
            left: Float(rect.minX), top: Float(rect.maxY), right: Float(rect.maxX), bottom: Float(rect.minY))
        guard m.a.isFinite, m.a > 0, m.e.isFinite, m.f.isFinite, w.isFinite, h.isFinite else { return false }
        if FPDFPage_TransFormWithClip(page, &m, &clip) == 0 && FPDFPage_CountObjects(page) > 0 { return false }
        FPDFPage_TransformAnnots(page, t.a, 0, 0, t.d, t.tx, t.ty)
        FPDFPage_SetMediaBox(page, 0, 0, w, h)
        FPDFPage_SetCropBox(page, 0, 0, w, h)
        FPDFPage_SetTrimBox(page, 0, 0, w, h)
        FPDFPage_SetBleedBox(page, 0, 0, w, h)
        FPDFPage_SetArtBox(page, 0, 0, w, h)
        return true
    }
}

// The annotation rectangle moves with the page. PDFKit exposes the points
// inside that rectangle in local coordinates, so only the scale applies.
private func resizeMark(_ note: PDFAnnotation, from original: PDFAnnotation, scale: CGFloat) -> Bool {
    let local = CGAffineTransform(scaleX: scale, y: scale)
    switch original.type {
    case "Line":
        note.startPoint = original.startPoint.applying(local)
        note.endPoint = original.endPoint.applying(local)
    case "Ink":
        guard let paths = original.paths, !paths.isEmpty else { return false }
        for path in note.paths ?? [] { note.remove(path) }
        for path in paths {
            let copy = NSBezierPath()
            copy.append(path)
            copy.transform(using: AffineTransform(scale: scale))
            note.add(copy)
        }
    case "Highlight", "StrikeOut", "Underline", "Squiggly", "Link":
        guard let points = original.quadrilateralPoints, !points.isEmpty else { return false }
        note.quadrilateralPoints = points.map { NSValue(point: $0.pointValue.applying(local)) }
        return true
    case "FreeText":
        guard let font = original.font, font.pointSize > 0 else { return false }
        note.font = NSFontManager.shared.convert(font, toSize: font.pointSize * scale)
    case "Circle", "Square":
        guard original.border != nil else { return false }
    default: return false
    }
    if let border = original.border?.copy() as? PDFBorder {
        border.lineWidth *= scale
        if let pattern = border.dashPattern as? [NSNumber] {
            border.dashPattern = pattern.map { NSNumber(value: $0.doubleValue * scale) }
        }
        note.border = border
    }
    return true
}

// Links on unchanged pages can still point into a resized page. Preserve
// unspecified coordinates and the destination's original zoom setting.
private func moveDestinations(in doc: PDFDocument, transforms: [Int: CGAffineTransform]) -> Bool {
    func mapped(_ old: PDFDestination?) -> PDFDestination? {
        guard let old, let page = old.page, page.document === doc,
            let t = transforms[doc.index(for: page)]
        else { return nil }
        var p = old.point
        if p.x != kPDFDestinationUnspecifiedValue { p.x = p.x * t.a + t.tx }
        if p.y != kPDFDestinationUnspecifiedValue { p.y = p.y * t.d + t.ty }
        guard p != old.point, p.x.isFinite, p.y.isFinite else { return nil }
        let dest = PDFDestination(page: page, at: p)
        dest.zoom = old.zoom
        return dest
    }
    var changed = false
    for i in 0..<doc.pageCount {
        guard let page = doc.page(at: i) else { continue }
        for link in page.annotations where link.type == "Link" {
            guard link.action == nil || link.action is PDFActionGoTo,
                let destination = mapped((link.action as? PDFActionGoTo)?.destination ?? link.destination)
            else { continue }
            // PDFKit can retain a separate /Dest when updating /A. Other
            // readers may prefer that stale destination over the new action.
            link.removeValue(forAnnotationKey: .destination)
            link.action = PDFActionGoTo(destination: destination)
            changed = true
        }
    }
    var nodes = [PDFOutline]()
    if let root = doc.outlineRoot { nodes.append(root) }
    var seen = Set<ObjectIdentifier>()
    while let node = nodes.popLast() {
        guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
        for i in 0..<node.numberOfChildren {
            if let child = node.child(at: i) { nodes.append(child) }
        }
        if let go = node.action as? PDFActionGoTo, let destination = mapped(go.destination) {
            node.action = PDFActionGoTo(destination: destination)
            changed = true
        } else if node.action == nil, let destination = mapped(node.destination) {
            node.destination = destination
            changed = true
        }
    }
    return changed
}

extension Reader {
    @discardableResult
    func unifyPaper(_ target: CGSize) -> Bool {
        guard target.width > 1, target.height > 1, target.width.isFinite, target.height.isFinite,
            commitInlineIfNeeded(), let doc = current, canChange(0), let root = PDFObjects(bytes, 0)
        else { return false }
        var transforms = [Int: CGAffineTransform]()
        for i in 0..<doc.pageCount {
            guard let old = doc.page(at: i) else { return false }
            let paper = Paper(old)
            if Paper.matches(paper.size, target) { continue }
            guard let engine = i == 0 ? root : root.anotherPage(i), engine.resize(paper, to: target) else {
                return false
            }
            transforms[i] = paper.fit(to: target)
        }
        guard !transforms.isEmpty else { return true }
        guard let data = root.savedCopy(), let checked = PDFDocument(data: data),
            checked.pageCount == doc.pageCount
        else { return false }
        var marksChanged = false
        for (i, transform) in transforms {
            guard let page = checked.page(at: i), Paper.matches(Paper(page).size, target),
                let old = doc.page(at: i), old.annotations.count == page.annotations.count
            else { return false }
            for (original, note) in zip(old.annotations, page.annotations) {
                guard original.type == note.type else { return false }
                if resizeMark(note, from: original, scale: transform.a) { marksChanged = true }
            }
        }
        var output = data
        if moveDestinations(in: checked, transforms: transforms) || marksChanged {
            guard let serialized = checked.dataRepresentation(), let result = PDFDocument(data: serialized),
                result.pageCount == doc.pageCount,
                (0..<doc.pageCount).allSatisfy({ i in
                    guard let page = result.page(at: i), let old = doc.page(at: i) else { return false }
                    return Paper.matches(Paper(page).size, target)
                        && page.annotations.count == old.annotations.count
                })
            else { return false }
            output = serialized
        }
        let selection = organizer?.selected ?? IndexSet(integer: number)
        return applyPageChanges(
            output, order: (0..<doc.pageCount).map { Optional($0) }, selection: selection,
            transforms: transforms)
    }

    func pageAction(_ what: String, pages: IndexSet? = nil, destination: Int? = nil) {
        guard commitInlineIfNeeded(), let doc = current else { return }
        let indices = pages ?? IndexSet(integer: number)
        guard let first = indices.first, let last = indices.last, last < doc.pageCount else { return }
        if what == "export" {
            owner?.exportCopy(pages: indices)
            return
        }
        guard canChange(first), let work = PDFDocument(data: bytes) else { return }
        var order = (0..<work.pageCount).map { Optional($0) }
        var selection = indices
        switch what {
        case "rotate", "left":
            for i in indices {
                guard let page = work.page(at: i) else { return }
                page.rotation = (page.rotation + (what == "rotate" ? 90 : 270)) % 360
            }
        case "duplicate", "blank", "insert", "merge":
            var additions = [PDFPage]()
            let start = what == "merge" ? work.pageCount : last + 1
            if what == "duplicate" {
                for i in indices {
                    guard let copy = doc.page(at: i)?.copy() as? PDFPage else { return }
                    additions.append(copy)
                }
            } else if what == "blank" {
                guard let p = doc.page(at: last) else { return }
                let page = PDFPage()
                let rect = CGRect(origin: .zero, size: Paper(p).size)
                page.setBounds(rect, for: .mediaBox)
                page.setBounds(rect, for: .cropBox)
                additions = [page]
            } else {
                let pick = NSOpenPanel()
                pick.allowedContentTypes = [.pdf]
                pick.allowsMultipleSelection = true
                guard pick.runModal() == .OK else { return }
                for file in pick.urls {
                    guard let other = PDFDocument(url: file), !other.isLocked, other.allowsCopying else {
                        alert("无法插入“\(file.name)”")
                        return
                    }
                    for i in 0..<other.pageCount {
                        guard let cp = other.page(at: i)?.copy() as? PDFPage else {
                            alert("无法复制第\(i+1)页")
                            return
                        }
                        additions.append(cp)
                    }
                }
            }
            guard !additions.isEmpty else { return }
            for (n, cp) in additions.enumerated() {
                work.insert(cp, at: start + n)
                order.insert(nil, at: start + n)
            }
            selection = IndexSet(integersIn: start..<(start + additions.count))
        case "remove":
            guard indices.count < work.pageCount else {
                NSSound.beep()
                return
            }
            let deletedPages = Set(indices.compactMap { work.page(at: $0).map(ObjectIdentifier.init) })
            for i in indices.reversed() {
                work.removePage(at: i)
                order.remove(at: i)
            }
            for i in 0..<work.pageCount {
                guard let page = work.page(at: i) else { continue }
                for link in page.annotations where link.type == "Link" {
                    let dest = (link.action as? PDFActionGoTo)?.destination ?? link.destination
                    if let target = dest?.page, deletedPages.contains(ObjectIdentifier(target)) {
                        link.removeValue(forAnnotationKey: .destination)
                        page.removeAnnotation(link)
                    }
                }
            }
            if let root = work.outlineRoot {
                var visited = Set<ObjectIdentifier>()
                func prune(_ node: PDFOutline) -> Bool {
                    guard visited.insert(ObjectIdentifier(node)).inserted else { return false }
                    for i in stride(from: node.numberOfChildren - 1, through: 0, by: -1) {
                        if let child = node.child(at: i), prune(child) { child.removeFromParent() }
                    }
                    let dest = (node.action as? PDFActionGoTo)?.destination ?? node.destination
                    if let target = dest?.page, deletedPages.contains(ObjectIdentifier(target)) {
                        if node.parent != nil && node.numberOfChildren == 0 { return true }
                        node.action = nil
                        node.destination = nil
                    }
                    return false
                }
                _ = prune(root)
            }
            selection = IndexSet(integer: min(first, order.count - 1))
        case "move", "earlier", "later", "reorder":
            let limit = work.pageCount - indices.count
            var start = first
            if what == "reorder" {
                guard let dest = destination, (0...work.pageCount).contains(dest) else { return }
                start = dest - indices.count(in: 0..<dest)
            } else if what == "move" {
                guard let destination else { return }
                start = destination
            } else {
                start += what == "earlier" ? -1 : 1
            }
            guard (0...limit).contains(start) else { return }
            let moving = order.indices.filter { indices.contains($0) }.map { order[$0] }
            var targetOrder = order.indices.filter { !indices.contains($0) }.map { order[$0] }
            targetOrder.insert(contentsOf: moving, at: start)
            if targetOrder == order { return }
            var currentOrder = order
            for i in 0..<targetOrder.count {
                guard let target = targetOrder[i] else { continue }
                if currentOrder[i] != target, let j = currentOrder.firstIndex(of: target) {
                    work.exchangePage(at: i, withPageAt: j)
                    currentOrder.swapAt(i, j)
                }
            }
            order = targetOrder
            selection = IndexSet(integersIn: start..<(start + indices.count))
        default: return
        }
        guard let output = work.dataRepresentation(), PDFDocument(data: output)?.pageCount == order.count else {
            alert("页面操作失败，原文档已保留")
            return
        }
        _ = applyPageChanges(output, order: order, selection: selection)
    }

    private func applyPageChanges(
        _ data: Data, order: [Int?], selection: IndexSet, transforms: [Int: CGAffineTransform] = [:]
    ) -> Bool {
        var state = pins.exportState()
        let oldGroups = groups
        let marks = bookmarks
        guard let n = selection.first, commit(data, page: n, order: order) else { return false }
        var map = [Int: Int]()
        for (i, source) in order.enumerated() { if let source { map[source] = i } }
        bookmarks = Dictionary(
            uniqueKeysWithValues: marks.compactMap { i, title in map[i].map { ($0, title) } })
        groups = oldGroups.compactMap { group in
            guard let old = group.first?.page, let new = map[old] else { return nil }
            return group.map { stamp in
                var moved = stamp
                moved.page = new
                if let t = transforms[old] { moved.box = stamp.box.applying(t) }
                return moved
            }
        }
        state.items = state.items.compactMap { pin in
            guard let page = map[pin.page] else { return nil }
            let r = transforms[pin.page].map { pin.rect.applying($0) } ?? pin.rect
            return SavedPin(
                page: page, x: r.minX, y: r.minY, width: r.width, height: r.height, title: pin.title)
        }
        pins.restore(state, in: self)
        for panel in panels {
            if let t = transforms[panel.clip.page] {
                panel.display(Clipping(page: panel.clip.page, rect: panel.clip.rect.applying(t)), reader: self)
            }
        }
        stage.place()
        persistBookmarks()
        pinsChanged?()
        if nav?.mode == .bookmarks { nav?.show(.bookmarks) }
        trail.reset()
        historyChanged()
        organizer?.reload(selecting: selection)
        if fitting != "manual" { fit(fitting) }
        return true
    }
}
