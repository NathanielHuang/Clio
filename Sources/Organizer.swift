import AppKit
import PDFKit

extension Reader {
    func toggleOrganizer() {
        if organizer != nil {
            closeOrganizer()
            return
        }
        guard !preview, let current, current.pageCount > 0, commitInlineIfNeeded() else { return }
        if editing { toggleEditing() }
        if cropMode { beginCrop() }
        if !findBar.isHidden { hideSearch() }
        endHover()
        if annotationPopover.isShown { annotationPopover.close() }
        clearPDFSelection()
        let view = PageOrganizer(self)
        organizer = view
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view, positioned: .above, relativeTo: nil)
        view.reload(selecting: IndexSet(integer: number))
        window?.makeFirstResponder(view.grid)
        refresh?()
    }
    func closeOrganizer(page: Int? = nil) {
        guard let view = organizer else { return }
        view.movePopup.close()
        let target = page ?? view.selected.first ?? number
        view.grid.stop()
        view.removeFromSuperview()
        organizer = nil
        window?.makeFirstResponder(pdf)
        go(target)
        refresh?()
    }
}

final class PageOrganizer: Surface {
    weak var reader: Reader?
    let movePopup = NSPopover()
    let grid = PageGrid()
    private let scroll = NSScrollView()
    private let controls = Surface(headerTone)
    private let rule = Surface(dividerTone)
    private let status = label("", 11.5, .medium, quietInk)
    let title = label("组织页面", 13, .semibold)
    private(set) var tools = [Tool]()
    private var separators = [NSView]()
    private var previousWidth = -1
    var selected = IndexSet()
    var count: Int { reader?.current?.pageCount ?? 0 }
    private var editable = false
    init(_ r: Reader) {
        reader = r
        super.init(canvasTone)
        grid.host = self
        scroll.documentView = grid
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.scrollerStyle = .overlay
        addSubview(scroll)
        addSubview(controls)
        addSubview(status)
        controls.addSubview(title)
        controls.addSubview(rule)
    }
    required init?(coder: NSCoder) { fatalError() }
    func reload(selecting indices: IndexSet) {
        guard let r = reader, count > 0 else { return }
        movePopup.close()
        selected = indices.intersection(IndexSet(integersIn: 0..<count))
        if selected.isEmpty { selected = IndexSet(integer: min(count - 1, indices.first ?? 0)) }
        grid.anchor = selected.first ?? 0
        do { grid.reset(try r.completePDF()) } catch {
            pretty(error)
            r.closeOrganizer()
            return
        }
        editable = r.permission && r.pageEngine(grid.anchor)?.editable == true
        previousWidth = -1
        needsLayout = true
        layoutSubtreeIfNeeded()
        grid.revealSelection()
        grid.primeViewport()
        update()
    }
    func update() {
        grid.needsDisplay = true
        let short = "已选\(selected.count)页，共\(count)页"
        status.stringValue = short + (bounds.width > 575 ? "　　　拖动调整顺序　　⇧连续选择　　⌘多选　　双击阅读" : "　　双击阅读")
        for b in tools {
            switch b.identifier?.rawValue {
            case "remove": b.isEnabled = editable && selected.count < count
            case "undo": b.isEnabled = reader?.history.isEmpty == false
            case "redo": b.isEnabled = reader?.future.isEmpty == false
            case "export":
                b.isEnabled = reader?.current?.allowsCopying == true && reader?.current?.isEncrypted != true
            case "done", "more": break
            default: b.isEnabled = editable
            }
        }
    }
    override func layout() {
        super.layout()
        controls.frame = CGRect(x: 0, y: max(0, bounds.height - 44), width: bounds.width, height: 44)
        rule.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 1)
        status.frame = CGRect(x: 16, y: 6, width: max(0, bounds.width - 32), height: 16)
        scroll.frame = CGRect(x: 0, y: 28, width: bounds.width, height: max(0, bounds.height - 72))
        grid.arrange(scroll.contentSize)
        let w = Int(bounds.width)
        if previousWidth != w {
            previousWidth = w
            buildTools()
        }
    }
    private func buildTools() {
        if movePopup.isShown { movePopup.close() }
        for tool in tools { tool.removeFromSuperview() }
        for sep in separators { sep.removeFromSuperview() }
        tools = []
        separators = []
        let width = bounds.width
        let gap: CGFloat = width < 400 ? 3 : 5
        var x: CGFloat = 10
        func button(_ id: String, _ symbol: String, _ help: String, caption: Bool = false) {
            let b = Tool(symbol, caption ? help : "", help) {}
            b.identifier = NSUserInterfaceItemIdentifier(id)
            b.handler = { [weak self, weak b] in if let b { self?.perform(id, from: b) } }
            if id == "done" { b.strong = true }
            let w = ceil(b.intrinsicContentSize.width)
            b.frame = CGRect(x: id == "done" ? width - 10 - w : x, y: 8, width: w, height: 28)
            x += w + gap
            tools.append(b)
            controls.addSubview(b)
        }
        func ruleBar() {
            let sep = Surface(dividerTone)
            sep.frame = CGRect(x: x + 2, y: 14, width: 1, height: 16)
            controls.addSubview(sep)
            separators.append(sep)
            x += 9
        }
        title.isHidden = width < 680
        if !title.isHidden {
            let tw = ceil(title.intrinsicContentSize.width) + 10
            centerLabel(title, x: x + 4, containerHeight: 44, width: tw)
            x += tw + 10
            ruleBar()
        }
        button("undo", "arrow.uturn.backward", "撤销")
        button("redo", "arrow.uturn.forward", "重做")
        ruleBar()
        let wide = width >= 880
        button("left", "rotate.left", "向左旋转")
        button("rotate", "rotate.right", "向右旋转")
        x += width < 400 ? 2 : 6
        if width >= 420 { button("insertMenu", "plus", "插入", caption: wide) }
        if width >= 530 { button("duplicate", "plus.square.on.square", "复制", caption: wide) }
        button("size", "rectangle.expand.vertical", "统一尺寸", caption: width >= 530)
        if width >= 590 { button("export", "square.and.arrow.up", "导出", caption: wide) }
        button("remove", "trash", "删除")
        button("more", "ellipsis", "更多页面操作")
        button("done", "", "完成", caption: true)
        update()
    }
    func apply(_ id: String, destination: Int? = nil) {
        if id == "remove" && selected.count == count {
            NSSound.beep()
            return
        }
        if !editable && id != "export" {
            NSSound.beep()
            return
        }
        reader?.pageAction(id, pages: selected, destination: destination)
    }
    private func menu(_ entries: [(String, String)]) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        for (id, name) in entries {
            if id.isEmpty {
                m.addItem(.separator())
                continue
            }
            let choice = Choice(name) { [weak self] in self?.perform(id, from: nil) }
            if id == "export" {
                choice.isEnabled =
                    reader?.current?.allowsCopying == true && reader?.current?.isEncrypted != true
            } else {
                choice.isEnabled = id == "selectAll" || editable
            }
            if id == "remove" || id == "move" { choice.isEnabled = editable && selected.count < count }
            m.addItem(choice)
        }
        return m
    }
    private let insertions = [("blank", "插入空白页"), ("insert", "在所选页后插入PDF…"), ("merge", "在文末追加PDF…")]
    func contextMenu() -> NSMenu {
        menu([
            ("rotate", "顺时针旋转"), ("left", "逆时针旋转"), ("", ""), ("move", "移动到…"), ("duplicate", "复制所选页"),
            ("export", "导出所选页…"), ("", ""), ("remove", "删除所选页"),
        ])
    }
    func perform(_ id: String, from b: NSView?) {
        switch id {
        case "done": reader?.closeOrganizer()
        case "undo", "redo": reader?.undo(id == "redo")
        case "move":
            guard editable, !selected.isEmpty, selected.count < count, let reader,
                let anchor = b ?? tools.first(where: { $0.identifier?.rawValue == "more" }),
                anchor.window != nil
            else { return }
            let pages = selected
            let revision = reader.identity
            let chooser = PageMoveChooser(pages: pages, count: count) { [weak self] target in
                guard let self else { return }
                self.movePopup.close()
                self.window?.makeFirstResponder(self.grid)
                guard let target, self.reader?.identity == revision, self.selected == pages else { return }
                self.apply("move", destination: target)
            }
            movePopup.behavior = .transient
            movePopup.animates = false
            movePopup.contentViewController = chooser
            movePopup.contentSize = chooser.view.bounds.size
            movePopup.show(relativeTo: anchor.bounds.insetBy(dx: 0, dy: -3), of: anchor, preferredEdge: .minY)
            chooser.focus()
        case "selectAll":
            selected = IndexSet(integersIn: 0..<count)
            update()
        case "insertMenu": if let b { menu(insertions).presentBelow(b) }
        case "size": if let b { sizeMenu().presentBelow(b) }
        case "more":
            guard let b else { return }
            var items = [("selectAll", "全选"), ("move", "移动到…")]
            if bounds.width < 530 { items.append(("duplicate", "复制所选页")) }
            if bounds.width < 590 { items.append(("export", "导出所选页…")) }
            if bounds.width < 420 { items += [("", "")] + insertions }
            menu(items).presentBelow(b, trailing: true)
        default: apply(id)
        }
    }
    func sizeMenu() -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        guard let doc = reader?.current else { return m }
        let sizes = (0..<doc.pageCount).compactMap { doc.page(at: $0).map { Paper($0).size } }
        var shown = [CGSize]()
        func option(_ name: String, _ target: CGSize) {
            if shown.contains(where: { Paper.matches($0, target) }) { return }
            shown.append(target)
            let changes = sizes.filter { !Paper.matches($0, target) }.count
            let entry = Choice(name + "　" + Paper.label(target)) { [weak self] in
                guard let self, let reader = self.reader, reader.current === doc else { return }
                if confirm(
                    "统一页面尺寸", "将\(changes)页调整为\(Paper.label(target))。\n内容等比缩放并居中，多余区域留白。",
                    buttons: ["统一尺寸", "取消"]) == 0
                {
                    if !reader.unifyPaper(target) { alert("未能统一页面尺寸", "原文档已保留。") }
                }
            }
            entry.isEnabled = changes > 0 && editable
            entry.state = changes == 0 ? .on : .off
            m.addItem(entry)
        }
        if let common = Paper.common(sizes), common.count > 1 {
            let paperName =
                Paper.matches(common.size, Paper.a4)
                ? "A4纵向"
                : Paper.matches(common.size, CGSize(width: Paper.a4.height, height: Paper.a4.width))
                    ? "A4横向" : "最常用尺寸"
            option("\(paperName)（\(common.count)页）", common.size)
        }
        option("A4纵向", Paper.a4)
        option("A4横向", CGSize(width: Paper.a4.height, height: Paper.a4.width))
        if let index = selected.first, sizes.indices.contains(index) { option("与第\(index+1)页一致", sizes[index]) }
        return m
    }
}

// Keep only visible thumbnails and a small working set. The PDFKit document
// used to make previews lives on one serial queue, separate from the reader.
private final class PageThumbnails {
    let cache = NSCache<NSNumber, NSImage>()
    let bytes: Data
    private var document: PDFDocument?
    init(_ data: Data) {
        bytes = data
        cache.countLimit = 72
    }
    func image(_ index: Int) -> NSImage? {
        if document == nil { document = PDFDocument(data: bytes) }
        guard let page = document?.page(at: index) else { return nil }
        let size = Paper(page).size
        let ratio = min(320 / max(1, size.width), 366 / max(1, size.height))
        let result = page.thumbnail(
            of: CGSize(width: ratio * size.width, height: ratio * size.height), for: .cropBox)
        cache.setObject(result, forKey: NSNumber(value: index))
        return result
    }
}

final class PageGrid: NSView {
    weak var host: PageOrganizer?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { false }
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInitiated
        return q
    }()
    private var source: PageThumbnails?
    private var pending = Set<Int>()
    var anchor = 0
    private var columns = 1
    private var cellWidth: CGFloat = 174
    private let rowHeight: CGFloat = 236
    private var margin: CGFloat = 0
    private var press: CGPoint?
    private var clicked: Int?
    private var insertion: Int?
    func stop() {
        queue.cancelAllOperations()
        source = nil
        pending.removeAll()
    }
    func reset(_ bytes: Data) {
        stop()
        source = PageThumbnails(bytes)
        insertion = nil
        clicked = nil
        needsDisplay = true
    }
    func arrange(_ size: CGSize) {
        guard let host, size.width > 0 else { return }
        columns = max(1, min(host.count, Int((size.width - 16) / 161)))
        cellWidth = min(194, floor((size.width - 16) / CGFloat(columns)))
        margin = (size.width - cellWidth * CGFloat(columns)) / 2
        let rows = (host.count + columns - 1) / columns
        let target = CGSize(width: size.width, height: max(size.height, CGFloat(rows) * rowHeight + 30))
        if frame.size != target { setFrameSize(target) }
        needsDisplay = true
    }
    func tile(_ i: Int) -> CGRect {
        CGRect(
            x: margin + CGFloat(i % columns) * cellWidth, y: 16 + CGFloat(i / columns) * rowHeight,
            width: cellWidth, height: rowHeight)
    }
    func primeViewport() {
        guard let host else { return }
        let start = max(0, Int(visibleRect.minY / rowHeight) * columns)
        let end = min(host.count, start + columns * (2 + Int(visibleRect.height / rowHeight)))
        guard start < end else { return }
        for i in start..<end { request(i) }
    }
    func revealSelection() {
        if let i = host?.selected.first { scrollToVisible(tile(i)) }
    }
    private func index(_ p: CGPoint) -> Int? {
        guard let host, cellWidth > 0, p.x >= margin, p.y >= 16 else { return nil }
        let col = Int((p.x - margin) / cellWidth)
        let i = Int((p.y - 16) / rowHeight) * columns + col
        return col < columns && i < host.count ? i : nil
    }
    #if CLIO_QA
        func renderedPages() -> Int {
            queue.waitUntilAllOperationsAreFinished()
            return (0..<(host?.count ?? 0)).filter { source?.cache.object(forKey: NSNumber(value: $0)) != nil }
                .count
        }
    #endif
    private func request(_ i: Int) {
        guard let source, pending.insert(i).inserted else { return }
        queue.addOperation { [weak self, weak source] in
            guard let source else { return }
            let image = autoreleasepool { source.image(i) }
            OperationQueue.main.addOperation { [weak self] in
                guard let self, self.source === source else { return }
                self.pending.remove(i)
                if image != nil {
                    self.setNeedsDisplay(self.tile(i))
                }
            }
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let host, let doc = host.reader?.current, host.count > 0 else { return }
        let visible = dirtyRect.intersection(visibleRect)
        guard !visible.isEmpty else { return }
        let low = max(0, Int((visible.minY - 16) / rowHeight) * columns)
        let high = min(host.count, (Int(visible.maxY / rowHeight) + 1) * columns)
        guard low < high else { return }
        for i in low..<high {
            let cell = tile(i)
            guard cell.intersects(visible), let p = doc.page(at: i) else { continue }
            let selected = host.selected.contains(i)
            if selected {
                irisInk.withAlphaComponent(0.085).setFill()
                NSBezierPath(roundedRect: cell.insetBy(dx: 4, dy: 3), xRadius: 11, yRadius: 11).fill()
            }
            let size = Paper(p).size
            let scale = min((cell.width - 34) / max(1, size.width), 169 / max(1, size.height))
            let rect = CGRect(
                x: cell.midX - size.width * scale / 2, y: cell.minY + 100 - size.height * scale / 2,
                width: size.width * scale, height: size.height * scale
            ).integral
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowOffset = CGSize(width: 0, height: -2)
            shadow.shadowBlurRadius = 6
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.14)
            shadow.set()
            NSColor.white.setFill()
            rect.fill()
            NSGraphicsContext.restoreGraphicsState()
            if let image = source?.cache.object(forKey: NSNumber(value: i)) {
                image.draw(
                    in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil
                )
            } else {
                request(i)
            }
            if selected {
                irisInk.setStroke()
                let path = NSBezierPath(roundedRect: rect.insetBy(dx: -2, dy: -2), xRadius: 3, yRadius: 3)
                path.lineWidth = 2
                path.stroke()
            }
            func text(_ value: String, _ y: CGFloat, _ font: NSFont, _ ink: NSColor) {
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
                let s = value as NSString
                s.draw(
                    at: CGPoint(x: cell.midX - s.size(withAttributes: attrs).width / 2, y: cell.minY + y),
                    withAttributes: attrs)
            }
            text(
                "\(i+1)", 192, .monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
                selected ? irisInk : primaryInk)
            text(Paper.label(size), 209, .systemFont(ofSize: 10.5), quietInk)
        }
        if let dest = insertion {
            let t = tile(min(dest, host.count - 1))
            irisInk.setFill()
            NSBezierPath(
                roundedRect: CGRect(
                    x: (dest == host.count ? t.maxX : t.minX) - 1.5, y: t.minY + 14, width: 3, height: 196),
                xRadius: 1.5, yRadius: 1.5
            ).fill()
        }
    }
    override func mouseDown(with event: NSEvent) {
        guard let host else { return }
        window?.makeFirstResponder(self)
        press = nil
        let p = convert(event.locationInWindow, from: nil)
        guard let i = index(p) else { return }
        if event.clickCount == 2 {
            host.reader?.closeOrganizer(page: i)
            return
        }
        if event.modifierFlags.contains(.shift) {
            host.selected = IndexSet(integersIn: min(i, anchor)...max(i, anchor))
        } else if event.modifierFlags.contains(.command) {
            if host.selected.contains(i) {
                if host.selected.count > 1 { host.selected.remove(i) }
            } else {
                host.selected.insert(i)
            }
            anchor = i
        } else {
            if !host.selected.contains(i) { host.selected = IndexSet(integer: i) }
            anchor = i
            press = p
            clicked = i
        }
        host.update()
    }
    override func mouseDragged(with event: NSEvent) {
        guard let press, let host else { return }
        autoscroll(with: event)
        let p = convert(event.locationInWindow, from: nil)
        guard hypot(press.x - p.x, press.y - p.y) > 4 else { return }
        let row = max(0, Int((p.y - 16) / rowHeight))
        let col = max(0, min(columns, Int(((p.x - margin) / max(1, cellWidth)).rounded())))
        insertion = min(host.count, row * columns + col)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        guard press != nil else { return }
        press = nil
        if let insertion {
            host?.apply("reorder", destination: insertion)
        } else if let clicked {
            host?.selected = IndexSet(integer: clicked)
        }
        insertion = nil
        clicked = nil
        host?.update()
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let host, let i = index(convert(event.locationInWindow, from: nil)) else { return nil }
        if !host.selected.contains(i) {
            host.selected = IndexSet(integer: i)
            anchor = i
            host.update()
        }
        return host.contextMenu()
    }
    @objc override func selectAll(_ sender: Any?) { host?.perform("selectAll", from: nil) }
    override func keyDown(with event: NSEvent) {
        guard let host else { return }
        switch event.keyCode {
        case 53:
            if press != nil {
                insertion = nil
                press = nil
                needsDisplay = true
            } else {
                host.reader?.closeOrganizer()
            }
        case 36, 76: host.reader?.closeOrganizer()
        case 51, 117: host.apply("remove")
        case 123...126:
            let delta = [-1, 1, columns, -columns][Int(event.keyCode) - 123]
            let i = max(0, min(host.count - 1, (host.selected.first ?? 0) + delta))
            host.selected = IndexSet(integer: i)
            anchor = i
            revealSelection()
            host.update()
        default: super.keyDown(with: event)
        }
    }
}
