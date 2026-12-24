import AppKit

struct OutlineItem: Equatable {
    let id: Int
    let level: Int
    let text: String
    let line: Int
    let from: Int
    let to: Int

    init?(_ dict: [String: Any]) {
        guard let id = dict["id"] as? Int,
            let level = dict["level"] as? Int,
            let text = dict["text"] as? String,
            let line = dict["line"] as? Int,
            let from = dict["from"] as? Int,
            let to = dict["to"] as? Int
        else { return nil }
        self.id = id
        self.level = max(1, min(6, level))
        self.text = text
        self.line = line
        self.from = from
        self.to = to
    }
}

private final class OutlineNode {
    let item: OutlineItem
    let pathKey: String
    var children = [OutlineNode]()
    init(item: OutlineItem, pathKey: String) {
        self.item = item
        self.pathKey = pathKey
    }
}

private final class OutlineRowCell: NSTableCellView {
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLabel.maximumNumberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.cell?.truncatesLastVisibleLine = true
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    func render(_ node: OutlineNode, active: Bool) {
        let level = node.item.level
        let weight: NSFont.Weight = active ? .semibold : (level == 1 ? .semibold : level == 2 ? .medium : .regular)
        let size: CGFloat = level == 1 ? 12.5 : 12
        titleLabel.font = .systemFont(ofSize: size, weight: weight)
        titleLabel.textColor = active ? teal : (level <= 2 ? primaryInk : quietInk)
        titleLabel.stringValue = node.item.text
        toolTip = node.item.text
    }
}

final class MarkdownOutline: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    var onSelect: ((OutlineItem) -> Void)?
    var onClose: (() -> Void)?
    var onResize: ((CGFloat) -> Void)?

    private let header = NSView()
    private let titleLabel = label("大纲", 13, .semibold)
    private let closeButton = Tool("xmark", "", "收起大纲") {}
    private let scroll = NSScrollView()
    private let outline = NSOutlineView()
    private let empty = label("输入 # 标题 添加章节", 12, .regular, .secondaryLabelColor)
    let resizeHandle = EdgeHandle(.vertical)

    private var roots = [OutlineNode]()
    private var collapsedKeys = Set<String>()
    private var activeFrom = -1
    private var lastItems = [OutlineItem]()
    private var suppressCollapseRecord = false
    private var programmaticScroll = false
    private var pauseAutoFollowUntil: TimeInterval = 0
    private var dragBaseWidth: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizesSubviews = false
        closeButton.image = systemIcon("xmark", 11)
        closeButton.tint = .secondaryLabelColor
        closeButton.handler = { [weak self] in self?.onClose?() }
        header.addSubview(titleLabel)
        header.addSubview(closeButton)
        addSubview(header)

        let col = NSTableColumn(identifier: .init("outline"))
        col.resizingMask = .autoresizingMask
        outline.addTableColumn(col)
        outline.outlineTableColumn = col
        outline.headerView = nil
        outline.backgroundColor = .clear
        outline.rowSizeStyle = .custom
        outline.usesAutomaticRowHeights = true
        outline.indentationPerLevel = 12
        outline.focusRingType = .none
        outline.delegate = self
        outline.dataSource = self
        outline.target = self
        outline.action = #selector(activateRow)
        outline.setAccessibilityLabel("文档大纲")

        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.hasHorizontalScroller = false
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.documentView = outline
        NotificationCenter.default.addObserver(
            self, selector: #selector(userScrolled), name: NSView.boundsDidChangeNotification,
            object: scroll.contentView)
        addSubview(scroll)

        empty.alignment = .center
        empty.isHidden = false
        addSubview(empty)

        resizeHandle.onBegin = { [weak self] in self?.dragBaseWidth = self?.bounds.width ?? 220 }
        resizeHandle.onDrag = { [weak self] delta in
            guard let self else { return }
            self.onResize?(self.dragBaseWidth + delta)
        }
        addSubview(resizeHandle)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { NotificationCenter.default.removeObserver(self) }

    override func cancelOperation(_ sender: Any?) {
        onClose?()
    }

    @objc private func userScrolled() {
        if !programmaticScroll {
            pauseAutoFollowUntil = ProcessInfo.processInfo.systemUptime + 1.5
        }
    }

    override func layout() {
        super.layout()
        let w = max(1, bounds.width - 1)
        let base = max(0, bounds.height - 44)
        header.frame = NSRect(x: 0, y: base, width: w, height: 44)
        centerLabel(titleLabel, x: 14, containerHeight: 44, width: max(1, w - 48))
        closeButton.frame = NSRect(x: w - 35, y: 8, width: 28, height: 28)
        scroll.frame = NSRect(x: 0, y: 0, width: w, height: base)
        empty.frame = NSRect(x: 9, y: max(0, base * 0.6 - 14), width: max(1, w - 18), height: 24)
        resizeHandle.frame = NSRect(x: max(0, bounds.width - 6), y: 0, width: 6, height: bounds.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        headerTone.setFill()
        bounds.fill()
        dividerTone.setFill()
        NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
    }

    func update(items: [OutlineItem]) {
        guard items != lastItems else { return }
        lastItems = items
        roots = Self.buildTree(items)
        empty.isHidden = !roots.isEmpty
        suppressCollapseRecord = true
        outline.reloadData()
        restoreExpansion(roots)
        suppressCollapseRecord = false
        highlightActive(scroll: false)
    }

    func setActive(from: Int) {
        guard activeFrom != from else { return }
        activeFrom = from
        let allowScroll = ProcessInfo.processInfo.systemUptime >= pauseAutoFollowUntil
        highlightActive(scroll: allowScroll)
    }

    private func highlightActive(scroll: Bool) {
        guard activeFrom >= 0 else { return }
        if let target = findNode(from: activeFrom, in: roots) {
            let row = outline.row(forItem: target)
            if row >= 0 {
                programmaticScroll = true
                outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                if scroll { outline.scrollRowToVisible(row) }
                programmaticScroll = false
            }
        }
        outline.reloadData(forRowIndexes: IndexSet(integersIn: 0..<outline.numberOfRows), columnIndexes: IndexSet(integer: 0))
    }

    private func restoreExpansion(_ nodes: [OutlineNode]) {
        for node in nodes where !node.children.isEmpty {
            if collapsedKeys.contains(node.pathKey) {
                outline.collapseItem(node)
            } else {
                outline.expandItem(node)
            }
            restoreExpansion(node.children)
        }
    }

    private func findNode(from: Int, in nodes: [OutlineNode]) -> OutlineNode? {
        for node in nodes {
            if node.item.from == from { return node }
            if let hit = findNode(from: from, in: node.children) { return hit }
        }
        return nil
    }

    private static func buildTree(_ items: [OutlineItem]) -> [OutlineNode] {
        var rootNodes = [OutlineNode]()
        var stack = [OutlineNode]()
        var occurrences = [String: Int]()
        for item in items {
            while let last = stack.last, last.item.level >= item.level {
                stack.removeLast()
            }
            let parentPath = stack.last?.pathKey ?? ""
            let baseKey = parentPath + "/" + item.text
            let count = occurrences[baseKey] ?? 0
            occurrences[baseKey] = count + 1
            let node = OutlineNode(item: item, pathKey: "\(baseKey)#\(count)")
            if let parent = stack.last {
                parent.children.append(node)
            } else {
                rootNodes.append(node)
            }
            stack.append(node)
        }
        return rootNodes
    }

    @objc private func activateRow() {
        let row = outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow
        guard row >= 0, let node = outline.item(atRow: row) as? OutlineNode else { return }
        onSelect?(node.item)
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? OutlineNode)?.children.count ?? roots.count
    }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? OutlineNode).map { !$0.children.isEmpty } ?? false
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? OutlineNode)?.children[index] ?? roots[index]
    }
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? OutlineNode else { return nil }
        let id = NSUserInterfaceItemIdentifier("mdOutlineRow")
        let cell = (outlineView.makeView(withIdentifier: id, owner: self) as? OutlineRowCell)
            ?? {
                let c = OutlineRowCell()
                c.identifier = id
                return c
            }()
        cell.render(node, active: node.item.from == activeFrom)
        return cell
    }
    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !suppressCollapseRecord, let node = notification.userInfo?["NSObject"] as? OutlineNode else { return }
        collapsedKeys.insert(node.pathKey)
    }
    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !suppressCollapseRecord, let node = notification.userInfo?["NSObject"] as? OutlineNode else { return }
        collapsedKeys.remove(node.pathKey)
    }
}
