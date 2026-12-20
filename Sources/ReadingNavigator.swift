import AppKit
import PDFKit

/// A presentation-only container. A second document can make this reader much
/// narrower than the window. In that case tools float and never force a split.
final class ReadingStage: NSView {
    weak var reader: Reader?
    private(set) var railFloats = false
    var preferredSidebarWidth: CGFloat?
    private var floating = [ObjectIdentifier: Bool]()

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Include the five points just outside the shelf in the resize target.
        if let board = reader?.pins, !board.isHidden, !board.collapsed {
            let p = board.rim.convert(point, from: superview)
            if board.rim.zone(at: p) != nil { return board.rim }
        }
        return super.hitTest(point)
    }

    private static let slideKey = "Clio.sidebar"
    private var motion: SidebarMotion?

    private final class SidebarMotion {
        let panel: CALayer
        let edge: CGFloat
        weak var unclipped: CALayer?

        init(_ panel: CALayer, from edge: CGFloat) {
            self.panel = panel
            self.edge = edge
        }
    }

    // Closing releases the live thumbnail list immediately. Keep only the
    // sidebar pixels for the slide out, never an image of the PDF.
    private func outgoingPanel(_ nav: ReadingNavigator) -> CALayer? {
        guard let bitmap = nav.bitmapImageRepForCachingDisplay(in: nav.bounds) else { return nil }
        nav.cacheDisplay(in: nav.bounds, to: bitmap)
        guard let image = bitmap.cgImage else { return nil }
        let panel = CALayer()
        panel.contents = image
        panel.frame = nav.frame.offsetBy(dx: -nav.frame.width, dy: 0)
        panel.zPosition = 1
        if railFloats, let rail = nav.layer {
            panel.shadowOpacity = rail.shadowOpacity
            panel.shadowRadius = rail.shadowRadius
            panel.shadowOffset = rail.shadowOffset
        }
        return panel
    }

    func changeSidebar(_ nav: ReadingNavigator, animated: Bool, layout: () -> Void) {
        guard animated, let reader, let container = layer, window?.isVisible == true,
            !isHiddenOrHasHiddenAncestor, !bounds.isEmpty, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        else {
            stopSidebarMotion()
            layout()
            return
        }
        let page = reader.visiblePage
        func paperFrame() -> CGRect {
            guard let page else { return .zero }
            let box = reader.pdf.convert(page.bounds(for: reader.pdf.displayBox), from: page)
            return convert(box, from: reader.pdf)
        }

        // Reverse a running transition at its on-screen position.
        var paper = paperFrame()
        var edge = reader.navigatorVisible ? nav.frame.width : 0
        if let motion {
            edge = motion.panel.presentation()?.frame.maxX ?? motion.edge
            if let ink = reader.overlay.layer, let visible = ink.presentation(), let stage = container.presentation() {
                paper = visible.convert(ink.convert(paper, from: container), to: stage)
            }
        }
        stopSidebarMotion()
        let panel = reader.navigatorVisible ? outgoingPanel(nav) : nav.layer
        layout()
        let distance = edge - (reader.navigatorVisible ? nav.frame.width : 0)
        guard let panel, nav.frame.width > 0, distance.isFinite, abs(distance) > 0.5 else { return }

        let slide = SidebarMotion(panel, from: edge)
        motion = slide
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self, weak slide] in
            guard let self, let slide, self.motion === slide else { return }
            self.stopSidebarMotion()
        }
        defer { CATransaction.commit() }
        if !reader.navigatorVisible { container.addSublayer(panel) }
        let shift = CABasicAnimation(keyPath: "transform")
        shift.duration = 0.20 * sqrt(min(1, abs(distance) / nav.frame.width))
        shift.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 0.68, 0.30, 1)
        shift.fromValue = NSValue(caTransform3D: CATransform3DMakeTranslation(distance, 0, 0))
        shift.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        panel.add(shift, forKey: Self.slideKey)

        let target = paperFrame()
        guard target.width > 0, paper.width > 0, target != paper else { return }
        // Clip at the pane edge until the narrower viewport is in place.
        if let clip = reader.clip?.layer, clip.masksToBounds {
            slide.unclipped = clip
            clip.masksToBounds = false
        }
        // Animate the paper and ink in their own coordinate spaces. The
        // scrollbars stay put and PDFKit only lays out the final zoom once.
        let ratio = paper.width / target.width
        for case let sheet? in [reader.pdf.documentView?.layer, reader.overlay.layer] {
            guard let parent = sheet.superlayer else { continue }
            let old = parent.convert(paper, from: container)
            let new = parent.convert(target, from: container)
            let pivot = sheet.position
            var initial = CATransform3DMakeScale(ratio, ratio, 1)
            initial.m41 = old.midX - pivot.x - (new.midX - pivot.x) * ratio
            initial.m42 = old.midY - pivot.y - (new.midY - pivot.y) * ratio
            shift.fromValue = NSValue(caTransform3D: initial)
            sheet.add(shift, forKey: Self.slideKey)
        }
    }

    func stopSidebarMotion() {
        guard let motion else { return }
        self.motion = nil
        motion.unclipped?.masksToBounds = true
        motion.panel.removeAnimation(forKey: Self.slideKey)
        if motion.panel !== reader?.nav?.layer { motion.panel.removeFromSuperlayer() }
        reader?.pdf.documentView?.layer?.removeAnimation(forKey: Self.slideKey)
        reader?.overlay.layer?.removeAnimation(forKey: Self.slideKey)
    }

    override func draw(_ dirtyRect: NSRect) {
        canvasTone.setFill()
        dirtyRect.fill()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { stopSidebarMotion() }
        super.viewWillMove(toWindow: newWindow)
    }

    func resizeSidebar(to newWidth: CGFloat) {
        stopSidebarMotion()
        guard bounds.width > 0 else { return }
        let maxW = min(420, max(222, (bounds.width * 0.45).rounded()))
        preferredSidebarWidth = min(maxW, max(180, newWidth.rounded()))
        place()
    }

    func place() {
        guard let reader, bounds.width > 0, bounds.height > 0 else { return }
        let width = bounds.width
        let rail = reader.nav
        let shown = reader.navigatorVisible
        let compactPreview = reader.preview && width < 684
        let defaultWidth = compactPreview ? 202 : min(272, max(222, (width * 0.222).rounded()))
        let sideWidth = min(
            width,
            preferredSidebarWidth.map { min(min(420, max(222, (width * 0.45).rounded())), max(180, $0)) }
                ?? defaultWidth)
        railFloats = shown && width < (reader.preview ? 520 : 684)
        let left = shown && !railFloats ? sideWidth : 0
        if let rail {
            rail.isHidden = !shown
            if shown {
                rail.frame = CGRect(x: 0, y: 0, width: sideWidth, height: bounds.height)
                configureShadow(on: rail, floating: railFloats)
                rail.window?.invalidateCursorRects(for: rail.resizeHandle)
            }
        }
        let area = CGRect(x: left, y: 0, width: max(1, width - left), height: bounds.height)
        let rect = reader.pins.place(in: area, hidden: railFloats || reader.cropMode)
        if reader.scrollHost.frame != rect {
            stopSidebarMotion()
            reader.scrollHost.frame = rect
        }
    }

    private func configureShadow(on view: NSView, floating value: Bool) {
        let key = ObjectIdentifier(view)
        if floating[key] == value { return }
        floating[key] = value
        view.wantsLayer = true
        view.layer?.masksToBounds = false
        view.layer?.shadowColor = NSColor.black.cgColor
        view.layer?.shadowRadius = 12
        view.layer?.shadowOpacity = value ? 0.18 : 0
        view.layer?.shadowOffset = CGSize(width: 0, height: -3)
    }

    override func layout() {
        super.layout()
        place()
    }
}

/// Section names and page numbers share a native outline. Only the visible cells
/// of a result list ask PDFKit for text, even for very common search words.
final class ReadingNavigator: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTableViewDataSource,
    NSTableViewDelegate
{
    enum Mode: Int { case chapters, pages, notes, bookmarks, results }
    struct Note {
        let page: Int
        let mark: PDFAnnotation
    }
    weak var reader: Reader?
    private let chooser = NSSegmentedControl(
        labels: ["目录", "页面", "批注", "书签"], trackingMode: .selectOne, target: nil, action: nil)
    private let header = NSView()
    private var symbolsOnly = false
    private let resultTitle = label("搜索结果", 13, .semibold)
    private let outline = NSOutlineView()
    private let list = NavigatorListView()
    private let chapterScroll = NSScrollView(), listScroll = NSScrollView()
    private let placeholder = label("", 12, .regular, .secondaryLabelColor)
    private let fillColor = headerTone
    let resizeHandle = EdgeHandle(.vertical)
    private var dragBaseWidth: CGFloat = 0
    private var tracking = false
    private var loaded = false
    private var pendingScan: DispatchWorkItem?
    private var scanToken: UInt64 = 0
    private var notes = [Note]()
    private var root: PDFOutline?
    private var requestedChapter: (item: PDFOutline, origin: CGPoint)?
    private var destinations = [(Int, CGFloat, PDFOutline)]()
    private var cached = [ObjectIdentifier: [PDFOutline]]()
    private(set) var mode: Mode = .chapters
    private(set) var normalMode: Mode = .chapters

    init(_ reader: Reader) {
        self.reader = reader
        super.init(frame: NSRect(x: 0, y: 0, width: 234, height: 520))
        autoresizesSubviews = false
        chooser.segmentStyle = .rounded
        chooser.controlSize = .regular
        chooser.font = .systemFont(ofSize: 11.5, weight: .medium)
        chooser.segmentDistribution = .fillEqually
        chooser.target = self
        chooser.action = #selector(switchToTab)
        chooser.setAccessibilityLabel("文档导航")
        let close = Tool("xmark", "", "收起侧栏") { [weak reader] in reader?.setNavigator(false) }
        close.image = systemIcon("xmark", 11)
        close.tint = .secondaryLabelColor
        header.addSubview(chooser)
        header.addSubview(resultTitle)
        header.addSubview(close)
        let thumbs = reader.thumbs
        thumbs.backgroundColor = fillColor
        thumbs.maximumNumberOfColumns = 1
        thumbs.thumbnailSize = NSSize(width: 135, height: 169)
        thumbs.labelFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        for view in [header, chapterScroll, listScroll, thumbs, placeholder, resizeHandle] { addSubview(view) }
        resizeHandle.onBegin = { [weak self] in self?.dragBaseWidth = self?.bounds.width ?? 234 }
        resizeHandle.onDrag = { [weak self] delta in
            guard let self else { return }
            self.reader?.stage.resizeSidebar(to: self.dragBaseWidth + delta)
        }
        placeholder.alignment = .center
        placeholder.maximumNumberOfLines = 2
        placeholder.cell?.wraps = true
        configure(outline, chapterScroll, "文档目录")
        configure(list, listScroll, "批注列表")
        outline.delegate = self
        outline.dataSource = self
        outline.outlineTableColumn = outline.tableColumns[0]
        outline.autoresizesOutlineColumn = false
        outline.indentationPerLevel = 13
        outline.rowHeight = 28
        outline.target = self
        outline.action = #selector(activateChapter)
        list.delegate = self
        list.dataSource = self
        list.rowHeight = 64
        list.target = self
        list.action = #selector(activateResult)
        list.onDelete = { [weak self] row in self?.deleteRow(row) }
        list.contextMenuProvider = { [weak self] row in self?.menuForRow(row) }
        outline.setAccessibilityLabel("文档目录")
        list.setAccessibilityLabel("批注")
        normalMode = (reader.current?.outlineRoot?.numberOfChildren ?? 0) > 0 ? .chapters : .pages
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { pendingScan?.cancel() }

    private func configure(_ table: NSTableView, _ scroll: NSScrollView, _ key: String) {
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(key))
        col.resizingMask = []
        col.minWidth = 1
        col.maxWidth = 1024
        table.addTableColumn(col)
        table.headerView = nil
        table.allowsMultipleSelection = false
        table.selectionHighlightStyle = .regular
        table.style = .inset
        table.allowsColumnResizing = false
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.backgroundColor = .clear
        table.autoresizingMask = [.width]
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.hasHorizontalScroller = false
        scroll.documentView = table
    }

    override func layout() {
        super.layout()
        let w = bounds.width - 1
        let base = max(0, bounds.height - 44)
        header.frame = NSRect(x: 0, y: base, width: w, height: 44)
        let size: CGFloat = w < 210 ? 10.5 : 11.5
        if chooser.font?.pointSize != size { chooser.font = .systemFont(ofSize: size, weight: .medium) }
        if symbolsOnly != (w < 180) {
            symbolsOnly = w < 180
            let symbols = ["list.bullet", "square.grid.2x2", "text.bubble", "bookmark"]
            for (i, name) in ["目录", "页面", "批注", "书签"].enumerated() {
                chooser.setLabel(symbolsOnly ? "" : name, forSegment: i)
                let icon = symbolsOnly ? systemIcon(symbols[i], 11) : nil
                icon?.accessibilityDescription = name
                chooser.setImage(icon, forSegment: i)
                chooser.setToolTip(name, forSegment: i)
            }
        }
        let width = min(188, max(95, floor(w * 0.60)))
        if let thumbs = reader?.thumbs, thumbs.thumbnailSize.width != width {
            thumbs.thumbnailSize = NSSize(width: width, height: round(width * 1.25))
        }
        chooser.frame = NSRect(x: 9, y: 9, width: max(1, w - 49), height: 25)
        centerLabel(resultTitle, x: 15, containerHeight: 44, width: max(1, w - 51))
        header.subviews.last?.frame = NSRect(x: w - 35, y: 8, width: 28, height: 28)
        for v in [chapterScroll, listScroll, reader?.thumbs].compactMap({ $0 }) {
            v.frame = NSRect(x: 0, y: 0, width: max(1, w), height: base)
        }
        // The first layout can happen before a newly installed document view
        // receives its final sidebar width.
        for scroll in [chapterScroll, listScroll] where !scroll.isHidden {
            guard let table = scroll.documentView as? NSTableView else { continue }
            scroll.tile()
            let width = scroll.contentSize.width
            if width > 0 && abs(table.frame.width - width) > 0.5 {
                table.setFrameSize(NSSize(width: width, height: table.frame.height))
            }
            // Inset rows have a 16pt leading and trailing margin.
            let available = max(1, width - 32)
            if let column = table.tableColumns.first, abs(column.width - available) > 0.5 {
                column.width = available
            }
        }
        placeholder.frame = NSRect(x: 9, y: max(0, base * 0.62 - 24), width: max(1, w - 18), height: 48)
        resizeHandle.frame = NSRect(x: max(0, bounds.width - 6), y: 0, width: 6, height: bounds.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        fillColor.setFill()
        bounds.fill()
        dividerTone.setFill()
        NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
    }

    @objc private func switchToTab() {
        guard let next = Mode(rawValue: chooser.selectedSegment) else { return }
        show(next)
    }

    func reset() {
        scanToken &+= 1
        pendingScan?.cancel()
        pendingScan = nil
        destinations.removeAll()
        requestedChapter = nil
        cached.removeAll()
        root = nil
        loaded = false
        notes.removeAll()
        tracking = true
        outline.reloadData()
        list.reloadData()
        tracking = false
        if !isHidden { show(mode) }
    }

    func show(_ option: Mode) {
        guard let r = reader else { return }
        mode = option
        if option != .results { normalMode = option }
        scanToken &+= 1
        pendingScan?.cancel()
        pendingScan = nil
        chooser.isHidden = option == .results
        resultTitle.isHidden = option != .results
        chooser.selectedSegment = normalMode.rawValue
        chapterScroll.isHidden = option != .chapters
        listScroll.isHidden = option != .results && option != .notes && option != .bookmarks
        r.thumbs.isHidden = option != .pages
        if option == .pages, r.thumbs.pdfView !== r.pdf { r.thumbs.pdfView = r.pdf }
        if option != .pages, r.thumbs.pdfView != nil { r.thumbs.pdfView = nil }
        placeholder.isHidden = true
        switch option {
        case .chapters:
            if !loaded { prepareChapters() }
            if root?.numberOfChildren ?? 0 == 0 {
                empty("此文档没有目录\n切换到“页面”按缩略图浏览")
            } else {
                syncChapter()
            }
        case .pages: break
        case .notes:
            notes.removeAll()
            list.setAccessibilityLabel("批注")
            list.reloadData()
            empty("正在查找批注…")
            scanNotes(startingAt: 0, token: scanToken, staged: [])
        case .bookmarks:
            list.setAccessibilityLabel("书签")
            list.reloadData()
            if r.bookmarks.isEmpty { empty("按⌘D为当前页添加书签") }
        case .results:
            list.setAccessibilityLabel("搜索结果")
            showResults()
        }
        needsLayout = true
    }

    func reloadNotes() {
        guard mode == .notes, !isHidden else { return }
        scanToken &+= 1
        pendingScan?.cancel()
        pendingScan = nil
        scanNotes(startingAt: 0, token: scanToken, staged: [])
    }

    func hide() {
        scanToken &+= 1
        pendingScan?.cancel()
        pendingScan = nil
        if let t = reader?.thumbs {
            t.isHidden = true
            t.pdfView = nil
        }
    }

    private func empty(_ text: String) {
        placeholder.stringValue = text
        placeholder.isHidden = false
    }

    private func children(_ item: PDFOutline?) -> [PDFOutline] {
        guard let item else { return [] }
        let key = ObjectIdentifier(item)
        if let old = cached[key] { return old }
        let all = (0..<item.numberOfChildren).compactMap { item.child(at: $0) }
        cached[key] = all
        return all
    }

    private func prepareChapters() {
        guard let r = reader else { return }
        loaded = true
        root = r.current?.outlineRoot
        tracking = true
        outline.reloadData()
        let items = children(root)
        let expand = items.count <= 16
        func visit(_ node: PDFOutline, depth: Int) {
            guard depth < 24 else { return }
            if let d = node.destination, let p = d.page {
                let rawY = d.point.y
                let y: CGFloat
                if rawY.isFinite && rawY != kPDFDestinationUnspecifiedValue {
                    let rawX = d.point.x
                    let pt = CGPoint(
                        x: rawX.isFinite && rawX != kPDFDestinationUnspecifiedValue ? rawX : 0, y: rawY)
                    y = pt.applying(p.transform(for: .cropBox)).y
                } else {
                    y = CGFloat.greatestFiniteMagnitude
                }
                destinations.append((r.index(p), y, node))
            }
            if node.numberOfChildren != 0 {
                if depth == 0 && (expand || node.isOpen) { outline.expandItem(node) }
                for child in children(node) { visit(child, depth: depth + 1) }
            }
        }
        for item in items { visit(item, depth: 0) }
        destinations.sort { $0.0 == $1.0 ? $0.1 > $1.1 : $0.0 < $1.0 }
        tracking = false
    }

    func syncChapter() {
        guard !tracking, mode == .chapters, !isHidden,
            let r = reader
        else { return }
        // Sample at the same height as scrollTo, including when two pages are visible.
        let b = r.pdf.bounds
        let probe = CGPoint(x: b.midX, y: b.minY + b.height * (r.pdf.isFlipped ? 0.38 : 0.62))
        guard let page = r.pdf.page(for: probe, nearest: false) ?? r.visiblePage else { return }
        let current = r.index(page)
        let y = r.pdf.convert(probe, to: page).applying(page.transform(for: .cropBox)).y
        let item =
            destinations.last { $0.0 < current || ($0.0 == current && $0.1 >= y) }
            ?? destinations.first(where: { $0.0 == current })
        var chapter = item?.2
        // On the first and last page the clip view may clamp the requested scroll.
        if let request = requestedChapter, let origin = r.clip?.bounds.origin,
            abs(request.origin.y - origin.y) < 2,
            let target = request.item.destination?.page, r.pdf.visiblePages.contains(target)
        {
            chapter = request.item
        } else {
            requestedChapter = nil
        }
        var i = -1
        while let node = chapter {
            i = outline.row(forItem: node)
            if i >= 0 { break }
            chapter = node.parent
        }
        guard i != outline.selectedRow else { return }
        tracking = true
        if i >= 0 {
            outline.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
            outline.scrollRowToVisible(i)
        } else {
            outline.deselectAll(nil)
        }
        tracking = false
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        children(item as? PDFOutline ?? root).count
    }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? PDFOutline)?.numberOfChildren ?? 0 > 0
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        children(item as? PDFOutline ?? root)[index]
    }
    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        let level = outlineView.level(forItem: item)
        switch level {
        case 0: return 30
        case 1: return 26
        default: return 24
        }
    }
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? PDFOutline else { return nil }
        let cell = ReadingRow.dequeue(outlineView)
        let name = node.label?.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") ?? ""
        let page = node.destination?.page.flatMap { reader?.index($0) }
        let level = max(0, outlineView.level(forItem: node))
        cell.render(name.isEmpty ? "无标题" : name, page: page, chapterLevel: level)
        return cell
    }

    @objc private func activateChapter() {
        guard !tracking, let r = reader, outline.selectedRow >= 0,
            let item = outline.item(atRow: outline.selectedRow) as? PDFOutline
        else { return }
        if let dest = item.destination {
            r.visit(dest, title: item.label)
            if let origin = r.clip?.bounds.origin, r.focusRect?.0 === dest.page {
                requestedChapter = (item, origin)
                syncChapter()
            }
        } else if item.numberOfChildren > 0 {
            if outline.isItemExpanded(item) { outline.collapseItem(item) } else { outline.expandItem(item) }
        } else if let action = item.action {
            r.pdf.perform(action)
        }
    }

    private func scanNotes(startingAt start: Int, token: UInt64, staged: [Note]) {
        guard token == scanToken, mode == .notes, let d = reader?.current else { return }
        var batch = staged
        let until = min(d.pageCount, start + 12)
        for index in start..<until {
            guard let p = d.page(at: index) else { continue }
            for a in p.annotations {
                let name = (a.type ?? "").replacingOccurrences(of: "/", with: "")
                if ReadingRow.markNames[name] != nil { batch.append(Note(page: index, mark: a)) }
            }
        }
        if until == d.pageCount {
            pendingScan = nil
            notes = batch
            placeholder.isHidden = !notes.isEmpty
            if notes.isEmpty { empty("还没有批注\n选中文字即可高亮或加下划线") }
            list.reloadData()
        } else {
            if until % 60 == 0 {
                notes = batch
                placeholder.isHidden = !notes.isEmpty
                list.reloadData()
            }
            let job = DispatchWorkItem { [weak self] in
                self?.scanNotes(startingAt: until, token: token, staged: batch)
            }
            pendingScan = job
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.01, execute: job)
        }
    }

    func showResults(_ reload: Bool = true) {
        guard mode == .results, let r = reader, !isHidden else { return }
        let count = r.findHits.count
        resultTitle.stringValue = count > 0 ? "搜索结果 · \(count)" : "搜索结果"
        if reload { list.reloadData() }
        placeholder.isHidden = count > 0
        if count == 0 {
            if r.finder.stringValue.isEmpty {
                empty("输入要查找的内容")
            } else {
                empty(r.searching ? "正在搜索…" : "未找到匹配项")
            }
        }
        if r.hitIndex >= 0 && r.hitIndex < count && r.hitIndex != list.selectedRow {
            list.selectRowIndexes(IndexSet(integer: r.hitIndex), byExtendingSelection: false)
            list.scrollRowToVisible(r.hitIndex)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        if mode == .bookmarks { return reader?.bookmarks.count ?? 0 }
        return mode == .results ? (reader?.findHits.count ?? 0) : notes.count
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, let r = reader else { return nil }
        let cell = ReadingRow.dequeue(tableView)
        if mode == .bookmarks, r.bookmarkedPages.indices.contains(row) {
            let page = r.bookmarkedPages[row]
            cell.render(
                "第\(page+1)页", detail: r.bookmarks[page] ?? "",
                deleteHelp: "移除书签"
            ) { [weak r] in
                r?.removeBookmark(at: page)
            }
        } else if mode == .results, r.findHits.indices.contains(row) {
            let match = r.findHits[row]
            guard let p = match.pages.first else { return nil }
            let context = match.copy() as? PDFSelection
            context?.extend(atStart: 15)
            context?.extend(atEnd: 45)
            let line = (context?.string ?? match.string ?? "").split(whereSeparator: { $0.isWhitespace })
                .joined(separator: " ")
            cell.render("第\(r.index(p)+1)页", detail: line, term: r.finder.stringValue)
        } else if mode == .notes, notes.indices.contains(row) {
            let note = notes[row]
            let a = note.mark
            let type = ReadingRow.markNames[(a.type ?? "").replacingOccurrences(of: "/", with: "")] ?? "批注"
            let comment = a.contents?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let text = comment.isEmpty ? (a.page?.selection(for: a.bounds)?.string ?? type) : comment
            cell.render(
                type, page: note.page, detail: text, swatchColor: a.color,
                deleteHelp: r.permission ? "删除批注" : nil,
                onDelete: r.permission
                    ? { [weak r, weak a] in
                        guard let r, let a, let p = a.page else { return }
                        r.deleteAnnotation(a, on: p)
                    } : nil
            )
        } else {
            return nil
        }
        return cell
    }
    func deleteRow(_ row: Int) {
        guard let r = reader, row >= 0 else { return }
        if mode == .bookmarks, r.bookmarkedPages.indices.contains(row) {
            r.removeBookmark(at: r.bookmarkedPages[row])
        } else if mode == .notes, notes.indices.contains(row), r.permission, let p = notes[row].mark.page {
            r.deleteAnnotation(notes[row].mark, on: p)
        }
    }
    private func menuForRow(_ row: Int) -> NSMenu? {
        guard let r = reader, row >= 0 else { return nil }
        let menu = NSMenu()
        if mode == .bookmarks, r.bookmarkedPages.indices.contains(row) {
            let page = r.bookmarkedPages[row]
            menu.addItem(
                Choice("前往此页") { [weak r] in
                    r?.jumpToPage(page, flash: true)
                    r?.dismissFloatingNavigator()
                })
            menu.addItem(.separator())
            menu.addItem(Choice("移除书签") { [weak r] in r?.removeBookmark(at: page) })
            return menu
        }
        if mode == .notes, notes.indices.contains(row) {
            let mark = notes[row].mark
            menu.addItem(
                Choice("前往批注") { [weak r, weak mark] in
                    if let mark, let p = mark.page {
                        r?.show(p, mark.bounds)
                        r?.dismissFloatingNavigator()
                    }
                })
            if r.permission {
                if AnnotationPalette.isEditableType(mark.type) {
                    menu.addItem(
                        Choice("编辑批注…") { [weak r, weak mark] in
                            if let mark, let p = mark.page {
                                r?.dismissFloatingNavigator()
                                r?.show(p, mark.bounds)
                                r?.editAnnotation(mark, on: p)
                            }
                        })
                }
                menu.addItem(.separator())
                menu.addItem(
                    Choice("删除批注") { [weak r, weak mark] in
                        guard let r, let mark, let p = mark.page else { return }
                        r.deleteAnnotation(mark, on: p)
                    })
            }
            return menu
        }
        return nil
    }
    @objc private func activateResult() {
        let i = list.selectedRow
        guard let r = reader, i >= 0 else { return }
        if mode == .bookmarks, r.bookmarkedPages.indices.contains(i) {
            r.jumpToPage(r.bookmarkedPages[i], flash: true)
        } else if mode == .results {
            r.chooseHit(i)
        } else if notes.indices.contains(i), let p = notes[i].mark.page {
            r.show(p, notes[i].mark.bounds)
        }
        r.dismissFloatingNavigator()
    }
}

private final class NavigatorListView: NSTableView {
    var onDelete: ((Int) -> Void)?
    var contextMenuProvider: ((Int) -> NSMenu?)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117, selectedRow >= 0 {
            onDelete?(selectedRow)
            return
        }
        super.keyDown(with: event)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0 else { return nil }
        selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        return contextMenuProvider?(row)
    }
}

private final class ReadingRow: NSTableCellView {
    static let markNames = [
        "Highlight": "高亮", "Underline": "下划线", "StrikeOut": "删除线",
        "Text": "便签", "FreeText": "文本", "Square": "矩形", "Circle": "椭圆",
        "Ink": "手写", "Stamp": "图章", "Line": "直线", "Polygon": "多边形",
        "PolyLine": "折线", "Squiggly": "波浪线", "Caret": "插入标记",
    ]
    private let title = label("", 13)
    private let page = label("", 11, .regular, .secondaryLabelColor)
    private let snippet = label("", 12)
    private let removeButton = CloseButton("移除")
    private var deleteAction: (() -> Void)?
    private var chapterLevel: Int?
    private var swatchColor: NSColor?
    private var hovering = false
    private var tracking: NSTrackingArea?

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            applyChapterColors()
            needsDisplay = true
        }
    }

    static func dequeue(_ table: NSTableView) -> ReadingRow {
        let key = NSUserInterfaceItemIdentifier("clio-reader-row")
        if let cell = table.makeView(withIdentifier: key, owner: nil) as? ReadingRow { return cell }
        let cell = ReadingRow()
        cell.identifier = key
        cell.addSubview(cell.title)
        cell.addSubview(cell.page)
        cell.addSubview(cell.snippet)
        cell.addSubview(cell.removeButton)
        cell.removeButton.handler = { [weak cell] in cell?.deleteAction?() }
        cell.removeButton.isHidden = true
        cell.textField = cell.title
        cell.title.maximumNumberOfLines = 1
        cell.title.cell?.usesSingleLineMode = true
        cell.title.cell?.wraps = false
        cell.title.lineBreakMode = .byTruncatingTail
        cell.clipsToBounds = true
        cell.page.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        cell.page.alignment = .right
        cell.snippet.maximumNumberOfLines = 2
        cell.snippet.cell?.wraps = true
        return cell
    }
    override func prepareForReuse() {
        super.prepareForReuse()
        hovering = false
        removeButton.isHidden = true
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        var options: NSTrackingArea.Options = [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect]
        if let window {
            let local = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            let inside = bounds.contains(local)
            hovering = inside
            removeButton.isHidden = deleteAction == nil || !hovering
            if inside { options.insert(.assumeInside) }
        }
        let area = NSTrackingArea(rect: .zero, options: options, owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
    }
    override func mouseEntered(with event: NSEvent) {
        hovering = true
        if deleteAction != nil { removeButton.isHidden = false }
    }
    override func mouseExited(with event: NSEvent) {
        hovering = false
        if deleteAction != nil { removeButton.isHidden = true }
    }
    override func layout() {
        super.layout()
        let detailed = !snippet.isHidden
        let deleteW: CGFloat = deleteAction != nil ? 22 : 0
        let w = page.isHidden ? 0 : min(bounds.width * 0.42, page.intrinsicContentSize.width + 5)
        let titleX: CGFloat = chapterLevel != nil ? 2 : (swatchColor != nil ? 16 : 4)
        let titleH = min(bounds.height, ceil(title.intrinsicContentSize.height))
        let y = detailed ? bounds.height - 22 : floor(bounds.midY - titleH / 2)
        let titleMidY = y + titleH / 2
        let rightEdge = bounds.width - 4 - deleteW
        title.frame = CGRect(
            x: titleX, y: y, width: max(1, rightEdge - w - titleX - (w > 0 ? 4 : 0)),
            height: titleH)
        let pageH = ceil(page.intrinsicContentSize.height)
        page.frame = CGRect(
            x: rightEdge - w,
            y: floor(titleMidY - pageH / 2),
            width: w, height: pageH)
        removeButton.frame = CGRect(
            x: bounds.width - 24, y: floor(titleMidY - 10),
            width: 20, height: 20)
        snippet.frame = CGRect(x: 4, y: 5, width: max(1, bounds.width - 8), height: max(1, y - 7))
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if let swatchColor {
            let swatch = AnnotationPalette.swatch(for: swatchColor)
            let dot = NSBezierPath(ovalIn: NSRect(x: 4, y: bounds.height - 17, width: 8, height: 8))
            swatch.chip.setFill()
            dot.fill()
            swatch.border.withAlphaComponent(0.85).setStroke()
            dot.lineWidth = 0.75
            dot.stroke()
        }
    }
    private func applyChapterColors() {
        guard let level = chapterLevel else { return }
        let selected = backgroundStyle == .emphasized
        let size: CGFloat = level == 0 ? 13 : level == 1 ? 12.5 : 12
        title.font = .systemFont(ofSize: size, weight: level == 0 ? .semibold : level == 1 ? .medium : .regular)
        title.textColor = selected ? .alternateSelectedControlTextColor : (level < 2 ? primaryInk : quietInk)
        page.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        page.textColor = selected ? .alternateSelectedControlTextColor : quietInk
    }
    func render(
        _ text: String, page n: Int? = nil, chapterLevel: Int? = nil, detail: String? = nil,
        term: String = "", swatchColor: NSColor? = nil, deleteHelp: String? = nil,
        onDelete: (() -> Void)? = nil
    ) {
        self.chapterLevel = chapterLevel
        self.swatchColor = swatchColor
        self.deleteAction = onDelete
        if let deleteHelp {
            removeButton.toolTip = deleteHelp
            removeButton.setAccessibilityLabel(deleteHelp)
        }
        removeButton.isHidden = onDelete == nil || !hovering
        page.isHidden = n == nil
        page.stringValue = n.map { String($0 + 1) } ?? ""
        title.stringValue = text
        if chapterLevel != nil {
            applyChapterColors()
        } else {
            title.font = .systemFont(
                ofSize: detail == nil ? 13 : 11.5, weight: detail != nil ? .medium : .regular)
            title.textColor = detail == nil ? .labelColor : .secondaryLabelColor
            page.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            page.textColor = .secondaryLabelColor
        }
        snippet.isHidden = detail == nil
        if let detail {
            let attr = NSMutableAttributedString(string: detail)
            if !term.isEmpty {
                let range = (detail as NSString).range(of: term, options: .caseInsensitive)
                if range.location != NSNotFound {
                    attr.addAttributes(
                        [
                            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                            .backgroundColor: NSColor.systemYellow.withAlphaComponent(0.35),
                        ], range: range)
                }
            }
            snippet.attributedStringValue = attr
        }
        toolTip = detail ?? text
        setAccessibilityLabel([text, detail, n.map { "第\($0+1)页" }].compactMap { $0 }.joined(separator: "，"))
        needsLayout = true
        needsDisplay = true
    }
}
