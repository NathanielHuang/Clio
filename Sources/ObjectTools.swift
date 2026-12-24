import AppKit
import PDFKit

struct ObjectStamp: Codable {
    var page: Int
    let kind: String
    var box: CGRect
    init(_ part: ObjectSelection, _ n: Int) {
        page = n
        if part.isParagraph {
            kind = "paragraph"
        } else {
            kind = part.item.map { String($0.kind) } ?? part.note?.type ?? "?"
        }
        box = part.box
    }
    func matches(_ other: Self) -> Bool {
        page == other.page && kind == other.kind && abs(box.midX - other.box.midX) < 1.2
            && abs(box.midY - other.box.midY) < 1.2 && abs(box.width - other.box.width) < 1.6
            && abs(box.height - other.box.height) < 1.6
    }
}

extension Reader {
    func persistGroups() {
        guard !dirty, let d = owner, !d.sample, let url = d.file else { return }
        let key = "groups:" + url.path
        if groups.isEmpty { UserDefaults.standard.removeObject(forKey: key) }
        else if let data = try? JSONEncoder().encode(groups) { UserDefaults.standard.set(data, forKey: key) }
    }
}

extension EditSession {
    func grouped(_ hit: ObjectSelection) -> [ObjectSelection] {
        let first = ObjectStamp(hit, reader.index(hit.page))
        guard let group = reader.groups.first(where: { $0.contains { $0.matches(first) } }) else {
            return [hit]
        }
        let found = resolve(group, on: hit.page)
        return found.count == group.count ? found : [hit]
    }
    func resolve(_ group: [ObjectStamp], on page: PDFPage) -> [ObjectSelection] {
        resolveAligned(group, on: page).compactMap { $0 }
    }
    func resolveAligned(_ group: [ObjectStamp], on page: PDFPage, relaxGeometry: Bool = false)
        -> [ObjectSelection?]
    {
        let r = reader
        let n = reader.index(page)
        guard r.pageEngine(n) != nil else { return Array(repeating: nil, count: group.count) }
        var all = r.objects.map { ObjectSelection(page: page, item: $0, note: nil, box: $0.rect) }
        all += page.annotations.map { ObjectSelection(page: page, item: nil, note: $0, box: $0.bounds) }
        var paragraphBlocks = [ObjectSelection]()
        if let layout = pageLayout(for: page) {
            paragraphBlocks = layout.blocks.filter(\.isTextEditable).map {
                ObjectSelection(
                    page: page, item: $0.allItems.first, runs: $0.allItems, blockID: $0.id,
                    note: nil, box: $0.bounds)
            }
        }
        return group.map { member in
            if member.kind == "paragraph" {
                if let i = paragraphBlocks.firstIndex(where: { ObjectStamp($0, n).matches(member) }) {
                    return paragraphBlocks.remove(at: i)
                }
                if relaxGeometry,
                    let i = paragraphBlocks.firstIndex(where: {
                        abs($0.box.midX - member.box.midX) < 16 && abs($0.box.midY - member.box.midY) < 16
                    })
                {
                    return paragraphBlocks.remove(at: i)
                }
                return nil
            }
            if let i = all.firstIndex(where: { ObjectStamp($0, n).matches(member) }) {
                return all.remove(at: i)
            }
            if relaxGeometry,
                let i = all.firstIndex(where: {
                    let s = ObjectStamp($0, n)
                    return s.page == member.page && s.kind == member.kind
                        && abs(s.box.midX - member.box.midX) < 12
                        && abs(s.box.midY - member.box.midY) < 12
                })
            {
                return all.remove(at: i)
            }
            return nil
        }
    }
    func group(_ join: Bool) {
        guard let page = parts.first?.page, parts.count > 1 else { return }
        let ids = parts.map { ObjectStamp($0, reader.index(page)) }
        reader.groups.removeAll { g in ids.contains { id in g.contains { $0.matches(id) } } }
        if join { reader.groups.append(ids) }
        reader.persistGroups()
        if !join { reader.clearSelection() }
        reader.objectTitle.stringValue = join ? "已组合\(ids.count)项" : "已取消组合"
    }
    func remapGroups(_ old: [ObjectSelection], _ fresh: [ObjectSelection?], on n: Int) {
        guard !reader.groups.isEmpty else { return }
        let before = old.map { ObjectStamp($0, n) }
        reader.groups = reader.groups.compactMap { group in
            let updated = group.compactMap { stamp -> ObjectStamp? in
                guard let i = before.firstIndex(where: { $0.matches(stamp) }) else { return stamp }
                guard fresh.indices.contains(i), let item = fresh[i] else { return nil }
                return ObjectStamp(item, n)
            }
            return updated.count > 1 ? updated : nil
        }
    }
    var currentFill: NSColor? {
        guard stylingSelection else { return fillColor }
        if let item = parts.first?.item, reader.engine?.vector(item)?.fill != nil {
            return reader.engine?.ink(item)
        }
        return parts.first?.note?.interiorColor
    }
    var currentWidth: CGFloat {
        guard stylingSelection else { return showsFill ? outlineWidth : lineWidth }
        if let item = parts.first?.item { return reader.engine?.vector(item)?.lineWidth ?? lineWidth }
        return parts.first?.note?.border?.lineWidth ?? 1
    }
    var widthLabel: String {
        currentWidth == 0 ? "无边框" : String(format: "%.2gpt", Double(currentWidth))
    }
    func sampleColor(fill: Bool = false) {
        let key = reader.identity
        let mode = reader.tool
        NSColorSampler().show { [weak self] color in
            guard let self, let color, self.reader.identity == key, self.reader.tool == mode else { return }
            if fill {
                self.styleObjects(fill: color, changeFill: true)
            } else {
                self.reader.palette.color = color
                self.chooseColor(color)
            }
        }
    }
    private func fillingOptions() -> [(String, () -> Void)] {
        [
            ("无填充", { [weak self] in self?.styleObjects(changeFill: true) }),
            (
                "与线条同色",
                { [weak self] in self?.styleObjects(fill: self?.reader.palette.color, changeFill: true) }
            ),
            ("白色填充", { [weak self] in self?.styleObjects(fill: .white, changeFill: true) }),
            ("吸管取色…", { [weak self] in self?.sampleColor(fill: true) }),
        ]
    }
    private func fillChoices() -> NSMenu {
        let menu = EditColorWell.inkMenu(current: currentFill) { [weak self] ink in
            self?.styleObjects(fill: ink, changeFill: true)
        }
        for (title, action) in fillingOptions() { menu.addItem(Choice(title, "", .command, action)) }
        return menu
    }
    func fillMenu(_ button: NSView) { fillChoices().presentBelow(button, trailing: true) }
    func drawingMenu(_ button: NSView) {
        let menu = NSMenu(title: "线宽")
        let stroke = currentWidth
        if showsFill && currentFill != nil {
            let none = Choice("无边框") { [weak self] in self?.styleObjects(width: 0) }
            none.state = stroke == 0 ? .on : .off
            menu.addItem(none)
        }
        for width: CGFloat in [0.5, 1, 1.8, 3, 5, 8] {
            let item = Choice(String(format: "%gpt", Double(width))) { [weak self] in
                self?.styleObjects(width: width)
            }
            item.state = abs(width - stroke) < 0.01 ? .on : .off
            menu.addItem(item)
        }
        if toolbarSize < 2 {
            menu.addItem(.separator())
            menu.addItem(Choice("吸管取色…") { [weak self] in self?.sampleColor() })
        }
        if toolbarSize == 0 && showsFill {
            let fill = NSMenuItem(title: "填充颜色", action: nil, keyEquivalent: "")
            fill.submenu = fillChoices()
            menu.addItem(fill)
        }
        menu.presentBelow(button)
    }
    func objectMenu(_ button: NSView) {
        var actions = [(String, () -> Void)]()
        if parts.count > 1 {
            actions.append(("组合", { [weak self] in self?.group(true) }))
            actions.append(("取消组合", { [weak self] in self?.group(false) }))
        }
        if !parts.contains(where: { $0.note?.type == "Stamp" }) {
            actions.append(("复制对象", { [weak self] in self?.duplicateOrLayer(nil) }))
        }
        actions.append(("置于顶层", { [weak self] in self?.duplicateOrLayer(true) }))
        actions.append(("上移一层", { [weak self] in self?.stepLayer(forward: true) }))
        actions.append(("下移一层", { [weak self] in self?.stepLayer(forward: false) }))
        actions.append(("置于底层", { [weak self] in self?.duplicateOrLayer(false) }))
        if parts.allSatisfy({
            $0.item != nil || ["Line", "Square", "Circle", "Ink"].contains($0.note?.type ?? "")
        }) {
            actions.append(("", {}))
            actions.append(("顺时针旋转90°", { [weak self] in self?.rotate(-90) }))
            actions.append(("逆时针旋转90°", { [weak self] in self?.rotate(90) }))
            if items.count == parts.count {
                actions.append(
                    (
                        "自定旋转角度…",
                        { [weak self] in
                            if let input = ask(
                                "逆时针旋转角度（°）", "15", action: "旋转", valid: { Double($0)?.isFinite == true }),
                                let angle = Double(input), angle.isFinite
                            {
                                self?.rotate(angle.truncatingRemainder(dividingBy: 360))
                            }
                        }
                    ))
            }
        }
        popup(button, actions)
    }

    private func mutate(
        _ operation: (PDFObjects) -> Bool, notes: (PDFDocument, PDFPage, PDFPage, [Int]) -> Bool,
        transformed: (CGRect) -> CGRect, remap: Bool = true
    ) {
        flushNudge()
        let r = reader
        let old = parts
        guard let p = old.first?.page, p.document === r.current else { return }
        let n = r.index(p)
        guard r.canChange(n), let engine = PDFObjects(r.bytes, n), items.isEmpty || operation(engine),
            let bytes = items.isEmpty ? r.bytes : engine.result()
        else {
            NSSound.beep()
            return
        }
        var next = bytes
        if old.contains(where: { $0.note != nil }) {
            guard let doc = PDFDocument(data: bytes), let page = doc.page(at: n),
                page.annotations.count == p.annotations.count
            else { return }
            let indices = p.annotations.indices.filter { i in old.contains { $0.note === p.annotations[i] } }
            guard indices.count == old.filter({ $0.note != nil }).count, notes(doc, page, p, indices),
                let data = doc.dataRepresentation()
            else { return }
            next = data
        }
        let targets = old.map { part -> ObjectStamp in
            var stamp = ObjectStamp(part, n)
            stamp.box = transformed(part.box)
            return stamp
        }
        guard r.commit(next, page: n), let page = r.current?.page(at: n) else { return }
        let aligned = resolveAligned(targets, on: page, relaxGeometry: true)
        if remap { remapGroups(old, aligned, on: n) }
        select(aligned.compactMap { $0 })
    }
    func stepLayer(forward: Bool) {
        mutate(
            { e in e.reorderStep(Set(items.map(\.id)), forward: forward) },
            notes: { _, page, _, indices in
                guard !indices.isEmpty else { return true }
                let all = page.annotations
                if forward {
                    guard let maxIdx = indices.max(), maxIdx < all.count - 1 else { return true }
                    let target = all[maxIdx + 1]
                    let moving = indices.sorted().map { all[$0] }
                    for n in moving { page.removeAnnotation(n) }
                    if let pos = page.annotations.firstIndex(where: { $0 === target }) {
                        // Re-append everything after pos to place moving right above target.
                        let above = Array(page.annotations[(pos + 1)...])
                        for n in above { page.removeAnnotation(n) }
                        for n in moving + above { page.addAnnotation(n) }
                    } else {
                        for n in moving { page.addAnnotation(n) }
                    }
                } else {
                    guard let minIdx = indices.min(), minIdx > 0 else { return true }
                    let target = all[minIdx - 1]
                    let moving = indices.sorted().map { all[$0] }
                    for n in moving { page.removeAnnotation(n) }
                    if let pos = page.annotations.firstIndex(where: { $0 === target }) {
                        let tail = Array(page.annotations[pos...])
                        for n in tail { page.removeAnnotation(n) }
                        for n in moving + tail { page.addAnnotation(n) }
                    } else {
                        for n in moving { page.addAnnotation(n) }
                    }
                }
                return true
            }, transformed: { $0 }, remap: false)
    }
    func styleObjects(width: CGFloat? = nil, fill: NSColor? = nil, changeFill: Bool = false) {
        guard width != 0 || (showsFill && currentFill != nil) else { return }
        if parts.isEmpty {
            if let width {
                if width > 0 { lineWidth = width }
                if showsFill { borderless = width == 0 }
            }
            if changeFill {
                fillColor = fill
                if fill == nil { borderless = false }
            }
            reader.updateTools()
            return
        }
        let width = changeFill && fill == nil && currentWidth == 0 ? lineWidth : width
        guard
            parts.allSatisfy({ part in
                part.item?.kind == 2
                    || (changeFill ? ["Square", "Circle"] : ["Square", "Circle", "Line", "Ink"]).contains(
                        part.note?.type ?? "")
            })
        else { return }
        mutate(
            { e in items.allSatisfy { e.lineStyle($0, width: width, fill: fill, changeFill: changeFill) } },
            notes: { _, page, _, indices in
                for i in indices {
                    let note = page.annotations[i]
                    note.removeValue(forAnnotationKey: .appearanceDictionary)
                    if let width {
                        let edge = note.border ?? PDFBorder()
                        edge.lineWidth = width
                        note.border = edge
                    }
                    if changeFill { note.interiorColor = fill }
                }
                return true
            }, transformed: { $0 })
    }
    func rotate(_ degrees: CGFloat) {
        guard let box = reader.selected?.box, degrees.isFinite else { return }
        let center = CGPoint(x: box.midX, y: box.midY)
        let rad = degrees * .pi / 180
        let turn = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: rad).translatedBy(
            x: -center.x, y: -center.y)
        mutate(
            { e in items.allSatisfy { e.rotate($0, around: center, angle: rad) } },
            notes: { _, page, _, indices in
                for i in indices {
                    let note = page.annotations[i]
                    note.removeValue(forAnnotationKey: .appearanceDictionary)
                    let from = note.bounds
                    let target = from.applying(turn).standardized
                    let t = CGAffineTransform(translationX: from.minX, y: from.minY).concatenating(turn)
                        .concatenating(.init(translationX: -target.minX, y: -target.minY))
                    if note.type == "Line" {
                        let a = note.startPoint.applying(t)
                        let b = note.endPoint.applying(t)
                        note.startPoint = a
                        note.endPoint = b
                    } else if note.type == "Ink" {
                        let affine = AffineTransform(m11: t.a, m12: t.b, m21: t.c, m22: t.d, tX: t.tx, tY: t.ty)
                        for path in note.paths ?? [] {
                            guard let copy = path.copy() as? NSBezierPath else { continue }
                            note.remove(path)
                            copy.transform(using: affine)
                            note.add(copy)
                        }
                    }
                    note.bounds = target
                }
                return true
            }, transformed: { $0.applying(turn).standardized })
    }
    // Page contents and annotations have separate stacking orders in PDF.
    func duplicateOrLayer(_ front: Bool?) {
        let offset = front == nil ? CGPoint(x: 12, y: -12) : .zero
        mutate(
            { e in
                let ids = Set(items.map(\.id))
                return front.map { e.reorder(ids, front: $0) }
                    ?? e.importObjects(from: reader.bytes, sourcePage: e.index, ids: ids, offset: offset)
            },
            notes: { _, page, original, indices in
                if let front {
                    let moving = page.annotations.enumerated().filter { indices.contains($0.offset) == front }
                        .map(\.element)
                    for note in moving {
                        page.removeAnnotation(note)
                        page.addAnnotation(note)
                    }
                } else {
                    let notes = page.annotations
                    for i in indices {
                        let src = notes[i]
                        guard let type = src.type,
                            [
                                "FreeText", "Square", "Circle", "Line", "Ink", "Text", "Highlight", "Underline",
                                "StrikeOut",
                            ].contains(type)
                        else { return false }
                        let subtype = PDFAnnotationSubtype(rawValue: type)
                        let note = PDFAnnotation(
                            bounds: src.bounds.offsetBy(dx: offset.x, dy: offset.y), forType: subtype,
                            withProperties: nil)
                        note.color = src.color
                        note.contents = src.contents
                        note.shouldPrint = src.shouldPrint
                        if let old = src.border {
                            let border = PDFBorder()
                            border.lineWidth = old.lineWidth
                            border.style = old.style
                            border.dashPattern = old.dashPattern
                            note.border = border
                        }
                        switch type {
                        case "Square", "Circle": note.interiorColor = src.interiorColor
                        case "FreeText":
                            note.font = src.font
                            note.fontColor = src.fontColor
                            note.alignment = src.alignment
                        case "Line":
                            note.startPoint = src.startPoint
                            note.endPoint = src.endPoint
                            note.startLineStyle = src.startLineStyle
                            note.endLineStyle = src.endLineStyle
                        case "Ink":
                            for path in src.paths ?? [] {
                                if let copy = path.copy() as? NSBezierPath { note.add(copy) }
                            }
                        case "Highlight", "Underline", "StrikeOut":
                            note.quadrilateralPoints = src.quadrilateralPoints
                        default: break
                        }
                        page.addAnnotation(note)
                    }
                }
                return true
            }, transformed: { $0.offsetBy(dx: offset.x, dy: offset.y) }, remap: false)
    }
}
