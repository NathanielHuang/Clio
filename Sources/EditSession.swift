import AppKit
import PDFKit

// Transient, per-document state. Only a completed gesture becomes a revision.
final class EditSession: NSObject, NSTextViewDelegate {
    unowned let reader: Reader
    var parts = [ObjectSelection]()
    var items: [PDFObjects.Item] { parts.flatMap(\.allItems) }
    var eraserTarget: ObjectSelection?
    var hoveredBlock: (page: PDFPage, block: PageLayout.Block)?
    var reflowMode: ReflowMode = .fixed
    var localFormatBar: LocalFormatBar?
    var paragraphWidthPreview: (paragraph: PDFParagraph, font: NSFont, width: CGFloat, plan: ReflowPlan)?
    private var layoutCache = [PageLayout]()
    var regionPage: PDFPage?
    var regionStart: CGPoint?
    var regionRect: CGRect?
    var corner = 0
    func hasEdgeHandles(_ selection: ObjectSelection, at scale: CGFloat) -> Bool {
        if selection.isParagraph && parts.count == 1 {
            return selection.box.width * scale >= 33
        }
        guard min(selection.box.width, selection.box.height) * scale >= 33 else { return false }
        return parts.count > 1 || [2, 3, 5].contains(selection.item?.kind ?? 0)
            || ["Square", "Circle", "Ink"].contains(selection.note?.type ?? "")
    }
    func clearLayoutCache() {
        layoutCache.removeAll()
        reader.clearEditHover()
        paragraphWidthPreview = nil
    }
    func pageLayout(for page: PDFPage, forceRefresh: Bool = false) -> PageLayout? {
        let r = reader
        let n = r.index(page)
        guard page.document === r.current, let engine = r.pageEngine(n) else { return nil }
        let rev = r.identity
        if !forceRefresh,
            let hitIdx = layoutCache.firstIndex(where: { $0.revisionID == rev && $0.pageIndex == n })
        {
            let entry = layoutCache.remove(at: hitIdx)
            layoutCache.append(entry)
            return entry
        }
        let layout = PageLayout.analyze(
            engine: engine, objects: r.objects, page: page, revisionID: rev,
            overrides: r.pageKeys.indices.contains(n) ? r.paragraphBreaks[r.pageKeys[n]] : nil)
        layoutCache.removeAll { $0.pageIndex == n }
        layoutCache.append(layout)
        if layoutCache.count > 8 { layoutCache.removeFirst() }
        return layout
    }
    func mergeSelectedParagraphs() {
        guard let page = parts.first?.page, parts.count >= 2, let layout = pageLayout(for: page) else { return }
        let blocks = parts.compactMap { part -> PageLayout.Block? in
            guard part.page === page, part.isParagraph, let id = part.blockID,
                layout.blocks.indices.contains(id) else { return nil }
            return layout.blocks[id]
        }.sorted { $0.bounds.maxY > $1.bounds.maxY }
        guard blocks.count == parts.count, let first = blocks.first,
            blocks.allSatisfy({ $0.columnID == first.columnID && ($0.kind == .paragraph || $0.kind == .heading) })
        else { reader.objectTitle.stringValue = "请选择同栏相邻的段落"; return }
        let boundaries = zip(blocks, blocks.dropFirst()).compactMap { a, b -> PageLayout.Boundary? in
            guard let end = a.lines.last, let start = b.lines.first else { return nil }
            return PageLayout.Boundary(end, start)
        }
        regroup(page, boundaries, separate: false, expected: Set(blocks.flatMap(\.runIDs)))
    }

    func splitSelectedParagraph(atLine lineIndex: Int? = nil) {
        guard parts.count == 1, let p = parts.first, p.isParagraph, let bid = p.blockID,
            let layout = pageLayout(for: p.page), layout.blocks.indices.contains(bid)
        else { return }
        let lines = layout.blocks[bid].lines
        let split = lineIndex ?? (lines.count / 2)
        guard split > 0, split < lines.count else { return }
        let expected = Set(lines[..<split].flatMap(\.allTextItems).map(\.id))
        regroup(p.page, [.init(lines[split - 1], lines[split])], separate: true, expected: expected)
    }

    private func regroup(_ page: PDFPage, _ boundaries: [PageLayout.Boundary], separate: Bool,
        expected: Set<Int32>)
    {
        let n = reader.index(page)
        guard !boundaries.isEmpty, reader.pageKeys.indices.contains(n), let id = expected.first else { return }
        let key = reader.pageKeys[n]
        let previous = reader.revision
        for boundary in boundaries { reader.paragraphBreaks[key, default: [:]][boundary] = separate }
        guard let result = pageLayout(for: page, forceRefresh: true)?.block(forRun: id),
            result.isTextEditable, result.runIDs == expected
        else {
            reader.paragraphBreaks = previous.paragraphBreaks
            clearLayoutCache()
            reader.objectTitle.stringValue = separate ? "无法在此处拆分" : "请选择同栏相邻的段落"
            return
        }
        reader.history.append(previous)
        reader.future.removeAll()
        reader.boundUndo()
        hoveredBlock = nil
        select([ObjectSelection(page: page, item: result.allItems.first, runs: result.allItems,
            blockID: result.id, note: nil, box: result.bounds)])
        reader.objectTitle.stringValue = separate ? "已拆分为两个段落" : "已合并为同一段落"
    }
    func hideLocalFormatBar() {
        localFormatBar?.isHidden = true
    }
    func positionLocalFormatBar() {
        guard let d = draft, d.note?.type != "Text", d.view.selectedRange().length > 0,
            let storage = d.view.textStorage, storage.length > 0
        else {
            hideLocalFormatBar()
            return
        }
        let sel = d.view.selectedRange()
        let host = reader.scrollHost.bounds
        guard sel.location < storage.length, sel.length <= storage.length - sel.location,
            host.width > 12, host.height > 12, let container = d.view.textContainer
        else {
            hideLocalFormatBar()
            return
        }
        if localFormatBar == nil {
            let bar = LocalFormatBar(self)
            bar.isHidden = true
            reader.scrollHost.addSubview(bar)
            localFormatBar = bar
        }
        guard let bar = localFormatBar else { return }
        let scale = max(0.1, d.lastScale > 0 ? d.lastScale : reader.pdf.scaleFactor)
        let rawFont =
            (storage.attribute(.font, at: sel.location, effectiveRange: nil) as? NSFont)
            ?? NSFontManager.shared.convert(d.font, toSize: max(3, d.font.pointSize * scale))
        let pdfFont = NSFontManager.shared.convert(rawFont, toSize: max(3, rawFont.pointSize / scale))
        let color =
            (storage.attribute(.foregroundColor, at: sel.location, effectiveRange: nil) as? NSColor)
            ?? d.color
        bar.sync(font: pdfFont, color: color, alignment: d.alignment)
        let glyphRange = d.view.layoutManager?.glyphRange(
            forCharacterRange: sel, actualCharacterRange: nil) ?? sel
        let localRect =
            d.view.layoutManager?.boundingRect(
                forGlyphRange: glyphRange, in: container) ?? d.view.bounds
        let inView = localRect.offsetBy(dx: d.view.textContainerOrigin.x, dy: d.view.textContainerOrigin.y)
        let inHost = reader.scrollHost.convert(inView, from: d.view)
        let bounds = host.insetBy(dx: 6, dy: 6)
        guard inHost.midX.isFinite, inHost.minY.isFinite, inHost.maxY.isFinite,
            bar.frame.height <= bounds.height, bar.frame.width <= bounds.width else {
            hideLocalFormatBar()
            return
        }
        let x = min(bounds.maxX - bar.frame.width, max(bounds.minX, inHost.midX - bar.frame.width / 2))
        let aboveY = inHost.maxY + 8
        let y =
            aboveY + bar.frame.height <= bounds.maxY
            ? aboveY
            : max(bounds.minY, inHost.minY - bar.frame.height - 8)
        let top = min(bounds.maxY - bar.frame.height, max(bounds.minY, y))
        bar.setFrameOrigin(CGPoint(x: x.rounded(), y: top.rounded()))
        bar.isHidden = false
    }
    func textViewDidChangeSelection(_ notification: Notification) {
        guard draft != nil else {
            hideLocalFormatBar()
            return
        }
        positionLocalFormatBar()
    }
    var lineDraft: (start: CGPoint, end: CGPoint)?
    var lineEndpoint: Int?
    var inkPage: PDFPage?
    var inkPoints = [CGPoint]()
    var polygonPage: PDFPage?
    var polygonPoints = [CGPoint]()
    var polygonHover: CGPoint?
    var guideX: CGFloat?, guideY: CGFloat?
    var targetsX = [CGFloat](), targetsY = [CGFloat]()
    var bubble: NSView?
    var draft: InlineDraft?
    var editor: NSTextView? { draft?.view }
    var hasChanges: Bool {
        nudgeBox != nil || (draft?.changed ?? false) || !polygonPoints.isEmpty || !inkPoints.isEmpty
    }
    private var nudgeBox: CGRect?
    private var nudgeTask: DispatchWorkItem?
    var toolbarSize = -1
    private var lastCompactWidth = -1
    var updating = false
    var lineWidth: CGFloat = 1.8
    var fillColor: NSColor?
    var borderless = false
    var outlineWidth: CGFloat { borderless && fillColor != nil ? 0 : lineWidth }
    var shapeColor = EditColorWell.vermilion
    var lastMark: (revision: UUID, page: Int, index: Int)?
    var textColor = paperInk
    var insertionFont: NSFont?
    var insertionAlignment: NSTextAlignment = .left
    var insertAsBody = false

    init(_ reader: Reader) { self.reader = reader }

    @discardableResult
    func escape() -> Bool {
        if !polygonPoints.isEmpty {
            cancelPolygon()
            return true
        }
        if !inkPoints.isEmpty || lineDraft != nil {
            if reader.marquee { reader.clearSelection() } else { resetGesture() }
            return true
        }
        if nudgeBox != nil {
            cancelNudge()
            resetGesture()
            reader.changed?()
            return true
        }
        if draft != nil {
            stopTyping()
            return true
        }
        if regionStart != nil || reader.origin != nil {
            if reader.marquee { reader.clearSelection() } else { resetGesture() }
            return true
        }
        if reader.tool != "select" {
            selectTool("select")
            return true
        }
        return false
    }

    var widthCategory: Int {
        let width = reader.bounds.width
        return width < 595 ? 0 : (width < 828 ? 1 : 2)
    }

    private var cursorBox: CGRect?
    func position() {
        let r = reader
        guard !updating, r.editing else { return }
        let current =
            draft == nil && r.tool == "select" && !r.marquee
            ? r.selected.map { r.pdf.convert($0.box, from: $0.page) } : nil
        if cursorBox != current {
            cursorBox = current
            r.window?.invalidateCursorRects(for: r.pdf)
        }
        let compactWidth = r.bounds.width < 370 ? 0 : r.bounds.width < 470 ? 1 : 2
        if widthCategory != toolbarSize || compactWidth != lastCompactWidth {
            lastCompactWidth = compactWidth
            toolbarSize = widthCategory
            DispatchQueue.main.async { [weak self] in
                guard let s = self, s.reader.editing else { return }
                s.reader.updateTools()
            }
        }
        if let draft {
            layoutText(draft)
            positionLocalFormatBar()
        }
        guard let b = bubble, let sel = r.selected else { return }
        let bounds = r.scrollHost.bounds.insetBy(dx: 5, dy: 5)
        let rect = r.pdf.convert(sel.box, from: sel.page)
        guard draft == nil, r.rubber == nil, regionStart == nil, !r.marquee,
            bounds.width >= b.frame.width, rect.intersects(bounds)
        else {
            b.isHidden = true
            return
        }
        let size = b.frame.size
        let x = min(bounds.maxX - size.width, max(bounds.minX, rect.midX - size.width / 2))
        let y =
            rect.maxY + 12 + size.height < bounds.maxY
            ? rect.maxY + 12
            : (rect.minY - 12 - size.height > bounds.minY
                ? rect.minY - 12 - size.height : bounds.maxY - size.height)
        b.setFrameOrigin(CGPoint(x: x.rounded(), y: y.rounded()))
        b.isHidden = false
    }

    func selectTool(_ name: String) {
        guard reader.commitInlineIfNeeded() else { return }
        if !polygonPoints.isEmpty {
            if polygonPoints.count >= 3 { _ = finishPolygon() } else { cancelPolygon() }
        }
        let mark = lastMark
        lastMark = nil
        reader.clearEditHover()
        reader.eraseFrame = nil
        reader.tool = name
        reader.window?.invalidateCursorRects(for: reader.pdf)
        if name == "select", let mark, reader.identity == mark.revision,
            let page = reader.current?.page(at: mark.page), page.annotations.indices.contains(mark.index)
        {
            let note = page.annotations[mark.index]
            reader.choose(page, nil, note, note.bounds)
        } else {
            reader.clearSelection()
        }
        reader.window?.makeFirstResponder(reader.pdf)
    }

    // While drawing, the next pointer-down always starts a new mark. Only
    // expose selection handles after explicitly returning to the pointer.
    func created(_ note: PDFAnnotation, on page: PDFPage) {
        if reader.tool == "select" {
            reader.choose(page, nil, note, note.bounds)
        } else if let i = page.annotations.firstIndex(where: { $0 === note }) {
            lastMark = (reader.identity, reader.index(page), i)
        }
    }

    func resetGesture() {
        cancelNudge()
        regionPage = nil
        regionStart = nil
        regionRect = nil
        lineDraft = nil
        lineEndpoint = nil
        inkPage = nil
        inkPoints.removeAll()
        guideX = nil
        guideY = nil
        paragraphWidthPreview = nil
        reader.ghost = nil
        reader.origin = nil
        reader.rubber = nil
        reader.resizing = false
        reader.marquee = false
        reader.overlay.needsDisplay = true
        position()
    }

    // Keyboard repeat is drawn as a live gesture. Rebuild the page once at
    // release instead of generating a new full PDF for every repeated key.
    func nudge(_ dx: CGFloat, _ dy: CGFloat) {
        guard let box = nudgeBox ?? reader.selected?.box else { return }
        if nudgeBox == nil, let s = reader.selected { prepareDrag(s) }
        nudgeBox = box.offsetBy(dx: dx, dy: dy)
        reader.rubber = nudgeBox
        reader.overlay.needsDisplay = true
        position()
        reader.changed?()
        nudgeTask?.cancel()
        let job = DispatchWorkItem { [weak self] in self?.flushNudge() }
        nudgeTask = job
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.11, execute: job)
    }

    func discardPendingEdits() {
        cancelNudge()
        stopTyping()
        cancelPolygon()
        resetGesture()
        lastMark = nil
    }

    private func cancelNudge() {
        nudgeTask?.cancel()
        nudgeTask = nil
        nudgeBox = nil
    }

    func flushNudge() {
        guard let target = nudgeBox else { return }
        cancelNudge()
        if target != reader.selected?.box { move(to: target) }
        resetGesture()
        reader.changed?()
    }

    func select(_ list: [ObjectSelection], drawing: Bool = false, refresh: Bool = true) {
        // All parts in a selection refer to a single page and revision.
        parts = list
        reader.selected = list.first
        if let head = list.first {
            reader.selected?.box = list.dropFirst().reduce(head.box) { $0.union($1.box) }
        }
        resetGesture()
        reader.marquee = drawing
        if reader.editing && refresh { reader.updateTools() }
    }

    func chooseItems(_ list: [PDFObjects.Item], on page: PDFPage) {
        select(list.map { ObjectSelection(page: page, item: $0, note: nil, box: $0.rect) })
    }

    func expandSelection() {
        guard let s = reader.selected, let item = s.item,
            let engine = reader.pageEngine(reader.index(s.page))
        else { return }
        let array =
            item.kind == 1
            ? engine.paragraph(item, in: reader.objects)
            : engine.figure(item, in: reader.objects, on: s.page.bounds(for: .cropBox))
        chooseItems(array, on: s.page)
        reader.window?.makeFirstResponder(reader.pdf)
    }

    // Only surface actions valid for the current objects. Keep destructive
    // actions away from the handles and the insertion point.
    func buildBubble() {
        bubble?.removeFromSuperview()
        bubble = nil
        let r = reader
        guard let s = r.selected, !r.marquee, draft == nil, r.editing, r.tool == "select", !parts.isEmpty else {
            return
        }
        var buttons = [NSView]()
        if parts.count == 1, let item = s.item, [2, 3, 5].contains(item.kind),
            let e = r.pageEngine(r.index(s.page)),
            e.figure(item, in: r.objects, on: s.page.bounds(for: .cropBox)).count > 1
        {
            buttons.append(
                Tool("square.on.square", "整图", "扩展至相邻图形  ⌥单击") { [weak self] in self?.expandSelection() })
        }
        if parts.count == 1, s.item?.kind == 3 {
            buttons.append(Tool("photo", "替换图片", "替换图片") { [weak r] in r?.rewrite() })
        }
        if let first = parts.first, first.isParagraph, parts.count == 1 {
            buttons.append(Tool("pencil", "编辑文字", "编辑文字  ↩") { [weak r] in r?.rewrite() })
            if let bid = first.blockID, let layout = pageLayout(for: first.page),
                layout.blocks.indices.contains(bid), layout.blocks[bid].lines.count >= 2
            {
                buttons.append(
                    Tool("scissors", "拆分", "拆分为两个段落") { [weak self] in self?.splitSelectedParagraph() })
            }
        } else if parts.count >= 2 && parts.allSatisfy(\.isParagraph) {
            buttons.append(
                Tool("text.append", "合并", "合并为同一段落") { [weak self] in self?.mergeSelectedParagraphs() })
        } else {
            let selectedParagraph =
                parts.count > 1 && items.count == parts.count && items.allSatisfy { $0.kind == 1 }
            if selectedParagraph
                || (parts.count == 1 && (s.item?.kind == 1 || ["FreeText", "Text"].contains(s.note?.type ?? "")))
            {
                buttons.append(Tool("pencil", "编辑文字", "编辑文字  ↩") { [weak r] in r?.rewrite() })
                if s.item != nil && !selectedParagraph {
                    buttons.append(
                        Tool("text.alignleft", "", "选中段落  ⌥单击") { [weak self] in self?.expandSelection() })
                }
            }
        }
        if parts.count > 1 {
            let align = Tool("align.horizontal.left", "对齐", "对齐与等距分布") {}
            align.handler = { [weak self, weak align] in
                guard let s = self, let align else { return }
                var actions: [(String, () -> Void)] = []
                for (id, title) in ["左对齐", "水平居中", "右对齐", "顶端对齐", "垂直居中", "底端对齐", "横向等距", "纵向等距"].enumerated() {
                    if id >= 6 && s.parts.count < 3 { break }
                    if id == 3 || id == 6 { actions.append(("", {})) }
                    actions.append((title, { [weak s] in s?.align(id) }))
                }
                popup(align, actions)
            }
            buttons.append(align)
        }
        let actions = Tool("ellipsis", "", "组合、复制、排列和旋转") {}
        actions.handler = { [weak self, weak actions] in if let actions { self?.objectMenu(actions) } }
        buttons.append(actions)
        buttons.append(separator(true))
        buttons.append(Tool("trash", "", "删除所选对象  ⌫") { [weak r] in r?.deleteObject() })
        let bar = row(buttons, gap: 3)
        let width =
            buttons.reduce(CGFloat(10)) {
                $0 + ($1 is Tool ? $1.intrinsicContentSize.width : 1)
            } + CGFloat(buttons.count - 1) * 3
        let host = Surface(.controlBackgroundColor, 9)
        host.frame = CGRect(x: 0, y: 0, width: width, height: 36)
        host.wantsLayer = true
        host.layer?.cornerRadius = 9
        host.layer?.borderWidth = 0.7
        host.layer?.borderColor = NSColor.separatorColor.cgColor
        host.shadow = NSShadow()
        host.layer?.shadowColor = NSColor.black.cgColor
        host.layer?.shadowOpacity = 0.13
        host.layer?.shadowOffset = CGSize(width: 0, height: -2)
        host.layer?.shadowRadius = 5
        bar.frame = CGRect(x: 5, y: 4, width: width - 10, height: 28)
        host.addSubview(bar)
        r.scrollHost.addSubview(host)
        bubble = host
        position()
    }

    struct ToolSpec {
        let key: String, icon: String, title: String, hint: String
        init(_ key: String, _ icon: String, _ title: String, _ hint: String) {
            self.key = key
            self.icon = icon
            self.title = title
            self.hint = hint
        }
    }

    static let pointer = ToolSpec("select", "cursorarrow", "选择", "拖动框选，按住⇧多选，按住⌥选取整图或段落")
    static let inserts = [
        ToolSpec("text", "textbox", "文字", "单击文字编辑，单击空白处或按住⌥单击新增"),
        ToolSpec("image", "photo", "图片", "单击页面插入图片"),
    ]
    static let shapes = [
        ToolSpec("line", "line.diagonal", "直线", "拖动绘制，按住⇧以45°为单位调整方向"),
        ToolSpec("arrow", "arrow.up.right", "箭头", "拖动绘制，按住⇧以45°为单位调整方向"),
        ToolSpec("square", "rectangle", "矩形", "拖动绘制，按住⇧画正方形"),
        ToolSpec("circle", "circle", "椭圆", "拖动绘制，按住⇧画正圆"),
        ToolSpec("polygon", "pentagon", "多边形", "单击添加顶点，双击或按回车闭合"),
    ]
    static let freehand = [
        ToolSpec("ink", "scribble.variable", "画笔", "按住鼠标连续绘制"),
        ToolSpec("erase", "eraser", "橡皮", "指向对象预览，单击擦除整个对象"),
    ]
    var currentSpec: ToolSpec {
        (Self.inserts + Self.shapes + Self.freehand).first { $0.key == reader.tool } ?? Self.pointer
    }
    var stylingSelection: Bool { reader.tool == "select" && !parts.isEmpty }
    var showsWidth: Bool {
        if !stylingSelection { return Self.shapes.contains { $0.key == reader.tool } || reader.tool == "ink" }
        return parts.allSatisfy {
            $0.item?.kind == 2 || ["Square", "Circle", "Ink", "Line"].contains($0.note?.type ?? "")
        }
    }
    var showsFill: Bool {
        if !stylingSelection { return ["square", "circle"].contains(reader.tool) }
        return parts.allSatisfy { $0.item?.kind == 2 || ["Square", "Circle"].contains($0.note?.type ?? "") }
    }
    func editControls() -> [NSView] {
        let r = reader
        toolbarSize = widthCategory
        if let draft { return textControls(draft) }
        let compact = toolbarSize == 0
        let wide = toolbarSize == 2
        var buttons = [NSView]()
        func tool(_ spec: ToolSpec, named: Bool = false) -> Tool {
            let b = Tool(spec.icon, named && wide ? spec.title : "", spec.title, selected: r.tool == spec.key) {
                [weak self] in
                self?.selectTool(spec.key)
            }
            b.identifier = NSUserInterfaceItemIdentifier(spec.key)
            return b
        }
        buttons += [tool(Self.pointer, named: true), separator(true)]
        buttons += Self.inserts.map { tool($0, named: true) }
        buttons.append(separator(true))
        if compact {
            let active = Self.shapes.first { $0.key == r.tool }
            let picker = Tool(active?.icon ?? "square.on.circle", "", "选择形状", selected: active != nil) {}
            picker.handler = { [weak r, weak self, weak picker] in
                guard let r, let picker else { return }
                let menu = NSMenu()
                for spec in Self.shapes {
                    let item = Choice(spec.title) { [weak self] in self?.selectTool(spec.key) }
                    item.image = systemIcon(spec.icon, 13)
                    item.state = r.tool == spec.key ? .on : .off
                    menu.addItem(item)
                }
                menu.presentBelow(picker)
            }
            buttons.append(picker)
        } else {
            buttons += Self.shapes.map { tool($0) }
            buttons.append(separator(true))
        }
        buttons += Self.freehand.map { tool($0) }
        buttons.append(separator(true))
        let reflowToggle = Tool(
            reflowMode == .linked ? "arrow.up.and.down.text.horizontal" : "lock.rectangle",
            wide ? reflowMode.title : "",
            reflowMode.hint,
            selected: reflowMode == .linked
        ) { [weak self] in
            guard let self else { return }
            self.reflowMode = self.reflowMode == .fixed ? .linked : .fixed
            if let d = self.draft {
                self.layoutText(d)
                self.reader.overlay.needsDisplay = true
            }
            self.reader.updateTools()
        }
        buttons.append(reflowToggle)
        buttons.append(spacer())
        let hasColor =
            stylingSelection
            ? parts.allSatisfy { part in part.note != nil || [1, 2].contains(part.item?.kind ?? 0) }
            : showsWidth || r.tool == "text"
        if hasColor {
            if stylingSelection, let first = parts.first {
                if let item = first.item, let color = r.engine?.ink(item) {
                    r.palette.color = color
                } else if let note = first.note {
                    r.palette.color = note.type == "FreeText" ? (note.fontColor ?? paperInk) : note.color
                }
            } else {
                r.palette.color = r.tool == "text" ? textColor : shapeColor
            }
            r.palette.toolTip = showsWidth ? "线条颜色" : "颜色"
            buttons.append(r.palette)
            if wide {
                buttons.append(Tool("eyedropper", "", "吸管取色") { [weak self] in self?.sampleColor() })
            }
        }
        if showsWidth {
            let style = Tool("lineweight", wide ? widthLabel : "", "线宽", selected: false) {}
            if compact && showsFill { style.toolTip = "线宽和填充" }
            style.handler = { [weak self, weak style] in if let style { self?.drawingMenu(style) } }
            buttons.append(style)
            if showsFill && !compact {
                let fill = Tool("square.fill", wide ? "填充" : "", "填充颜色", selected: currentFill != nil) {}
                if let currentFill {
                    fill.tint = currentFill.isEqual(NSColor.white) ? quietInk : currentFill
                } else {
                    fill.image = systemIcon("square.slash", 14) ?? systemIcon("square", 14)
                }
                fill.handler = { [weak self, weak fill] in if let fill { self?.fillMenu(fill) } }
                buttons.append(fill)
            }
        }
        let undo = Tool("arrow.uturn.backward", "", "撤销  ⌘Z") { [weak r] in r?.undo() }
        let redo = Tool("arrow.uturn.forward", "", "重做  ⇧⌘Z") { [weak r] in r?.undo(true) }
        undo.isEnabled = !r.history.isEmpty
        redo.isEnabled = !r.future.isEmpty
        if !compact || r.bounds.width >= 370 {
            if hasColor { buttons.append(separator(true)) }
            buttons += [undo, redo]
        }
        return buttons
    }
}

extension Reader {
    func updateTools() {
        let edit = editSession
        guard editing, !edit.updating else { return }
        edit.updating = true
        let controls = edit.editControls()
        for case let button as Tool in controls {
            button.sharesBaseline = true
        }
        toolbar.replace(controls)
        hint()
        edit.buildBubble()
        edit.updating = false
        edit.position()
    }

    func showEditShortcut(_ visible: Bool) {
        if visible {
            if editKey.superview == nil { editFooter.addArrangedSubview(editKey) }
        } else if editKey.superview != nil {
            editFooter.removeArrangedSubview(editKey)
            editKey.removeFromSuperview()
        }
    }

    func hint() {
        let session = editSession
        let spec = session.currentSpec
        editMode.stringValue = spec.title
        objectTitle.textColor = quietInk
        objectTitle.stringValue = spec.hint
        editKey.stringValue = tool == "select" ? "" : "Esc返回选择"
        if let draft = session.draft {
            editMode.stringValue =
                draft.paragraph != nil ? "编辑段落" : draft.runs.isEmpty ? (draft.asBody ? "正文" : "文本框") : "编辑文字"
            if draft.changed,
                let plan = draft.reflowPlan(pageLayout: session.pageLayout(for: draft.page), mode: session.reflowMode),
                !plan.fits
            {
                objectTitle.stringValue = plan.blockedMessage ?? "段落空间不足，点“适配”缩小字号或开启“联动排版”"
                objectTitle.textColor = amberInk
            } else {
                objectTitle.stringValue =
                    (draft.substituted ? "使用相近字体　" : "")
                    + (draft.paragraph == nil && !draft.runs.isEmpty ? "保留相邻对象" : "自动换行　⇧回车另起一行")
            }
            editKey.stringValue = "回车应用　Esc取消"
        } else if !session.polygonPoints.isEmpty {
            editMode.stringValue = "已标记\(session.polygonPoints.count)个顶点"
            objectTitle.stringValue = "双击或按回车闭合，⌫撤回顶点"
            editKey.stringValue = "Esc取消"
        } else if tool == "select" {
            if session.parts.count > 1 {
                editMode.stringValue = "已选\(session.parts.count)项"
                objectTitle.stringValue = "按住⇧增减选择，拖动可一起移动"
            } else if let s = selected {
                let names = [
                    "Line": s.note?.endLineStyle == PDFLineStyle.none ? "直线" : "箭头", "Ink": "手绘线条",
                    "Square": "矩形", "Circle": "椭圆", "FreeText": "文本框", "Text": "文字批注",
                ]
                editMode.stringValue = s.item?.title ?? names[s.note?.type ?? ""] ?? "批注"
                if s.item?.kind == 1 || ["FreeText", "Text"].contains(s.note?.type ?? "") {
                    objectTitle.stringValue = "双击或按回车编辑文字"
                } else if s.note?.type == "Line" {
                    objectTitle.stringValue = "拖动端点调整长度和方向"
                } else {
                    objectTitle.stringValue =
                        session.hasEdgeHandles(s, at: pdf.scaleFactor)
                        ? "拖动内部移动，拖边调整宽高，拖角等比缩放" : "拖动手柄等比缩放，按住⇧自由缩放"
                }
            }
        }
        objectTitle.toolTip = objectTitle.stringValue
        if bounds.width < 370 && session.draft == nil && selected == nil && session.polygonPoints.isEmpty {
            if tool == "select" { objectTitle.stringValue = "拖动框选，⇧多选，⌥选整图或段落" }
            if tool == "text" { objectTitle.stringValue = "点文字编辑，点空白处新增" }
        }
        showEditShortcut(bounds.width >= 470 && !editKey.stringValue.isEmpty)
    }
    func clearSelection() {
        editSession.select([])
    }
    func choose(_ p: PDFPage, _ item: PDFObjects.Item?, _ note: PDFAnnotation?, _ box: CGRect) {
        editSession.select([ObjectSelection(page: p, item: item, note: note, box: box)])
    }
}
