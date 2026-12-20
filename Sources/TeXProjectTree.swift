import AppKit

final class TeXProjectTree: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    var onSelect: ((URL) -> Void)?
    var onClose: (() -> Void)?
    var onResize: ((CGFloat) -> Void)?

    private let header = NSView()
    private let titleLabel = label("项目文件", 13, .semibold)
    private let refreshButton = Tool("arrow.clockwise", "", "刷新文件列表") {}
    private let closeButton = Tool("xmark", "", "收起项目文件") {}
    private let scroll = NSScrollView()
    private let outline = NSOutlineView()
    private let empty = label("没有可显示的项目文件", 12, .regular, .secondaryLabelColor)
    let resizeHandle = EdgeHandle(.vertical)

    private var roots = [TeXTreeNode]()
    private var rootFolder: URL?
    private var mainFile: URL?
    private var activeFile: URL?
    private var loadTicket = 0
    private var tracking = false
    private var dragBaseWidth: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizesSubviews = false
        refreshButton.image = systemIcon("arrow.clockwise", 12)
        refreshButton.tint = .secondaryLabelColor
        refreshButton.handler = { [weak self] in
            guard let self, let folder = self.rootFolder else { return }
            self.reload(rootFolder: folder, mainFile: self.mainFile, activeFile: self.activeFile)
        }
        closeButton.image = systemIcon("xmark", 11)
        closeButton.tint = .secondaryLabelColor
        closeButton.handler = { [weak self] in self?.onClose?() }
        header.addSubview(titleLabel)
        header.addSubview(refreshButton)
        header.addSubview(closeButton)
        addSubview(header)

        FileTreeRow.configure(outline)
        outline.delegate = self
        outline.dataSource = self
        outline.target = self
        outline.action = #selector(activateRow)
        outline.setAccessibilityLabel("项目文件")

        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.hasHorizontalScroller = false
        scroll.documentView = outline
        addSubview(scroll)

        empty.alignment = .center
        empty.isHidden = true
        addSubview(empty)

        resizeHandle.onBegin = { [weak self] in self?.dragBaseWidth = self?.bounds.width ?? 220 }
        resizeHandle.onDrag = { [weak self] delta in
            guard let self else { return }
            self.onResize?(self.dragBaseWidth + delta)
        }
        addSubview(resizeHandle)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = max(1, bounds.width - 1)
        let base = max(0, bounds.height - 44)
        header.frame = NSRect(x: 0, y: base, width: w, height: 44)
        centerLabel(titleLabel, x: 14, containerHeight: 44, width: max(1, w - 76))
        refreshButton.frame = NSRect(x: w - 64, y: 8, width: 28, height: 28)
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

    func reload(rootFolder: URL, mainFile: URL?, activeFile: URL?) {
        let folder = rootFolder.normalized
        self.rootFolder = folder
        self.mainFile = mainFile?.normalized
        self.activeFile = activeFile?.normalized
        loadTicket += 1
        let ticket = loadTicket
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let tree = TeXTreeNode.scan(rootFolder: folder)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.loadTicket == ticket else { return }
                self.roots = tree
                self.empty.isHidden = !tree.isEmpty
                self.tracking = true
                self.outline.reloadData()
                for node in tree.prefix(12) where node.isDirectory {
                    self.outline.expandItem(node)
                }
                if let active = self.activeFile {
                    self.expandAncestors(for: active, in: tree)
                    if let target = self.findNode(for: active, in: tree) {
                        let row = self.outline.row(forItem: target)
                        if row >= 0 {
                            self.outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                            self.outline.scrollRowToVisible(row)
                        }
                    }
                }
                self.tracking = false
            }
        }
    }

    private func expandAncestors(for target: URL, in nodes: [TeXTreeNode]) {
        let path = target.path
        for node in nodes where node.isDirectory {
            let prefix = node.url.path.hasSuffix("/") ? node.url.path : node.url.path + "/"
            if path.hasPrefix(prefix) {
                outline.expandItem(node)
                expandAncestors(for: target, in: node.children)
            }
        }
    }

    private func findNode(for target: URL, in nodes: [TeXTreeNode]) -> TeXTreeNode? {
        for node in nodes {
            if !node.isDirectory && node.url == target { return node }
            if node.isDirectory, let found = findNode(for: target, in: node.children) { return found }
        }
        return nil
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? TeXTreeNode)?.children.count ?? roots.count
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? TeXTreeNode)?.isDirectory == true
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? TeXTreeNode)?.children[index] ?? roots[index]
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? TeXTreeNode else { return nil }
        let cell = FileTreeRow.dequeue(outlineView)
        cell.render(
            url: node.url, isMain: !node.isDirectory && node.url == mainFile, isDirectory: node.isDirectory)
        return cell
    }

    @objc private func activateRow() {
        guard !tracking, outline.selectedRow >= 0,
            let node = outline.item(atRow: outline.selectedRow) as? TeXTreeNode
        else { return }
        if node.isDirectory {
            if outline.isItemExpanded(node) { outline.collapseItem(node) } else { outline.expandItem(node) }
            return
        }
        onSelect?(node.url)
    }
}

final class FileTreeRow: NSTableCellView {
    private let glyph = NSImageView()
    private let title = label("", 12.5)
    private let badge = label("主文件", 10.5, .medium, teal)

    static func configure(_ outline: NSOutlineView) {
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("clio-files"))
        col.resizingMask = .autoresizingMask
        col.minWidth = 1
        col.maxWidth = 1024
        outline.addTableColumn(col)
        outline.headerView = nil
        outline.outlineTableColumn = col
        outline.allowsMultipleSelection = false
        outline.selectionHighlightStyle = .regular
        outline.style = .inset
        outline.allowsColumnResizing = false
        outline.allowsColumnReordering = false
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.intercellSpacing = NSSize(width: 0, height: 2)
        outline.backgroundColor = .clear
        outline.indentationPerLevel = 12
        outline.rowHeight = 26
    }

    static func dequeue(_ table: NSOutlineView) -> FileTreeRow {
        let key = NSUserInterfaceItemIdentifier("clio-file-row")
        if let cell = table.makeView(withIdentifier: key, owner: nil) as? FileTreeRow { return cell }
        let cell = FileTreeRow()
        cell.identifier = key
        cell.addSubview(cell.glyph)
        cell.addSubview(cell.title)
        cell.addSubview(cell.badge)
        cell.textField = cell.title
        cell.badge.alignment = .right
        return cell
    }

    override func layout() {
        super.layout()
        let badgeW: CGFloat = badge.isHidden ? 0 : 40
        glyph.frame = CGRect(x: 4, y: floor(bounds.midY - 7), width: 15, height: 14)
        title.frame = CGRect(
            x: 23, y: floor(bounds.midY - 8.5), width: max(1, bounds.width - 27 - badgeW), height: 17)
        badge.frame = CGRect(
            x: bounds.width - badgeW - 4, y: floor(bounds.midY - 7.5), width: badgeW, height: 15)
    }

    func render(url: URL, isMain: Bool = false, isDirectory: Bool) {
        let name = url.name
        let icon: String
        if isDirectory {
            icon = "folder"
        } else {
            switch url.ext {
            case "tex", "latex": icon = "doc.text"
            case "bib": icon = "books.vertical"
            case "pdf": icon = "doc.richtext"
            case "md", "markdown", "mdown": icon = "note.text"
            case "png", "jpg", "jpeg", "svg", "eps", "webp", "heic", "gif", "tif", "tiff": icon = "photo"
            default: icon = "doc"
            }
        }
        glyph.image = systemIcon(icon, 12.5)
        glyph.contentTintColor = isDirectory ? quietInk : (isMain ? teal : glyphTone)
        title.stringValue = name
        title.font = .systemFont(ofSize: 12.5, weight: isMain ? .medium : .regular)
        badge.isHidden = !isMain
        toolTip = name
        setAccessibilityLabel(isMain ? "\(name)（主文件）" : name)
        needsLayout = true
    }
}
